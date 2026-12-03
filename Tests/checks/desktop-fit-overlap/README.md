# Fit requests during desktop restoration

Run `Tests/checks/desktop-fit-overlap/run.sh` on macOS. It compiles the host's desktop fit stage, recovery and journal with an in-memory window, compositor and capture catalog. Each run owns a temporary journal directory. The script inspects the binary before launching it and rejects links to live desktop access functions.

The fixture holds a fitted window away from its home frame while a second session requests Fit. The check requires the old owner and display to survive while the window is away, its journal to survive compositor settling, and the replacement to snapshot the original frame. It delivers the old session's release and termination callback again. It then injects an AX read failure immediately after staging moves a window, checks rollback, retries and verifies the final frame, display and journal. A separate case keeps recovery pending beyond the six-second staging deadline and checks the background completion signal. Another case returns a window that clamps its requested frame on its original display. The fixture then moves it as a user would, and the check requires zero further position writes through display removal and journal cleanup. The output timestamps use a monotonic clock.

The test covers host lifecycle. Its simulated window does not establish device pairing, perform a socket reconnect or verify physical display or focus behavior.

## Paired-device probe

`Scripts/restore-probe/overlap.py` is a separate physical acceptance probe. Run it **only during a coordinated whole-desktop test on the designated test Mac**. Enabling Fit on a live host moves eligible windows on its active laptop Space. This probe requires the paired development host, one connected test phone, and macOS system Python with Quartz.

1. Start with Fit off and the previous journal cleared. Start `/usr/bin/python3 Scripts/restore-probe/overlap.py` and retain its JSON lines.
2. After the fixture opens, enable Fit. Once the probe confirms its own staged window is held, interrupt the connection and restore it. Let the phone reconnect automatically. Keep the phone's layout steady.
3. The probe waits for a disconnect, pending recovery, the new client's hello and the new Fit request. It verifies the first journal still owns its window, then lets that window answer the host. Its window also resumes automatically after 60 seconds or if its supervisor exits.
4. When the replacement desktop streams, disconnect directly from Fit. The probe checks the fixture's original bounds and that its journal cleared. Verify the other supported windows, physical displays and focus separately.
