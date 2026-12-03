#!/usr/bin/env python3
"""Launch a fixed key-surface check in Sill Duo's own Debug app and fetch its receipt."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile
import time
import uuid

BUNDLE = "com.christianbragado.sillduo"
RECEIPT = "Library/Caches/SillSharedKeyboardCheck.json"
POSTURES = {"laptop": ("669x951", "half"), "book": ("951x669", "half"),
            "cover": ("466x678", "closed"), "flat": ("951x669", "flat")}


def xcrun(*arguments, check=True, timeout=30):
    return subprocess.run(["xcrun", *arguments], capture_output=True, text=True, timeout=timeout, check=check)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    target = parser.add_mutually_exclusive_group(required=True)
    target.add_argument("--simulator", metavar="BOOTED-SIMULATOR-UDID")
    target.add_argument("--device", metavar="PAIRED-DEVICE-ID")
    parser.add_argument("--posture", choices=POSTURES, default="laptop")
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    if args.output.exists():
        parser.error("Choose a fresh receipt path.")
    run_id = str(uuid.uuid4())
    size, hinge = POSTURES[args.posture]
    flags = ["-SillLayout", size, "-SillHinge", hinge, "-SillActive", "desktop",
             "-SillSharedKeyboard", "1", "-SillSharedKeyboardCheck", "1", "-SillKeyboardCheckRun", run_id]
    if args.simulator:
        # Resolve the app installation before replacing its session.
        container = Path(xcrun("simctl", "get_app_container", args.simulator, BUNDLE, "data").stdout.strip())
        xcrun("simctl", "launch", "--terminate-running-process", args.simulator, BUNDLE, *flags)
    else:
        xcrun("devicectl", "device", "process", "launch", "--terminate-existing", "--device", args.device, BUNDLE, "--", *flags)
    with tempfile.TemporaryDirectory(prefix="sill-keyboard-receipt-") as path:
        deadline = time.monotonic() + 45
        while time.monotonic() < deadline:
            if args.simulator:
                candidate = container / RECEIPT
            else:
                candidate = Path(path) / "check.json"
                candidate.unlink(missing_ok=True)
                xcrun("devicectl", "device", "copy", "from", "--device", args.device,
                      "--domain-type", "appDataContainer", "--domain-identifier", BUNDLE,
                      "--source", RECEIPT, "--destination", str(candidate), check=False, timeout=10)
            if candidate.is_file():
                data = json.loads(candidate.read_text())
                if data.get("runID", "").lower() == run_id:
                    data.update(posture=args.posture, target="simulator" if args.simulator else "device")
                    args.output.parent.mkdir(parents=True, exist_ok=True)
                    with args.output.open("x") as out:
                        json.dump(data, out, indent=2, ensure_ascii=False)
                        out.write("\n")
                    for result in data["results"]:
                        print(f"{'PASS' if result['passed'] else 'FAIL'}  {result['name']}  ({len(result['inputs'])} input frames)")
                    print(args.output.resolve())
                    return 0 if data["passed"] else 1
            time.sleep(0.5)
    raise SystemExit("No matching receipt arrived. Verify that the installed Debug Sill Duo build includes this check.")


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except subprocess.CalledProcessError as error:
        raise SystemExit(error.stderr.strip() or error.stdout.strip() or str(error))
