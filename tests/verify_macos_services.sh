#!/bin/bash
# Use only temporary files and loopback sockets. Do not register a service.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

verify() {
    local name="$1"
    shift
    swiftc -parse-as-library -module-cache-path "$work/cache" "$@" "tests/${name}Verification.swift" -o "$work/$name"
    "$work/$name"
}

verify SystemProxy native/SystemProxyPolicy.swift
verify RuntimeProxy native/SystemProxyPolicy.swift native/RuntimeProxy.swift
verify NetworkControl native/NetworkControl.swift
verify NetworkHealth native/NetworkControl.swift
verify NetworkUpgrade native/NetworkControl.swift native/NetworkService.swift
verify AttemptLog native/AttemptLog.swift
verify Slot native/Policy.swift native/ClosingWarning.swift native/SeriesDetector.swift native/BrowserGuard.swift
verify WarningTargets native/Policy.swift native/ClosingWarning.swift native/WarningTargets.swift
