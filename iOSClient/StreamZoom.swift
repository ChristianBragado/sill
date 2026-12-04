import CoreGraphics
import Foundation

/// Pinch to zoom on the stream picture (issue #65; Noah's decisions of 2026-10-19 and 2026-10-20): two
/// fingers on the picture zoom it from 1× to 5×, centred on the pinch (the midpoint between the
/// fingers) as a photo in Photos is, and move it with that midpoint; no slider, and the Mac's pointer
/// is not involved (no zoom about the cursor, no view following it). A slight pinch out leaves the
/// picture where it is; only a pinch all the way out gives back the whole picture. The zoom is this
/// device's alone: nothing is sent, and the Mac's window and the viewport stay as they are.
///
/// The picture is drawn scaled about the pane's middle, then moved by `offset` (`ZoomedStreamView`:
/// `.scaleEffect(scale).offset(offset)` on the stream's view), so a point `u` of the pane as it is at
/// 1× shows at `c + scale·(u − c) + offset`, `c` the pane's middle. The offset stays within
/// `±size·(scale − 1)/2` on each axis, so the zoomed picture always covers its pane. The input view
/// takes every touch back through `unzoomedPoint` before it makes it a fraction of the frame, and a
/// scroll's movement through `unzoomedDelta`, so a tap, a click, the Pencil, a hover and a scroll land
/// on the pixel shown under the finger, and the content under a scrolling finger moves with it.
///
/// Who a stroke on the picture belongs to, the Mac or the picture, is `Stroke`'s.
/// Pure: CoreGraphics and Foundation (Tests/checks/stream-zoom).
struct StreamZoom: Equatable, Sendable {
    static let minScale: CGFloat = 1
    static let maxScale: CGFloat = 5
    /// A stroke that leaves the picture under this is the whole picture again (`settle`): the 1 % or so
    /// between them shows nothing more, and two fingers on a picture that looks whole would otherwise
    /// move it rather than scroll the Mac (`Stroke`).
    static let wholeBelow: CGFloat = 1.02

    /// 1 to 5.
    private(set) var scale: CGFloat = 1
    /// How far the scaled picture is moved, in the pane's points; zero at 1×.
    private(set) var offset: CGSize = .zero
    /// The pane the offset was made in: the last pinch's, or the last `resized(to:)`.
    private(set) var pane: CGSize = .zero

    var isZoomed: Bool { scale > Self.minScale }

    /// The whole picture.
    mutating func reset() {
        scale = Self.minScale
        offset = .zero
    }

    /// Show a contained sheet at 1× while keeping the window's reading or picture zoom underneath.
    struct SheetFraming: Equatable {
        private var parent: UInt32?
        private var manuallyAdjusted = false
        var onCover = false

        var showsWhole: Bool { onCover && parent != nil && !manuallyAdjusted }

        mutating func present(_ window: UInt32?) {
            guard window != parent else { return }
            parent = window
            manuallyAdjusted = false
        }

        mutating func adjustManually() {
            if parent != nil { manuallyAdjusted = true }
        }

        func visible(_ picture: StreamZoom) -> StreamZoom {
            var result = picture
            if showsWhole { result.reset() }
            return result
        }
    }

    /// Where the video appears at 1×, including the same letterboxing as the display and input views.
    static func videoRect(in bounds: CGRect, videoSize: CGSize) -> CGRect {
        guard videoSize.width > 0, videoSize.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(bounds.width / videoSize.width, bounds.height / videoSize.height)
        let size = CGSize(width: videoSize.width * scale, height: videoSize.height * scale)
        return CGRect(x: bounds.minX + (bounds.width - size.width) / 2,
                      y: bounds.minY + (bounds.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    /// Read picks a point once. Following the pointer during editing would make the text move.
    struct Reading: Equatable {
        static let olderHostScale: CGFloat = 2.62
        static let readableWindowScale: CGFloat = 1.15
        static let initialWindowReadingScale: CGFloat = 1.35
        enum Kind: Equatable { case desktop, window, windowBeginning }

        let anchor: CGPoint
        let kind: Kind

        init(intent: CGPoint?, pointer: CGPoint?, kind: Kind = .desktop) {
            self.kind = kind
            if kind == .windowBeginning { anchor = .zero; return }
            func valid(_ point: CGPoint?) -> CGPoint? {
                guard let point, (0...1).contains(point.x), (0...1).contains(point.y) else { return nil }
                return point
            }
            // Sill may seed the pointer at the exact center when the frame changes. A deliberate
            // input there still counts. Without an anchor, start where a document normally begins.
            let seed = CGPoint(x: 0.5, y: 0.5)
            anchor = valid(intent) ?? valid(pointer == seed ? nil : pointer) ?? CGPoint(x: 0.22, y: 0.28)
        }

        func zoom(in pane: CGSize, video: CGSize, logicalSize: CGSize?) -> StreamZoom {
            var result = StreamZoom()
            result.resized(to: pane)
            let picture = StreamZoom.videoRect(in: CGRect(origin: .zero, size: pane), videoSize: video)
            guard !picture.isEmpty else { return result }

            var target = kind == .window ? 2 : Self.olderHostScale
            if let logicalSize, logicalSize.width > 0, logicalSize.height > 0 {
                let encodedScale = min(video.width / logicalSize.width, video.height / logicalSize.height)
                // An HEVC dimension may be rounded to an even pixel. A larger disagreement means
                // the confirmation and the decoded picture may still be from different captures.
                if abs(video.width - logicalSize.width * encodedScale) <= 2,
                   abs(video.height - logicalSize.height * encodedScale) <= 2 {
                    let natural = logicalSize.width / picture.width
                    switch kind {
                    case .desktop: target = natural
                    case .window: target = max(2, Self.readableWindowScale * natural)
                    case .windowBeginning: target = Self.initialWindowReadingScale * natural
                    }
                }
            }
            let scale = min(StreamZoom.maxScale, target)
            guard scale >= StreamZoom.wholeBelow else { return result }
            result.scale = scale

            func offset(fraction: CGFloat, origin: CGFloat, extent: CGFloat, span: CGFloat) -> CGFloat {
                let requested = scale * (span / 2 - origin - fraction * extent)
                let limit = max(0, (scale * extent - span) / 2)
                return min(limit, max(-limit, requested))
            }
            result.offset = CGSize(
                width: offset(fraction: anchor.x, origin: picture.minX, extent: picture.width, span: pane.width),
                height: offset(fraction: anchor.y, origin: picture.minY, extent: picture.height, span: pane.height)
            )
            return result
        }
    }

    /// One step of a pinch in a pane of `size`: the scale times `factor` (kept to 1×–5×), and the point
    /// of the picture that was under `from` (the fingers' last midpoint) now under `to` (their midpoint
    /// now), as far as the pane's edges allow. Reaching 1× is the whole picture, centred.
    mutating func pinch(factor: CGFloat, from: CGPoint, to: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0, factor > 0, factor.isFinite else { return }
        pane = size
        let oldScale = max(Self.minScale, scale)
        let nextScale = min(Self.maxScale, max(Self.minScale, oldScale * factor))
        if nextScale <= Self.minScale + 0.001 {
            reset()
            return
        }
        let cx = size.width / 2
        let cy = size.height / 2
        let ratio = nextScale / oldScale
        let rawX = (to.x - cx) - (from.x - cx - offset.width) * ratio
        let rawY = (to.y - cy) - (from.y - cy - offset.height) * ratio
        let maxX = size.width * (nextScale - 1) / 2
        let maxY = size.height * (nextScale - 1) / 2
        scale = nextScale
        offset = CGSize(
            width: min(maxX, max(-maxX, rawX)),
            height: min(maxY, max(-maxY, rawY))
        )
    }

    /// The stroke that zoomed is over: a picture left within `wholeBelow` of the whole is the whole one.
    mutating func settle() {
        if scale < Self.wholeBelow { reset() }
    }

    /// The pane is another size (a turn, the other layout, Split View or Stage Manager, a fold of the
    /// iPhone Duo, Larger Picture's pane at the picture's shape): the zoom stays, and so does the point
    /// of the picture at the pane's middle (the offset in proportion, which keeps it inside the edges).
    mutating func resized(to size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        defer { pane = size }
        guard isZoomed, pane.width > 0, pane.height > 0, pane != size else { return }
        let maxX = size.width * (scale - 1) / 2
        let maxY = size.height * (scale - 1) / 2
        offset = CGSize(width: min(maxX, max(-maxX, offset.width * size.width / pane.width)),
                        height: min(maxY, max(-maxY, offset.height * size.height / pane.height)))
    }

    /// A point of the pane on screen, back to where it is in the picture at 1×: what the input view
    /// takes as a fraction of the frame.
    func unzoomedPoint(_ point: CGPoint, in size: CGSize) -> CGPoint {
        guard isZoomed, size.width > 0, size.height > 0 else { return point }
        let cx = size.width / 2
        let cy = size.height / 2
        let s = max(Self.minScale, scale)
        return CGPoint(
            x: cx + (point.x - cx - offset.width) / s,
            y: cy + (point.y - cy - offset.height) / s
        )
    }

    /// Where a point of the picture at 1× shows on screen now (`unzoomedPoint`'s inverse).
    func zoomedPoint(_ point: CGPoint, in size: CGSize) -> CGPoint {
        guard isZoomed, size.width > 0, size.height > 0 else { return point }
        let cx = size.width / 2
        let cy = size.height / 2
        return CGPoint(x: cx + (point.x - cx) * scale + offset.width,
                       y: cy + (point.y - cy) * scale + offset.height)
    }

    /// The part of the picture at 1× that shows in a pane of `size`, in its points.
    func visibleRect(in size: CGSize) -> CGRect {
        let origin = unzoomedPoint(.zero, in: size)
        let s = max(Self.minScale, scale)
        return CGRect(x: origin.x, y: origin.y, width: size.width / s, height: size.height / s)
    }

    /// A scroll's movement on screen, in the picture's points at 1×: the content under the fingers
    /// moves as far as they do (a finger's, a trackpad's and a wheel's alike, as a zoomed scroll view's
    /// on iPadOS), whatever the zoom. Reverse Scrolling turns it around afterwards.
    func unzoomedDelta(_ delta: CGPoint) -> CGPoint {
        let s = max(Self.minScale, scale)
        return CGPoint(x: delta.x / s, y: delta.y / s)
    }
}

extension StreamZoom {
    /// A cover zoom chosen without pointing at the Mac. Keep the source point under the middle
    /// of the pane across levels and layouts, even if a shallower level has to stop at an edge.
    struct PicturePreset: Equatable {
        static let levels: [CGFloat] = [1, 1.5, 2, 2.6, 3.5, 5]

        let scale: CGFloat
        let anchor: CGPoint

        init?(scale: CGFloat, current: StreamZoom, video: CGSize, documentWindow: Bool = false) {
            let pane = current.pane
            let picture = StreamZoom.videoRect(in: CGRect(origin: .zero, size: pane), videoSize: video)
            guard Self.levels.contains(scale), !picture.isEmpty else { return nil }
            if documentWindow && !current.isZoomed {
                self.init(scale: scale, anchor: .zero)
                return
            }
            let center = current.unzoomedPoint(CGPoint(x: pane.width / 2, y: pane.height / 2), in: pane)
            self.init(scale: scale, anchor: CGPoint(
                x: min(1, max(0, (center.x - picture.minX) / picture.width)),
                y: min(1, max(0, (center.y - picture.minY) / picture.height))
            ))
        }

        private init(scale: CGFloat, anchor: CGPoint) {
            self.scale = scale
            self.anchor = anchor
        }

        func choosing(_ scale: CGFloat) -> Self? {
            guard Self.levels.contains(scale) else { return nil }
            return Self(scale: scale, anchor: anchor)
        }

        func zoom(in pane: CGSize, video: CGSize) -> StreamZoom {
            var result = StreamZoom()
            result.resized(to: pane)
            let picture = StreamZoom.videoRect(in: CGRect(origin: .zero, size: pane), videoSize: video)
            guard scale > StreamZoom.minScale, !picture.isEmpty else { return result }

            let focus = CGPoint(x: picture.minX + picture.width * anchor.x,
                                y: picture.minY + picture.height * anchor.y)
            result.pinch(factor: scale, from: focus, to: CGPoint(x: pane.width / 2, y: pane.height / 2), in: pane)
            // The pinch bounds use the pane. Presets stop at the actual video edges, whose
            // aspect ratio can differ when the shared keyboard changes the picture's pane.
            let maxX = max(0, (picture.width * scale - pane.width) / 2)
            let maxY = max(0, (picture.height * scale - pane.height) / 2)
            result.offset = CGSize(width: min(maxX, max(-maxX, result.offset.width)),
                                   height: min(maxY, max(-maxY, result.offset.height)))
            return result
        }
    }
}

extension StreamZoom {
    /// Who a stroke on the picture belongs to. One finger is always the Mac's (a tap, a hold, a drag's
    /// scroll), as before the zoom. Two fingers at 1× are the Mac's scroll, as before, unless they pinch
    /// first: their spacing changes more than their midpoint moves (`pinchTravel`, before the finger
    /// pan begins; when it begins, `panBegan`), and then they are the picture's. On a zoomed picture any
    /// two fingers are the picture's, as in Photos: they pinch it and move it, and one finger still
    /// scrolls the Mac. Three fingers are the Mac's gesture (TrackpadGestures, `silenced`), and the
    /// picture goes back to how the stroke found it. Once decided, a stroke keeps its owner until its
    /// last finger lifts, so a scroll never turns into a zoom halfway, and a pinch's fingers never
    /// scroll the Mac when one of them lifts.
    ///
    /// Fed every direct touch on the picture, in the pane's points, by the input view's stroke observer
    /// (each touch's id as it landed; a touch event's moves together, so one event is one step); told
    /// when the finger pan begins and when three fingers take the stroke. While the picture owns the stroke, the first two fingers down drive it: the factor is
    /// their spacing now over their spacing at the last step, the midpoint theirs, and from the moment
    /// they pinch it catches up from where they landed, so the point of the picture that was under them
    /// stays under them.
    struct Stroke: Equatable, Sendable {
        enum Owner: Equatable, Sendable {
            /// No finger down.
            case none
            /// Fingers down, the stroke not decided.
            case undecided
            /// The Mac's: the finger pan scrolls it. The picture stays as it is.
            case mac
            /// The picture's: two fingers pinch and move it. Nothing goes to the Mac.
            case picture
            /// Three fingers: a gesture for the Mac (TrackpadGestures). The picture as the stroke found it.
            case gesture
        }

        /// How far two fingers' spacing changes, more than their midpoint moves, before the finger pan
        /// begins, for a pinch: the picture's.
        static let pinchTravel: CGFloat = 12
        /// Two fingers closer than this tell no scale (they are one on the glass).
        static let minSpacing: CGFloat = 1

        private(set) var owner: Owner = .none
        /// Every finger down, where it is now.
        private var at: [Int: CGPoint] = [:]
        /// The two fingers that drive the picture, in the order they landed.
        private var pair: [Int] = []
        /// Where they were when the second landed, and at the last step taken.
        private var pairFrom: [CGPoint] = []
        private var pairLast: [CGPoint] = []
        /// The zoom as the stroke found it, and as its last step left it.
        private var before: StreamZoom? = nil
        private var made: StreamZoom? = nil

        /// The finger pan may scroll the Mac: the stroke is the Mac's, or no finger of it was seen (as
        /// before the zoom).
        var scrollsMac: Bool { owner == .mac || owner == .none }
        /// Fingers down now.
        var fingers: Int { at.count }

        /// A finger lands at `point`. Two fingers down make the pair; on a zoomed picture they are the
        /// picture's at once, and so are two down again after one of a picture's pair lifted.
        mutating func down(_ id: Int, at point: CGPoint, zoom: StreamZoom) {
            if owner == .none {
                owner = .undecided
                before = zoom
            }
            at[id] = point
            guard owner == .undecided || owner == .picture, pair.count < 2, at.count == 2 else { return }
            formPair()
            if owner == .undecided, zoom.isZoomed { owner = .picture }
        }

        /// Fingers move, one touch event's together (each id to where it is now): while the picture owns
        /// the stroke, its pair's move is one step of the pinch in a pane of `size`. True when the zoom
        /// changed.
        @discardableResult
        mutating func moved(_ moves: [Int: CGPoint], zoom: inout StreamZoom, in size: CGSize) -> Bool {
            var seen = false
            for (id, point) in moves where at[id] != nil {
                at[id] = point
                seen = true
            }
            guard seen, pair.count == 2, pair.contains(where: { moves[$0] != nil }),
                  let a = at[pair[0]], let b = at[pair[1]] else { return false }
            if owner == .undecided {
                let (spacing, travel) = Self.change(from: pairFrom, to: [a, b])
                guard spacing >= Self.pinchTravel, spacing > travel else { return false }
                owner = .picture   // a pinch: caught up from where the pair landed (pairLast == pairFrom)
            }
            guard owner == .picture else { return false }
            let last = pairLast
            pairLast = [a, b]
            let was = Self.distance(last[0], last[1]), now = Self.distance(a, b)
            guard was >= Self.minSpacing, now >= Self.minSpacing else { return false }
            let before = zoom
            zoom.pinch(factor: now / was, from: Self.midpoint(last[0], last[1]), to: Self.midpoint(a, b), in: size)
            made = zoom
            return zoom != before
        }

        /// The finger pan began (its fingers' midpoint moved UIKit's hysteresis): the Mac's scroll, unless
        /// the stroke is already the picture's (a pinch, two fingers on a zoomed picture) or its two
        /// fingers' spacing has changed more than their midpoint moved (a pinch whose midpoint moved
        /// too). A tie is the Mac's, as before the zoom.
        mutating func panBegan() {
            guard owner == .undecided else { return }
            if pair.count == 2, let a = at[pair[0]], let b = at[pair[1]] {
                let (spacing, travel) = Self.change(from: pairFrom, to: [a, b])
                if spacing > travel {
                    owner = .picture
                    return
                }
            }
            owner = .mac
        }

        /// A finger lifts, or UIKit cancels it (the system took the touch). One of a picture's pair
        /// lifting leaves the picture where it is (two fingers down again carry on); the last finger
        /// ends the stroke, and a picture left within `wholeBelow` of the whole is the whole one. True
        /// when the zoom changed.
        @discardableResult
        mutating func up(_ id: Int, zoom: inout StreamZoom) -> Bool {
            guard at.removeValue(forKey: id) != nil else { return false }
            if pair.contains(id) {
                pair = []
                pairFrom = []
                pairLast = []
                if owner == .picture, at.count == 2 { formPair() }
            }
            guard at.isEmpty else { return false }
            let ended = owner
            self = Stroke()
            guard ended == .picture else { return false }
            let before = zoom
            zoom.settle()
            return zoom != before
        }

        /// Three fingers took the stroke for a gesture: the picture goes back to how the stroke found
        /// it, and the stroke's fingers do nothing more here. True when the zoom changed.
        @discardableResult
        mutating func silenced(zoom: inout StreamZoom) -> Bool {
            let was = owner
            owner = .gesture
            pair = []
            pairFrom = []
            pairLast = []
            // Only a zoom this stroke made: one changed meanwhile by something else (another source, a
            // new session) stays as it is.
            guard was == .picture, let before, let made, zoom == made, before != zoom else { return false }
            zoom = before
            return true
        }

        /// The two fingers down, in the order they landed.
        private mutating func formPair() {
            pair = at.keys.sorted()
            pairFrom = pair.compactMap { at[$0] }
            pairLast = pairFrom
        }

        /// How much two fingers' spacing changed, and how far their midpoint moved.
        static func change(from: [CGPoint], to: [CGPoint]) -> (spacing: CGFloat, travel: CGFloat) {
            guard from.count == 2, to.count == 2 else { return (0, 0) }
            let spacing = abs(distance(to[0], to[1]) - distance(from[0], from[1]))
            let travel = distance(midpoint(to[0], to[1]), midpoint(from[0], from[1]))
            return (spacing, travel)
        }

        static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
        static func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
    }
}
