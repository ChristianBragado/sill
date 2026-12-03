# `desktop-fit-session`

**Checks:** Fitted Desktop ownership. Spectators cannot resize or release the live panel. Stock clients use the paired host opt-in. A fork client can explicitly turn fit off. Mac point dimensions follow the device panel and its text scale. The iOS client shows an active fit when Desktop is selected and the Mac confirms it for this device. It also shows pending requests and the Mac’s fallback reason. Fit resumes only on an automatic reconnect with the same paired key after a connection loss. A second resize can replace a pending layout while the previous capture switch finishes. A stale preparation cannot mute the latest request or release its display. A failure for the current preparation still reaches the client.

**Compiles:** The host's DesktopFitRequest, the client's DesktopFitStatus, and the shared viewport and message definitions.

Run `Tests/checks/desktop-fit-session/run.sh` on macOS. This check does not create a display or move a window.
