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

/// Waits for layout changes to settle. Once a switch starts, it owns its capture and recovery work.
@MainActor
final class DesktopFitDebounce {
    private var pending: Task<Void, Never>?

    func cancel() {
        pending?.cancel()
        pending = nil
    }

    func schedule(after delay: Duration, apply: @escaping @MainActor () async -> Void) {
        cancel()
        pending = Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            pending = nil
            await apply()
        }
    }
}

/// Resizes reuse the journal's session ID. Each preparation has its own identity across awaits.
final class DesktopFitPreparation<Device: Hashable> {
    let id: UUID
    let request: DesktopFitRequest<Device>
    private var capturedLogicalSize: DesktopFitLogicalSize?

    init(id: UUID, request: DesktopFitRequest<Device>) {
        self.id = id
        self.request = request
    }

    func confirmCapture(size: CGSize?) {
        guard let size, let width = Int(exactly: size.width), let height = Int(exactly: size.height),
              width > 0, height > 0 else {
            capturedLogicalSize = nil
            return
        }
        capturedLogicalSize = DesktopFitLogicalSize(width: width, height: height)
    }

    func logicalSize(for device: Device, requested: DesktopFitRequest<Device>?) -> DesktopFitLogicalSize? {
        guard request.owner == device, requested == request else { return nil }
        return capturedLogicalSize
    }

    enum FailureAction { case ignore, restore, report }

    func failureAction(current: DesktopFitPreparation?, requested: DesktopFitRequest<Device>?) -> FailureAction {
        guard current === self else { return .ignore }
        return requested == request ? .report : .restore
    }
}
