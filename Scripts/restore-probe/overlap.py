#!/usr/bin/python3
"""Hold this probe's own fitted window until a replacement connection requests Fit."""
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import time
from datetime import datetime

import Quartz

here = Path(__file__).resolve().parent
journal = Path.home() / "Library/Application Support/Sill Duo/Desktop Fit/recovery.json"
host_log = Path.home() / "Library/Logs/Sill Duo/Sill.log"


def event(action, **details):
    print(json.dumps(dict(time=datetime.now().astimezone().isoformat(timespec="milliseconds"),
                          event=action, **details)), flush=True)


def ledger():
    try:
        return json.loads(journal.read_text())
    except FileNotFoundError:
        return {}


def frame(window):
    rows = Quartz.CGWindowListCopyWindowInfo(Quartz.kCGWindowListOptionIncludingWindow, window)
    if rows:
        rect = rows[0]["kCGWindowBounds"]
        return [rect[key] for key in ("X", "Y", "Width", "Height")]


def main():
    with tempfile.TemporaryDirectory(prefix="sill-overlap-") as root:
        contents = Path(root) / "Sill Overlap Probe.app/Contents"
        binary = contents / "MacOS/owner"
        binary.parent.mkdir(parents=True)
        info = plistlib.loads((here / "Info.plist").read_bytes())
        info.pop("LSUIElement")
        info["CFBundleIdentifier"] += ".overlap"
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))
        subprocess.run(["swiftc", str(here / "owner.swift"), "-o", str(binary)], check=True)
        subprocess.run(["codesign", "-s", "-", "--force", str(contents.parent)], check=True)
        with host_log.open() as log:
            log.seek(0, os.SEEK_END)
            displays = Quartz.CGGetActiveDisplayList(32, None, None)[1]
            laptop = next((i for i in displays if Quartz.CGDisplayIsBuiltin(i)), Quartz.CGMainDisplayID())
            area = Quartz.CGDisplayBounds(laptop)
            arguments = ["Sill overlap fixture", str(int(area.origin.x + 64)), str(int(area.origin.y + 96)),
                         "420", "300", "desktop-fit"]
            proc = subprocess.Popen([str(binary), *arguments], stdin=subprocess.PIPE,
                                    stdout=subprocess.PIPE, text=True)
            try:
                _, pid, window = proc.stdout.readline().split()
                assert int(pid) == proc.pid
                window = int(window)
                home = frame(window)
                assert home, "Cannot see the probe window"
                event("fixture ready; connect and enable Fit", pid=proc.pid, window=window, home=home)
                observe(proc, window, home, log)
            finally:
                if proc.poll() is None:
                    proc.communicate("resume\nquit\n", timeout=5)


def observe(proc, window, home, log):
    deadline = time.monotonic() + 280
    state = "fit"
    previous = None
    old = None
    replacement = None
    while time.monotonic() < deadline and proc.poll() is None:
        current = ledger()
        owner = current.get("session")
        bounds = frame(window)
        timeline = (owner, bounds)
        if timeline != previous:
            event("geometry", journal=owner, bounds=bounds)
            previous = timeline
        recorded = any(w["id"] == window and w["owner"]["pid"] == proc.pid for w in current.get("windows", []))
        if state == "fit" and recorded and bounds != home and bounds:
            old = owner
            state = "ready"
        for line in log:
            if not any(word in line for word in ("Client left:", "Desktop fit", "Streaming the fitted", "Client hello:", "Remote client connected:")):
                continue
            event("host", line=line.strip())
            recovered = "Desktop fit recovery verified" in line or "Desktop fit recovery finished" in line
            if state == "ready" and "Streaming the fitted" in line:
                proc.stdin.write("hold\n")
                proc.stdin.flush()
                assert proc.stdout.readline().strip() == "held"
                event("fixture held; interrupt and restore the connection", old=old, bounds=frame(window))
                state = "left"
            elif state == "left" and "Client left:" in line:
                state = "repair"
            elif state == "repair" and "window recovery is still pending" in line:
                state = "hello"
            elif state == "hello" and "Client hello:" in line:
                state = "request"
            elif state == "request" and "Desktop fit request: on" in line:
                assert ledger().get("session") == old and frame(window) != home, "Old window already restored"
                proc.stdin.write("resume\n")
                proc.stdin.flush()
                event("replacement Fit received during old recovery; fixture resumed", old=old)
                state = "verified"
            elif state == "verified" and recovered:
                state = "new"
            elif state == "new" and "Streaming the fitted" in line:
                replacement = ledger().get("session")
                assert replacement and replacement != old and frame(window) != home
                state = "disconnect"
                event("replacement streaming; disconnect from Fit", replacement=replacement)
            elif state == "disconnect" and "Client left:" in line:
                state = "home"
            elif state == "home" and recovered:
                final = frame(window)
                assert not journal.exists() and final and all(abs(a - b) <= 2 for a, b in zip(home, final)), (home, final)
                event("passed", old=old, replacement=replacement, home=home, restored=final)
                return
        time.sleep(0.04)
    raise RuntimeError("Probe timed out in state " + state)


if __name__ == "__main__":
    main()
