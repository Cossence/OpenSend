import XCTest
@testable import DeviceKit

final class SpeedTestTests: XCTestCase {
    func item(_ name: String, _ size: Int64) -> DeviceItem {
        DeviceItem(path: "/DCIM/Camera/" + name, name: name, isFolder: false, size: size, modified: nil, storageID: 1)
    }

    func testPicksLargestMediaWithinBudget() {
        let items = [item("a.jpg", 100), item("b.mp4", 500), item("c.jpg", 300), item("notes.txt", 9999), item(".hidden.jpg", 999)]
        XCTAssertEqual(SpeedTest.pick(items, budget: 800).map(\.name), ["b.mp4", "c.jpg"])
        XCTAssertEqual(SpeedTest.pick(items, budget: 700).map(\.name), ["b.mp4", "a.jpg"]) // c doesn't fit, a does
        XCTAssertEqual(SpeedTest.pick(items, budget: 900).map(\.name), ["b.mp4", "c.jpg", "a.jpg"])
    }

    func testSkipsFilesTooBigForTheBudget() {
        // A 786 MB video mustn't turn a quick test into a 30-second one.
        let items = [item("huge.mp4", 786_000_000), item("a.jpg", 4_000_000), item("b.jpg", 3_000_000)]
        XCTAssertEqual(SpeedTest.pick(items).map(\.name), ["a.jpg", "b.jpg"])
    }

    func testOnlyHugeFilesPicksTheSmallest() {
        XCTAssertEqual(SpeedTest.pick([item("huge.mp4", 5_000_000_000), item("big.mp4", 900_000_000)], budget: 100).map(\.name), ["big.mp4"])
    }

    func testNothingToPick() {
        XCTAssertTrue(SpeedTest.pick([item("a.txt", 10), item("empty.jpg", 0)]).isEmpty)
    }

    func testLinkDescriptions() {
        XCTAssertEqual(USBDeviceSnapshot.describeLink(480_000_000), "USB 2.0 (480 Mbit/s)")
        XCTAssertEqual(USBDeviceSnapshot.describeLink(5_000_000_000), "USB 3.2 Gen 1 (5 Gbit/s)")
        XCTAssertEqual(USBDeviceSnapshot.describeLink(10_000_000_000), "USB 3.2 Gen 2 (10 Gbit/s)")
        XCTAssertEqual(USBDeviceSnapshot.describeLink(12_000_000), "USB 1.1 (12 Mbit/s)")
        var d = USBDeviceSnapshot(name: "p", vendorID: 0x04E8, productID: 1, interfaces: [], linkSpeed: 480_000_000)
        XCTAssertTrue(d.isSlowLink)
        d.linkSpeed = 5_000_000_000
        XCTAssertFalse(d.isSlowLink)
        d.linkSpeed = nil
        XCTAssertFalse(d.isSlowLink) // unknown: don't nag
    }

    func testRunOnDemoPhoneChangesNothing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SpeedTest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let phone = try DemoDevice(root: root)
        phone.simulatesUSB = false
        let before = try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted()
        let result = try await SpeedTest.run(device: phone, storage: 65537)
        XCTAssertEqual(result.folder, "/DCIM/Camera")
        XCTAssertEqual(result.listedItems, 36)
        XCTAssertGreaterThan(result.files, 0)
        XCTAssertGreaterThan(result.bytes, 0)
        XCTAssertTrue(result.report.contains("MB/s"))
        XCTAssertTrue(result.report.contains("Google Demo Phone"))
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted(), before)
    }

    func testRunFailsClearlyWithNoMedia() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SpeedTest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let phone = try DemoDevice(root: root)
        phone.simulatesUSB = false
        do {
            _ = try await SpeedTest.run(device: phone, storage: 131073 + 999)
            XCTFail("expected an error")
        } catch let error as DeviceError {
            XCTAssertTrue(error.message.contains("No photos or videos"))
        }
    }
}
