import XCTest
@testable import DeviceKit

final class OrganizeTests: XCTestCase {
    func item(_ path: String, folder: Bool = false, size: Int64 = 1) -> DeviceItem {
        DeviceItem(path: path, name: DevicePath.name(of: path), isFolder: folder, size: size, modified: nil, storageID: 1)
    }

    // MARK: Move plan

    func testFolderCantMoveIntoItself() {
        let trip = item("/DCIM/Trip", folder: true)
        XCTAssertThrowsError(try MovePlan.itemsToMove([trip], into: "/DCIM/Trip"))
        XCTAssertThrowsError(try MovePlan.itemsToMove([trip], into: "/DCIM/Trip/Day 1"))
        XCTAssertNoThrow(try MovePlan.itemsToMove([trip], into: "/DCIM/Trip 2")) // similar name is fine
    }

    func testAlreadyThereAndNestedAreDropped() throws {
        let items = [item("/Download/a.pdf"), item("/DCIM/b.jpg"), item("/DCIM/Old", folder: true), item("/DCIM/Old/c.jpg")]
        let moving = try MovePlan.itemsToMove(items, into: "/Download")
        XCTAssertEqual(moving.map(\.path), ["/DCIM/b.jpg", "/DCIM/Old"])
    }

    func testMoveOnDemoPhone() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Move-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let phone = try DemoDevice(root: root)
        phone.simulatesUSB = false
        let camera = try await phone.contents(of: "/DCIM/Camera", storage: 65537)
        let two = Array(camera.prefix(2))
        try await phone.move(two.map(\.path), storage: 65537, into: "/Pictures")
        let pictures = try await phone.contents(of: "/Pictures", storage: 65537).map(\.name)
        XCTAssertTrue(two.allSatisfy { pictures.contains($0.name) })
        let after = try await phone.contents(of: "/DCIM/Camera", storage: 65537)
        XCTAssertEqual(after.count, camera.count - 2)
        // Moving onto an existing name is refused, not overwritten.
        try FileManager.default.copyItem(at: root.appendingPathComponent("Internal shared storage/Pictures/\(two[0].name)"),
                                         to: root.appendingPathComponent("Internal shared storage/DCIM/Camera/\(two[0].name)"))
        do {
            try await phone.move(["/DCIM/Camera/\(two[0].name)"], storage: 65537, into: "/Pictures")
            XCTFail("expected a clash")
        } catch {}
    }

    // MARK: Search

    func testSearchMatchesAllWordsIgnoringCaseAndAccents() {
        let items = [item("/Download/Résumé 2026.pdf"), item("/Documents/resume old.docx"), item("/DCIM/IMG_1.jpg"),
                     item("/Download/.hidden/resume.pdf"), item("/Android/data/x/resume.tmp")]
        XCTAssertEqual(PhoneSearch.matches(items, query: "RESUME").map(\.name), ["resume old.docx", "Résumé 2026.pdf", "resume.tmp"])
        XCTAssertEqual(PhoneSearch.matches(items, query: "resume 2026").map(\.name), ["Résumé 2026.pdf"])
        XCTAssertEqual(PhoneSearch.matches(items, query: "resume", includeHidden: true).count, 4)
        XCTAssertTrue(PhoneSearch.matches(items, query: "   ").isEmpty)
    }

    func testSearchRanksExactThenPrefixThenShallow() {
        let items = [item("/a/b/c/my cat.jpg"), item("/cat"), item("/x/cat.jpg"), item("/cats.jpg"), item("/Pictures/cat.jpg")]
        XCTAssertEqual(PhoneSearch.matches(items, query: "cat").map(\.path),
                       ["/cat", "/cats.jpg", "/Pictures/cat.jpg", "/x/cat.jpg", "/a/b/c/my cat.jpg"])
    }

    func testSearchLimit() {
        let items = (0..<50).map { item("/f/file\($0).txt") }
        XCTAssertEqual(PhoneSearch.matches(items, query: "file", limit: 10).count, 10)
    }

    // MARK: Favourites

    func testFavouritesAddRemoveNoDuplicates() {
        var list = FavouriteList()
        list.add(1, "/DCIM/Camera")
        list.add(1, "/DCIM/Camera")
        list.add(2, "/DCIM/Camera") // same path on the SD card is different
        XCTAssertEqual(list.items.count, 2)
        XCTAssertTrue(list.contains(1, "/DCIM/Camera"))
        list.remove(1, "/DCIM/Camera")
        XCTAssertFalse(list.contains(1, "/DCIM/Camera"))
        XCTAssertEqual(Favourite(storageID: 1, path: "/DCIM/Camera").name, "Camera")
    }

    func testFavouritesFollowRenamesAndDeletes() {
        var list = FavouriteList()
        list.add(1, "/Trips")
        list.add(1, "/Trips/Goa")
        list.add(1, "/Tripsheet")
        list.pathChanged(1, from: "/Trips", to: "/Travel")
        XCTAssertEqual(list.items.map(\.path), ["/Travel", "/Travel/Goa", "/Tripsheet"])
        list.deleted(1, "/Travel")
        XCTAssertEqual(list.items.map(\.path), ["/Tripsheet"])
    }

    func testFavouritesReorderAndPersist() {
        var list = FavouriteList()
        for p in ["/a", "/b", "/c"] { list.add(1, p) }
        list.move(from: [2], to: 0)
        XCTAssertEqual(list.items.map(\.path), ["/c", "/a", "/b"])
        list.move(from: [0], to: 3)
        XCTAssertEqual(list.items.map(\.path), ["/a", "/b", "/c"])
        let defaults = UserDefaults(suiteName: "fav-\(UUID().uuidString)")!
        list.save(to: defaults, phone: "SN1")
        XCTAssertEqual(FavouriteList.load(from: defaults, phone: "SN1"), list)
        XCTAssertEqual(FavouriteList.load(from: defaults, phone: "other").items, [])
    }

    // MARK: Move checks (delete originals only when the copy is whole)

    func testArrivedOnMac() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Arrived-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Album/Sub"), withIntermediateDirectories: true)
        try Data(count: 5).write(to: dir.appendingPathComponent("whole.jpg"))
        try Data(count: 2).write(to: dir.appendingPathComponent("cut.jpg"))
        try Data(count: 3).write(to: dir.appendingPathComponent("Album/a.jpg"))
        try Data(count: 4).write(to: dir.appendingPathComponent("Album/Sub/b.jpg"))
        let album = item("/DCIM/Album", folder: true)
        let inside = ["/DCIM/Album": [item("/DCIM/Album/a.jpg", size: 3), item("/DCIM/Album/Sub", folder: true), item("/DCIM/Album/Sub/b.jpg", size: 4)]]
        let items = [item("/DCIM/whole.jpg", size: 5), item("/DCIM/cut.jpg", size: 9), item("/DCIM/missing.jpg", size: 1), album]
        XCTAssertEqual(MoveCheck.arrivedOnMac(items, at: dir, inside: inside).map(\.name), ["whole.jpg", "Album"])
        // A folder missing one file is not whole.
        let more = ["/DCIM/Album": inside["/DCIM/Album"]! + [item("/DCIM/Album/c.jpg", size: 1)]]
        XCTAssertEqual(MoveCheck.arrivedOnMac([album], at: dir, inside: more).count, 0)
        // Without the folder's listing, don't risk it.
        XCTAssertEqual(MoveCheck.arrivedOnMac([album], at: dir, inside: [:]).count, 0)
    }

    func testArrivedOnPhone() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ToPhone-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Docs"), withIntermediateDirectories: true)
        let a = dir.appendingPathComponent("a.pdf"), b = dir.appendingPathComponent("b.pdf"), docs = dir.appendingPathComponent("Docs")
        try Data(count: 10).write(to: a)
        try Data(count: 10).write(to: b)
        try Data(count: 7).write(to: docs.appendingPathComponent("x.txt"))
        try Data(count: 1).write(to: docs.appendingPathComponent(".DS_Store")) // never uploaded, mustn't block
        let phone = [item("/Download/a.pdf", size: 10), item("/Download/b.pdf", size: 3), item("/Download/Docs", folder: true)]
        let inside = ["/Download/Docs": [item("/Download/Docs/x.txt", size: 7)]]
        XCTAssertEqual(MoveCheck.arrivedOnPhone([a, b, docs], phoneFolder: phone, destination: "/Download", inside: inside).map(\.lastPathComponent),
                       ["a.pdf", "Docs"])
        XCTAssertEqual(MoveCheck.arrivedOnPhone([docs], phoneFolder: phone, destination: "/Download", inside: [:]).count, 0)
    }
}
