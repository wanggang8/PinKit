#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/pinkit-probe.XXXXXX")"
trap 'rm -f "$work/NativeProbe"; rmdir "$work"' EXIT
sources=()
for file in PinKit/*.swift; do
  if [[ "$file" != PinKit/main.swift ]]; then sources+=("$file"); fi
done
xcrun swiftc -O -whole-module-optimization -swift-version 6 -parse-as-library \
  "${sources[@]}" Checks/NativeProbe.swift -o "$work/NativeProbe"
"$work/NativeProbe"
