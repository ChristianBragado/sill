import AppKit
import StreamProtocol

/// Watch the drag pasteboard for the Finder operation just started by this device.
@MainActor
final class FinderDragProbe {
    private struct Attempt {
        let generation = UUID()
        let owner: ObjectIdentifier
        let token: UUID
        let point: CGPoint
        let originalCount: Int
        let stillValid: () -> Bool
        let confirm: (FinderDragReceipt) -> Void
    }

    private var attempt: Attempt?
    private var probe: Task<Void, Never>?

    func begin(owner: ObjectIdentifier, token: UUID, at point: CGPoint,
               stillValid: @escaping () -> Bool, confirm: @escaping (FinderDragReceipt) -> Void) {
        clear()
        let board = NSPasteboard(name: .drag)
        guard Self.mayRead(board) else { return }
        attempt = Attempt(owner: owner, token: token, point: point, originalCount: board.changeCount,
                          stillValid: stillValid, confirm: confirm)
    }

    func moved(by owner: ObjectIdentifier, to point: CGPoint) {
        guard let attempt, attempt.owner == owner, probe == nil, point != attempt.point else { return }
        let board = NSPasteboard(name: .drag)
        // The count must still belong to this press right before its first movement goes out.
        // An unrelated change while the pointer was stationary must never confirm the drag.
        guard Self.mayRead(board), board.changeCount == attempt.originalCount else { clear(); return }
        probe = Task { [weak self] in
            let board = NSPasteboard(name: .drag)
            for _ in 0..<12 {
                try? await Task.sleep(for: .milliseconds(40))
                guard !Task.isCancelled, let self, self.attempt?.generation == attempt.generation else { return }
                guard attempt.stillValid(), Self.mayRead(board) else { self.clear(); return }
                let count = board.changeCount
                guard count != attempt.originalCount else { continue }
                let types = board.types?.map(\.rawValue) ?? []
                guard count == board.changeCount else { continue }
                if FinderDrag.confirmsFile(originalCount: attempt.originalCount, currentCount: count, types: types) {
                    self.clear()
                    attempt.confirm(FinderDragReceipt(attempt: attempt.token))
                    return
                }
            }
            if self?.attempt?.generation == attempt.generation { self?.clear() }
        }
    }

    func clear(owner: ObjectIdentifier? = nil) {
        guard owner == nil || attempt?.owner == owner else { return }
        probe?.cancel()
        probe = nil
        attempt = nil
    }

    private static func mayRead(_ board: NSPasteboard) -> Bool {
        guard #available(macOS 15.4, *) else { return true }
        // The system's default for the drag pasteboard allows access. Respect a custom setting
        // to ask or deny. Read only the type declarations of this pasteboard.
        return board.accessBehavior == .default || board.accessBehavior == .alwaysAllow
    }
}
