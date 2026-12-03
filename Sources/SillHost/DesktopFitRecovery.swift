import AppKit
import ApplicationServices

extension DesktopFitStage {
    /// One synchronous attempt for disconnect, Quit and startup. A busy app or the
    /// compositor can finish later. The host owns retries without a connected phone.
    @discardableResult
    func recover() -> Bool {
        guard activeSession == nil, preparingSession == nil else { return false }
        let done = repairOnePass()
        if !done, cleanupTask == nil {
            cleanupTask = Task { [weak self] in
                var delay = 100
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(delay))
                    guard let self, !Task.isCancelled else { return }
                    if self.preparingSession != nil || self.activeSession != nil {
                        self.cleanupTask = nil
                        return
                    }
                    if self.repairOnePass() {
                        self.cleanupTask = nil
                        self.onRecoveryFinished?()
                        return
                    }
                    delay = min(2000, delay * 2)
                }
            }
        }
        return done
    }

    func repairOnePass() -> Bool {
        do {
            if journal == nil {
                // Normal launch, or an old compatibility session, has nothing to recover.
                guard FileManager.default.fileExists(atPath: store.file.path) else { store.unlock(); return true }
                try store.lock()
                journal = try store.read()
                // After a process crash, the window server can still be rearranging
                // displays. Verify the same settle period used after a clean removal.
                if journal != nil { removedAt = Date() }
            }
            guard var ledger = journal else { store.unlock(); return true }
            capture = nil
            captureSpace = nil
            fittedModeSize = nil
            fitChecks.removeAll()
            guard mayMakeDisplay?() != false else { return false }
            guard windows.available, AXIsProcessTrusted(), CGPreflightScreenCaptureAccess(), let rows = windows.rows(onScreenOnly: false) else { return false }
            let listed = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
            var pending: [DesktopFitJournal.Window] = []
            let physical = DesktopFitWindows.physical.map { CGDisplayBounds($0) }
            for index in ledger.windows.indices {
                let id = ledger.windows[index].id
                if try !restored(index, row: listed[id], ledger: &ledger, physical: physical) {
                    pending.append(ledger.windows[index])
                }
            }
            // AX read-back alone can lead CG by tens of milliseconds. restored() checks
            // CG's own listing. Keep the display while a surviving window is still away.
            if let d = display {
                guard pending.isEmpty else { return false }
                d.onTerminated = nil
                retiredDisplay = d.displayID
                d.destroy()
                display = nil
                removedAt = Date()
                return false
            }
            if let id = retiredDisplay, CGDisplayIsOnline(id) != 0,
               CGDisplayVendorNumber(id) == VirtualStage.vendorID, CGDisplayModelNumber(id) == 2 { return false }
            // WindowServer and individual apps can re-place a window after display removal.
            // Recheck their authoritative frames after the same settle interval as the upstream stage.
            if let removedAt, Date().timeIntervalSince(removedAt) < StageRelease.afterLook { return false }
            if !pending.isEmpty {
                // While one app is busy, a completed repair no longer owns the other windows.
                if pending.count != ledger.windows.count {
                    ledger.windows = pending
                    try store.write(ledger)
                    journal = ledger
                }
                return false
            }
            if ledger.focus != nil {
                // When the source Space changed, activating the saved app could switch it back.
                let sourceExists = DesktopFitWindows.physical.contains { DesktopFitWindows.uuid($0) == ledger.source }
                if (!sourceExists || windows.activeSpace(ledger.source) == ledger.space),
                   let saved = try store.takeFocus(from: &ledger) {
                    journal = ledger
                    // Activation is best-effort. A later user selection must win.
                    _ = windows.restoreFocus(saved, listed: listed)
                }
            }
            try store.clear()
            journal = nil
            removedAt = nil
            retiredDisplay = nil
            lastRepairError = nil
            store.unlock()
            print("Desktop fit recovery verified.")
            return true
        } catch {
            if lastRepairError != error.localizedDescription { print("Desktop fit recovery pending: \(error.localizedDescription)") }
            lastRepairError = error.localizedDescription
            return false
        }
    }

    /// Only a surviving, positively identified AX window on the appropriate active
    /// Space may be moved. A busy app stays in the journal. A closed or replaced
    /// window is retired without a write, even when the same PID reuses its CG ID.
    private func restored(_ index: Int, row: DesktopFitWindows.Row?, ledger: inout DesktopFitJournal,
                          physical: [CGRect]) throws -> Bool {
        let entry = ledger.windows[index]
        guard let row, row.pid == entry.owner.pid else { return true }
        guard let owner = windows.owner(row.pid) else { return false }
        guard owner == entry.owner else { return true }
        guard let home = home(entry) else { return false }
        var progress = entry.recovery ?? DesktopFitJournal.Recovery()

        // A window which was home before staging failed is already released. Remember this
        // while another app or display removal keeps the journal open.
        if !row.onScreen && (StageRelease.same(row.frame, home.frame)
                             || (progress.reachedHome && physical.contains { progress.onDisplay(row.frame, $0) })) {
            if !progress.reachedHome {
                progress.reachedHome = true
                try save(progress, at: index, in: &ledger)
            }
            return true
        }
        guard row.onScreen, let live = windows.exactElement(row.id, pid: row.pid), let token = windows.token(of: live) else { return false }
        guard token == entry.token else { return true }
        guard let frame = WindowSizer.frame(of: live) else { return false }
        let now = Date()
        let step = progress.step(listed: row.frame, ax: frame, target: home.frame, display: home.display, physical: physical, now: now)
        switch step {
        case .accept:
            if !progress.reachedHome {
                progress.reachedHome = true
                try save(progress, at: index, in: &ledger)
                if !StageRelease.same(row.frame, home.frame) {
                    print("Desktop fit: released \(owner.bundle)'s window on its home display at its current frame.")
                }
            }
            return true
        case .wait:
            return false
        case .restoreFrame, .rescuePosition:
            guard !WindowSizer.isFullScreen(live) else { return false }
            let sourceExists = DesktopFitWindows.physical.contains { DesktopFitWindows.uuid($0) == entry.display }
            guard !sourceExists || windows.activeSpace(entry.display) == ledger.space else { return false }
            progress.writes += 1
            progress.lastWriteAt = now
            try save(progress, at: index, in: &ledger)
            if step == .rescuePosition || WindowRestore.same(frame.size, home.frame.size) {
                _ = WindowSizer.setPosition(live, home.frame.origin)
            } else {
                let placement = WindowSizer.Placement(windowID: row.id, pid: row.pid, element: live,
                                                      originalFrame: home.frame, appName: owner.bundle, title: "")
                _ = sizer.move(placement, to: home.frame)
            }
            // The subsequent pass reads AX and CG again before releasing the display.
            return false
        }
    }

    private func save(_ progress: DesktopFitJournal.Recovery, at index: Int, in ledger: inout DesktopFitJournal) throws {
        ledger.windows[index].recovery = progress
        try store.write(ledger)
        journal = ledger
    }

    private func home(_ entry: DesktopFitJournal.Window) -> (frame: CGRect, display: CGRect)? {
        let ids = DesktopFitWindows.physical
        if let id = ids.first(where: { DesktopFitWindows.uuid($0) == entry.display }) {
            let current = CGDisplayBounds(id)
            if current.size == entry.displayBounds.size {
                return (entry.frame.offsetBy(dx: current.minX - entry.displayBounds.minX, dy: current.minY - entry.displayBounds.minY), current)
            }
            return (DesktopFitGeometry.fit(entry.frame, from: entry.displayBounds, into: VirtualStage.usableArea(of: id) ?? current), current)
        }
        guard let fallback = DesktopFitWindows.laptop else { return nil }
        let bounds = CGDisplayBounds(fallback)
        return (DesktopFitGeometry.fit(entry.frame, from: entry.displayBounds,
                                       into: VirtualStage.usableArea(of: fallback) ?? bounds), bounds)
    }
}
