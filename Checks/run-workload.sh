#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/pinkit-workload.XXXXXX")
trap 'rm -f "$work/probe" "$work/PinKitOCR"; rmdir "$work"' EXIT
sources=()
for file in PinKit/*.swift; do
  if [[ "$file" != PinKit/main.swift ]]; then sources+=("$file"); fi
done
case "${1:-interactive}" in
  interactive) probe=Checks/WorkloadProbe.swift ;;
  history) probe=Checks/HistoryProbe.swift ;;
  stress)
    probe=Checks/StressProbe.swift
    xcrun swiftc -O -swift-version 6 OCR/main.swift -o "$work/PinKitOCR"
    ;;
  *) echo "Usage: Checks/run-workload.sh [interactive|history|stress]" >&2; exit 2 ;;
esac
xcrun swiftc -O -whole-module-optimization -swift-version 6 -parse-as-library \
  "${sources[@]}" "$probe" -o "$work/probe"
"$work/probe"
