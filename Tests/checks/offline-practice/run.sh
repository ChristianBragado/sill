#!/bin/bash
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -emit-module -emit-library -static -module-name StreamProtocol \
    -emit-module-path "$out/StreamProtocol.swiftmodule" Sources/StreamProtocol/*.swift \
    -o "$out/libStreamProtocol.a"
swiftc -O -I "$out" iOSClient/OfflinePracticeState.swift "$here/main.swift" "$out/libStreamProtocol.a" -o "$out/check"
"$out/check"
