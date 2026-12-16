import XCTest
@testable import DeviceKit

final class SafeNameTests: XCTestCase {
    func testRejectsNamesThatEscapeTheDestination() {
        for name in ["", ".", "..", "../evil", "a/b", "a\0b"] {
            XCTAssertFalse(KalamDevice.isSafeName(name), name)
        }
    }

    func testAllowsOrdinaryNames() {
        for name in ["IMG_0001.jpg", ".thumbnails", "..hidden", "photo (1).heic"] {
            XCTAssertTrue(KalamDevice.isSafeName(name), name)
        }
    }
}
