import Foundation
import Darwin

/// Orderly exit for `--virtual-display` mode: a Ctrl-C, `kill` or hangup must put the streamed
/// window back on its real display before the process dies. Without this the window server dumps
/// the window somewhere on a real display when the virtual one vanishes with the process, which
/// is "not lost" but not where the user left it either.
///
/// The CLI installs it only under the flag; its default path installs `installKeyRelease` instead,
/// which lets go of a device's keys and puts back a window Sill sized for a device, then dies of the
/// signal exactly as it did. Under the flag, and in the app, `shutdownForExit` puts such a window
/// back too (WindowRestore, issue #57). The menu bar app
/// always installs it, because Settings can turn the virtual display on while it runs; its Quit
/// (NSApp.terminate: the menu, logout, "Quit & Reopen") comes through `releaseForQuit` instead, and
/// AppKit does the exit.
///
/// Threading: the signal sources fire on the main queue, i.e. on the main thread at a point where
/// no main-actor code is mid-statement (an in-flight `select` is parked at an await), so the
/// coordinator's state is consistent and `shutdownForExit()` can run synchronously. A watchdog on
/// a global queue exits anyway if an Accessibility call into a wedged app never returns.
package enum HostShutdown {
    /// Kept for the life of the process: a released DispatchSourceSignal stops delivering.
    static var sources: [DispatchSourceSignal] = []
    static var began = false

    /// `coordinator` is read at signal time, not now: the coordinator is created asynchronously
    /// after `install` runs.
    package static func install(coordinator: @escaping () -> StreamCoordinator?) {
        for sig in [SIGINT, SIGTERM, SIGHUP] {
            // The default disposition would kill the process before the source fires.
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { begin(code: 128 + sig, coordinator: coordinator) }
            source.resume()
            sources.append(source)
        }
        // Covers `exit(1)` from a failed listener or startup: nothing is staged at either in
        // practice, but the snapshot restore costs nothing and needs no main-actor state.
        atexit { VirtualStage.emergencyRestore() }
    }

    /// The app's Quit: the same window-home and display-gone as a signal, once, with the same
    /// watchdog, but no exit: the caller returns to AppKit, which ends the process (exit code 0).
    @MainActor
    @discardableResult
    package static func releaseForQuit(coordinator: StreamCoordinator?, didFinish: @escaping @MainActor () -> Void) -> Bool {
        guard !began else { return true }
        began = true
        print("Shutting down: putting the window back and removing the virtual display.")
        return release(coordinator: coordinator, code: 0, didFinish: didFinish)
    }

    /// Return immediately on the stock path. A fitted desktop needs WindowServer to commit its
    /// restored frames after display removal. AppKit continues processing events during that wait.
    @MainActor
    private static func release(coordinator: StreamCoordinator?, code: Int32, didFinish: @escaping @MainActor () -> Void) -> Bool {
        let fitted = coordinator?.hasDesktopFitToRestore == true
        DispatchQueue.global().asyncAfter(deadline: .now() + (fitted ? 10 : 3)) {
            print("Shutdown timed out; exiting anyway.")
            exit(code)
        }
        coordinator?.shutdownForExit()
        guard fitted, let coordinator, !coordinator.desktopFitRestoredForExit() else { return true }
        let observer = DesktopQuitObserver(coordinator: coordinator, didFinish: didFinish)
        let poll = Timer(timeInterval: 0.1, target: observer, selector: #selector(DesktopQuitObserver.poll(_:)), userInfo: nil, repeats: true)
        RunLoop.main.add(poll, forMode: .common)
        return false
    }

    /// AppKit uses a modal run loop while it waits for the termination reply. A common-mode timer
    /// continues to run there. The timer retains its target until verification or the deadline.
    @MainActor
    private final class DesktopQuitObserver: NSObject {
        let coordinator: StreamCoordinator
        let didFinish: @MainActor () -> Void
        let deadline = Date().addingTimeInterval(7)

        init(coordinator: StreamCoordinator, didFinish: @escaping @MainActor () -> Void) {
            self.coordinator = coordinator
            self.didFinish = didFinish
        }

        @objc func poll(_ timer: Timer) {
            let restored = coordinator.desktopFitRestoredForExit()
            guard restored || Date() >= deadline else { return }
            if !restored { print("Desktop fit recovery will resume when the host starts again.") }
            timer.invalidate()
            didFinish()
        }
    }

    static func begin(code: Int32, coordinator: () -> StreamCoordinator?) {
        if began { exit(code) }
        began = true
        print("Shutting down: putting the window back and removing the virtual display.")
        let finished = MainActor.assumeIsolated {
            release(coordinator: coordinator(), code: code) { exit(code) }
        }
        if finished { exit(code) }
    }

    /// The CLI's default path (no --virtual-display): a Ctrl-C, `kill` or hangup still ends the
    /// process by that signal as it always did, with the same exit status, but first every key and
    /// button a device holds down on the Mac goes up
    /// (StreamCoordinator.releaseKeysForExit), so a modifier held there (a ⌘-drag on the trackpad, a
    /// hardware ⌘) does not outlive the host and make the Mac's next click a ⌘-click, and a window Sill
    /// sized for a device goes back to its own frame, with a line each (only when a window was
    /// sized). No goodbye and no virtual display: those are the flag's (`install`). A
    /// signal the process was started ignoring (nohup's hangup) stays ignored.
    ///
    /// Under dispatchMain the main queue runs on a worker thread, where MainActor.assumeIsolated
    /// traps: the keys go from a main-actor Task. A second signal ends the process at once, and so
    /// does a watchdog a second after the first (a main actor held by an Accessibility call into a
    /// wedged app).
    package static func installKeyRelease(coordinator: @escaping () -> StreamCoordinator?) {
        for sig in [SIGINT, SIGTERM, SIGHUP] {
            // The default disposition would kill the process before the source fires.
            if isIgnore(signal(sig, SIG_IGN)) { continue }
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                if began { die(of: sig) }
                began = true
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) { die(of: sig) }
                Task { @MainActor in
                    coordinator()?.releaseKeysForExit()
                    die(of: sig)
                }
            }
            source.resume()
            sources.append(source)
        }
    }

    /// Whether a disposition signal() returned is SIG_IGN (Swift compares no C function pointers).
    private static func isIgnore(_ handler: sig_t?) -> Bool {
        unsafeBitCast(handler, to: Int.self) == unsafeBitCast(SIG_IGN, to: Int.self)
    }

    /// Ends the process of `sig`, as its default disposition always did: the same status for the
    /// shell and for a parent's wait, and no exit handlers. Sent to the process, not raised on this
    /// thread (a dispatch worker may block it), which ends while this waits; only if nothing takes
    /// it, an exit with the shell's status for it.
    private static func die(of sig: Int32) -> Never {
        signal(sig, SIG_DFL)
        kill(getpid(), sig)
        usleep(500_000)
        _exit(128 + sig)
    }
}
