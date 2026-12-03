#!/bin/bash
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O Sources/SillHost/StageSheetCapture.swift Sources/SillHost/CaptureScale.swift "$here/main.swift" -o "$out/check"
"$out/check"
