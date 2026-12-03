import Foundation
import CoreGraphics

/// Resolves touches before the shared keyboard sends anything to the Mac. The caller hit-tests
/// once at landing and submits each UIKit movement or lift callback as one batch in surface points.
struct SharedKeyboardGestures {
    enum Target: Hashable {
        case key(String), modifier(UInt16), primary, secondary, surface

        fileprivate var tracksMotion: Bool {
            switch self {
            case .key, .surface: return true
            default: return false
            }
        }
    }

    enum Output: Equatable {
        case key(String), modifier(UInt16, down: Bool), primary(down: Bool), secondaryClick
        case pointer(CGPoint), scrollBegan, scroll(CGPoint), scrollEnded
    }

    private struct Touch {
        let target: Target
        let origin: CGPoint
        var position: CGPoint
        var pairOrigin: CGPoint
        let modifiersAtLanding: Set<UInt16>
        var canTap = true
    }

    private enum Motion {
        case undecided, pointer, scroll, suppressed
    }

    /// In surface points. Keep small keyboard jitter inside the tap, including on the lift event.
    var travel: CGFloat = 8
    private var touches: [Int: Touch] = [:]
    private var motion = Motion.undecided

    var highlighted: Set<Target> {
        Set(touches.values.compactMap { $0.canTap && $0.target != .surface ? $0.target : nil })
    }

    private var motionIDs: [Int] {
        touches.compactMap { id, touch in touch.target.tracksMotion ? id : nil }.sorted()
    }
    private var modifiers: Set<UInt16> {
        Set(touches.values.compactMap { touch in
            if case .modifier(let usage) = touch.target { return usage }
            return nil
        })
    }

    private func isHeld(_ target: Target) -> Bool {
        touches.values.contains { $0.target == target }
    }

    /// IDs increase in landing order. For a batch of lands, deliver modifiers before buttons and keys.
    mutating func began(_ id: Int, at point: CGPoint, target: Target) -> [Output] {
        guard touches[id] == nil else { return [] }
        let alreadyHeld = isHeld(target)
        let primaryHeld = isHeld(.primary)
        touches[id] = Touch(target: target, origin: point, position: point, pairOrigin: point,
                            modifiersAtLanding: modifiers)

        switch target {
        case .modifier(let usage):
            return alreadyHeld ? [] : [.modifier(usage, down: true)]
        case .primary:
            guard !alreadyHeld else { return [] }
            let end: [Output] = motion == .scroll ? [.scrollEnded] : []
            suppressTaps(motionIDs)
            if motionIDs.count > 1 { motion = .suppressed }
            return end + [.primary(down: true)]
        case .secondary:
            return []
        case .key, .surface:
            let ids = motionIDs
            if ids.count == 1 {
                motion = .undecided
                if primaryHeld { touches[id]?.canTap = false }
            } else if motion == .scroll || motion == .suppressed || primaryHeld {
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
            if touch.target == .secondary && delta(point, touch.origin).length >= travel {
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
            guard step != .zero, motion == .pointer || isHeld(.primary) || fromOrigin.length >= travel else { return [] }
            motion = .pointer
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
    mutating func ended(_ positions: [Int: CGPoint]) -> [Output] {
        var out = moved(positions)
        let ids = positions.keys.filter { touches[$0] != nil }.sorted()
        let finishesMotionTouch = ids.contains { touches[$0]!.target.tracksMotion }
        if finishesMotionTouch && motion == .scroll {
            out.append(.scrollEnded)
            motion = .suppressed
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
            case .secondary: out.append(.secondaryClick)
            default: break
            }
        }
        let hadPrimary = isHeld(.primary)
        let held = modifiers
        for id in ids { touches.removeValue(forKey: id) }
        if hadPrimary && !isHeld(.primary) { out.append(.primary(down: false)) }
        out += held.subtracting(modifiers).sorted(by: >).map { .modifier($0, down: false) }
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
        if isHeld(.primary) { out.append(.primary(down: false)) }
        out += modifiers.sorted(by: >).map { .modifier($0, down: false) }
        touches.removeAll()
        motion = .undecided
        return out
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
