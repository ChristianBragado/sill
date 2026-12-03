import CoreGraphics
import StreamProtocol

var reading = PracticeReading()
reading.answer("10:35")
precondition(reading.step == .open)
precondition(!reading.zoomChanged(isZoomed: true))
reading.answer("09:20")
precondition(reading.step == .answer && reading.wrongAnswer)
precondition(!reading.zoomChanged(isZoomed: false))
precondition(reading.step == .open && !reading.wrongAnswer)
precondition(!reading.zoomChanged(isZoomed: true))
reading.answer("10:35")
precondition(reading.step == .overview && !reading.wrongAnswer)
precondition(reading.zoomChanged(isZoomed: false))

var edit = PracticeEdit()
precondition(!edit.canReset && edit.instruction.contains("select"))
edit.selectWord(at: 11)
precondition(edit.selection == PracticeEdit.typo && edit.instruction.contains("Type"))
edit.apply(.text("map"))
precondition(edit.isCorrect)
edit.apply(.key(hidUsage: 0x2A, down: true, modifiers: 0))
precondition(!edit.isCorrect && edit.canReset && !edit.instruction.contains("form"))

edit = PracticeEdit()
for _ in "form" { edit.apply(.key(hidUsage: 0x2A, down: true, modifiers: 0)) }
for letter in "map" { edit.apply(.text(String(letter))) }
precondition(edit.isCorrect)
edit.selectWord(at: 0)
edit.apply(.text("Take"))
precondition(!edit.isCorrect)

func pointer(_ action: PointerAction, _ position: CGPoint) -> InputEvent {
    .pointer(action, x: position.x, y: position.y)
}

let source = PracticeFileMove.initialPointer
let target = CGPoint(x: PracticeFileMove.destination.midX, y: PracticeFileMove.destination.midY)
var move = PracticeFileMove()
move.apply(pointer(.leftDown, source))
move.apply(pointer(.leftUp, target))
precondition(!move.movedFile)
move.apply(pointer(.leftDragDown, target))
precondition(!move.carrying)
move.apply(pointer(.leftDragDown, source))
move.apply(pointer(.leftUp, target))
precondition(!move.movedFile && move.feedback == .missed && move.pointer == source)
move.apply(pointer(.leftDragDown, source))
move.apply(pointer(.move, target))
precondition(move.carrying && move.hoveringDestination)
move.apply(.key(hidUsage: 0x29, down: true, modifiers: 0))
move.apply(pointer(.leftUp, target))
precondition(!move.movedFile && move.feedback == .cancelled && move.pointer == source)
move.apply(pointer(.leftDragDown, source))
move.apply(pointer(.move, target))
move.apply(pointer(.leftUp, CGPoint(x: target.x, y: 0.10)))
precondition(!move.movedFile && move.feedback == .missed)
move.apply(pointer(.leftDragDown, source))
move.apply(pointer(.move, target))
move.apply(pointer(.leftUp, target))
precondition(move.movedFile && !move.carrying)
precondition(move.reseed == 3)
print("offline practice: checked Read/Overview, exact edit, and drag destination with retry")
