import Foundation

/// Client → host input. Positions are fractions of the streamed video frame (0…1 across its width
/// and height), whatever size the client draws it at; the host maps them onto the source's screen
/// rectangle. That keeps the client ignorant of Mac geometry and survives window moves.
public enum PointerAction: String, Codable {
    case move       // cursor only (Pencil hover, finger position)
    case leftDown
    /// A fresh primary press for an explicit drag. Send only if the host advertises it.
    case leftDragDown
    case leftUp
    case rightDown
    case rightUp

    public var isButtonDown: Bool {
        self == .leftDown || self == .leftDragDown || self == .rightDown
    }

    public static func dragDown(supported: Bool) -> PointerAction {
        supported ? .leftDragDown : .leftDown
    }
}

public enum InputEvent: Codable, Hashable {
    case pointer(PointerAction, x: Double, y: Double)

    /// Scroll with the cursor at (x, y). dx/dy are fractions of the frame the content should move,
    /// natural-scrolling sign: positive dy means the content moves down (finger dragged down, or up
    /// while the device's Reverse Scrolling turns its fingers' scrolls around: `ScrollDirection`).
    case scroll(x: Double, y: Double, dx: Double, dy: Double)

    /// Text from the software keyboard. "\n", "\t" and "\u{8}" (backspace) are delivered as the
    /// matching keys; everything else is typed as Unicode.
    case text(String)

    /// Scroll gesture boundaries, so the Mac sees a trackpad-like gesture (rubber-banding, and
    /// momentum after the fingers lift) rather than a bare wheel. Sent around `.scroll` deltas:
    /// began → deltas… → ended, then optionally momentumBegan → deltas… → momentumEnded, with the
    /// client generating the decaying momentum deltas itself.
    case scrollGesture(ScrollPhase, x: Double, y: Double)

    /// A key by USB HID usage (UIKeyboardHIDUsage.rawValue on iOS) with UIKeyModifierFlags bits,
    /// which are the same bit positions as CGEventFlags for shift/control/option/command.
    case key(hidUsage: UInt16, down: Bool, modifiers: UInt64)
}

public enum ScrollPhase: String, Codable {
    case began, ended, momentumBegan, momentumEnded
}

/// A receipt is about one explicit drag attempt. It carries no item identity or path.
public struct FinderDragReceipt: Codable, Equatable {
    public let attempt: UUID

    public init(attempt: UUID) { self.attempt = attempt }
}

public enum FinderDrag {
    /// Keep the input event readable by old hosts. The hint is read only for a fresh drag press.
    public static func input(_ event: InputEvent, attempt: UUID) -> Data {
        Wire.encode(TaggedInput(event: event, attempt: attempt))
    }

    public static func attempt(in payload: Data) -> UUID? {
        Wire.decode(Tag.self, from: payload)?.finderDragAttempt
    }

    /// Only a newly written file data declaration counts. No pasteboard contents are needed.
    public static func confirmsFile(originalCount: Int, currentCount: Int, types: [String]) -> Bool {
        originalCount != currentCount && (types.contains("public.file-url") || types.contains("NSFilenamesPboardType"))
    }

    public struct Feedback: Equatable {
        public private(set) var held = false
        public private(set) var confirmed = false
        private var attempt: UUID?

        public init() {}

        public mutating func begin(attempt: UUID?) {
            held = true
            confirmed = false
            self.attempt = attempt
        }

        public mutating func confirm(_ receipt: FinderDragReceipt) -> Bool {
            guard held, !confirmed, receipt.attempt == attempt else { return false }
            confirmed = true
            return true
        }

        public mutating func clear() { self = Self() }
    }

    private struct Tag: Codable { let finderDragAttempt: UUID }

    private struct TaggedInput: Encodable {
        let event: InputEvent
        let attempt: UUID

        func encode(to encoder: Encoder) throws {
            try event.encode(to: encoder)
            try Tag(finderDragAttempt: attempt).encode(to: encoder)
        }
    }
}
