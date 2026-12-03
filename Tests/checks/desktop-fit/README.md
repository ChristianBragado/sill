# `desktop-fit`

**Checks:** Viewport fitting preserves the requested aspect ratio and keeps windows inside the usable area. An isolated recovery journal retains each window's owner, opaque identity and original bounds. The test covers exclusive writers, private file permissions, atomic updates, legacy records, durable write limits, clamped and user-moved windows across physical monitors, rescue after a move back onto the virtual display, one-time focus restoration across restarts, conflicting AX/CG observations, corrupt data and reopening the journal after a child process dies while holding the lock.

**Compiles:** `Sources/SillHost/DesktopFitJournal.swift` and `StageRelease.swift` with `Tests/checks/desktop-fit/main.swift`. The test uses a temporary directory and does not create a display or move a window.
