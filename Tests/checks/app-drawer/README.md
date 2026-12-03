# `app-drawer`

**Checks:** Finds windows by title and keeps distinct window titles and IDs in stable order within an app. Uses the captured window or the host’s reported desktop focus for the current marker. Keeps both windows available when an older host supplies no focus, and clears the marker when a window disappears.

**Compiles:** `iOSClient/AppDrawerCatalog.swift`, `Sources/StreamProtocol/Switcher.swift` and `Sources/StreamProtocol/StreamMessage.swift`.

Run `Tests/checks/app-drawer/run.sh` on macOS. The check does not open a simulator or a host.
