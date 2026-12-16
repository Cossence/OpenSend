import XCTest
@testable import DeviceKit

final class SelectionTests: XCTestCase {
    let order = Array(1...10)

    func testPlainCommandAndShiftClicks() {
        var s = Selection<Int>()
        s.click(3, in: order, command: false, shift: false)
        XCTAssertEqual(s.selected, [3])
        s.click(7, in: order, command: false, shift: true)            // 3…7
        XCTAssertEqual(s.selected, Set(3...7))
        s.click(1, in: order, command: false, shift: true)            // range re-pivots on the anchor: 1…3
        XCTAssertEqual(s.selected, Set(1...3))
        s.click(9, in: order, command: true, shift: false)            // add 9
        XCTAssertEqual(s.selected, [1, 2, 3, 9])
        s.click(2, in: order, command: true, shift: false)            // remove 2
        XCTAssertEqual(s.selected, [1, 3, 9])
        s.click(10, in: order, command: true, shift: true)            // ⌘⇧: add range from anchor 2…10
        XCTAssertEqual(s.selected, Set([1]).union(2...10))
        s.click(5, in: order, command: false, shift: false)
        XCTAssertEqual(s.selected, [5])
    }

    func testShiftWithoutAnchorSelectsJustThat() {
        var s = Selection<Int>()
        s.click(4, in: order, command: false, shift: true)
        XCTAssertEqual(s.selected, [4])
        XCTAssertEqual(s.anchor, 4)
    }

    func testClickingSelectedKeepsGroupForDragging() {
        var s = Selection<Int>(selected: [2, 3, 4], anchor: 2)
        s.click(3, in: order, command: false, shift: false, keepIfSelected: true)
        XCTAssertEqual(s.selected, [2, 3, 4])
        s.click(8, in: order, command: false, shift: false, keepIfSelected: true)
        XCTAssertEqual(s.selected, [8])
    }

    func testShiftArrows() {
        var s = Selection<Int>(selected: [5], anchor: 5)
        s.moved(to: 6, in: order, shift: true)
        s.moved(to: 7, in: order, shift: true)
        XCTAssertEqual(s.selected, [5, 6, 7])
        s.moved(to: 4, in: order, shift: true)   // back past the anchor
        XCTAssertEqual(s.selected, [4, 5])
        s.moved(to: 9, in: order, shift: false)
        XCTAssertEqual(s.selected, [9])
    }

    func testRubberBand() {
        let frames: [Int: CGRect] = [1: CGRect(x: 0, y: 0, width: 50, height: 50),
                                     2: CGRect(x: 60, y: 0, width: 50, height: 50),
                                     3: CGRect(x: 0, y: 60, width: 50, height: 50)]
        let r = Selection<Int>.rect(from: CGPoint(x: 100, y: 40), to: CGPoint(x: 20, y: 10))
        XCTAssertEqual(r, CGRect(x: 20, y: 10, width: 80, height: 30))
        XCTAssertEqual(Selection.band(r, frames: frames, before: [3], additive: false), [1, 2])
        XCTAssertEqual(Selection.band(r, frames: frames, before: [1, 3], additive: true), [2, 3])
        XCTAssertEqual(Selection.band(.zero, frames: frames, before: [], additive: false), [])
    }
}
