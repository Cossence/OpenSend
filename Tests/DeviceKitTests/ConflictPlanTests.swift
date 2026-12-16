import XCTest
@testable import DeviceKit

final class ConflictPlanTests: XCTestCase {
    func testNoClashesAsksNothing() {
        let result = ConflictPlan.resolve(names: ["a", "b"], existing: ["c"]) { _, _ in XCTFail("asked"); return .stop }
        XCTAssertEqual(result, [:])
    }

    func testEachAnswerIsUsed() {
        var answers: [ConflictAnswer] = [.init(.replace), .init(.skip), .init(.keepBoth)]
        var asked: [String] = []
        let result = ConflictPlan.resolve(names: ["a", "b", "c", "d"], existing: ["a", "b", "c"]) { name, _ in
            asked.append(name); return answers.removeFirst()
        }
        XCTAssertEqual(asked, ["a", "b", "c"])
        XCTAssertEqual(result, ["a": .replace, "b": .skip, "c": .keepBoth])
    }

    func testSkipApplyToAllStopsAsking() {
        var count = 0
        let result = ConflictPlan.resolve(names: ["a", "b", "c"], existing: ["a", "b", "c"]) { _, remaining in
            count += 1
            XCTAssertEqual(remaining, 3)
            return ConflictAnswer(.skip, applyToAll: true)
        }
        XCTAssertEqual(count, 1)
        XCTAssertEqual(result, ["a": .skip, "b": .skip, "c": .skip])
    }

    func testApplyToAllPartWay() {
        var answers: [ConflictAnswer] = [.init(.keepBoth), .init(.replace, applyToAll: true)]
        let result = ConflictPlan.resolve(names: ["a", "b", "c", "d"], existing: ["a", "b", "c", "d"]) { _, _ in answers.removeFirst() }
        XCTAssertEqual(result, ["a": .keepBoth, "b": .replace, "c": .replace, "d": .replace])
    }

    func testRemainingCountsDown() {
        var seen: [Int] = []
        _ = ConflictPlan.resolve(names: ["a", "b", "c"], existing: ["a", "b", "c"]) { _, remaining in
            seen.append(remaining); return .init(.skip)
        }
        XCTAssertEqual(seen, [3, 2, 1])
    }

    func testStopReturnsNilEvenAfterEarlierAnswers() {
        var answers: [ConflictAnswer] = [.init(.replace), .stop]
        XCTAssertNil(ConflictPlan.resolve(names: ["a", "b"], existing: ["a", "b"]) { _, _ in answers.removeFirst() })
    }

    func testDuplicateNamesAskedOnce() {
        var count = 0
        let result = ConflictPlan.resolve(names: ["a", "a"], existing: ["a"]) { _, remaining in
            count += 1; XCTAssertEqual(remaining, 1); return .init(.skip)
        }
        XCTAssertEqual(count, 1)
        XCTAssertEqual(result, ["a": .skip])
    }

    func testCaseMatters() {
        // Android storage is case-sensitive over MTP; don't treat IMG.jpg and img.jpg as one.
        let result = ConflictPlan.resolve(names: ["IMG.jpg"], existing: ["img.jpg"]) { _, _ in XCTFail(); return .stop }
        XCTAssertEqual(result, [:])
    }

    func testSameFile() {
        let d = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertTrue(ConflictPlan.isSameFile(.init(name: "a", size: 5, modified: d), .init(name: "a", size: 5, modified: d.addingTimeInterval(1.5))))
        XCTAssertFalse(ConflictPlan.isSameFile(.init(name: "a", size: 5, modified: d), .init(name: "a", size: 5, modified: d.addingTimeInterval(60))))
        XCTAssertFalse(ConflictPlan.isSameFile(.init(name: "a", size: 5, modified: d), .init(name: "a", size: 6, modified: d)))
        XCTAssertFalse(ConflictPlan.isSameFile(.init(name: "a", size: 5), .init(name: "b", size: 5)))
        XCTAssertFalse(ConflictPlan.isSameFile(.init(name: "a"), .init(name: "a", size: 5)))
        XCTAssertTrue(ConflictPlan.isSameFile(.init(name: "a", size: 5), .init(name: "a", size: 5, modified: d)))
    }
}
