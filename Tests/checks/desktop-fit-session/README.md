# `desktop-fit-session`

**Checks:** Fitted Desktop ownership. Spectators cannot resize or release the live panel. Stock clients use the paired host opt-in. A fork client can explicitly turn fit off. Mac point dimensions follow the device panel and its text scale. The iOS client shows an active fit when Desktop is selected and the Mac confirms it for this device. It also shows pending requests and the Mac’s fallback reason.

**Compiles:** The host's DesktopFitRequest, the client's DesktopFitStatus, and the shared viewport and message definitions.

Run `Tests/checks/desktop-fit-session/run.sh` on macOS. This check does not create a display or move a window.
