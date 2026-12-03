#!/bin/bash
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
sed '/^import StreamProtocol$/d' iOSClient/AppDrawerCatalog.swift > "$out/AppDrawerCatalog.swift"
swiftc -O Sources/StreamProtocol/Switcher.swift Sources/StreamProtocol/StreamMessage.swift \
    "$out/AppDrawerCatalog.swift" "$here/main.swift" -o "$out/check"
"$out/check"
