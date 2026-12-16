import XCTest
@testable import DeviceKit

final class TransferMathTests: XCTestCase {
    func p(_ done: Int64, _ total: Int64, files: Int = 1, of filesTotal: Int = 1, name: String = "a.jpg") -> TransferProgress {
        TransferProgress(currentFileName: name, bytesDone: done, bytesTotal: total, filesDone: files, filesTotal: filesTotal, speed: 0)
    }

    func testRemainingNeedsDataAndTime() {
        XCTAssertNil(TransferMath.remainingSeconds(done: 0, total: 100, elapsed: 10))
        XCTAssertNil(TransferMath.remainingSeconds(done: 50, total: 100, elapsed: 1))   // too early
        XCTAssertNil(TransferMath.remainingSeconds(done: 50, total: 0, elapsed: 10))    // total unknown
        XCTAssertNil(TransferMath.remainingSeconds(done: 150, total: 100, elapsed: 10)) // nonsense
        XCTAssertEqual(TransferMath.remainingSeconds(done: 25, total: 100, elapsed: 10)!, 30, accuracy: 0.001)
        XCTAssertEqual(TransferMath.remainingSeconds(done: 100, total: 100, elapsed: 10)!, 0, accuracy: 0.001)
    }

    func testRemainingWords() {
        XCTAssertEqual(TransferMath.describeRemaining(0.2), "About 1 second")
        XCTAssertEqual(TransferMath.describeRemaining(40), "About 40 seconds")
        XCTAssertEqual(TransferMath.describeRemaining(61), "About 2 minutes") // rounds up
        XCTAssertEqual(TransferMath.describeRemaining(180), "About 3 minutes")
        XCTAssertEqual(TransferMath.describeRemaining(3600 + 300), "About 1 hour, 5 minutes")
    }

    func testDescribe() {
        XCTAssertEqual(TransferMath.describe(p(0, 0), elapsed: 0), "Preparing…")
        XCTAssertEqual(TransferMath.describe(p(0, 0, files: 0, of: 12), elapsed: 0), "Preparing 12 files…")
        let single = TransferMath.describe(p(1_000_000, 4_000_000), elapsed: 1)
        XCTAssertFalse(single.contains("files"))
        XCTAssertFalse(single.contains("About"))
        let many = TransferMath.describe(p(1_000_000, 4_000_000, files: 3, of: 10), elapsed: 10)
        XCTAssertTrue(many.contains("4 of 10 files"), many)       // the one in flight
        XCTAssertTrue(many.contains("About 30 seconds"), many)
        let last = TransferMath.describe(p(3_999_000, 4_000_000, files: 10, of: 10), elapsed: 10)
        XCTAssertTrue(last.contains("10 of 10 files"), last)      // never "11 of 10"
    }

    func testAlreadyThere() {
        let remote = [
            DeviceItem(path: "/a.jpg", name: "a.jpg", isFolder: false, size: 10, modified: nil, storageID: 1),
            DeviceItem(path: "/b.jpg", name: "b.jpg", isFolder: false, size: 99, modified: nil, storageID: 1),
            DeviceItem(path: "/c", name: "c", isFolder: true, size: 0, modified: nil, storageID: 1),
        ]
        let same = TransferMath.alreadyThere(local: [("a.jpg", 10), ("b.jpg", 10), ("c", 0), ("d.jpg", 5)], remote: remote)
        XCTAssertEqual(same, ["a.jpg"])
    }

    func testShortfall() {
        XCTAssertNil(TransferMath.shortfall(needed: 100, free: nil))
        XCTAssertNil(TransferMath.shortfall(needed: 0, free: 0))
        XCTAssertNil(TransferMath.shortfall(needed: 1_000, free: 200_000_000))
        XCTAssertEqual(TransferMath.shortfall(needed: 1_000_000_000, free: 500_000_000), 600_000_000)
        XCTAssertEqual(TransferMath.shortfall(needed: 10, free: 10, reserve: 0), nil)
        XCTAssertEqual(TransferMath.shortfall(needed: 11, free: 10, reserve: 0), 1)
    }

    func testFriendlyMessages() {
        XCTAssertTrue(TransferMath.friendlyMessage(for: DeviceError.storageFull, toMac: false).contains("phone is full"))
        XCTAssertTrue(TransferMath.friendlyMessage(for: DeviceError.disconnected, toMac: true).contains("Try Again"))
        XCTAssertTrue(TransferMath.friendlyMessage(for: DeviceError.deviceLocked, toMac: true).contains("Unlock"))
        let enospc = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        XCTAssertTrue(TransferMath.friendlyMessage(for: enospc, toMac: true).contains("Mac is out of space"))
        let cocoaFull = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
        XCTAssertTrue(TransferMath.friendlyMessage(for: cocoaFull, toMac: true).contains("Mac is out of space"))
        XCTAssertEqual(TransferMath.friendlyMessage(for: DeviceError.other("Odd"), toMac: true), "Odd")
    }

    /// The engine's "stopped" error becomes a normal cancellation, not a failure.
    func testEngineCancelErrorIsRecognised() {
        XCTAssertEqual(KalamEngine.mapError(type: "ErrorGeneral", message: "ErrorCancelled"), .other("ErrorCancelled"))
    }
}
