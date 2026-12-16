import XCTest
@testable import DeviceKit

final class PasteActionTests: XCTestCase {
    let clip = PhoneClipboard(phone: "R5", storage: 1, paths: ["/DCIM/a.jpg", "/DCIM/Trip"])
    let mac = URL(fileURLWithPath: "/Users/me/Desktop")

    func testClipboardRoundTrip() {
        XCTAssertEqual(PhoneClipboard.decode(clip.encoded()), clip)
        XCTAssertNil(PhoneClipboard.decode(Data("junk".utf8)))
        XCTAssertNil(PhoneClipboard.decode(nil))
    }

    func testPhoneItemsIntoPhone() {
        XCTAssertEqual(PasteAction.decide(phoneItems: clip, files: [], target: .phone(phone: "R5", storage: 1, folder: "/Download"), move: false),
                       .copyOnPhone(paths: clip.paths, storage: 1, into: "/Download"))
        XCTAssertEqual(PasteAction.decide(phoneItems: clip, files: [], target: .phone(phone: "R5", storage: 1, folder: "/Download"), move: true),
                       .moveOnPhone(paths: clip.paths, storage: 1, into: "/Download"))
        // Copying into the same folder is fine (makes copies); moving there does nothing.
        XCTAssertEqual(PasteAction.decide(phoneItems: clip, files: [], target: .phone(phone: "R5", storage: 1, folder: "/DCIM"), move: false),
                       .copyOnPhone(paths: clip.paths, storage: 1, into: "/DCIM"))
        if case .cannot = PasteAction.decide(phoneItems: clip, files: [], target: .phone(phone: "R5", storage: 1, folder: "/DCIM"), move: true) {} else { XCTFail() }
    }

    func testNotIntoItselfOrAnotherPhone() {
        if case .cannot = PasteAction.decide(phoneItems: clip, files: [], target: .phone(phone: "R5", storage: 1, folder: "/DCIM/Trip/Day 1"), move: false) {} else { XCTFail() }
        if case .cannot = PasteAction.decide(phoneItems: clip, files: [], target: .phone(phone: "R5", storage: 1, folder: "/DCIM/Trip"), move: false) {} else { XCTFail() }
        // "/DCIM/Trips" is not inside "/DCIM/Trip".
        XCTAssertEqual(PasteAction.decide(phoneItems: clip, files: [], target: .phone(phone: "R5", storage: 1, folder: "/DCIM/Trips"), move: false),
                       .copyOnPhone(paths: clip.paths, storage: 1, into: "/DCIM/Trips"))
        if case .cannot = PasteAction.decide(phoneItems: clip, files: [], target: .phone(phone: "OTHER", storage: 1, folder: "/"), move: false) {} else { XCTFail() }
    }

    func testAcrossStoragesCopyButNotMove() {
        XCTAssertEqual(PasteAction.decide(phoneItems: clip, files: [], target: .phone(phone: "R5", storage: 2, folder: "/"), move: false),
                       .copyOnPhone(paths: clip.paths, storage: 1, into: "/"))
        if case .cannot = PasteAction.decide(phoneItems: clip, files: [], target: .phone(phone: "R5", storage: 2, folder: "/"), move: true) {} else { XCTFail() }
    }

    func testPhoneItemsIntoMac() {
        XCTAssertEqual(PasteAction.decide(phoneItems: clip, files: [], target: .mac(mac), move: false), .copyToMac(paths: clip.paths, storage: 1, into: mac))
        XCTAssertEqual(PasteAction.decide(phoneItems: clip, files: [], target: .mac(mac), move: true), .moveToMac(paths: clip.paths, storage: 1, into: mac))
    }

    func testMacFiles() {
        let a = URL(fileURLWithPath: "/Users/me/Documents/a.pdf")
        let web = URL(string: "https://example.com/a.pdf")!
        XCTAssertEqual(PasteAction.decide(phoneItems: nil, files: [a, web], target: .phone(phone: "R5", storage: 1, folder: "/Download"), move: false),
                       .copyToPhone(files: [a], into: "/Download"))
        XCTAssertEqual(PasteAction.decide(phoneItems: nil, files: [a], target: .phone(phone: "R5", storage: 1, folder: "/Download"), move: true),
                       .moveToPhone(files: [a], into: "/Download"))
        XCTAssertEqual(PasteAction.decide(phoneItems: nil, files: [a], target: .mac(mac), move: false), .copyOnMac(files: [a], into: mac))
        XCTAssertEqual(PasteAction.decide(phoneItems: nil, files: [a], target: .mac(mac), move: true), .moveOnMac(files: [a], into: mac))
        if case .cannot = PasteAction.decide(phoneItems: nil, files: [a], target: .mac(a.deletingLastPathComponent()), move: true) {} else { XCTFail() }
        let folder = URL(fileURLWithPath: "/Users/me/Documents")
        if case .cannot = PasteAction.decide(phoneItems: nil, files: [folder], target: .mac(folder.appendingPathComponent("x")), move: false) {} else { XCTFail() }
        if case .cannot = PasteAction.decide(phoneItems: nil, files: [], target: .mac(mac), move: false) {} else { XCTFail() }
        // An empty phone clipboard falls back to the files.
        XCTAssertEqual(PasteAction.decide(phoneItems: PhoneClipboard(phone: "R5", storage: 1, paths: []), files: [a], target: .mac(mac), move: false),
                       .copyOnMac(files: [a], into: mac))
    }
}

final class MacCopyTests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("MacCopy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("from/Folder"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("to"), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: dir.appendingPathComponent("from/a.txt"))
        try Data("b".utf8).write(to: dir.appendingPathComponent("from/Folder/b.txt"))
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testCopyKeepsOriginalsAndNumbersClashes() throws {
        try Data("old".utf8).write(to: dir.appendingPathComponent("to/A.txt"))
        let out = try MacCopy.paste([dir.appendingPathComponent("from/a.txt"), dir.appendingPathComponent("from/Folder")],
                                    into: dir.appendingPathComponent("to"), move: false)
        XCTAssertEqual(out.map(\.lastPathComponent), ["a 2.txt", "Folder"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("from/a.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("to/Folder/b.txt").path))
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("to/A.txt"), encoding: .utf8), "old")
    }

    func testCopyIntoSameFolderMakesACopy() throws {
        let from = dir.appendingPathComponent("from")
        let out = try MacCopy.paste([from.appendingPathComponent("a.txt")], into: from, move: false)
        XCTAssertEqual(out.map(\.lastPathComponent), ["a copy.txt"])
        let again = try MacCopy.paste([from.appendingPathComponent("a.txt")], into: from, move: false)
        XCTAssertEqual(again.map(\.lastPathComponent), ["a copy 2.txt"])
    }

    func testMove() throws {
        let out = try MacCopy.paste([dir.appendingPathComponent("from/a.txt")], into: dir.appendingPathComponent("to"), move: true)
        XCTAssertEqual(out.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("from/a.txt").path))
        // Moving into the folder it's already in does nothing.
        XCTAssertTrue(try MacCopy.paste([out[0]], into: dir.appendingPathComponent("to"), move: true).isEmpty)
    }
}
