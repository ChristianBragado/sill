#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
mkdir -p .build/checks/desktop-fit
swiftc Sources/SillHost/{DesktopFitJournal,StageRelease}.swift Tests/checks/desktop-fit/main.swift -o .build/checks/desktop-fit/check
.build/checks/desktop-fit/check
