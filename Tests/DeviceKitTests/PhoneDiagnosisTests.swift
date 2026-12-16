import XCTest
@testable import DeviceKit

final class PhoneDiagnosisTests: XCTestCase {
    typealias I = USBDeviceSnapshot.Interface
    let mtp = I(interfaceClass: 0xFF, subclass: 0xFF, protocol: 0, name: "MTP")
    let adb = I(interfaceClass: 0xFF, subclass: 0x42, protocol: 1, name: "ADB Interface")
    let ptp = I(interfaceClass: 6, subclass: 1, protocol: 1, name: "PTP")

    func phone(_ interfaces: [I], owner: String? = nil, vendor: Int = 0x04E8, name: String = "SAMSUNG_Android") -> USBDeviceSnapshot {
        USBDeviceSnapshot(name: name, vendorID: vendor, productID: 0x6860, owner: owner, interfaces: interfaces)
    }
    let keyboard = USBDeviceSnapshot(name: "Magic Keyboard", vendorID: 0x05AC, productID: 0x1, interfaces: [I(interfaceClass: 3, subclass: 1, protocol: 1)])

    func testNothingPluggedIn() {
        XCTAssertEqual(PhoneDiagnosis.diagnose([], ownPID: 1), .noPhone)
        XCTAssertEqual(PhoneDiagnosis.diagnose([keyboard], ownPID: 1), .noPhone)
    }

    func testFreePhoneIsReady() {
        XCTAssertEqual(PhoneDiagnosis.diagnose([keyboard, phone([mtp])], ownPID: 1), .ready(phoneName: "SAMSUNG_Android"))
        XCTAssertEqual(PhoneDiagnosis.diagnose([phone([mtp, adb])], ownPID: 1), .ready(phoneName: "SAMSUNG_Android"))
        XCTAssertEqual(PhoneDiagnosis.diagnose([phone([ptp], vendor: 0x18D1, name: "Pixel 9")], ownPID: 1), .ready(phoneName: "Pixel 9"))
    }

    func testOurOwnClaimIsNotABlocker() {
        XCTAssertEqual(PhoneDiagnosis.diagnose([phone([mtp], owner: "pid 42, OpenSend")], ownPID: 42), .ready(phoneName: "SAMSUNG_Android"))
    }

    func testAnotherAppHoldingTheDevice() {
        let result = PhoneDiagnosis.diagnose([phone([mtp], owner: "pid 354, Google Drive")], ownPID: 1)
        XCTAssertEqual(result, .blocked(phoneName: "SAMSUNG_Android", by: USBBlocker(pid: 354, process: "Google Drive", displayName: "Google Drive")))
    }

    func testImageCaptureHelperHoldingTheMTPInterface() {
        var held = mtp
        held.owner = "pid 900, ptpcamerad"
        let result = PhoneDiagnosis.diagnose([phone([held, adb])], ownPID: 1)
        XCTAssertEqual(result, .blocked(phoneName: "SAMSUNG_Android", by: USBBlocker(pid: 900, process: "ptpcamerad", displayName: "Image Capture")))
    }

    func testUnknownBlockerKeepsItsProcessName() {
        let result = PhoneDiagnosis.diagnose([phone([mtp], owner: "pid 7, SomeSyncTool")], ownPID: 1)
        XCTAssertEqual(result, .blocked(phoneName: "SAMSUNG_Android", by: USBBlocker(pid: 7, process: "SomeSyncTool", displayName: "SomeSyncTool")))
    }

    func testKernelDriverOwnerIsIgnored() {
        var held = mtp
        held.owner = "AppleUSBHostCompositeDevice"
        XCTAssertEqual(PhoneDiagnosis.diagnose([phone([held])], ownPID: 1), .ready(phoneName: "SAMSUNG_Android"))
    }

    func testChargingOnlyOrDebuggingOnly() {
        XCTAssertEqual(PhoneDiagnosis.diagnose([phone([])], ownPID: 1), .chargingOnly(phoneName: "SAMSUNG_Android"))
        XCTAssertEqual(PhoneDiagnosis.diagnose([phone([adb])], ownPID: 1), .chargingOnly(phoneName: "SAMSUNG_Android"))
    }

    func testTwoPhones() {
        XCTAssertEqual(PhoneDiagnosis.diagnose([phone([mtp]), phone([mtp], vendor: 0x18D1, name: "Pixel")], ownPID: 1), .severalPhones(count: 2))
    }

    func testUnknownVendorWithMTPCountsAsPhone() {
        XCTAssertEqual(PhoneDiagnosis.diagnose([phone([mtp], vendor: 0x9999, name: "Rugged Phone")], ownPID: 1), .ready(phoneName: "Rugged Phone"))
    }

    func testMalformedOwnerStrings() {
        XCTAssertNil(PhoneDiagnosis.blocker(from: "pid , x", ownPID: 1))
        XCTAssertNil(PhoneDiagnosis.blocker(from: nil, ownPID: 1))
        XCTAssertEqual(PhoneDiagnosis.blocker(from: "pid 12", ownPID: 1)?.displayName, "another app")
    }

    func testReadingTheRealRegistryDoesNotCrash() {
        _ = USBInspector.snapshot()
        _ = PhoneDiagnosis.current()
    }

    func testTetheringIsSpotted() {
        var d = USBDeviceSnapshot(name: "SAMSUNG_Android", vendorID: 0x04e8, productID: 0x6860, serial: "x", owner: nil,
                                  interfaces: [.init(interfaceClass: 6, subclass: 1, protocol: 1, name: "MTP", owner: "pid 9, ptpcamerad")],
                                  linkSpeed: nil)
        XCTAssertFalse(d.isTethering)
        d.interfaces.append(.init(interfaceClass: 2, subclass: 13, protocol: 0, name: "NCM Control"))
        XCTAssertTrue(d.isTethering)
    }
}
