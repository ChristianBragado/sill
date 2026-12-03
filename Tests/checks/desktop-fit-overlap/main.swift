import Foundation

let start = ContinuousClock.now
func mark(_ message: String) { print("\(start.duration(to: .now))  \(message)") }

@MainActor
func wait(until condition: () throws -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(8)
    while try !condition() {
        precondition(ContinuousClock.now < deadline, "Lifecycle barrier timed out")
        try await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor
func run() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "sill-fit-overlap-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = DesktopFitStore(directory: directory)
    let stage = DesktopFitStage(sizer: WindowSizer(), catalog: WindowCatalog(), store: store)
    let first = UUID(), second = UUID(), retry = UUID()
    let phone = CGSize(width: 935, height: 567)
    let old = try await stage.prepare(session: first, size: phone, refreshHz: 60)
    precondition(stage.activeSession == first && window.frame != window.home)
    window.busy = true
    precondition(!stage.release(session: first) && window.busyLookups > 0)
    let oldCleanup = stage.cleanupTask!
    let oldDisplay = stage.display!
    let oldTermination = oldDisplay.onTerminated!
    mark("Old session released while its window was busy away from home")

    let next = Task { try await stage.prepare(session: second, size: phone, refreshHz: 60) }
    try await wait { stage.preparingSession == second && window.busyLookups >= 2 }
    let oldLedger = try store.read()
    precondition(oldLedger?.session == first && currentDisplay?.displayID == old.displayID && window.frame != window.home)
    precondition(stage.release(session: first) && stage.preparingSession == second, "Stale release cancelled replacement")
    try await wait { stage.cleanupTask == nil }
    await oldCleanup.value
    precondition(stage.cleanupTask == nil && stage.preparingSession == second)
    mark("Replacement request is waiting on the old window; stale release and old retry returned")
    window.busy = false

    try await wait { currentDisplay == nil && window.frame == window.home }
    let settling = try store.read()
    precondition(settling?.session == first && stage.preparingSession == second)
    mark("Old display retired; old journal remains through compositor settling")
    let replacement = try await next.value
    let replacementLedger = try store.read()
    precondition(replacement.displayID != old.displayID && replacementLedger?.session == second)
    precondition(replacementLedger?.windows.first?.frame == window.home && window.frame != window.home)
    stage.onLost = { preconditionFailure("Old termination callback reached replacement") }
    oldTermination()
    precondition(stage.release(session: first))
    await Task.yield()
    withExtendedLifetime(oldDisplay) {}
    precondition(stage.activeSession == second && currentDisplay?.displayID == replacement.displayID)
    mark("Replacement fitted from the original frame and survived late old-display events")

    precondition(!stage.release(session: second))
    window.failAfterMove = true
    do {
        _ = try await stage.prepare(session: retry, size: phone, refreshHz: 60)
        preconditionFailure("Staging failure was not observed")
    } catch let error as DesktopFitStage.Failure {
        precondition(error.description.contains("after the move"))
    }
    let rollback = try store.read()
    precondition(rollback?.session == retry && stage.activeSession == nil && window.frame == window.home)
    mark("Injected failure after a staging write; home restored and rollback journal retained")
    let recovered = try await stage.prepare(session: retry, size: phone, refreshHz: 60)
    precondition(stage.activeSession == retry && currentDisplay?.displayID == recovered.displayID && window.frame != window.home)
    precondition(!stage.release(session: retry))
    try await wait { stage.cleanupTask == nil && !FileManager.default.fileExists(atPath: store.file.path) }
    precondition(stage.activeSession == nil && currentDisplay == nil && window.frame == window.home)
    mark("Retry fitted, then final disconnect restored the original window and cleared the journal")

    // The coordinator holds the new request while this flag is set, then reconciles the latest
    // request on the completion callback. A busy app may take longer than prepare's six-second limit.
    let slow = UUID(), reconnected = UUID()
    _ = try await stage.prepare(session: slow, size: phone, refreshHz: 60)
    window.busy = true
    precondition(!stage.release(session: slow) && stage.restoringReleasedDesktop)
    var completions = 0
    stage.onRecoveryFinished = {
        precondition(!stage.restoringReleasedDesktop && stage.journal == nil && window.frame == window.home)
        completions += 1
    }
    mark("New connection requested Fit while the fixture held its old frame")
    try await Task.sleep(for: .milliseconds(6200))
    let pending = try store.read()
    precondition(stage.restoringReleasedDesktop && completions == 0 && pending?.session == slow)
    window.busy = false
    try await wait { completions == 1 }
    precondition(!stage.restoringReleasedDesktop)
    _ = try await stage.prepare(session: reconnected, size: phone, refreshHz: 60)
    precondition(stage.activeSession == reconnected && window.frame != window.home)
    stage.onRecoveryFinished = nil
    precondition(!stage.release(session: reconnected))
    try await wait { !stage.restoringReleasedDesktop }
    precondition(currentDisplay == nil && window.frame == window.home && !FileManager.default.fileExists(atPath: store.file.path))
    mark("A request held beyond six seconds can fit after verified asynchronous recovery")

    let clamped = UUID()
    _ = try await stage.prepare(session: clamped, size: phone, refreshHz: 60)
    let writesBeforeRelease = window.hostWrites
    window.clampedHome = window.home.offsetBy(dx: 12, dy: 16)
    precondition(!stage.release(session: clamped))
    precondition(window.frame == window.clampedHome && window.hostWrites == writesBeforeRelease + 1)
    // The app accepted the move onto the home display but adjusted its frame. The person now
    // chooses another spot on that same display before the next WindowServer confirmation.
    let userFrame = window.home.offsetBy(dx: 52, dy: 62)
    window.frame = userFrame
    try await wait { stage.cleanupTask == nil || window.hostWrites > writesBeforeRelease + 1 }
    precondition(window.hostWrites == writesBeforeRelease + 1 && window.frame == userFrame)
    precondition(currentDisplay == nil && !FileManager.default.fileExists(atPath: store.file.path))
    mark("One restore write reached home; the user's new frame survived every subsequent pass")
}
try await run()
