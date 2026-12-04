import Foundation
import CoreGraphics

/// Resolves touches before the shared keyboard sends anything to the Mac. The caller hit-tests
/// once at landing and submits each UIKit movement or lift callback as one batch in surface points.
struct SharedKeyboardGestures {
    enum Target: Hashable {
        case key(String), modifier(UInt16), primary, drag, secondary, cancel, surface

        fileprivate var tracksMotion: Bool {
            switch self {
            case .key, .surface: return true
            default: return false
            }
        }

        fileprivate var isModifier: Bool {
            if case .modifier = self { return true }
            return false
        }
    }

    enum Output: Equatable {
        case key(String), accent(String), modifier(UInt16, down: Bool), primary(down: Bool), dragDown, secondaryClick
        case pointer(CGPoint), scrollBegan, scroll(CGPoint), scrollEnded
        case escape
    }

    enum Primary {
        case idle, pressed, dragging, latched

        var isDown: Bool { self != .idle }
        var showsDrag: Bool { self == .dragging || self == .latched }
    }

    private struct Touch {
        let target: Target
        let origin: CGPoint
        var position: CGPoint
        var pairOrigin: CGPoint
        let modifiersAtLanding: Set<UInt16>
        let startedAt: TimeInterval
        var canTap = true
        var accentChoices: [String]?
    }

    private enum Motion {
        case undecided, pointer, scroll, suppressed
    }

    /// In surface points. Keep small keyboard jitter inside the tap, including on the lift event.
    var travel: CGFloat = 8
    var latchesModifierTaps = false
    private var touches: [Int: Touch] = [:]
    private var motion = Motion.undecided
    private var latchedModifiers: Set<UInt16> = []
    private(set) var primary = Primary.idle

    var highlighted: Set<Target> {
        Set(touches.values.compactMap { $0.canTap && $0.target != .surface ? $0.target : nil })
    }

    private var motionIDs: [Int] {
        touches.compactMap { id, touch in touch.target.tracksMotion ? id : nil }.sorted()
    }
    private var physicalModifiers: Set<UInt16> {
        Set(touches.values.compactMap { touch in
            if case .modifier(let usage) = touch.target { return usage }
            return nil
        })
    }

    private var modifiers: Set<UInt16> { physicalModifiers.union(latchedModifiers) }

    private func isHeld(_ target: Target) -> Bool {
        touches.values.contains { $0.target == target }
    }

    /// IDs increase in landing order. For a batch of lands, deliver modifiers before buttons and keys.
    mutating func began(_ id: Int, at point: CGPoint, target: Target, time: TimeInterval = 0) -> [Output] {
        guard touches[id] == nil else { return [] }
        let alreadyHeld = isHeld(target)
        let chord = latchesModifierTaps ? physicalModifiers : modifiers
        touches[id] = Touch(target: target, origin: point, position: point, pairOrigin: point,
                            modifiersAtLanding: chord, startedAt: time)
        if latchesModifierTaps && touches.count > 1 {
            for (finger, touch) in touches where touch.target.isModifier { touches[finger]?.canTap = false }
        }

        switch target {
        case .modifier(let usage):
            return alreadyHeld || latchedModifiers.contains(usage) ? [] : [.modifier(usage, down: true)]
        case .primary:
            if primary == .latched { touches[id]?.canTap = false }
            guard !primary.isDown else { return [] }
            return beginPrimary(.pressed)
        case .secondary:
            if primary.isDown { touches[id]?.canTap = false }
            return []
        case .drag:
            if primary == .pressed || primary == .dragging { touches[id]?.canTap = false }
            return []
        case .cancel:
            if !primary.showsDrag { touches[id]?.canTap = false }
            return []
        case .key, .surface:
            let ids = motionIDs
            if ids.count == 1 {
                motion = .undecided
                if primary.isDown { touches[id]?.canTap = false }
            } else if motion == .scroll || motion == .suppressed || primary.isDown {
                let end: [Output] = motion == .scroll ? [.scrollEnded] : []
                suppressTaps(ids)
                motion = .suppressed
                return end
            } else if ids.count == 2 {
                // A second finger joins a pointer stroke. Measure scroll from where both are now.
                if motion == .pointer { suppressTaps(ids) }
                motion = .undecided
                for finger in ids {
                    let current = touches[finger]!.position
                    touches[finger]?.pairOrigin = current
                }
            } else if ids.contains(where: { touches[$0]?.canTap == false }) {
                suppressTaps(ids)
                motion = .suppressed
            }
            return []
        }
    }

    /// Only updated fingers need appear. A one-sided sample cannot turn two staggered taps into
    /// scroll. A scroll needs both fingers to travel in a shared direction from their pair origin.
    mutating func moved(_ positions: [Int: CGPoint]) -> [Output] {
        let ids = motionIDs
        let previous = ids.map { touches[$0]!.position }
        for (id, point) in positions {
            guard var touch = touches[id] else { continue }
            touch.position = point
            if ([.secondary, .drag, .cancel].contains(touch.target) || (latchesModifierTaps && touch.target.isModifier))
                && delta(point, touch.origin).length >= travel {
                touch.canTap = false
            }
            touches[id] = touch
        }
        guard motion != .suppressed, !ids.isEmpty else { return [] }
        let fingers = ids.map { touches[$0]! }
        if ids.count == 1 {
            let finger = fingers[0]
            guard finger.position != previous[0] else { return [] }
            let fromOrigin = delta(finger.position, finger.origin)
            let step = motion == .pointer ? delta(finger.position, previous[0]) : fromOrigin
            guard step != .zero, motion == .pointer || primary.isDown || fromOrigin.length >= travel else { return [] }
            motion = .pointer
            if primary == .pressed { primary = .dragging }
            suppressTaps(ids)
            return [.pointer(step)]
        }
        if ids.count > 2 {
            if fingers.contains(where: { delta($0.position, $0.origin).length >= travel }) {
                motion = .suppressed
                suppressTaps(ids)
            }
            return []
        }

        let from = motion == .scroll ? previous : fingers.map(\.pairOrigin)
        let a = delta(fingers[0].position, from[0])
        let b = delta(fingers[1].position, from[1])
        let step = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        if motion == .scroll { return step == .zero ? [] : [.scroll(step)] }
        if fingers.contains(where: { delta($0.position, $0.origin).length >= travel }) { suppressTaps(ids) }
        // Within 60 degrees of each other. Two fingers moving apart should neither scroll nor type.
        guard min(a.length, b.length) >= travel,
              a.x * b.x + a.y * b.y >= 0.5 * a.length * b.length else { return [] }
        motion = .scroll
        return [.scrollBegan, .scroll(step)]
    }

    /// Resolve final positions first. Commit simultaneous taps in landing order, with any ending
    /// modifiers and primary click still held. After a scroll, ignore its remaining finger until lift.
    mutating func ended(_ positions: [Int: CGPoint], time: TimeInterval = 0) -> [Output] {
        var out = moved(positions)
        let ids = positions.keys.filter { touches[$0] != nil }.sorted()
        let finishesMotionTouch = ids.contains { touches[$0]!.target.tracksMotion }
        if finishesMotionTouch && motion == .scroll {
            out.append(.scrollEnded)
            motion = .suppressed
        }
        if primary.showsDrag && ids.contains(where: { touches[$0]?.target == .cancel && touches[$0]?.canTap == true }) {
            return out + cancelAll()
        }
        // Resolve the drag control before tap candidates so keys lifted in the same batch stay quiet.
        if ids.contains(where: { touches[$0]?.target == .drag && touches[$0]?.canTap == true }) {
            out += toggleDrag()
        }
        for id in ids {
            let touch = touches[id]!
            guard touch.canTap else { continue }
            switch touch.target {
            case .key(let key):
                // A rolled chord: Shift/Command can lift a moment before the letter lands on the
                // Mac. Restore its flags around the committed key, then revert to the actual holds.
                let released = touch.modifiersAtLanding.subtracting(modifiers).sorted()
                out += released.map { .modifier($0, down: true) }
                out.append(.key(key))
                out += released.reversed().map { .modifier($0, down: false) }
                out += releaseLatchedModifiers()
            case .secondary where !primary.isDown:
                out.append(.secondaryClick)
                out += releaseLatchedModifiers()
            default: break
            }
        }
        let held = modifiers
        if latchesModifierTaps && !primary.isDown {
            // An isolated short tap keeps the existing modifier down for one key. An overlapping
            // contact, a slide, or a longer hold keeps its original momentary behavior.
            for id in ids {
                guard let touch = touches[id], touch.canTap, case .modifier(let usage) = touch.target,
                      (0..<0.3).contains(time - touch.startedAt) else { continue }
                if !latchedModifiers.insert(usage).inserted { latchedModifiers.remove(usage) }
            }
        }
        for id in ids { touches.removeValue(forKey: id) }
        let released = held.subtracting(modifiers)
        if (primary == .pressed || primary == .dragging)
            && !touches.values.contains(where: { $0.target == .primary && $0.canTap }) {
            out += endPrimary()
        }
        out += released.sorted(by: >).map { .modifier($0, down: false) }
        let remaining = motionIDs
        if finishesMotionTouch && remaining.count == 2 && motion == .undecided {
            // A third typing finger left. A new pair's travel begins now.
            for finger in remaining {
                let point = touches[finger]!.position
                touches[finger]?.pairOrigin = point
            }
        }
        if finishesMotionTouch && remaining.count == 1 && motion == .undecided,
           touches[remaining[0]]?.canTap == false {
            motion = .suppressed
        }
        if remaining.isEmpty { motion = .undecided }
        return out
    }

    /// Use on UIKit cancellation, loss of focus, a mode switch, or teardown. Later lifts are inert.
    mutating func cancelAll() -> [Output] {
        var out: [Output] = motion == .scroll ? [.scrollEnded] : []
        let releaseModifiers = modifiers.sorted(by: >).map { Output.modifier($0, down: false) }
        if primary.showsDrag {
            out += releaseModifiers + [.escape, .primary(down: false)]
        } else {
            if primary.isDown { out.append(.primary(down: false)) }
            out += releaseModifiers
        }
        primary = .idle
        latchedModifiers.removeAll()
        touches.removeAll()
        motion = .undecided
        return out
    }

    /// UIKit accessibility activation uses the same held button and modifiers as touch input.
    mutating func activate(_ target: Target) -> [Output] {
        switch target {
        case .modifier(let usage):
            let wasDown = modifiers.contains(usage)
            if !latchedModifiers.insert(usage).inserted { latchedModifiers.remove(usage) }
            let down = modifiers.contains(usage)
            return down == wasDown ? [] : [.modifier(usage, down: down)]
        case .key(let key) where !primary.isDown:
            return [.key(key)] + releaseLatchedModifiers()
        case .primary where !primary.isDown:
            return [.primary(down: true), .primary(down: false)] + releaseLatchedModifiers()
        case .secondary where !primary.isDown:
            return [.secondaryClick] + releaseLatchedModifiers()
        case .drag:
            return toggleDrag()
        case .cancel where primary.showsDrag:
            return cancelAll()
        default:
            return []
        }
    }

    mutating func assistiveMove(_ delta: CGPoint) -> [Output] {
        if primary == .pressed { primary = .dragging }
        return [.pointer(delta)]
    }

    /// An accent hold can claim one stationary letter, before pointer or drag movement starts.
    mutating func beginAccent(_ id: Int, capsLock: Bool = false) -> [String]? {
        guard !primary.isDown, motion == .undecided, touches.count == physicalModifiers.count + 1,
              let touch = touches[id], touch.canTap, case .key(let key) = touch.target else { return nil }
        let flags = modifiers.union(touch.modifiersAtLanding)
        guard flags.isSubset(of: Self.shiftKeys) else { return nil }
        let choices = Self.accents(for: key, uppercase: !flags.isEmpty != capsLock)
        guard !choices.isEmpty else { return nil }
        touches[id]?.accentChoices = choices
        touches[id]?.canTap = false
        motion = .suppressed
        return choices
    }

    mutating func finishAccent(_ id: Int, choosing choice: String?) -> [Output] {
        let choices = touches[id]?.accentChoices
        touches[id]?.accentChoices = nil
        guard let choice, choices?.contains(choice) == true,
              !primary.isDown, modifiers.isSubset(of: Self.shiftKeys) else { return [] }
        return commitAccent(choice)
    }

    mutating func activateAccent(_ choice: String, for key: String, uppercase: Bool? = nil) -> [Output] {
        guard !primary.isDown, motionIDs.isEmpty, modifiers.isSubset(of: Self.shiftKeys),
              Self.accents(for: key, uppercase: uppercase ?? !modifiers.isEmpty).contains(choice) else { return [] }
        return commitAccent(choice)
    }

    // A Unicode event clears this device's modifiers on the host. Spend a latch and restore a
    // physically held Shift after sending, so the next letter or click still sees the hold.
    private mutating func commitAccent(_ choice: String) -> [Output] {
        let released = modifiers.sorted(by: >)
        latchedModifiers.removeAll()
        return released.map { .modifier($0, down: false) } + [.accent(choice)]
            + physicalModifiers.sorted().map { .modifier($0, down: true) }
    }

    private static let shiftKeys: Set<UInt16> = [0xE1, 0xE5]
    private static let accentLetters = [
        "a": "áàâäãå", "c": "çćč", "d": "ďđð", "e": "éèêëēę", "g": "ğ",
        "i": "íìîïī", "l": "łľ", "n": "ñńň", "o": "óòôöõø", "r": "ř",
        "s": "śšşșß", "t": "ťţțþ", "u": "úùûüūů", "w": "ŵ", "y": "ýÿ", "z": "źżž"
    ]

    static func accents(for key: String, uppercase: Bool) -> [String] {
        (accentLetters[key] ?? "").map { letter in
            guard uppercase else { return String(letter) }
            return letter == "ß" ? "ẞ" : letter.uppercased()
        }
    }

    private mutating func toggleDrag() -> [Output] {
        switch primary {
        case .idle: return beginPrimary(.latched)
        case .latched: return endPrimary()
        case .pressed, .dragging: return []
        }
    }

    private mutating func beginPrimary(_ state: Primary) -> [Output] {
        let wasScrolling = motion == .scroll
        let moving = motionIDs
        suppressTaps(moving)
        suppressButtonTaps([.drag, .secondary])
        if moving.count > 1 { motion = .suppressed }
        primary = state
        let down: Output = state == .latched ? .dragDown : .primary(down: true)
        return wasScrolling ? [.scrollEnded, down] : [down]
    }

    private mutating func endPrimary() -> [Output] {
        suppressButtonTaps([.drag])
        primary = .idle
        return [.primary(down: false)] + releaseLatchedModifiers()
    }

    private mutating func suppressButtonTaps(_ targets: Set<Target>) {
        for (id, touch) in touches where targets.contains(touch.target) { touches[id]?.canTap = false }
    }

    private mutating func releaseLatchedModifiers() -> [Output] {
        let released = latchedModifiers.subtracting(physicalModifiers).sorted(by: >)
        latchedModifiers.removeAll()
        return released.map { .modifier($0, down: false) }
    }

    private mutating func suppressTaps(_ ids: [Int]) {
        for id in ids { touches[id]?.canTap = false }
    }

    private func delta(_ to: CGPoint, _ from: CGPoint) -> CGPoint {
        CGPoint(x: to.x - from.x, y: to.y - from.y)
    }
}

private extension CGPoint {
    var length: CGFloat { hypot(x, y) }
}
