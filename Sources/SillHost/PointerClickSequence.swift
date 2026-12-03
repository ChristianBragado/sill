import CoreGraphics
import Foundation

/// The count stays the same from a button's down through its drag and up. An explicit drag
/// starts with one and breaks the chain of ordinary clicks on either side.
struct PointerClickSequence {
    private static let multiClickInterval: TimeInterval = 0.35
    private static let multiClickSlop: CGFloat = 12

    private var lastClick: (time: TimeInterval, location: CGPoint)?
    private(set) var count: Int64 = 1

    mutating func begin(at location: CGPoint, time: TimeInterval, explicitDrag: Bool) {
        if explicitDrag {
            count = 1
            lastClick = nil
            return
        }
        if let previous = lastClick, time - previous.time <= Self.multiClickInterval,
           hypot(location.x - previous.location.x, location.y - previous.location.y) <= Self.multiClickSlop {
            count += 1
        } else {
            count = 1
        }
        lastClick = (time, location)
    }
}
