import XCTest
@testable import DeviceKit

final class DevicePathTests: XCTestCase {
    func testParentAndJoin() {
        XCTAssertEqual(DevicePath.parent(of: "/DCIM/Camera"), "/DCIM")
        XCTAssertEqual(DevicePath.parent(of: "/DCIM"), "/")
        XCTAssertEqual(DevicePath.join("/", "DCIM"), "/DCIM")
        XCTAssertEqual(DevicePath.join("/DCIM", "Camera"), "/DCIM/Camera")
        XCTAssertEqual(DevicePath.ancestry(of: "/DCIM/Camera"), ["/", "/DCIM", "/DCIM/Camera"])
    }

    func testKeepBothNaming() {
        XCTAssertEqual(DevicePath.uniqueName(for: "a.jpg", existing: []), "a.jpg")
        XCTAssertEqual(DevicePath.uniqueName(for: "a.jpg", existing: ["a.jpg"]), "a 2.jpg")
        XCTAssertEqual(DevicePath.uniqueName(for: "a.jpg", existing: ["a.jpg", "a 2.jpg"]), "a 3.jpg")
        XCTAssertEqual(DevicePath.uniqueName(for: "folder", existing: ["folder"]), "folder 2")
    }
}

final class EngineTests: XCTestCase {
    func testErrorMapping() {
        XCTAssertEqual(KalamEngine.mapError(type: "ErrorMtpDetectFailed", message: ""), .noDevice)
        XCTAssertEqual(KalamEngine.mapError(type: "ErrorDeviceLocked", message: ""), .deviceLocked)
        XCTAssertEqual(KalamEngine.mapError(type: "ErrorMtpLockExists", message: ""), .deviceBusy)
    }

    /// Loads the real engine and asks for a phone. With none plugged in it must
    /// answer with an error, not hang or crash. Set OPENSEND_KALAM_PATH or build
    /// Engine/build/kalam.dylib first.
    func testEngineLoadsAndReportsMissingPhone() async throws {
        try XCTSkipUnless(KalamDevice.isEngineAvailable, KalamDevice.engineLoadError ?? "engine not built")
        do {
            let device = try await KalamDevice.connect()
            // A phone happens to be connected: listing its storages must work.
            let storages = try await device.storages()
            XCTAssertFalse(storages.isEmpty)
            await device.disconnect()
        } catch let error as DeviceError {
            XCTAssertNotEqual(error, .engineUnavailable(""), "engine should have loaded")
        }
    }
}

final class DemoDeviceTests: XCTestCase {
    func testBrowseCopyRenameDelete() async throws {
        let demo = try DemoDevice()
        let storage = try await demo.storages()[0].id
        let root = try await demo.contents(of: "/", storage: storage)
        XCTAssertTrue(root.contains { $0.name == "DCIM" && $0.isFolder })

        let photos = try await demo.contents(of: "/DCIM/Camera", storage: storage)
        XCTAssertFalse(photos.isEmpty)

        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }
        try await demo.download([photos[0].path], storage: storage, to: out) { _ in }
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.appendingPathComponent(photos[0].name).path))

        let folder = "/Test-\(UUID().uuidString.prefix(6))"
        try await demo.makeFolder(at: folder, storage: storage)
        try await demo.rename(folder, to: "Renamed-\(folder.dropFirst())", storage: storage)
        let renamed = "/Renamed-\(folder.dropFirst())"
        let found = try await demo.exists([renamed, folder], storage: storage)
        XCTAssertEqual(found, [renamed])
        try await demo.delete([renamed], storage: storage)
        let gone = try await demo.exists([renamed], storage: storage)
        XCTAssertTrue(gone.isEmpty)
    }
}

final class StorageReportTests: XCTestCase {
    private func file(_ path: String, _ size: Int64, daysAgo: Double = 1) -> DeviceItem {
        DeviceItem(path: path, name: DevicePath.name(of: path), isFolder: false, size: size,
                   modified: Date(timeIntervalSince1970: 1_800_000_000 - daysAgo * 86_400), storageID: 1)
    }
    private func folder(_ path: String) -> DeviceItem {
        DeviceItem(path: path, name: DevicePath.name(of: path), isFolder: true, size: 0, modified: nil, storageID: 1)
    }

    func testCategoriesSuggestionsAndTree() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let items = [
            folder("/DCIM"), folder("/DCIM/Camera"), folder("/Download"), folder("/Empty"), folder("/Empty/Inner"),
            folder("/Android"), folder("/Android/data"), folder("/Android/data/com.app"), folder("/Android/data/com.app/cache"),
            file("/DCIM/Camera/a.jpg", 3_000_000),
            file("/DCIM/Camera/b.mp4", 400_000_000),
            file("/Download/a.jpg", 3_000_000),               // duplicate of the camera photo
            file("/Download/old.pdf", 1_000, daysAgo: 400),   // old download
            file("/Download/app.apk", 50_000_000),
            file("/Android/data/com.app/cache/c.bin", 10_000),
            file("/Pictures/.thumbnails/1.jpg", 5_000),
            file("/Android/.Trash/x.jpg", 7_000),
            file("/.seprivate/secure.bin", 150_000_000),       // hidden system folder: never suggested
        ]
        let report = StorageReport(items: items, capacity: 1_000_000_000, freeSpace: 100_000_000, now: now)
        func kinds(_ k: StorageReport.Suggestion.Kind) -> [String] {
            report.suggestions.first { $0.kind == k }?.items.map(\.path) ?? []
        }
        XCTAssertEqual(report.usage[.videos]?.bytes, 400_000_000)
        XCTAssertEqual(report.usage[.apps]?.count, 1)
        XCTAssertEqual(kinds(.appCaches), ["/Android/data/com.app/cache/c.bin"])
        XCTAssertEqual(kinds(.thumbnails), ["/Pictures/.thumbnails/1.jpg"])
        XCTAssertEqual(kinds(.trash), ["/Android/.Trash/x.jpg"])
        XCTAssertEqual(kinds(.installers), ["/Download/app.apk"])
        XCTAssertEqual(kinds(.largeFiles), ["/DCIM/Camera/b.mp4"])
        XCTAssertEqual(kinds(.oldDownloads), ["/Download/old.pdf"])
        XCTAssertEqual(kinds(.duplicates).count, 1)
        XCTAssertEqual(kinds(.emptyFolders), ["/Empty"])
        XCTAssertEqual(report.root.children.first?.path, "/DCIM")  // largest folder first
        XCTAssertFalse(kinds(.largeFiles).contains("/.seprivate/secure.bin"))
        XCTAssertEqual(report.root.bytes, report.listedBytes)
    }
}
