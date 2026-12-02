import CoreGraphics
import Foundation
import StreamProtocol

/// One Desktop stream can fit one panel. A spectator's viewport cannot resize or release its owner's display.
struct DesktopFitRequest<Device: Hashable>: Equatable {
    let owner: Device
    let size: CGSize

    static func update(_ current: Self?, from device: Device, viewport: Viewport, pairedHostOptIn: Bool) -> Self? {
        guard current == nil || current?.owner == device else { return current }
        guard viewport.fitDesktop ?? pairedHostOptIn else { return nil }
        let scale = viewport.scale ?? 1
        return Self(owner: device, size: CGSize(width: max(1, (viewport.width / scale).rounded()),
                                                height: max(1, (viewport.height / scale).rounded())))
    }
}
