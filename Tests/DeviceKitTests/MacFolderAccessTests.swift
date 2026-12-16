import XCTest
@testable import DeviceKit

final class MacFolderAccessTests: XCTestCase {
    let home = URL(fileURLWithPath: "/Users/someone")
    var defaults: UserDefaults!
    override func setUp() { defaults = UserDefaults(suiteName: "access-\(UUID().uuidString)") }

    func testWhichFolder() {
        XCTAssertEqual(MacFolderAccess.folder(containing: home.appendingPathComponent("Downloads"), home: home), .downloads)
        XCTAssertEqual(MacFolderAccess.folder(containing: home.appendingPathComponent("Desktop/a/b.txt"), home: home), .desktop)
        XCTAssertEqual(MacFolderAccess.folder(containing: home.appendingPathComponent("Documents/"), home: home), .documents)
        XCTAssertNil(MacFolderAccess.folder(containing: home, home: home))
        XCTAssertNil(MacFolderAccess.folder(containing: home.appendingPathComponent("DownloadsOld"), home: home))
        XCTAssertNil(MacFolderAccess.folder(containing: home.appendingPathComponent("Pictures"), home: home))
    }

    func testRecording() {
        let downloads = home.appendingPathComponent("Downloads/x")
        XCTAssertEqual(MacFolderAccess.status(.downloads, in: defaults), .notAskedYet)
        let denied = NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError,
                             userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))])
        MacFolderAccess.record(downloads, error: denied, in: defaults, home: home)
        XCTAssertEqual(MacFolderAccess.status(.downloads, in: defaults), .notAllowed)
        // Other errors (e.g. folder missing) don't change the answer.
        MacFolderAccess.record(downloads, error: NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError), in: defaults, home: home)
        XCTAssertEqual(MacFolderAccess.status(.downloads, in: defaults), .notAllowed)
        MacFolderAccess.record(downloads, error: nil, in: defaults, home: home)
        XCTAssertEqual(MacFolderAccess.status(.downloads, in: defaults), .allowed)
        XCTAssertEqual(MacFolderAccess.status(.desktop, in: defaults), .notAskedYet)
        // Folders that aren't protected are ignored.
        MacFolderAccess.record(home.appendingPathComponent("Music"), error: nil, in: defaults, home: home)
        XCTAssertNil(defaults.string(forKey: "folderAccess.Music"))
    }

    func testPermissionErrors() {
        XCTAssertTrue(MacFolderAccess.isPermissionError(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))))
        XCTAssertFalse(MacFolderAccess.isPermissionError(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))))
    }
}
