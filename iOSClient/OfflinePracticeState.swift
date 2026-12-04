import CoreGraphics
import StreamProtocol

enum PracticeLesson: String, CaseIterable {
    case read, edit, drag
}

enum PracticeOutcome: String {
    case completed, skipped
}

struct PracticeReading {
    enum Step: Equatable { case open, answer, wholeView }

    static let rows = [
        ("Hilltop", "08:40"), ("Alder Pier", "09:20"), ("Harbor Point", "10:35"),
        ("West Quay", "11:10"), ("North Island", "12:50")
    ]
    static let destination = "Harbor Point"
    static let choices = ["09:20", "10:35", "11:10"]

    private(set) var step: Step = .open
    private(set) var wrongAnswer = false

    mutating func startReading() {
        if step == .open { step = .answer }
    }

    /// The user must answer after using Read and then select 1× Whole View.
    mutating func showWholeView() -> Bool {
        if step == .wholeView { return true }
        step = .open
        wrongAnswer = false
        return false
    }

    mutating func answer(_ choice: String) {
        guard step == .answer else { return }
        let schedule = Self.rows.first { $0.0 == Self.destination }
        wrongAnswer = choice != schedule?.1
        if !wrongAnswer { step = .wholeView }
    }
}

struct PracticeEdit {
    static let original = "Bring the form to the pier."
    static let target = "Bring the map to the pier."
    static let typo = 10..<14
    private static let selectInstruction = "Tap “form” in the note to select it."
    private static let typeInstruction = "Type “map” on the keyboard."
    private static let correctInstruction = "Make the note say “Bring the map to the pier.”"
    static let editingInstructions = [selectInstruction, typeInstruction, correctInstruction]

    private(set) var text = Array(original)
    private(set) var selection = typo.upperBound..<typo.upperBound
    private(set) var highlight: Range<Int>? = typo

    var isCorrect: Bool { text.elementsEqual(Self.target) }
    var canReset: Bool { !isCorrect && !text.elementsEqual(Self.original) }

    var instruction: String {
        if isCorrect { return "The sentence now says to bring the map." }
        if canReset { return Self.correctInstruction }
        if selection == Self.typo { return Self.typeInstruction }
        return Self.selectInstruction
    }

    mutating func selectWord(at index: Int) {
        let caret = min(max(0, index), text.count)
        guard text.indices.contains(caret), text[caret].isLetter else {
            selection = caret..<caret
            return
        }
        let start = (0..<caret).last { !text[$0].isLetter }.map { $0 + 1 } ?? 0
        let end = ((caret + 1)..<text.count).first { !text[$0].isLetter } ?? text.count
        selection = start..<end
    }

    mutating func apply(_ input: InputEvent) {
        switch input {
        case .text(let value):
            if value == "\u{8}" { delete() } else { replace(with: value) }
        case .key(let usage, true, let modifiers):
            let command = modifiers & ((1 << 18) | (1 << 19) | (1 << 20)) != 0
            if command {
                if usage == 0x04, modifiers & (1 << 20) != 0 { selection = 0..<text.count }
                return
            }
            switch usage {
            case 0x2A: delete()
            case 0x2C: replace(with: " ")
            case 0x4F:
                let end = min(text.count, selection.isEmpty ? selection.upperBound + 1 : selection.upperBound)
                selection = end..<end
            case 0x50:
                let start = max(0, selection.isEmpty ? selection.lowerBound - 1 : selection.lowerBound)
                selection = start..<start
            case 0x04...0x1D:
                let letter = String(UnicodeScalar(UInt32(usage - 0x04 + 97))!)
                replace(with: modifiers & (1 << 17) != 0 ? letter.uppercased() : letter)
            default: break
            }
        default: break
        }
    }

    private mutating func delete() {
        if selection.isEmpty, selection.lowerBound > 0 {
            selection = (selection.lowerBound - 1)..<selection.lowerBound
        }
        replace(with: "")
    }

    private mutating func replace(with value: String) {
        let letters = value.filter { $0.isLetter || $0.isNumber || $0.isPunctuation || $0 == " " }
        guard value.isEmpty || !letters.isEmpty else { return }
        guard text.count - selection.count + letters.count <= 64 else { return }
        guard !letters.isEmpty || !selection.isEmpty else { return }
        text.replaceSubrange(selection, with: letters)
        let end = selection.lowerBound + letters.count
        selection = end..<end
        highlight = nil
    }
}

struct PracticeFileMove {
    enum Feedback { case startOnFile, missed, cancelled }

    static let source = CGRect(x: 0.09, y: 0.26, width: 0.34, height: 0.58)
    static let destination = CGRect(x: 0.57, y: 0.26, width: 0.34, height: 0.58)
    static let initialPointer = CGPoint(x: Self.source.midX, y: Self.source.midY)
    private(set) var pointer = initialPointer
    private(set) var holding = false
    private(set) var carrying = false
    private(set) var movedFile = false
    private(set) var feedback: Feedback?
    private(set) var reseed = 0
    private var slid = false

    var hoveringDestination: Bool { carrying && Self.destination.contains(pointer) }

    mutating func apply(_ input: InputEvent) {
        guard !movedFile else { return }
        switch input {
        case .key(0x29, true, _) where holding:
            if carrying { retry(.cancelled) }
            holding = false
        case .pointer(let action, let x, let y):
            if action == .leftUp, !holding { return }
            pointer = CGPoint(x: x, y: y)
            switch action {
            case .leftDragDown:
                holding = true
                carrying = Self.source.contains(pointer)
                slid = false
                feedback = carrying ? nil : .startOnFile
            case .move where carrying:
                slid = slid || !Self.source.contains(pointer)
            case .leftUp:
                holding = false
                guard carrying else { return }
                if slid && Self.destination.contains(pointer) {
                    carrying = false
                    movedFile = true
                } else {
                    retry(.missed)
                }
            default: break
            }
        default: break
        }
    }

    private mutating func retry(_ notice: Feedback) {
        feedback = notice
        carrying = false
        pointer = Self.initialPointer
        reseed += 1
    }
}
