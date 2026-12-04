import CoreGraphics

typealias Event = SharedKeyboardGestures.Output
func p(_ x: CGFloat, _ y: CGFloat = 0) -> CGPoint { CGPoint(x: x, y: y) }
func expect(_ actual: [Event], _ expected: [Event], line: Int = #line) {
    guard actual == expected else { fatalError("Line \(line): expected \(expected), got \(actual)") }
}

var board = SharedKeyboardGestures()
let sentence = "Find the file, then open it."
var typed: [Event] = []
for (i, character) in sentence.enumerated() {
    let id = i + 1
    typed += board.began(id, at: p(20, 48), target: .key(String(character)))
    typed += board.moved([id: p(21, 49)])
    typed += board.ended([id: p(22, 49)])
}
expect(typed, sentence.map { .key(String($0)) })

// Two thumbs land and lift in a batch. A partial movement update cannot reorder the keys.
expect(board.began(4, at: p(20), target: .key("f")), [])
expect(board.began(5, at: p(130), target: .key("i")), [])
precondition(board.highlighted == [.key("f"), .key("i")])
expect(board.moved([5: p(128, 2)]), [])
expect(board.ended([5: p(130), 4: p(19)]), [.key("f"), .key("i")])
precondition(board.highlighted.isEmpty)

// Twenty swipes traverse key widths, alternating direction; one is reported only on lift.
// All movement is relative, even after landing at a completely different position.
for i in 0..<20 {
    let direction: CGFloat = i.isMultiple(of: 2) ? 1 : -1
    let x: CGFloat = direction == 1 ? 10 : 240
    expect(board.began(i, at: p(x, 60), target: .key("s")), [])
    if i == 19 {
        expect(board.ended([i: p(x + direction * 120, 60)]), [.pointer(p(direction * 120))])
    } else {
        expect(board.moved([i: p(x + direction * 48, 60)]), [.pointer(p(direction * 48))])
        precondition(board.highlighted.isEmpty)
        expect(board.moved([i: p(x + direction * 120, 60)]), [.pointer(p(direction * 72))])
        expect(board.ended([i: p(x + direction * 120, 60)]), [])
    }
}
print("Exact sentence and two overlapping key taps passed. 20 swipes, 0 keys, 0 clicks.")

// Returning to the original key does not turn a stroke back into a tap.
expect(board.began(1, at: .zero, target: .key("r")), [])
expect(board.moved([1: p(12)]), [.pointer(p(12))])
expect(board.ended([1: .zero]), [.pointer(p(-12))])

// The control holds the Mac's button while an independent touch moves, even by one point.
expect(board.began(1, at: p(30), target: .primary), [.primary(down: true)])
precondition(board.primary == .pressed)
expect(board.began(2, at: p(40), target: .key("m")), [])
expect(board.moved([2: p(41)]), [.pointer(p(1))])
precondition(board.primary == .dragging)
expect(board.moved([2: p(95)]), [.pointer(p(54))])
expect(board.ended([1: p(30), 2: p(99)]), [.pointer(p(4)), .primary(down: false)])
precondition(board.primary == .idle)
expect(board.began(1, at: .zero, target: .secondary), [])
expect(board.ended([1: p(1)]), [.secondaryClick])
expect(board.began(1, at: .zero, target: .secondary), [])
expect(board.ended([1: p(20)]), [])

// Scroll starts only when both fingers have moved in the same direction. A partial update moves
// the centroid by half the step of that finger. One lift closes once; the tail cannot type or click.
expect(board.began(1, at: .zero, target: .key("h")), [])
expect(board.began(2, at: p(40), target: .key("k")), [])
expect(board.moved([1: p(0, 10)]), [])
expect(board.moved([2: p(40, 10)]), [.scrollBegan, .scroll(p(0, 10))])
expect(board.moved([1: p(0, 14)]), [.scroll(p(0, 2))])
expect(board.ended([2: p(40, 14)]), [.scroll(p(0, 2)), .scrollEnded])
expect(board.moved([1: p(40, 48)]), [])
expect(board.ended([1: p(40, 48)]), [])

// Opposing motion and a third finger joining a scroll suppress all taps until lift.
expect(board.began(1, at: .zero, target: .key("a")), [])
expect(board.began(2, at: p(50), target: .key("s")), [])
expect(board.ended([1: p(-16), 2: p(66)]), [])
expect(board.began(1, at: .zero, target: .surface), [])
expect(board.began(2, at: p(10), target: .surface), [])
expect(board.moved([1: p(10), 2: p(20)]), [.scrollBegan, .scroll(p(10))])
expect(board.began(3, at: p(30), target: .key("e")), [.scrollEnded])
expect(board.ended([1: p(10), 2: p(20), 3: p(30)]), [])

let cmd: UInt16 = 0xE3, shift: UInt16 = 0xE1
expect(board.began(1, at: .zero, target: .modifier(cmd)), [.modifier(cmd, down: true)])
expect(board.began(2, at: .zero, target: .key("a")), [])
expect(board.ended([1: .zero, 2: .zero]), [.key("a"), .modifier(cmd, down: false)])
// The earlier lift of a rolled Shift still capitalizes the key that landed with Shift.
expect(board.began(1, at: .zero, target: .modifier(shift)), [.modifier(shift, down: true)])
expect(board.began(2, at: .zero, target: .key("t")), [])
expect(board.ended([1: .zero]), [.modifier(shift, down: false)])
expect(board.ended([2: .zero]), [.modifier(shift, down: true), .key("t"), .modifier(shift, down: false)])

// Duplicate touches on one held control cannot release it early. Cancellation unwinds the click
// with Escape after releasing its modifier, without committing the key. Old UIKit lifts are inert.
expect(board.began(1, at: .zero, target: .modifier(shift)), [.modifier(shift, down: true)])
expect(board.began(2, at: .zero, target: .modifier(shift)), [])
expect(board.ended([1: .zero]), [])
expect(board.began(3, at: .zero, target: .primary), [.primary(down: true)])
expect(board.began(4, at: .zero, target: .key("u")), [])
expect(board.moved([4: p(12)]), [.pointer(p(12))])
expect(board.cancelAll(), [.modifier(shift, down: false), .escape, .primary(down: false)])
expect(board.cancelAll(), [])
expect(board.ended([2: .zero, 3: .zero, 4: p(12)]), [])
precondition(board.highlighted.isEmpty)
expect(board.began(1, at: .zero, target: .key("n")), [])
expect(board.began(2, at: p(40), target: .key("m")), [])
expect(board.moved([1: p(20), 2: p(60)]), [.scrollBegan, .scroll(p(20))])
expect(board.cancelAll(), [.scrollEnded])
expect(board.ended([1: p(20), 2: p(60)]), [])
expect(board.began(1, at: .zero, target: .key("b")), [])
expect(board.ended([1: .zero]), [.key("b")])
print("Drag, secondary click, phased scroll, modifier chords, cancellation and fresh input passed.")

// The visible drag control latches on a deliberate tap, can lift and reposition, and drops once.
// A second finger, Click, and an assistive right click or letter cannot cause stray input.
expect(board.began(1, at: .zero, target: .drag), [])
expect(board.ended([1: p(20)]), [])
expect(board.began(2, at: .zero, target: .drag), [])
expect(board.began(3, at: .zero, target: .key("d")), [])
expect(board.ended([2: .zero, 3: .zero]), [.dragDown])
precondition(board.primary == .latched && board.primary.showsDrag)
expect(board.began(4, at: .zero, target: .key("a")), [])
expect(board.ended([4: .zero]), [])
expect(board.began(5, at: p(40), target: .key("w")), [])
expect(board.ended([5: p(41)]), [.pointer(p(1))])
expect(board.began(6, at: .zero, target: .key("z")), [])
expect(board.began(7, at: p(40), target: .key("b")), [])
expect(board.ended([6: p(0, 30), 7: p(40, 30)]), [])
expect(board.began(8, at: .zero, target: .primary), [])
expect(board.activate(.secondary), [])
expect(board.activate(.key("a")), [])
expect(board.began(9, at: .zero, target: .drag), [])
expect(board.ended([9: .zero]), [.primary(down: false)])
precondition(board.primary == .idle)
expect(board.began(10, at: .zero, target: .primary), [.primary(down: true)])
expect(board.ended([10: .zero]), [.primary(down: false)])
expect(board.ended([8: .zero]), [])

// VoiceOver starts the same latch. Its move, touch Cancel, and subsequent click share one state.
expect(board.activate(.modifier(cmd)), [.modifier(cmd, down: true)])
expect(board.activate(.drag), [.dragDown])
expect(board.assistiveMove(p(15)), [.pointer(p(15))])
expect(board.began(11, at: .zero, target: .cancel), [])
expect(board.ended([11: .zero]), [.modifier(cmd, down: false), .escape, .primary(down: false)])
expect(board.cancelAll(), [])
expect(board.activate(.primary), [.primary(down: true), .primary(down: false)])
expect(board.activate(.secondary), [.secondaryClick])

// Canceling a click that never became a drag releases the button without sending Escape.
expect(board.began(12, at: .zero, target: .primary), [.primary(down: true)])
expect(board.cancelAll(), [.primary(down: false)])
expect(board.ended([12: .zero]), [])

// Staggered taps on the same drag cap must not drop or start the drag a second time.
expect(board.began(13, at: .zero, target: .drag), [])
expect(board.began(14, at: .zero, target: .drag), [])
expect(board.ended([13: .zero]), [.dragDown])
expect(board.ended([14: .zero]), [])
expect(board.began(15, at: .zero, target: .drag), [])
expect(board.began(16, at: .zero, target: .drag), [])
expect(board.ended([15: .zero]), [.primary(down: false)])
expect(board.ended([16: .zero]), [])

// An assistive modifier and a finger on the same cap share a single release.
expect(board.activate(.modifier(shift)), [.modifier(shift, down: true)])
expect(board.began(17, at: .zero, target: .modifier(shift)), [])
expect(board.began(18, at: .zero, target: .primary), [.primary(down: true)])
expect(board.ended([17: .zero, 18: .zero]), [.primary(down: false), .modifier(shift, down: false)])
print("Latched drop, mixed assistive and touch drag, Escape before up, and resumed clicks passed.")

// An accent choice replaces the letter tap, and its movement never becomes pointer input.
expect(board.began(19, at: .zero, target: .key("e")), [])
precondition(board.beginAccent(19)?.first == "é")
expect(board.moved([19: p(35, -45)]), [])
expect(board.finishAccent(19, choosing: "é"), [.accent("é")])
expect(board.finishAccent(19, choosing: "é"), [])
expect(board.ended([19: p(35, -45)]), [])
expect(board.began(20, at: .zero, target: .key("e")), [])
expect(board.moved([20: p(10)]), [.pointer(p(10))])
precondition(board.beginAccent(20) == nil)
expect(board.ended([20: p(10)]), [])
expect(board.began(21, at: .zero, target: .key("e")), [])
precondition(board.beginAccent(21) != nil)
expect(board.finishAccent(21, choosing: nil), [])
expect(board.ended([21: .zero]), [])

// A physical Shift remains held after the Unicode event. A Shift latch is spent.
expect(board.began(22, at: .zero, target: .modifier(shift)), [.modifier(shift, down: true)])
expect(board.began(23, at: .zero, target: .key("e")), [])
precondition(board.beginAccent(23)?.first == "É")
expect(board.finishAccent(23, choosing: "É"), [.modifier(shift, down: false), .accent("É"), .modifier(shift, down: true)])
expect(board.ended([23: .zero, 22: .zero]), [.modifier(shift, down: false)])
expect(board.activate(.modifier(shift)), [.modifier(shift, down: true)])
expect(board.activateAccent("é", for: "e"), [])
expect(board.activateAccent("É", for: "e"), [.modifier(shift, down: false), .accent("É")])
expect(board.activateAccent("é", for: "e"), [.accent("é")])

// The full keyboard's Caps Lock inverts the case shown by the accent picker.
expect(board.began(29, at: .zero, target: .key("e")), [])
precondition(board.beginAccent(29, capsLock: true)?.first == "É")
expect(board.finishAccent(29, choosing: "É"), [.accent("É")])
expect(board.ended([29: .zero]), [])
expect(board.began(30, at: .zero, target: .modifier(shift)), [.modifier(shift, down: true)])
expect(board.began(31, at: .zero, target: .key("e")), [])
precondition(board.beginAccent(31, capsLock: true)?.first == "é")
expect(board.finishAccent(31, choosing: "é"), [.modifier(shift, down: false), .accent("é"), .modifier(shift, down: true)])
expect(board.ended([31: .zero, 30: .zero]), [.modifier(shift, down: false)])

// A chord or Finder's held button keeps its normal input path.
expect(board.began(24, at: .zero, target: .modifier(cmd)), [.modifier(cmd, down: true)])
expect(board.began(25, at: .zero, target: .key("e")), [])
precondition(board.beginAccent(25) == nil)
expect(board.ended([25: .zero, 24: .zero]), [.key("e"), .modifier(cmd, down: false)])
expect(board.activate(.drag), [.dragDown])
expect(board.began(26, at: .zero, target: .key("e")), [])
precondition(board.beginAccent(26) == nil)
expect(board.ended([26: p(12)]), [.pointer(p(12))])
expect(board.activate(.drag), [.primary(down: false)])
expect(board.began(27, at: .zero, target: .secondary), [])
expect(board.began(28, at: .zero, target: .key("e")), [])
precondition(board.beginAccent(28) == nil)
expect(board.cancelAll(), [])
print("Accent selection, cancellation, Shift, assistive action, pointer and drag arbitration passed.")

// Only the full cover latches isolated modifier taps. Held and rolled chords stay momentary.
var coverBoard = SharedKeyboardGestures()
coverBoard.latchesModifierTaps = true
let cmdDown = Event.modifier(cmd, down: true)
let cmdUp = Event.modifier(cmd, down: false)

expect(coverBoard.began(1, at: .zero, target: .modifier(cmd), time: 1), [cmdDown])
expect(coverBoard.ended([1: .zero], time: 1.1), [])
expect(coverBoard.began(2, at: .zero, target: .key("a")), [])
expect(coverBoard.ended([2: .zero]), [.key("a"), cmdUp])
expect(coverBoard.began(3, at: .zero, target: .key("a")), [])
expect(coverBoard.ended([3: .zero]), [.key("a")])

expect(coverBoard.began(4, at: .zero, target: .modifier(cmd), time: 2), [cmdDown])
expect(coverBoard.ended([4: .zero], time: 2.1), [])
expect(coverBoard.began(5, at: .zero, target: .modifier(cmd), time: 2.5), [])
expect(coverBoard.ended([5: .zero], time: 2.6), [cmdUp])

expect(coverBoard.began(6, at: .zero, target: .modifier(cmd), time: 3), [cmdDown])
expect(coverBoard.ended([6: .zero], time: 3.6), [cmdUp])
expect(coverBoard.began(7, at: .zero, target: .modifier(cmd), time: 4), [cmdDown])
expect(coverBoard.ended([7: p(16)], time: 4.1), [cmdUp])

expect(coverBoard.began(8, at: .zero, target: .modifier(cmd), time: 5), [cmdDown])
expect(coverBoard.began(9, at: .zero, target: .key("a"), time: 5.1), [])
expect(coverBoard.ended([8: .zero], time: 5.15), [cmdUp])
expect(coverBoard.ended([9: .zero], time: 5.2), [cmdDown, .key("a"), cmdUp])

expect(coverBoard.began(10, at: .zero, target: .modifier(cmd), time: 6), [cmdDown])
expect(coverBoard.ended([10: .zero], time: 6.1), [])
expect(coverBoard.cancelAll(), [cmdUp])
expect(coverBoard.cancelAll(), [])

// Overlapping letters cannot restore a modifier that the first letter already spent.
expect(coverBoard.began(11, at: .zero, target: .modifier(cmd), time: 7), [cmdDown])
expect(coverBoard.ended([11: .zero], time: 7.1), [])
expect(coverBoard.began(12, at: .zero, target: .key("a")), [])
expect(coverBoard.began(13, at: p(40), target: .key("b")), [])
expect(coverBoard.ended([12: .zero, 13: p(40)]), [.key("a"), cmdUp, .key("b")])
print("Full cover sticky modifier, next key, toggle off, hold, slide, rolled chord and cancellation passed.")
