import XCTest
@testable import DeviceKit

final class AndroidNamesTests: XCTestCase {
    func testProblems() {
        XCTAssertNil(AndroidNames.problem(with: "IMG_0001.jpg"))
        XCTAssertNil(AndroidNames.problem(with: "Résumé 2026 (final).pdf"))
        XCTAssertNil(AndroidNames.problem(with: "🎉 party.mp4"))
        XCTAssertNotNil(AndroidNames.problem(with: "Meeting 10:30.pdf"))
        for c in ["\"", "*", ":", "<", ">", "?", "\\", "|", "\u{01}", "\u{7F}"] {
            XCTAssertNotNil(AndroidNames.problem(with: "a\(c)b"), c)
        }
        XCTAssertNotNil(AndroidNames.problem(with: "Notes."))
        XCTAssertNotNil(AndroidNames.problem(with: "Notes "))
        XCTAssertNotNil(AndroidNames.problem(with: ""))
        XCTAssertNotNil(AndroidNames.problem(with: ".."))
        XCTAssertNotNil(AndroidNames.problem(with: String(repeating: "a", count: 256)))
        XCTAssertNil(AndroidNames.problem(with: String(repeating: "a", count: 255)))
    }

    func testSafe() {
        XCTAssertEqual(AndroidNames.safe("Meeting 10:30.pdf"), "Meeting 10_30.pdf")
        XCTAssertEqual(AndroidNames.safe("What? *Really*.txt"), "What_ _Really_.txt")
        XCTAssertEqual(AndroidNames.safe("Notes. . "), "Notes")
        XCTAssertEqual(AndroidNames.safe("..."), "Untitled")
        XCTAssertEqual(AndroidNames.safe("fine.jpg"), "fine.jpg")
        // Composed form: e + combining acute becomes é.
        let decomposed = "Re\u{301}sume\u{301}.pdf"
        XCTAssertEqual(AndroidNames.safe(decomposed), "Résumé.pdf")
        XCTAssertEqual(AndroidNames.safe(decomposed).unicodeScalars.count, 10)
    }

    func testLongNamesKeepExtensionAndWholeCharacters() {
        let long = String(repeating: "😀", count: 100) + ".jpeg" // 400 bytes of emoji
        let safe = AndroidNames.safe(long)
        XCTAssertLessThanOrEqual(safe.utf8.count, 255)
        XCTAssertTrue(safe.hasSuffix(".jpeg"))
        XCTAssertTrue(safe.dropLast(5).allSatisfy { $0 == "😀" }, "cut through an emoji")
        let noExt = String(repeating: "x", count: 300)
        XCTAssertEqual(AndroidNames.safe(noExt).utf8.count, 255)
    }

    func testUniqueIgnoringCase() {
        XCTAssertEqual(AndroidNames.safe("a:b.txt", unlike: ["A_B.txt"]), "a_b 2.txt")
        XCTAssertEqual(AndroidNames.safe("a:b.txt", unlike: ["a_b.txt", "a_b 2.txt"]), "a_b 3.txt")
        XCTAssertEqual(AndroidNames.safe("a:b", unlike: ["a_b"]), "a_b 2")
        XCTAssertEqual(AndroidNames.safe("ok.txt", unlike: []), "ok.txt")
    }

    func testPlanForFilesAndFolders() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Names-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let folder = dir.appendingPathComponent("Trip: Goa")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Day 1?"), withIntermediateDirectories: true)
        for name in ["a:b.jpg", "a|b.jpg", "a_b.jpg", "fine.jpg"] { try Data().write(to: folder.appendingPathComponent(name)) }
        try Data().write(to: folder.appendingPathComponent("Day 1?/x*.png"))
        let plain = dir.appendingPathComponent("plain.txt")
        try Data().write(to: plain)
        let odd = dir.appendingPathComponent("10:30.txt")
        try Data().write(to: odd)

        let plan = AndroidNames.plan([folder, plain, odd], existing: ["10_30.txt"])
        XCTAssertEqual(plan.topLevel[folder], "Trip_ Goa")
        XCTAssertEqual(plan.topLevel[plain], "plain.txt")
        XCTAssertEqual(plan.topLevel[odd], "10_30 2.txt") // the phone already has 10_30.txt
        // Inside: a_b.jpg keeps its name; the two that clean to it get numbers.
        let inside = Set(plan.nested.values)
        XCTAssertEqual(inside, ["a_b 2.jpg", "a_b 3.jpg", "Day 1_", "x_.png"])
        XCTAssertNil(plan.nested[folder.appendingPathComponent("fine.jpg").path])
        XCTAssertEqual(plan.visible.count, 6)
    }

    func testUnicodeFormOnlyChangesAreSilent() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NFD-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("Cafe\u{301}.txt")
        try Data().write(to: url)
        let plan = AndroidNames.plan([url])
        XCTAssertEqual(plan.topLevel[url], "Café.txt")
        XCTAssertTrue(plan.visible.isEmpty)
    }
}

final class UploadRenameTests: XCTestCase {
    func testDemoPhoneAppliesTopLevelAndNestedRenames() async throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("Ren-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let phone = try DemoDevice(root: work.appendingPathComponent("phone"))
        phone.simulatesUSB = false
        let mac = work.appendingPathComponent("mac")
        let folder = mac.appendingPathComponent("Trip: Goa")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Day?"), withIntermediateDirectories: true)
        try Data([1]).write(to: folder.appendingPathComponent("a:b.jpg"))
        try Data([2]).write(to: folder.appendingPathComponent("Day?/c|d.jpg"))
        let file = mac.appendingPathComponent("10:30.txt")
        try Data([3]).write(to: file)

        let plan = AndroidNames.plan([folder, file])
        var renames = plan.nested
        for (url, name) in plan.topLevel where name != url.lastPathComponent { renames[url.path] = name }
        try await phone.upload([folder, file], to: "/Download", storage: 65537, renames: renames) { _ in }

        let download = try await phone.contents(of: "/Download", storage: 65537).map(\.name)
        XCTAssertTrue(download.contains("Trip_ Goa"), "\(download)")
        XCTAssertTrue(download.contains("10_30.txt"))
        let trip = try await phone.allItems(under: "/Download/Trip_ Goa", storage: 65537).map(\.path).sorted()
        XCTAssertEqual(trip, ["/Download/Trip_ Goa/Day_", "/Download/Trip_ Goa/Day_/c_d.jpg", "/Download/Trip_ Goa/a_b.jpg"])
        XCTAssertTrue(trip.allSatisfy { AndroidNames.problem(with: DevicePath.name(of: $0)) == nil })
    }
}
