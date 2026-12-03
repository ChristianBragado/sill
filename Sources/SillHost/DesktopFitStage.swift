import AppKit
import ApplicationServices
import ScreenCaptureKit
import StreamProtocol

/// A whole desktop has several peers. The single-window VirtualStage deliberately
/// evicts them; DesktopFitStage instead keeps a write-ahead home for each one.
@MainActor
final class DesktopFitStage {
    struct Failure: LocalizedError, CustomStringConvertible {
        let description: String
        init(_ message: String) { description = message }
        var errorDescription: String? { description }
    }

    let sizer: WindowSizer
    let catalog: WindowCatalog
    let store: DesktopFitStore
    let windows = DesktopFitWindows()
    var onLost: (() -> Void)?
    var onRecoveryFinished: (() -> Void)?
    var mayMakeDisplay: (() -> Bool)?

    var journal: DesktopFitJournal?
    var display: VirtualDisplay?
    var capture: SCDisplay?
    var captureSpace: UInt64?
    var fittedModeSize: CGSize?
    struct FitCheck {
        let window: DesktopFitJournal.Window
        var retried = false
        var next = Date().addingTimeInterval(0.2)
    }
    var fitChecks: [FitCheck] = []
    var operation: UUID?
    var preparingSession: UUID?
    var activeSession: UUID?
    var cleanupTask: Task<Void, Never>?
    /// While this retry owns the old desktop, a newly connected device keeps its ordinary stream.
    var restoringReleasedDesktop: Bool { cleanupTask != nil && preparingSession == nil && activeSession == nil }
    var removedAt: Date?
    var retiredDisplay: CGDirectDisplayID?
    var lastRepairError: String?

    init(sizer: WindowSizer, catalog: WindowCatalog, store: DesktopFitStore = DesktopFitStore()) {
        self.sizer = sizer
        self.catalog = catalog
        self.store = store
    }

    var captureRectOnScreen: CGRect? {
        guard capture != nil, activeSession != nil, let display, !display.bounds.isEmpty else { return nil }
        return display.bounds
    }

    func prepare(session: UUID, size: CGSize, refreshHz: Int) async throws -> SCDisplay {
        guard let size = DesktopFitGeometry.size(size), (1...240).contains(refreshHz) else { throw Failure("Unsupported desktop size or refresh rate") }
        guard mayMakeDisplay?() != false, AXIsProcessTrusted(), CGPreflightScreenCaptureAccess(), windows.available else {
            throw Failure("Desktop fit needs an unlocked Mac, Accessibility, Screen Recording and window identity support")
        }
        if activeSession == session, let display, let capture, display.currentScale == 2, display.bounds.size == fittedModeSize,
           display.widthPt == Int(size.width), display.heightPt == Int(size.height), Int(display.refreshHz) == refreshHz {
            return capture
        }
        let previous = activeSession == session ? journal : nil
        let currentFocus = previous == nil ? nil : windows.focus()
        let ticket = UUID()
        operation = ticket
        preparingSession = session
        // A new layout starts only after the old display has gone and its moves have settled.
        activeSession = nil
        do {
            let deadline = Date().addingTimeInterval(6)
            while true {
                try check(ticket)
                if repairOnePass() { break }
                guard Date() < deadline else { throw Failure("Previous desktop recovery is still pending") }
                try await Task.sleep(for: .milliseconds(100))
            }
            try check(ticket)
            try store.lock()
            // Another process could claim the journal between the preceding pass and lock().
            guard try store.read() == nil else { throw Failure("Another desktop recovery is pending") }
            guard let sourceID = DesktopFitWindows.laptop, let source = DesktopFitWindows.uuid(sourceID),
                  let space = windows.activeSpace(source) else { throw Failure("Choose a regular Space on the MacBook display") }

            if let previous, previous.source != source || previous.space != space {
                throw Failure("Return to the original MacBook Space to resize the fitted desktop")
            }
            var first = DesktopFitJournal(session: session, source: source, space: space,
                                          focus: previous?.focus ?? windows.focus(), windows: [])
            guard let rows = windows.rows(onScreenOnly: true) else { throw Failure("Could not read the active Space") }
            let sourceBounds = CGDisplayBounds(sourceID)
            for row in rows {
                if let record = record(row, sourceID: sourceID, space: space, original: sourceBounds) { first.windows.append(record) }
            }
            try store.write(first)
            journal = first

            let d = try VirtualDisplay(name: "Sill Duo", widthPt: Int(size.width), heightPt: Int(size.height), scale: 2,
                                       refreshHz: Double(refreshHz), vendorID: VirtualStage.vendorID,
                                       productID: DesktopDisplays.desktopProduct, serialNum: 2)
            display = d
            catalog.stageDisplayIDs.insert(d.displayID)
            d.onTerminated = { [weak self, weak d] in
                Task { @MainActor in
                    guard let self, let d, self.display === d, self.activeSession == session else { return }
                    self.onLost?()
                }
            }
            try await selectMode(d, ticket: ticket)
            let limit = Date().addingTimeInterval(3)
            var listed: SCDisplay?
            while listed == nil, Date() < limit {
                let content = await WindowCatalog.shareableContent(excludingDesktopWindows: true, onScreenWindowsOnly: true,
                                                                   timeout: max(0.1, limit.timeIntervalSinceNow))
                try check(ticket)
                listed = content?.displays.first { $0.displayID == d.displayID }
                if listed == nil { try await Task.sleep(for: .milliseconds(100)); try check(ticket) }
            }
            guard let listed, !d.bounds.isEmpty, let usable = VirtualStage.usableArea(of: d.displayID),
                  let stageKey = DesktopFitWindows.uuid(d.displayID), let stageSpace = windows.activeSpace(stageKey),
                  windows.activeSpace(source) == space else { throw Failure("The fitted desktop or original Space is unavailable") }
            guard let visibleRows = windows.rows(onScreenOnly: true) else { throw Failure("Could not verify the original Space") }
            let visible = Dictionary(uniqueKeysWithValues: visibleRows.map { ($0.id, $0) })
            for entry in first.windows {
                guard windows.activeSpace(source) == space, windows.activeSpace(stageKey) == stageSpace else {
                    throw Failure("The Space changed while preparing the desktop")
                }
                guard let row = visible[entry.id], row.pid == entry.owner.pid, windows.belongs(entry.id, to: space) else { continue }
                try place(entry, from: sourceBounds, into: usable)
                fitChecks.append(FitCheck(window: entry))
            }
            // Finder can accept the first size change, reach the new display and then
            // settle at a larger width. Verify the complete CG and AX frames there.
            for delay in [220, 300] where !fitChecks.isEmpty {
                try await Task.sleep(for: .milliseconds(delay))
                try check(ticket)
                try verifyFits(on: d, space: stageSpace, area: usable)
            }
            guard fitChecks.isEmpty else { throw Failure("A window could not settle inside the fitted desktop. Use Display.") }
            if let currentFocus, let currentRows = windows.rows(onScreenOnly: true) {
                _ = windows.restoreFocus(currentFocus, listed: Dictionary(uniqueKeysWithValues: currentRows.map { ($0.id, $0) }))
            }
            fittedModeSize = d.bounds.size
            captureSpace = stageSpace
            capture = listed
            activeSession = session
            preparingSession = nil
            print("Desktop fit ready: \(Int(d.bounds.width))×\(Int(d.bounds.height)) pt @\(d.currentScale)×, \(first.windows.count) window(s) recorded.")
            return listed
        } catch {
            if operation == ticket {
                operation = nil
                preparingSession = nil
                activeSession = nil
                _ = recover()
            }
            throw error
        }
    }

    /// macOS may list a small HiDPI mode and reject it with illegalArgument.
    /// Try the closest larger HiDPI mode with the same aspect. Verify CoreGraphics'
    /// actual logical and backing dimensions before making the first AX move.
    private func selectMode(_ display: VirtualDisplay, ticket: UUID) async throws {
        let exact = await display.waitUntilOnline(timeout: 1)
        try check(ticket)
        if exact { return }
        let wanted = CGSize(width: display.widthPt, height: display.heightPt)
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        let modes = CGDisplayCopyAllDisplayModes(display.displayID, options) as? [CGDisplayMode] ?? []
        let candidates = modes.filter { mode in
            let size = CGSize(width: mode.width, height: mode.height)
            return size.width >= wanted.width && size.height >= wanted.height && size != wanted
                && abs(size.height - size.width * wanted.height / wanted.width) <= 2
                && mode.pixelWidth == 2 * mode.width && mode.pixelHeight == 2 * mode.height
        }.sorted { $0.width < $1.width }
        for mode in candidates {
            guard CGDisplaySetDisplayMode(display.displayID, mode, nil) == .success else { continue }
            let finish = Date().addingTimeInterval(0.5)
            repeat {
                try check(ticket)
                if display.bounds.size == CGSize(width: mode.width, height: mode.height),
                   display.pixelSize == (mode.pixelWidth, mode.pixelHeight) {
                    print("Desktop fit: macOS declined \(display.widthPt)×\(display.heightPt) pt @2×; using \(mode.width)×\(mode.height) pt @2×.")
                    return
                }
                try await Task.sleep(for: .milliseconds(30))
            } while Date() < finish
        }
        throw Failure("The fitted display could not use a HiDPI size for this viewport")
    }

    private func check(_ ticket: UUID) throws {
        try Task.checkCancellation()
        guard operation == ticket, mayMakeDisplay?() != false else { throw CancellationError() }
    }

    /// Recheck exact Space membership on every catalog poll. A new Space visible on
    /// the MacBook during the stream is never a new source of windows.
    func reconcileNewWindows(session: UUID) throws {
        guard activeSession == session, let d = display, var ledger = journal, mayMakeDisplay?() != false else { return }
        guard let sourceID = DesktopFitWindows.physical.first(where: { DesktopFitWindows.uuid($0) == ledger.source }),
              let stage = DesktopFitWindows.uuid(d.displayID), let stageSpace = captureSpace, windows.activeSpace(stage) == stageSpace,
              let area = VirtualStage.usableArea(of: d.displayID), let rows = windows.rows(onScreenOnly: true) else { return }
        try verifyFits(on: d, space: stageSpace, area: area)
        let sourceActive = windows.activeSpace(ledger.source) == ledger.space
        let sourceBounds = CGDisplayBounds(sourceID)
        let known = Set(ledger.windows.map(\.id))
        var added: [(DesktopFitJournal.Window, CGRect)] = []
        for row in rows where !known.contains(row.id) {
            let onStage = d.bounds.contains(CGPoint(x: row.frame.midX, y: row.frame.midY))
            guard onStage || sourceActive else { continue }
            let from = onStage ? d.bounds : sourceBounds
            guard var entry = record(row, sourceID: sourceID, space: onStage ? stageSpace : ledger.space, original: from) else { continue }
            if onStage {
                let home = VirtualStage.usableArea(of: sourceID) ?? sourceBounds
                entry.frame = DesktopFitGeometry.fit(entry.frame, from: area, into: home)
            }
            ledger.windows.append(entry)
            added.append((entry, from))
        }
        guard !added.isEmpty else { return }
        try store.write(ledger)
        journal = ledger
        for (entry, from) in added {
            let onStage = from == d.bounds
            let space = onStage ? stageSpace : ledger.space
            guard windows.activeSpace(stage) == stageSpace,
                  onStage || windows.activeSpace(ledger.source) == ledger.space,
                  windows.belongs(entry.id, to: space) else { continue }
            if onStage, let row = rows.first(where: { $0.id == entry.id }), area.contains(row.frame) { continue }
            try place(entry, from: from, into: area)
            fitChecks.append(FitCheck(window: entry))
        }
    }

    /// First read after the cross-display move: retry a clipped window once, using the
    /// new display's coordinates. Second read: report an explicit Display fallback.
    /// Polls for windows opened later use the same checks without delaying capture.
    private func verifyFits(on d: VirtualDisplay, space: UInt64, area: CGRect) throws {
        guard !fitChecks.isEmpty else { return }
        guard let key = DesktopFitWindows.uuid(d.displayID), windows.activeSpace(key) == space else {
            throw Failure("The desktop Space changed while fitting a window. Use Display.")
        }
        var remaining: [FitCheck] = []
        for var item in fitChecks {
            if Date() < item.next { remaining.append(item); continue }
            let entry = item.window
            guard let cg = WindowSizer.liveBounds(of: entry.id), windows.owner(entry.owner.pid) == entry.owner,
                  let el = windows.element(entry.token, id: entry.id, owner: entry.owner),
                  let ax = WindowSizer.frame(of: el) else { continue } // closed or replaced
            if DesktopFitGeometry.contains(cg, in: area), DesktopFitGeometry.contains(ax, in: area) { continue }
            let name = NSRunningApplication(processIdentifier: entry.owner.pid)?.localizedName ?? entry.owner.bundle
            guard !item.retried, windows.belongs(entry.id, to: space), !WindowSizer.isFullScreen(el) else {
                throw Failure("\(name)’s \(Int(ax.width))×\(Int(ax.height)) window could not fit inside \(Int(area.width))×\(Int(area.height)) usable points. Use Display for the full window.")
            }
            if !DesktopFitGeometry.contains(ax, in: area) { try place(entry, from: area, into: area) }
            item.retried = true
            item.next = Date().addingTimeInterval(0.25)
            remaining.append(item)
        }
        fitChecks = remaining
    }

    private func record(_ row: DesktopFitWindows.Row, sourceID: CGDirectDisplayID, space: UInt64, original: CGRect) -> DesktopFitJournal.Window? {
        guard row.onScreen, original.contains(CGPoint(x: row.frame.midX, y: row.frame.midY)),
              windows.eligibleApp(row.pid), windows.belongs(row.id, to: space), let owner = windows.owner(row.pid),
              let el = windows.exactElement(row.id, pid: row.pid), windows.supported(el, frame: row.frame),
              let frame = WindowSizer.frame(of: el), !frame.isEmpty, StageRelease.same(row.frame, frame),
              let token = windows.token(of: el), windows.element(token, id: row.id, owner: owner) != nil,
              let display = DesktopFitWindows.uuid(sourceID) else { return nil }
        return .init(owner: owner, id: row.id, token: token, frame: frame, display: display, displayBounds: CGDisplayBounds(sourceID))
    }

    private func place(_ entry: DesktopFitJournal.Window, from source: CGRect, into area: CGRect) throws {
        guard windows.owner(entry.owner.pid) == entry.owner,
              let el = windows.element(entry.token, id: entry.id, owner: entry.owner),
              !WindowSizer.isFullScreen(el), let frame = WindowSizer.frame(of: el) else { return }
        let destination = DesktopFitGeometry.fit(frame, from: source, into: area)
        let placement = WindowSizer.Placement(windowID: entry.id, pid: entry.owner.pid, element: el,
                                              originalFrame: entry.frame, appName: entry.owner.bundle, title: "")
        if frame.size == destination.size { _ = WindowSizer.setPosition(el, destination.origin) }
        else { _ = sizer.move(placement, to: destination) }
        guard let moved = WindowSizer.frame(of: el) else { throw Failure("A window did not answer after the move") }
        // Apps can impose a larger minimum width. Keep the title bar reachable and
        // allow switching to normal Desktop for the remainder of a fixed-size window.
        let reachable = WindowRestore.keep(moved, in: area)
        if !WindowRestore.same(moved.origin, reachable) { _ = WindowSizer.setPosition(el, reachable) }
        guard let final = WindowSizer.frame(of: el), area.insetBy(dx: -2, dy: -2).contains(final.origin) else {
            throw Failure("An app refused to move onto the fitted display")
        }
    }

    @discardableResult
    func release(session: UUID) -> Bool {
        guard preparingSession == session || activeSession == session || (preparingSession == nil && activeSession == nil && journal?.session == session) else { return true }
        operation = nil
        activeSession = nil
        preparingSession = nil
        return recover()
    }
}
