import XCTest
@testable import DeviceKit

final class ResumeJournalTests: XCTestCase {
    var file: URL!
    override func setUp() { file = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString)/Unfinished.json") }
    override func tearDown() { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

    func task(_ phone: String, _ kind: ResumableTask.Kind = .copyToMac, ago: TimeInterval = 0) -> ResumableTask {
        ResumableTask(kind: kind, phone: phone, title: "t", started: Date(timeIntervalSince1970: 1_000_000 - ago),
                      storage: 1, phonePaths: ["/DCIM"], destination: "/tmp/x")
    }

    func testSavedAndReloadedPerPhoneOldestFirst() {
        let j = ResumeJournal(file: file)
        let newer = task("A"), older = task("A", .delete, ago: 50), other = task("B")
        j.add(newer); j.add(older); j.add(other)
        let reloaded = ResumeJournal(file: file)
        XCTAssertEqual(reloaded.pending(phone: "A").map(\.id), [older.id, newer.id])
        XCTAssertEqual(reloaded.pending(phone: "B"), [other])
        XCTAssertTrue(reloaded.pending(phone: "C").isEmpty)
    }

    func testUpdateRemoveAndEmptyFileGoesAway() {
        let j = ResumeJournal(file: file)
        let t = task("A")
        j.add(t)
        j.add(t) // adding again doesn't duplicate
        XCTAssertEqual(j.all.count, 1)
        j.update(t.id) { $0.reason = "The phone was disconnected." }
        XCTAssertEqual(ResumeJournal(file: file).all.first?.reason, "The phone was disconnected.")
        j.remove(t.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        j.add(task("A")); j.add(task("B"))
        j.removeAll(phone: "A")
        XCTAssertEqual(ResumeJournal(file: file).all.map(\.phone), ["B"])
    }

    func testCorruptFileStartsEmpty() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        XCTAssertTrue(ResumeJournal(file: file).all.isEmpty)
    }
}

final class ResumeRunnerTests: XCTestCase {
    var work: URL!
    var phone: DemoDevice!
    let s: UInt32 = 65537
    let fm = FileManager.default

    override func setUp() async throws {
        work = fm.temporaryDirectory.appendingPathComponent("Resume-\(UUID().uuidString)")
        phone = try DemoDevice(root: work.appendingPathComponent("phone"))
        phone.simulatesUSB = false
    }
    override func tearDown() { try? fm.removeItem(at: work) }

    @discardableResult
    func macFile(_ rel: String, _ bytes: Int) throws -> URL {
        let url = work.appendingPathComponent(rel)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<bytes).map { UInt8($0 % 251) }).write(to: url)
        return url
    }
    func size(_ url: URL) -> Int? { (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize }
    func phoneSizes(_ folder: String) async throws -> [String: Int64] {
        Dictionary(try await phone.allItems(under: folder, storage: s).filter { !$0.isFolder }.map { ($0.path, $0.size) }, uniquingKeysWith: { a, _ in a })
    }

    /// Puts a folder "Trip" (a.jpg 1000, b.jpg 2000, Day 2/c.mp4 3000, Empty/) on the phone in /Download.
    func seedPhone() async throws {
        try macFile("seed/Trip/a.jpg", 1000)
        try macFile("seed/Trip/b.jpg", 2000)
        try macFile("seed/Trip/Day 2/c.mp4", 3000)
        try fm.createDirectory(at: work.appendingPathComponent("seed/Trip/Empty"), withIntermediateDirectories: true)
        try macFile("seed/solo.txt", 10)
        try await phone.upload([work.appendingPathComponent("seed/Trip"), work.appendingPathComponent("seed/solo.txt")],
                               to: "/Download", storage: s) { _ in }
    }

    // Phone → Mac

    func testCopyToMacCarriesOnAndRedoesTheCutShortFile() async throws {
        try await seedPhone()
        let dest = work.appendingPathComponent("mac")
        try macFile("mac/Trip/a.jpg", 1000)   // arrived before the cable came out
        try macFile("mac/Trip/b.jpg", 700)    // cut short
        let task = ResumableTask(kind: .copyToMac, phone: "p", title: "", storage: s,
                                 phonePaths: ["/Download/Trip", "/Download/solo.txt"], destination: dest.path)
        let outcome = try await ResumeRunner.run(task, device: phone) { _ in }
        XCTAssertEqual(outcome, .init(done: 3, alreadyDone: 1))
        XCTAssertEqual(size(dest.appendingPathComponent("Trip/b.jpg")), 2000)
        XCTAssertEqual(size(dest.appendingPathComponent("Trip/Day 2/c.mp4")), 3000)
        XCTAssertEqual(size(dest.appendingPathComponent("solo.txt")), 10)
        XCTAssertTrue(fm.fileExists(atPath: dest.appendingPathComponent("Trip/Empty").path))
        XCTAssertFalse(fm.fileExists(atPath: dest.appendingPathComponent("Trip/b 2.jpg").path), "made a duplicate")
        // Bytes match the phone's.
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("Trip/Day 2/c.mp4")),
                       try Data(contentsOf: work.appendingPathComponent("seed/Trip/Day 2/c.mp4")))
        // Running again finds nothing to do.
        let again = try await ResumeRunner.run(task, device: phone) { _ in }
        XCTAssertEqual(again, .init(done: 0, alreadyDone: 4))
        // The phone is unchanged.
        let left = try await phoneSizes("/Download/Trip")
        XCTAssertEqual(left.count, 3)
    }

    func testCopyToMacSkipsSourcesDeletedFromThePhoneMeanwhile() async throws {
        try await seedPhone()
        let task = ResumableTask(kind: .copyToMac, phone: "p", title: "", storage: s,
                                 phonePaths: ["/Download/gone.jpg", "/Download/solo.txt"], destination: work.appendingPathComponent("m").path)
        let outcome = try await ResumeRunner.run(task, device: phone) { _ in }
        XCTAssertEqual(outcome.done, 1)
    }

    func testMoveToMacDeletesFromPhoneOnlyWhenAllArrived() async throws {
        try await seedPhone()
        let dest = work.appendingPathComponent("mac")
        try macFile("mac/Trip/a.jpg", 1000)
        let task = ResumableTask(kind: .moveToMac, phone: "p", title: "", storage: s,
                                 phonePaths: ["/Download/Trip"], destination: dest.path)
        _ = try await ResumeRunner.run(task, device: phone) { _ in }
        let still = try await phone.exists(["/Download/Trip"], storage: s)
        XCTAssertTrue(still.isEmpty, "moved folder should be gone from the phone")
        XCTAssertEqual(size(dest.appendingPathComponent("Trip/b.jpg")), 2000)
    }

    func testProgressIsReported() async throws {
        try await seedPhone()
        let seen = Counter()
        let task = ResumableTask(kind: .copyToMac, phone: "p", title: "", storage: s,
                                 phonePaths: ["/Download/Trip"], destination: work.appendingPathComponent("m").path)
        _ = try await ResumeRunner.run(task, device: phone) { _ in seen.add() }
        XCTAssertGreaterThan(seen.value, 0)
    }

    func testStopWhileResumingThrowsCancellation() async throws {
        try await seedPhone()
        let task = ResumableTask(kind: .copyToMac, phone: "p", title: "", storage: s,
                                 phonePaths: ["/Download/Trip"], destination: work.appendingPathComponent("m").path)
        let phone = self.phone!
        let t = Task { try await ResumeRunner.run(task, device: phone) { _ in } }
        t.cancel()
        do { _ = try await t.value } catch is CancellationError {} catch {}
        // Whatever arrived is whole; resuming again completes it.
        let outcome = try await ResumeRunner.run(task, device: phone) { _ in }
        XCTAssertEqual(outcome.done + outcome.alreadyDone, 3)
        XCTAssertEqual(size(work.appendingPathComponent("m/Trip/Day 2/c.mp4")), 3000)
    }

    // Mac → phone

    func testRemainingToPhonePlan() throws {
        let trip = work.appendingPathComponent("up/Trip: Goa")
        try macFile("up/Trip: Goa/a.jpg", 100)
        try macFile("up/Trip: Goa/b.jpg", 200)
        try macFile("up/Trip: Goa/.DS_Store", 5)
        try macFile("up/Trip: Goa/Sub/c.jpg", 300)
        let plan = ResumeRunner.remainingToPhone([trip], destination: "/Download", renames: [trip.path: "Trip_ Goa"],
                                                 onPhone: ["/Download/Trip_ Goa": -1, "/Download/Trip_ Goa/a.jpg": 100,
                                                           "/Download/Trip_ Goa/b.jpg": 50])
        XCTAssertEqual(plan.folders, ["/Download/Trip_ Goa/Sub"])
        XCTAssertEqual(plan.files.map(\.name).sorted(), ["b.jpg", "c.jpg"])
        XCTAssertEqual(plan.files.first { $0.name == "c.jpg" }?.folder, "/Download/Trip_ Goa/Sub")
        XCTAssertEqual(plan.alreadyDone, 1)
    }

    func testCopyToPhoneCarriesOnWithoutDuplicates() async throws {
        let trip = work.appendingPathComponent("up/Trip")
        try macFile("up/Trip/a.jpg", 1000)
        try macFile("up/Trip/b.jpg", 2000)
        try macFile("up/Trip/Sub/c.jpg", 3000)
        let odd = try macFile("up/10:30.txt", 44)
        // Before the cable came out: the folder, a.jpg whole and b.jpg cut short.
        try await phone.makeFolder(at: "/Download/Trip", storage: s)
        try macFile("partial/a.jpg", 1000)
        try macFile("partial/b.jpg", 300)
        try await phone.upload([work.appendingPathComponent("partial/a.jpg"), work.appendingPathComponent("partial/b.jpg")],
                               to: "/Download/Trip", storage: s) { _ in }
        let task = ResumableTask(kind: .copyToPhone, phone: "p", title: "", storage: s, macPaths: [trip.path, odd.path],
                                 destination: "/Download", renames: [odd.path: "10_30.txt"])
        let outcome = try await ResumeRunner.run(task, device: phone) { _ in }
        XCTAssertEqual(outcome, .init(done: 3, alreadyDone: 1))
        let sizes = try await phoneSizes("/Download")
        XCTAssertEqual(sizes["/Download/Trip/b.jpg"], 2000)
        XCTAssertEqual(sizes["/Download/Trip/Sub/c.jpg"], 3000)
        XCTAssertEqual(sizes["/Download/10_30.txt"], 44)
        XCTAssertNil(sizes["/Download/Trip/b 2.jpg"])
        XCTAssertTrue(fm.fileExists(atPath: trip.path), "a copy must keep the Mac originals")
        let again = try await ResumeRunner.run(task, device: phone) { _ in }
        XCTAssertEqual(again.done, 0)
    }

    func testMoveToPhoneTrashesOnlyOriginalsThatArrived() async throws {
        let a = try macFile("up/a.jpg", 1000)
        let b = try macFile("up/b.jpg", 2000)
        let task = ResumableTask(kind: .moveToPhone, phone: "p", title: "", storage: s, macPaths: [a.path, b.path], destination: "/Download")
        _ = try await ResumeRunner.run(task, device: phone) { _ in }
        XCTAssertFalse(fm.fileExists(atPath: a.path))
        XCTAssertFalse(fm.fileExists(atPath: b.path))
        let sizes = try await phoneSizes("/Download")
        XCTAssertEqual(sizes["/Download/b.jpg"], 2000)
    }

    func testMacSourceDeletedMeanwhileIsSkipped() async throws {
        let a = try macFile("up/a.jpg", 10)
        let task = ResumableTask(kind: .copyToPhone, phone: "p", title: "", storage: s,
                                 macPaths: [a.path, work.appendingPathComponent("up/gone.jpg").path], destination: "/Download")
        let outcome = try await ResumeRunner.run(task, device: phone) { _ in }
        XCTAssertEqual(outcome.done, 1)
    }

    // On the phone

    func testMoveOnPhoneMovesOnlyWhatsLeft() async throws {
        try await seedPhone()
        try await phone.makeFolder(at: "/Download/Into", storage: s)
        try await phone.move(["/Download/solo.txt"], storage: s, into: "/Download/Into") // done before the cut
        let task = ResumableTask(kind: .moveOnPhone, phone: "p", title: "", storage: s,
                                 phonePaths: ["/Download/solo.txt", "/Download/Trip"], destination: "/Download/Into")
        let outcome = try await ResumeRunner.run(task, device: phone) { _ in }
        XCTAssertEqual(outcome, .init(done: 1, alreadyDone: 1))
        let inside = try await phone.contents(of: "/Download/Into", storage: s).map(\.name).sorted()
        XCTAssertEqual(inside, ["Trip", "solo.txt"])
    }

    func testDeleteDeletesOnlyWhatsLeft() async throws {
        try await seedPhone()
        try await phone.delete(["/Download/solo.txt"], storage: s)
        let task = ResumableTask(kind: .delete, phone: "p", title: "", storage: s,
                                 phonePaths: ["/Download/solo.txt", "/Download/Trip"], destination: "/Download")
        let outcome = try await ResumeRunner.run(task, device: phone) { _ in }
        XCTAssertEqual(outcome, .init(done: 1, alreadyDone: 1))
        let left = try await phone.exists(["/Download/Trip"], storage: s)
        XCTAssertTrue(left.isEmpty)
    }

    func testBackupCarriesOn() async throws {
        try await seedPhone()
        let dest = work.appendingPathComponent("backup")
        try macFile("backup/Download/Trip/a.jpg", 1000)
        let task = ResumableTask(kind: .backup, phone: "p", title: "", storage: s, phonePaths: ["/Download/Trip"],
                                 destination: dest.path, labels: [""])
        let outcome = try await ResumeRunner.run(task, device: phone) { _ in }
        XCTAssertEqual(outcome.alreadyDone, 1)
        XCTAssertEqual(outcome.done, 2)
    }

    func testTaskSurvivesEncoding() throws {
        let t = ResumableTask(kind: .moveToPhone, phone: "R5CW", title: "Moving 3 items", storage: 65537,
                              macPaths: ["/a"], destination: "/DCIM", renames: ["/a": "b"], reason: "x")
        let back = try JSONDecoder().decode(ResumableTask.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(back, t)
        XCTAssertEqual(back.verb, "Move")
    }
}
