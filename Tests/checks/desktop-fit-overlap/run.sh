#!/bin/bash
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
# Import the protocol constants into the test module. Compile the production lifecycle unchanged.
sed '/^import StreamProtocol$/d' Sources/SillHost/DesktopFitStage.swift > "$out/DesktopFitStage.swift"
swiftc -package-name sill "$out/DesktopFitStage.swift" Sources/SillHost/{DesktopFitRecovery,DesktopFitJournal,StageRelease,WindowRestore}.swift \
    Sources/StreamProtocol/DesktopDisplays.swift "$here"/{WindowServer,main}.swift -o "$out/check"
# A new OS call in the stage must get a stand-in before this check can run.
if nm -u "$out/check" | grep -E '(_AXUIElement|_AXIsProcessTrusted|_CGDisplay(Set|Move|IsOnline|Bounds|Copy)|_CGWindowList|_CGPreflightScreen|_OBJC_CLASS_.*(NSRunningApplication|SCShareableContent|CGVirtualDisplay))'; then
    echo "The overlap check unexpectedly references a live desktop API." >&2
    exit 1
fi
"$out/check"
