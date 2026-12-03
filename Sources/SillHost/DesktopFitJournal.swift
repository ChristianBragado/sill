import Darwin
import Foundation
import CoreGraphics

struct DesktopFitJournal: Codable {
    struct Owner: Codable, Equatable {
        var pid: pid_t
        var bundle: String
        var launched: Date
    }

    /// AX's opaque remote token identifies this particular accessibility element for its
    /// lifetime. A title can change while typing and a window number can be reused.
    struct Window: Codable {
        var owner: Owner
        var id: CGWindowID
        var token: Data
        var frame: CGRect
        var display: String
        var displayBounds: CGRect
        // Absent in journals written by the first fork release.
        var recovery: Recovery?
    }

    /// Write-ahead: a crash cannot grant a new series of writes against the same window.
    struct Recovery: Codable {
        var writes = 0
        var lastWriteAt: Date?
        var reachedHome = false

        enum Step: Equatable { case accept, wait, restoreFrame, rescuePosition }

        func step(listed: CGRect, ax: CGRect, target: CGRect, display: CGRect, physical: [CGRect], now: Date) -> Step {
            if StageRelease.same(listed, target) && StageRelease.same(ax, target) { return .accept }
            // A full-frame restore got the window home. The app may clamp its size or the
            // user may move it again. Wait for both AX and CG before retiring ownership.
            if writes > 0 || reachedHome {
                // Once the source was confirmed, the user owns the window on every physical
                // monitor. A compositor move back onto the stage still needs recovery.
                let acceptable = reachedHome ? physical : [display]
                let cgHome = acceptable.contains { onDisplay(listed, $0) }
                let axHome = acceptable.contains { onDisplay(ax, $0) }
                if cgHome && axHome { return .accept }
                if cgHome != axHome { return .wait }
            }
            // AX has already accepted this position. CG can lag by a few callbacks.
            if StageRelease.same(ax, target) { return .wait }
            guard writes < 3 else { return .wait }
            if let lastWriteAt {
                let age = now.timeIntervalSince(lastWriteAt)
                let delay = writes == 1 ? StageRelease.commitDeadline : 6
                if age >= 0 && age < delay { return .wait }
            }
            return writes == 0 ? .restoreFrame : .rescuePosition
        }

        func onDisplay(_ frame: CGRect, _ display: CGRect) -> Bool {
            // Use the same midpoint as enrollment. A window larger than the destination
            // can have its midpoint off-screen even with its title bar safely at home.
            if display.contains(CGPoint(x: frame.midX, y: frame.midY)) { return true }
            guard frame.width > display.width || frame.height > display.height else { return false }
            return display.contains(CGPoint(x: frame.minX + min(80, frame.width / 2),
                                            y: frame.minY + min(12, frame.height / 2)))
        }
    }

    struct Focus: Codable {
        var owner: Owner
        var windowID: CGWindowID?
        var token: Data?
    }

    var version = 1
    var session: UUID
    var source: String
    var space: UInt64
    var focus: Focus?
    var windows: [Window]
}

/// Atomic replacement makes a partial write invisible. The advisory lock also excludes
/// a second host process. A crash releases the lock and leaves the journal for the next host.
final class DesktopFitStore {
    let directory: URL
    var file: URL { directory.appendingPathComponent("recovery.json") }
    private var lockFD: Int32 = -1

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "Sill Duo/Desktop Fit", directoryHint: .isDirectory)) {
        self.directory = directory
    }

    func lock() throws {
        guard lockFD < 0 else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = open(directory.appendingPathComponent("owner.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let error = POSIXError(.init(rawValue: errno) ?? .EIO)
            close(fd)
            throw error
        }
        lockFD = fd
    }

    func unlock() {
        if lockFD >= 0 { close(lockFD); lockFD = -1 }
    }

    deinit { unlock() }

    func read() throws -> DesktopFitJournal? {
        do {
            let journal = try JSONDecoder().decode(DesktopFitJournal.self, from: Data(contentsOf: file))
            guard journal.version == 1 else { throw CocoaError(.fileReadUnknown) }
            return journal
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    func write(_ journal: DesktopFitJournal) throws {
        precondition(lockFD >= 0)
        let temp = directory.appendingPathComponent(UUID().uuidString)
        let data = try JSONEncoder().encode(journal)
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close(); try? FileManager.default.removeItem(at: temp) }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        guard rename(temp.path, file.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }

    /// Remove the saved focus before any call that can activate or raise an app. Recovery may
    /// restart during that call or after a failed clear; neither may take focus a second time.
    func takeFocus(from ledger: inout DesktopFitJournal) throws -> DesktopFitJournal.Focus? {
        guard let saved = ledger.focus else { return nil }
        var consumed = ledger
        consumed.focus = nil
        try write(consumed)
        ledger = consumed
        return saved
    }

    func clear() throws {
        precondition(lockFD >= 0)
        try FileManager.default.removeItem(at: file)
    }
}

enum DesktopFitGeometry {
    /// Preserve the viewport aspect when CoreGraphics' display limits apply. Desktop fit
    /// requests the actual readable size even below the single-window stage's envelope.
    static func size(_ panel: CGSize) -> CGSize? {
        guard panel.width.isFinite, panel.height.isFinite, panel.width > 0, panel.height > 0 else { return nil }
        let minimum = max(320 / panel.width, 240 / panel.height)
        let maximum = min(4096 / panel.width, 4096 / panel.height)
        guard minimum.isFinite, maximum.isFinite, minimum <= maximum else { return nil }
        let factor = min(max(1, minimum), maximum)
        return CGSize(width: (panel.width * factor).rounded(), height: (panel.height * factor).rounded())
    }

    static func contains(_ frame: CGRect, in area: CGRect) -> Bool {
        area.insetBy(dx: -2, dy: -2).contains(frame)
    }

    static func fit(_ frame: CGRect, from source: CGRect, into area: CGRect) -> CGRect {
        let size = CGSize(width: min(frame.width, area.width), height: min(frame.height, area.height))
        func map(_ offset: CGFloat, _ oldRoom: CGFloat, _ newRoom: CGFloat) -> CGFloat {
            guard oldRoom > 0 else { return 0 }
            return (min(1, max(0, offset / oldRoom)) * newRoom).rounded()
        }
        return CGRect(x: area.minX + map(frame.minX - source.minX, source.width - frame.width, area.width - size.width),
                      y: area.minY + map(frame.minY - source.minY, source.height - frame.height, area.height - size.height),
                      width: size.width, height: size.height)
    }
}
