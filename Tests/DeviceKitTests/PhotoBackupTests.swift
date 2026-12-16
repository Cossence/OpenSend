import XCTest
@testable import DeviceKit

final class PhotoBackupTests: XCTestCase {
    var work: URL!
    var phone: DemoDevice!
    var backup: URL!
    let phoneStorage: UInt32 = 65537
    let sd: UInt32 = 131073

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("BackupTests-\(UUID().uuidString)")
        phone = try DemoDevice(root: work.appendingPathComponent("phone"))
        phone.simulatesUSB = false
        backup = work.appendingPathComponent("Backup")
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: work)
    }

    var sources: [PhotoBackup.Source] {
        PhotoBackup.defaultFolders.map { .init(storageID: phoneStorage, path: $0) }
            + [.init(storageID: sd, path: "/DCIM", label: "SD card")]
    }

    func phoneFile(_ path: String, storage: String = "Internal shared storage") -> URL {
        work.appendingPathComponent("phone/\(storage)\(path)")
    }

    func item(_ path: String, size: Int64 = 10, folder: Bool = false) -> DeviceItem {
        DeviceItem(path: path, name: DevicePath.name(of: path), isFolder: folder, size: size, modified: nil, storageID: 1)
    }

    // MARK: Choosing files

    func testOnlyVisibleMediaIsBackedUp() {
        XCTAssertTrue(PhotoBackup.isMedia(item("/DCIM/Camera/IMG_1.JPG")))
        XCTAssertTrue(PhotoBackup.isMedia(item("/DCIM/Camera/VID_1.mp4")))
        XCTAssertTrue(PhotoBackup.isMedia(item("/DCIM/Camera/IMG_1.heic")))
        XCTAssertTrue(PhotoBackup.isMedia(item("/DCIM/Camera/IMG_1.dng")))
        XCTAssertFalse(PhotoBackup.isMedia(item("/DCIM/Camera", folder: true)))
        XCTAssertFalse(PhotoBackup.isMedia(item("/DCIM/.thumbnails/1.jpg")))
        XCTAssertFalse(PhotoBackup.isMedia(item("/DCIM/Camera/.trashed-1712345678-IMG_2.jpg")))
        XCTAssertFalse(PhotoBackup.isMedia(item("/DCIM/Camera/.pending-1712345678-VID_2.mp4")))
        XCTAssertFalse(PhotoBackup.isMedia(item("/DCIM/Camera/notes.txt")))
        XCTAssertFalse(PhotoBackup.isMedia(item("/DCIM/Camera/.nomedia")))
    }

    func testRelativePaths() {
        XCTAssertEqual(PhotoBackup.relativePath(of: item("/DCIM/Camera/a.jpg"), label: ""), "DCIM/Camera/a.jpg")
        XCTAssertEqual(PhotoBackup.relativePath(of: item("/DCIM/Camera/a.jpg"), label: "SD card"), "SD card/DCIM/Camera/a.jpg")
    }

    func testPlanChecksDateAsWellAsSize() {
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        var phone = item("/DCIM/a.jpg", size: 10)
        phone = DeviceItem(path: phone.path, name: phone.name, isFolder: false, size: 10, modified: when, storageID: 1)
        let same: [String: ConflictFile] = ["DCIM/a.jpg": .init(name: "a.jpg", size: 10, modified: when.addingTimeInterval(1))]
        let changed: [String: ConflictFile] = ["DCIM/a.jpg": .init(name: "a.jpg", size: 10, modified: when.addingTimeInterval(3600))]
        XCTAssertEqual(PhotoBackup.plan(items: [(phone, "")]) { same[$0] }.toCopy.count, 0)
        XCTAssertEqual(PhotoBackup.plan(items: [(phone, "")]) { changed[$0] }.toCopy.count, 1)
    }

    func testPlanSkipsSameSizeAndRecopiesDifferentSize() {
        let items = [item("/DCIM/a.jpg", size: 10), item("/DCIM/b.jpg", size: 20), item("/DCIM/c.jpg", size: 30)]
        let existing: [String: ConflictFile] = ["DCIM/a.jpg": .init(name: "a.jpg", size: 10), "DCIM/b.jpg": .init(name: "b.jpg", size: 7)]
        let plan = PhotoBackup.plan(items: items.map { ($0, "") }) { existing[$0] }
        XCTAssertEqual(plan.toCopy.map(\.relativePath), ["DCIM/b.jpg", "DCIM/c.jpg"])
        XCTAssertEqual(plan.alreadyBackedUp, 1)
        XCTAssertEqual(plan.bytesAlreadyBackedUp, 10)
        XCTAssertEqual(plan.bytesToCopy, 50)
        XCTAssertEqual(plan.replacing, 1)
    }

    func testNamesDifferingOnlyInCaseGetSeparateFiles() {
        let items = [item("/DCIM/IMG.JPG"), item("/DCIM/img.jpg"), item("/DCIM/Img.jpg"), item("/DCIM/img 2.jpg")]
        let plan = PhotoBackup.plan(items: items.map { ($0, "") }) { _ in nil }
        let paths = plan.toCopy.map(\.relativePath)
        XCTAssertEqual(paths.count, 4)
        XCTAssertEqual(Set(paths.map { $0.lowercased() }).count, 4, "\(paths)")
    }

    func testPlanIsStableAcrossRuns() {
        let items = [item("/DCIM/b.jpg"), item("/DCIM/a.jpg"), item("/DCIM/A.jpg")]
        let first = PhotoBackup.plan(items: items.map { ($0, "") }) { _ in nil }.toCopy.map(\.relativePath)
        let second = PhotoBackup.plan(items: items.reversed().map { ($0, "") }) { _ in nil }.toCopy.map(\.relativePath)
        XCTAssertEqual(first, second)
    }

    // MARK: End to end with the demo phone

    func testFirstBackupCopiesEverythingWithLayoutAndDates() async throws {
        let plan = try await PhotoBackup.plan(sources: sources, device: phone, destination: backup)
        XCTAssertEqual(plan.toCopy.count, 36 + 8 + 6) // camera, screenshots, SD card camera
        XCTAssertEqual(plan.alreadyBackedUp, 0)
        let result = try await PhotoBackup.run(plan, device: phone, destination: backup) { _ in }
        XCTAssertEqual(result.copied, 50)
        XCTAssertEqual(result.bytesCopied, plan.bytesToCopy)

        let camera = try FileManager.default.contentsOfDirectory(atPath: backup.appendingPathComponent("DCIM/Camera").path)
        XCTAssertEqual(camera.count, 36)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backup.appendingPathComponent("SD card/DCIM/Camera").path).count, 6)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backup.appendingPathComponent("Pictures/Screenshots").path).count, 8)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.appendingPathComponent(".OpenSend-incoming").path))

        // Dates match the phone's.
        let entry = plan.toCopy[0]
        let copied = try FileManager.default.attributesOfItem(atPath: backup.appendingPathComponent(entry.relativePath).path)
        XCTAssertEqual((copied[.modificationDate] as! Date).timeIntervalSince1970, entry.item.modified!.timeIntervalSince1970, accuracy: 1)
        // Bytes match.
        let original = try Data(contentsOf: phoneFile(entry.item.path))
        XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent(entry.relativePath)), original)
    }

    func testSecondRunIsUpToDate() async throws {
        let first = try await PhotoBackup.plan(sources: sources, device: phone, destination: backup)
        try await PhotoBackup.run(first, device: phone, destination: backup) { _ in }
        let second = try await PhotoBackup.plan(sources: sources, device: phone, destination: backup)
        XCTAssertTrue(second.isUpToDate)
        XCTAssertEqual(second.alreadyBackedUp, 50)
    }

    func testNewPhotoOnPhoneIsTheOnlyOneCopied() async throws {
        try await PhotoBackup.run(try await PhotoBackup.plan(sources: sources, device: phone, destination: backup),
                                  device: phone, destination: backup) { _ in }
        try Data(repeating: 7, count: 1234).write(to: phoneFile("/DCIM/Camera/IMG_new.jpg"))
        let plan = try await PhotoBackup.plan(sources: sources, device: phone, destination: backup)
        XCTAssertEqual(plan.toCopy.map(\.relativePath), ["DCIM/Camera/IMG_new.jpg"])
        try await PhotoBackup.run(plan, device: phone, destination: backup) { _ in }
        let final = try await PhotoBackup.plan(sources: sources, device: phone, destination: backup)
        XCTAssertTrue(final.isUpToDate)
    }

    func testCutShortCopyIsReplacedAndOldGoesAway() async throws {
        let plan = try await PhotoBackup.plan(sources: sources, device: phone, destination: backup)
        try await PhotoBackup.run(plan, device: phone, destination: backup) { _ in }
        let victim = backup.appendingPathComponent(plan.toCopy[3].relativePath)
        try Data(repeating: 0, count: 5).write(to: victim) // a half-written file
        let again = try await PhotoBackup.plan(sources: sources, device: phone, destination: backup)
        XCTAssertEqual(again.toCopy.map(\.relativePath), [plan.toCopy[3].relativePath])
        XCTAssertEqual(again.replacing, 1)
        try await PhotoBackup.run(again, device: phone, destination: backup) { _ in }
        XCTAssertEqual(try Data(contentsOf: victim), try Data(contentsOf: phoneFile(plan.toCopy[3].item.path,
                                                                                  storage: plan.toCopy[3].item.storageID == sd ? "SD card" : "Internal shared storage")))
    }

    func testMissingFoldersAreFine() async throws {
        let plan = try await PhotoBackup.plan(sources: [.init(storageID: phoneStorage, path: "/NoSuchFolder"), .init(storageID: phoneStorage, path: "/Movies")],
                                              device: phone, destination: backup)
        XCTAssertTrue(plan.isUpToDate)
        XCTAssertEqual(plan.alreadyBackedUp, 0)
    }

    func testFailurePartWayKeepsFinishedFilesAndResumes() async throws {
        let plan = try await PhotoBackup.plan(sources: sources, device: phone, destination: backup)
        let flaky = FlakyDevice(wrapping: phone, failAfterBatches: 1)
        do {
            try await PhotoBackup.run(plan, device: flaky, destination: backup) { _ in }
            XCTFail("expected the cable to be pulled")
        } catch DeviceError.disconnected {}
        let resumed = try await PhotoBackup.plan(sources: sources, device: phone, destination: backup)
        XCTAssertGreaterThan(resumed.alreadyBackedUp, 0)
        XCTAssertLessThan(resumed.toCopy.count, plan.toCopy.count)
        XCTAssertEqual(resumed.alreadyBackedUp + resumed.toCopy.count, 50)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.appendingPathComponent(".OpenSend-incoming").path))
        try await PhotoBackup.run(resumed, device: phone, destination: backup) { _ in }
        let final = try await PhotoBackup.plan(sources: sources, device: phone, destination: backup)
        XCTAssertTrue(final.isUpToDate)
    }

    func testProgressIsOverallAndOnlyGoesUp() async throws {
        let plan = try await PhotoBackup.plan(sources: sources, device: phone, destination: backup)
        let seen = Recorder()
        try await PhotoBackup.run(plan, device: phone, destination: backup) { seen.add($0) }
        let all = seen.values
        XCTAssertFalse(all.isEmpty)
        XCTAssertTrue(all.allSatisfy { $0.bytesTotal == plan.bytesToCopy && $0.filesTotal == 50 })
        XCTAssertEqual(all.map(\.bytesDone), all.map(\.bytesDone).sorted())
        XCTAssertEqual(all.last?.bytesDone, plan.bytesToCopy)
        XCTAssertEqual(all.last?.filesDone, 50)
    }

    func testFreeSpace() {
        XCTAssertNotNil(PhotoBackup.freeSpace(at: backup))
        XCTAssertNotNil(PhotoBackup.freeSpace(at: backup.appendingPathComponent("not/made/yet")))
    }
}

final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [TransferProgress] = []
    func add(_ p: TransferProgress) { lock.lock(); items.append(p); lock.unlock() }
    var values: [TransferProgress] { lock.lock(); defer { lock.unlock() }; return items }
}

/// Passes calls to a real device but "loses the cable" after some downloads.
final class FlakyDevice: DeviceService, @unchecked Sendable {
    let inner: any DeviceService
    var remaining: Int
    init(wrapping inner: any DeviceService, failAfterBatches: Int) {
        self.inner = inner
        remaining = failAfterBatches
    }
    var info: DeviceInfo { inner.info }
    func storages() async throws -> [DeviceStorage] { try await inner.storages() }
    func contents(of path: String, storage: UInt32) async throws -> [DeviceItem] { try await inner.contents(of: path, storage: storage) }
    func download(_ paths: [String], storage: UInt32, to folder: URL, progress: @escaping @Sendable (TransferProgress) -> Void) async throws {
        if remaining == 0 {
            // Half the files arrive, then the cable is pulled.
            try await inner.download(Array(paths.prefix(paths.count / 2)), storage: storage, to: folder, progress: progress)
            // And one file only partly.
            if let last = paths.dropFirst(paths.count / 2).first {
                try Data(repeating: 1, count: 3).write(to: folder.appendingPathComponent(DevicePath.name(of: last)))
            }
            throw DeviceError.disconnected
        }
        remaining -= 1
        try await inner.download(paths, storage: storage, to: folder, progress: progress)
    }
    func upload(_ files: [URL], to path: String, storage: UInt32, renames: [String: String], progress: @escaping @Sendable (TransferProgress) -> Void) async throws {
        try await inner.upload(files, to: path, storage: storage, renames: renames, progress: progress)
    }
    func makeFolder(at path: String, storage: UInt32) async throws { try await inner.makeFolder(at: path, storage: storage) }
    func rename(_ path: String, to newName: String, storage: UInt32) async throws { try await inner.rename(path, to: newName, storage: storage) }
    func delete(_ paths: [String], storage: UInt32) async throws { try await inner.delete(paths, storage: storage) }
    func exists(_ paths: [String], storage: UInt32) async throws -> Set<String> { try await inner.exists(paths, storage: storage) }
    func move(_ paths: [String], storage: UInt32, into folder: String) async throws { try await inner.move(paths, storage: storage, into: folder) }
    func disconnect() async {}
}
