import XCTest
@testable import DeviceKit

/// Read-only checks against a real phone. Runs only when asked:
///
///   OPENSEND_PHONE_TEST=1 OPENSEND_KALAM_PATH=$PWD/Engine/build/kalam.dylib swift test --filter RealPhoneTests
///
/// It lists storages and folders and copies one small file to a temporary
/// folder on the Mac. It never changes anything on the phone.
final class RealPhoneTests: XCTestCase {
    func testReadOnlyTour() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OPENSEND_PHONE_TEST"] == "1", "set OPENSEND_PHONE_TEST=1")
        try XCTSkipUnless(KalamDevice.isEngineAvailable, KalamDevice.engineLoadError ?? "")

        let device = try await KalamDevice.connect()
        print("PHONE:", device.info.manufacturer, "|", device.info.model)

        let storages = try await device.storages()
        XCTAssertFalse(storages.isEmpty)
        for s in storages {
            print("STORAGE:", s.id, s.name, "removable:", s.isRemovable,
                  "free:", ByteCountFormatter.string(fromByteCount: s.freeSpace, countStyle: .file),
                  "of", ByteCountFormatter.string(fromByteCount: s.capacity, countStyle: .file))
        }

        let storage = storages[0].id
        let start = Date()
        let root = try await device.contents(of: "/", storage: storage)
        print("ROOT (\(root.count) items, \(Int(Date().timeIntervalSince(start) * 1000)) ms):",
              root.map { $0.name + ($0.isFolder ? "/" : "") }.sorted().joined(separator: ", "))
        XCTAssertFalse(root.isEmpty)

        // Find a small file to copy: DCIM/Camera, Download, or anywhere in root.
        var candidates = root.filter { !$0.isFolder }
        for folder in ["/DCIM/Camera", "/Download", "/Pictures/Screenshots", "/DCIM/Screenshots"] {
            if let list = try? await device.contents(of: folder, storage: storage) {
                print("FOLDER \(folder): \(list.count) items; first:",
                      list.prefix(3).map { "\($0.name) \($0.size)B \($0.modified.map { "\($0)" } ?? "no date")" })
                candidates += list.filter { !$0.isFolder }
            }
        }
        guard let file = candidates.filter({ $0.size > 0 && $0.size < 20_000_000 }).min(by: { $0.size < $1.size }) else {
            print("No small file found to copy; skipping the copy check.")
            await device.disconnect()
            return
        }

        let out = FileManager.default.temporaryDirectory.appendingPathComponent("OpenSend-phone-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }
        let progressCount = Counter()
        try await device.download([file.path], storage: storage, to: out) { _ in progressCount.add() }
        let copied = out.appendingPathComponent(file.name)
        let size = (try FileManager.default.attributesOfItem(atPath: copied.path)[.size] as? NSNumber)?.int64Value
        print("COPIED:", file.path, "→", size ?? -1, "bytes, progress callbacks:", progressCount.value)
        XCTAssertEqual(size, file.size)

        await device.disconnect()
    }

    /// Times the batch scan against the old per-file walk. Read-only.
    func testFastScan() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OPENSEND_PHONE_TEST"] == "1")
        let d = try await KalamDevice.connect()
        let st = try await d.storages()[0]
        for mode in ["all"] {
            let t = Date()
            do {
                let items = try await d.scanStorage(st.id, mode: mode)
                let r = StorageReport(items: items, capacity: st.capacity, freeSpace: st.freeSpace)
                print("FAST \(mode): \(items.count) items in \(String(format: "%.1f", Date().timeIntervalSince(t))) s; listed \(r.listedBytes/1_000_000) MB; folders \(items.filter(\.isFolder).count)")
                print("FAST \(mode) sample:", items.filter { $0.path.hasPrefix("/DCIM/Camera/") }.prefix(2).map { "\($0.path) \($0.size) \($0.modified as Any)" })
                print("FAST \(mode) top:", r.root.children.prefix(5).map { "\($0.name) \($0.bytes/1_000_000)" })
            } catch { print("FAST \(mode): error \(error)") }
        }
        await d.disconnect()
    }

    /// Compares the one-request folder listing with the old per-item walk,
    /// and times the phone's own thumbnails. Read-only.
    func testFastListingAndThumbnails() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OPENSEND_PHONE_TEST"] == "1")
        let d = try await KalamDevice.connect()
        let st = try await d.storages()[0].id
        func ms(_ t: Date) -> Int { Int(Date().timeIntervalSince(t) * 1000) }
        for path in ["/", "/DCIM", "/DCIM/Camera", "/Download"] {
            var t = Date()
            let slow = try await d.allItemsWalk(path, storage: st)
            let slowMs = ms(t)
            t = Date()
            let fast = try await d.contents(of: path, storage: st)
            let fastMs = ms(t)
            t = Date()
            _ = try await d.contents(of: path, storage: st, allProps: true)
            print("LIST \(path): walk \(slow.count) items \(slowMs) ms | 4 props \(fast.count) items \(fastMs) ms | all props \(ms(t)) ms")
            func key(_ i: DeviceItem) -> String { "\(i.path)|\(i.isFolder)|\(i.size)|\(i.modified?.timeIntervalSince1970 ?? 0)" }
            let onlySlow = Set(slow.map(key)).subtracting(fast.map(key))
            let onlyFast = Set(fast.map(key)).subtracting(slow.map(key))
            if !onlySlow.isEmpty { print("DIFF \(path) walk only:", onlySlow.sorted().prefix(3), "fast only:", onlyFast.sorted().prefix(3)) }
        }
        let photos = try await d.contents(of: "/DCIM/Camera", storage: st).filter { $0.name.lowercased().hasSuffix(".jpg") }.prefix(5)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opensend-thumbs")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for photo in photos {
            let t = Date()
            let url = dir.appendingPathComponent(photo.name)
            let ok = await d.thumbnail(of: photo, to: url)
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            print("THUMB \(photo.name) (\(photo.size / 1000) KB photo): \(ok ? "\(size / 1000) KB thumbnail" : "none") in \(ms(t)) ms")
        }
        for mode in ["", "allProps"] {
            let t = Date()
            let all = try await d.scanStorage(st, mode: mode)
            print("SCAN \(mode.isEmpty ? "selected props" : mode): \(all.count) items in \(ms(t)) ms")
        }
        if let photo = photos.first {
            let byID = dir.appendingPathComponent("by-id"), byPath = dir.appendingPathComponent("by-path")
            for folder in [byID, byPath] {
                try? FileManager.default.removeItem(at: folder)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            var t = Date()
            let updates = Counter()
            try await d.download([photo.path], storage: st, to: byID) { _ in updates.add() }
            print("DOWNLOAD \(photo.name) by id: \(ms(t)) ms, \(updates.value) progress updates")
            t = Date()
            try await d.downloadByPath([photo.path], storage: st, to: byPath)
            print("DOWNLOAD \(photo.name) by path: \(ms(t)) ms")
            let a = try Data(contentsOf: byID.appendingPathComponent(photo.name))
            let b = try Data(contentsOf: byPath.appendingPathComponent(photo.name))
            XCTAssertEqual(a, b, "by-id copy differs from by-path copy")
            let date = try FileManager.default.attributesOfItem(atPath: byID.appendingPathComponent(photo.name).path)[.modificationDate] as? Date
            print("DOWNLOAD identical: \(a == b), \(a.count) bytes; date on copy \(date as Any), on phone \(photo.modified as Any)")
        }
        await d.disconnect()
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }

}

/// Read-only checks of the newer features against a real phone (OPENSEND_PHONE_TEST=1).
/// Copies go to temporary folders on the Mac; nothing on the phone changes.
final class RealPhoneFeatureTests: XCTestCase {
    var device: KalamDevice!
    var storage: UInt32 = 0
    var scratch: URL!

    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OPENSEND_PHONE_TEST"] == "1", "set OPENSEND_PHONE_TEST=1")
        try XCTSkipUnless(KalamDevice.isEngineAvailable, KalamDevice.engineLoadError ?? "")
        device = try await KalamDevice.connect()
        storage = try await device.storages()[0].id
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("OpenSend-phone-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
        await device?.disconnect()
    }

    func testMacSeesThePhoneAndItsLinkSpeed() throws {
        let phone = try XCTUnwrap(PhoneDiagnosis.connectedPhone(), "macOS should list exactly one phone")
        print("USB:", phone.name, String(format: "%04x:%04x", phone.vendorID, phone.productID),
              phone.linkSpeed.map(USBDeviceSnapshot.describeLink) ?? "speed unknown",
              "owner:", phone.owner ?? "-", phone.interfaces.map { "\($0.name)=\($0.owner ?? "-")" })
        XCTAssertNotNil(phone.linkSpeed)
        switch PhoneDiagnosis.current() {
        case .ready, .blocked: break // blocked is right when another copy of OpenSend holds it
        case let other: XCTFail("unexpected \(other)")
        }
    }

    func testSpeedTest() async throws {
        let result = try await SpeedTest.run(device: device, storage: storage)
        print("SPEED:\n" + result.report)
        XCTAssertGreaterThan(result.megabytesPerSecond, 1)
    }

    func testBackupPlanAndResumeOnPhone() async throws {
        let sources = PhotoBackup.defaultFolders.map { PhotoBackup.Source(storageID: storage, path: $0) }
        var start = Date()
        let plan = try await PhotoBackup.plan(sources: sources, device: device, destination: scratch)
        print("BACKUP PLAN: \(plan.toCopy.count) files, \(TransferMath.size(plan.bytesToCopy)) in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
        XCTAssertGreaterThan(plan.toCopy.count, 0)
        XCTAssertTrue(plan.toCopy.allSatisfy { PhotoBackup.isMedia($0.item) })

        // Copy a few small ones, then check the plan sees them as backed up.
        var few = plan
        few.toCopy = Array(plan.toCopy.filter { $0.item.size < 8_000_000 }.prefix(5))
        few.bytesToCopy = few.toCopy.reduce(0) { $0 + $1.item.size }
        start = Date()
        let result = try await PhotoBackup.run(few, device: device, destination: scratch) { _ in }
        print("BACKUP RUN: \(result.copied) files, \(TransferMath.size(result.bytesCopied)) in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
        XCTAssertEqual(result.copied, few.toCopy.count)
        for entry in few.toCopy {
            let url = scratch.appendingPathComponent(entry.relativePath)
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual((attrs[.size] as? NSNumber)?.int64Value, entry.item.size, entry.relativePath)
            if let phoneDate = entry.item.modified {
                XCTAssertEqual((attrs[.modificationDate] as! Date).timeIntervalSince(phoneDate), 0, accuracy: 2, entry.relativePath)
            }
        }
        let again = try await PhotoBackup.plan(sources: sources, device: device, destination: scratch)
        XCTAssertEqual(again.alreadyBackedUp, few.toCopy.count)
        XCTAssertEqual(again.toCopy.count, plan.toCopy.count - few.toCopy.count)
    }

    func testStopFinishesCurrentFileThenStops() async throws {
        let camera = try await device.contents(of: "/DCIM/Camera", storage: storage)
        let photos = Array(camera.filter { !$0.isFolder && $0.size > 1_000_000 && $0.size < 15_000_000 }.prefix(12))
        try XCTSkipIf(photos.count < 6, "need a few photos in DCIM/Camera")
        let device = self.device!, storage = self.storage, scratch = self.scratch!
        let started = Counter()
        let task = Task {
            try await device.download(photos.map(\.path), storage: storage, to: scratch) { _ in started.add() }
        }
        while started.value == 0 { try await Task.sleep(for: .milliseconds(20)) }
        task.cancel()
        do {
            try await task.value
            XCTFail("expected the copy to stop")
        } catch is CancellationError {}
        let arrived = try FileManager.default.contentsOfDirectory(atPath: scratch.path)
        print("STOP: \(arrived.count) of \(photos.count) files arrived")
        XCTAssertLessThan(arrived.count, photos.count)
        // Every file that arrived is whole: Stop never cuts one short.
        for name in arrived {
            let size = try FileManager.default.attributesOfItem(atPath: scratch.appendingPathComponent(name).path)[.size] as? NSNumber
            XCTAssertEqual(size?.int64Value, photos.first { $0.name == name }?.size, name)
        }
        // The session still works afterwards.
        let again = try await device.contents(of: "/DCIM", storage: storage)
        XCTAssertFalse(again.isEmpty)
    }

    func testFolderDownloadGoesByHandle() async throws {
        // A small folder with files in it: Screenshots if it has some.
        let pictures = try await device.contents(of: "/Pictures", storage: storage)
        var picked: (DeviceItem, [DeviceItem])?
        for candidate in pictures.filter(\.isFolder).sorted(by: { a, _ in a.name == "Screenshots" }) {
            let inside = try await device.allItems(under: candidate.path, storage: storage)
            let size = inside.reduce(0) { $0 + $1.size }
            if inside.contains(where: { !$0.isFolder }), size < 300_000_000 { picked = (candidate, inside); break }
        }
        guard let (folder, inside) = picked else { throw XCTSkip("no small folder with files in /Pictures") }
        let files = inside.filter { !$0.isFolder }
        let start = Date()
        try await device.download([folder.path], storage: storage, to: scratch) { _ in }
        print("FOLDER \(folder.path): \(files.count) files in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
        for file in files {
            let relative = String(file.path.dropFirst(folder.parentPath == "/" ? 1 : folder.parentPath.count + 1))
            let size = try FileManager.default.attributesOfItem(atPath: scratch.appendingPathComponent(relative).path)[.size] as? NSNumber
            XCTAssertEqual(size?.int64Value, file.size, relative)
        }
    }

    /// Files over 4 GB (MTP's 32-bit size field overflows): OPENSEND_PHONE_BIG=1, reads one if the phone has one.
    func testFileOver4GB() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OPENSEND_PHONE_BIG"] == "1", "set OPENSEND_PHONE_BIG=1")
        var big: DeviceItem?
        for folder in ["/DCIM/Camera", "/Movies", "/Download", "/DCIM"] {
            big = (try? await device.contents(of: folder, storage: storage))?.first { !$0.isFolder && $0.size > 4_294_967_295 }
            if big != nil { break }
        }
        let file = try XCTUnwrap(big, "no file over 4 GB in Camera, Movies or Download")
        let start = Date()
        try await device.download([file.path], storage: storage, to: scratch) { _ in }
        let size = try FileManager.default.attributesOfItem(atPath: scratch.appendingPathComponent(file.name).path)[.size] as? NSNumber
        print("BIG: \(file.name) \(TransferMath.size(file.size)) in \(String(format: "%.0f", Date().timeIntervalSince(start))) s")
        XCTAssertEqual(size?.int64Value, file.size)
    }
}

/// Checks that CHANGE the phone, only inside /Download/OpenSend Test, which they
/// create and delete. Runs only with OPENSEND_PHONE_TEST=1 and OPENSEND_PHONE_WRITE=1.
final class RealPhoneWriteTests: XCTestCase {
    var device: KalamDevice!
    var storage: UInt32 = 0
    var mac: URL!
    let folder = "/Download/OpenSend Test"

    override func setUp() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["OPENSEND_PHONE_TEST"] == "1" && env["OPENSEND_PHONE_WRITE"] == "1", "set OPENSEND_PHONE_TEST=1 OPENSEND_PHONE_WRITE=1")
        device = try await KalamDevice.connect()
        storage = try await device.storages()[0].id
        _ = try await device.contents(of: "/Download", storage: storage) // learn handles
        if try await device.exists([folder], storage: storage).contains(folder) {
            try await device.delete([folder], storage: storage)
        }
        try await device.makeFolder(at: folder, storage: storage)
        _ = try await device.contents(of: "/Download", storage: storage)
        mac = FileManager.default.temporaryDirectory.appendingPathComponent("OpenSend-write-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: mac, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let device {
            _ = try? await device.contents(of: "/Download", storage: storage)
            try? await device.delete([folder], storage: storage)
            await device.disconnect()
        }
        if let mac { try? FileManager.default.removeItem(at: mac) }
    }

    func file(_ name: String, bytes: Int) throws -> URL {
        let url = mac.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = Data(count: bytes)
        for i in stride(from: 0, to: bytes, by: 4096) { data[i] = UInt8(i / 4096 % 251) }
        try data.write(to: url)
        return url
    }

    func testUploadWithAndroidNamesThenDownloadBack() async throws {
        let plain = try file("plain.bin", bytes: 3_000_000)
        let odd = try file("Meeting 10:30.txt", bytes: 1234)
        let trip = mac.appendingPathComponent("Trip: Goa")
        _ = try file("Trip: Goa/a|b.jpg", bytes: 50_000)
        _ = try file("Trip: Goa/Day?/c.jpg", bytes: 60_000)
        let naming = AndroidNames.plan([plain, odd, trip])
        var renames = naming.nested
        for (url, name) in naming.topLevel where name != url.lastPathComponent { renames[url.path] = name }
        let start = Date()
        try await device.upload([plain, odd, trip], to: folder, storage: storage, renames: renames) { _ in }
        print("UPLOAD: \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
        let there = try await device.allItems(under: folder, storage: storage)
        let byPath = Dictionary(there.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byPath["\(folder)/plain.bin"]?.size, 3_000_000)
        XCTAssertEqual(byPath["\(folder)/Meeting 10_30.txt"]?.size, 1234)
        XCTAssertEqual(byPath["\(folder)/Trip_ Goa/a_b.jpg"]?.size, 50_000)
        XCTAssertEqual(byPath["\(folder)/Trip_ Goa/Day_/c.jpg"]?.size, 60_000)
        // And back: bytes identical.
        let back = mac.appendingPathComponent("back")
        try FileManager.default.createDirectory(at: back, withIntermediateDirectories: true)
        _ = try await device.contents(of: folder, storage: storage)
        try await device.download(["\(folder)/plain.bin", "\(folder)/Trip_ Goa"], storage: storage, to: back) { _ in }
        XCTAssertEqual(try Data(contentsOf: back.appendingPathComponent("plain.bin")), try Data(contentsOf: plain))
        XCTAssertEqual(try Data(contentsOf: back.appendingPathComponent("Trip_ Goa/Day_/c.jpg")).count, 60_000)
    }

    func testStopDuringUploadLeavesOnlyWholeFiles() async throws {
        let files = try (0..<8).map { try file("chunk\($0).bin", bytes: 8_000_000) }
        let device = self.device!, storage = self.storage, folder = self.folder
        let seen = Counter()
        let task = Task { try await device.upload(files, to: folder, storage: storage) { _ in seen.add() } }
        while seen.value == 0 { try await Task.sleep(for: .milliseconds(20)) }
        task.cancel()
        do { try await task.value; XCTFail("expected Stop") } catch is CancellationError {}
        let there = try await device.contents(of: folder, storage: storage).filter { !$0.isFolder }
        print("UPLOAD STOP: \(there.count) of 8 on the phone")
        XCTAssertLessThan(there.count, 8)
        XCTAssertTrue(there.allSatisfy { $0.size == 8_000_000 }, "a cut-short file was left: \(there.map { ($0.name, $0.size) })")
        _ = try await device.contents(of: "/Download", storage: storage) // still works
    }

    func testMoveRenameDeleteOnPhone() async throws {
        let a = try file("move-me.bin", bytes: 10_000)
        try await device.upload([a], to: folder, storage: storage) { _ in }
        try await device.makeFolder(at: "\(folder)/Inner", storage: storage)
        _ = try await device.contents(of: folder, storage: storage)
        let start = Date()
        try await device.move(["\(folder)/move-me.bin"], storage: storage, into: "\(folder)/Inner")
        print("MOVE: \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        let inner = try await device.contents(of: "\(folder)/Inner", storage: storage)
        XCTAssertEqual(inner.map(\.name), ["move-me.bin"])
        let top = try await device.contents(of: folder, storage: storage)
        XCTAssertFalse(top.contains { $0.name == "move-me.bin" })
        try await device.rename("\(folder)/Inner/move-me.bin", to: "renamed.bin", storage: storage)
        let renamed = try await device.contents(of: "\(folder)/Inner", storage: storage)
        XCTAssertEqual(renamed.map(\.name), ["renamed.bin"])
        try await device.delete(["\(folder)/Inner/renamed.bin"], storage: storage)
        let empty = try await device.contents(of: "\(folder)/Inner", storage: storage)
        XCTAssertTrue(empty.isEmpty)
    }
}
