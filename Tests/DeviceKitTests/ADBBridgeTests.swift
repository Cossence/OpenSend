import XCTest
@testable import DeviceKit

final class ADBBridgeTests: XCTestCase {
    var work: URL!
    var phone: URL!
    var mac: URL!
    let fake = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/fake-adb.sh")

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("ADB-\(UUID().uuidString)")
        phone = work.appendingPathComponent("phone")
        mac = work.appendingPathComponent("mac")
        try FileManager.default.createDirectory(at: phone.appendingPathComponent("DCIM/Camera"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mac, withIntermediateDirectories: true)
        setenv("FAKE_PHONE", phone.path, 1)
        unsetenv("FAKE_EXIT"); unsetenv("FAKE_SLOW"); unsetenv("FAKE_DEVICES")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: work)
        unsetenv("FAKE_EXIT"); unsetenv("FAKE_SLOW"); unsetenv("FAKE_DEVICES")
    }

    func photo(_ name: String, bytes: Int, date: Date) throws -> ADBBridge.File {
        let url = phone.appendingPathComponent("DCIM/Camera/\(name)")
        try Data(repeating: 9, count: bytes).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        return ADBBridge.File(path: "/DCIM/Camera/\(name)", size: Int64(bytes), destination: mac.appendingPathComponent(name))
    }

    // MARK: Parsing and matching

    func testParseDevices() {
        let output = """
        * daemon not running; starting now at tcp:5037
        * daemon started successfully
        List of devices attached
        R5CW123ABC             device usb:1-1 product:dm3qxxx model:SM_S918B device:dm3q transport_id:1
        emulator-5554          device product:sdk_gphone64 model:sdk transport_id:2
        0A1B2C                 unauthorized usb:2-1 transport_id:3
        XYZ                    offline

        """
        let devices = ADBBridge.parseDevices(output)
        XCTAssertEqual(devices.map(\.serial), ["R5CW123ABC", "emulator-5554", "0A1B2C", "XYZ"])
        XCTAssertEqual(devices.map(\.state), [.device, .device, .unauthorized, .offline])
        XCTAssertTrue(ADBBridge.parseDevices("List of devices attached\n\n").isEmpty)
    }

    func testMatchBySerial() {
        let devices: [(serial: String, state: ADBBridge.DeviceState)] = [("R5CW123ABC", .device), ("OTHER", .device)]
        XCTAssertEqual(ADBBridge.match(devices, mtpSerial: "r5cw123abc"), .ready(serial: "R5CW123ABC"))
        XCTAssertEqual(ADBBridge.match(devices, mtpSerial: "NOPE"), .notConnected)
        XCTAssertEqual(ADBBridge.match(devices, mtpSerial: ""), .notConnected) // two phones, can't tell which
        XCTAssertEqual(ADBBridge.match([("ONE", .device), ("emulator-5554", .device)], mtpSerial: ""), .ready(serial: "ONE"))
        XCTAssertEqual(ADBBridge.match([("ONE", .unauthorized)], mtpSerial: "ONE"), .needsApproval)
        XCTAssertEqual(ADBBridge.match([("ONE", .offline)], mtpSerial: "ONE"), .notConnected)
        XCTAssertEqual(ADBBridge.match([], mtpSerial: "ONE"), .notConnected)
    }

    func testPaths() {
        XCTAssertEqual(ADBBridge.adbPath("/DCIM/Camera/a.jpg"), "/sdcard/DCIM/Camera/a.jpg")
        XCTAssertEqual(ADBBridge.adbPath("/"), "/sdcard")
        XCTAssertEqual(ADBBridge.adbPath("Download"), "/sdcard/Download")
        XCTAssertEqual(ADBBridge.candidatePaths(environment: ["OPENSEND_ADB": "/x/adb"]).first, "/x/adb")
        XCTAssertTrue(ADBBridge.candidatePaths(environment: ["ANDROID_HOME": "/sdk"]).contains("/sdk/platform-tools/adb"))
        XCTAssertNil(ADBBridge.findExecutable(environment: ["OPENSEND_ADB": "/definitely/not/here"]).flatMap { $0.path == "/definitely/not/here" ? $0 : nil })
    }

    // MARK: With the fake adb

    func testConnectFindsThePhone() async {
        let (bridge, status) = await ADBBridge.connect(mtpSerial: "R5CW123ABC", executable: fake)
        XCTAssertEqual(status, .ready(serial: "R5CW123ABC"))
        XCTAssertEqual(bridge?.serial, "R5CW123ABC")
        setenv("FAKE_DEVICES", "R5CW123ABC unauthorized usb:1-1", 1)
        let (none, approval) = await ADBBridge.connect(mtpSerial: "R5CW123ABC", executable: fake)
        XCTAssertNil(none)
        XCTAssertEqual(approval, .needsApproval)
        let (_, missing) = await ADBBridge.connect(mtpSerial: "X", executable: nil)
        XCTAssertEqual(missing, .notInstalled)
    }

    func testPullKeepsBytesDatesAndFolders() async throws {
        let date = Date(timeIntervalSince1970: 1_750_000_000)
        var files = [try photo("a.jpg", bytes: 1000, date: date), try photo("b.mp4", bytes: 5000, date: date)]
        // One into a subfolder, one renamed (Keep Both).
        files[1].destination = mac.appendingPathComponent("Videos/b.mp4")
        var renamed = try photo("c.jpg", bytes: 10, date: date)
        renamed.destination = mac.appendingPathComponent("c 2.jpg")
        files.append(renamed)
        let seen = Recorder()
        try await ADBBridge(executable: fake, serial: "R5CW123ABC").pull(files) { seen.add($0) }
        for file in files {
            XCTAssertEqual(ADBBridge.size(file.destination), file.size, file.destination.path)
            let modified = try FileManager.default.attributesOfItem(atPath: file.destination.path)[.modificationDate] as! Date
            XCTAssertEqual(modified.timeIntervalSince1970, date.timeIntervalSince1970, accuracy: 1)
        }
        XCTAssertEqual(seen.values.last?.bytesDone, 6010)
        XCTAssertEqual(seen.values.last?.filesDone, 3)
    }

    func testPullFailureRemovesIncompleteAndExplains() async throws {
        let ok = try photo("a.jpg", bytes: 100, date: Date())
        let missing = ADBBridge.File(path: "/DCIM/Camera/gone.jpg", size: 5, destination: mac.appendingPathComponent("gone.jpg"))
        do {
            try await ADBBridge(executable: fake, serial: "S").pull([ok, missing]) { _ in }
            XCTFail("expected a failure")
        } catch let error as DeviceError {
            XCTAssertTrue(error.message.contains("USB debugging"), error.message)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.destination.path))
    }

    func testStopEndsAdbQuicklyAndRemovesThePartFile() async throws {
        let big = try photo("big.mp4", bytes: 100_000, date: Date())
        setenv("FAKE_SLOW", "1", 1)
        let bridge = ADBBridge(executable: fake, serial: "S")
        let task = Task { try await bridge.pull([big]) { _ in } }
        // Wait for the part file to appear.
        let deadline = Date().addingTimeInterval(5)
        while ADBBridge.size(big.destination) == nil, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(ADBBridge.size(big.destination), 3)
        let stopped = Date()
        task.cancel()
        do { try await task.value; XCTFail("expected Stop") } catch is CancellationError {}
        XCTAssertLessThan(Date().timeIntervalSince(stopped), 3, "Stop should not wait for the file")
        XCTAssertFalse(FileManager.default.fileExists(atPath: big.destination.path), "part file left behind")
    }
}
