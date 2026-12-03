#!/bin/bash
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -emit-module -emit-object -parse-as-library -module-name StreamProtocol \
    -emit-module-path "$out/StreamProtocol.swiftmodule" Sources/StreamProtocol/Input.swift \
    -o "$out/Input.o"
swiftc -O -I "$out" iOSClient/OfflinePracticeState.swift "$here/main.swift" "$out/Input.o" -o "$out/check"
"$out/check"
