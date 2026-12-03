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
            for entry in ledger.windows where !restored(entry, row: listed[entry.id], sourceSpace: ledger.space) {
                pending.append(entry)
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
            if let focus = ledger.focus {
                // When the source Space changed, activating the saved app could switch it back.
                let sourceExists = DesktopFitWindows.physical.contains { DesktopFitWindows.uuid($0) == ledger.source }
                if !sourceExists || windows.activeSpace(ledger.source) == ledger.space {
                    guard windows.restoreFocus(focus, listed: listed) else { return false }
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
    private func restored(_ entry: DesktopFitJournal.Window, row: DesktopFitWindows.Row?, sourceSpace: UInt64) -> Bool {
        guard let row, row.pid == entry.owner.pid else { return true }
        guard let owner = windows.owner(row.pid) else { return false }
        guard owner == entry.owner else { return true }
        guard let target = home(entry) else { return false }
        if StageRelease.same(row.frame, target) { return true }
        guard row.onScreen, let live = windows.exactElement(row.id, pid: row.pid), let token = windows.token(of: live) else { return false }
        guard token == entry.token else { return true }
        guard !WindowSizer.isFullScreen(live) else { return false }
        let sourceExists = DesktopFitWindows.physical.contains { DesktopFitWindows.uuid($0) == entry.display }
        guard !sourceExists || windows.activeSpace(entry.display) == sourceSpace else { return false }
        guard let frame = WindowSizer.frame(of: live) else { return false }
        if !StageRelease.same(frame, target) {
            let placement = WindowSizer.Placement(windowID: row.id, pid: row.pid, element: live,
                                                  originalFrame: target, appName: owner.bundle, title: "")
            if WindowRestore.same(frame.size, target.size) { _ = WindowSizer.setPosition(live, target.origin) }
            else { _ = sizer.move(placement, to: target) }
        }
        return WindowSizer.liveBounds(of: row.id).map { StageRelease.same($0, target) } ?? false
    }

    private func home(_ entry: DesktopFitJournal.Window) -> CGRect? {
        let ids = DesktopFitWindows.physical
        if let id = ids.first(where: { DesktopFitWindows.uuid($0) == entry.display }) {
            let current = CGDisplayBounds(id)
            if current.size == entry.displayBounds.size {
                return entry.frame.offsetBy(dx: current.minX - entry.displayBounds.minX, dy: current.minY - entry.displayBounds.minY)
            }
            return DesktopFitGeometry.fit(entry.frame, from: entry.displayBounds, into: VirtualStage.usableArea(of: id) ?? current)
        }
        guard let fallback = DesktopFitWindows.laptop else { return nil }
        return DesktopFitGeometry.fit(entry.frame, from: entry.displayBounds,
                                      into: VirtualStage.usableArea(of: fallback) ?? CGDisplayBounds(fallback))
    }
}
