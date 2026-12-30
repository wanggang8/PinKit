#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/pinkit-workload.XXXXXX")
trap 'rm -f "$work/probe" "$work/PinKitOCR" "$work/footprint"; rmdir "$work"' EXIT
sources=()
for file in PinKit/*.swift; do
  if [[ "$file" != PinKit/main.swift ]]; then sources+=("$file"); fi
done
case "${1:-interactive}" in
  interactive) probe=Checks/WorkloadProbe.swift ;;
  history) probe=Checks/HistoryProbe.swift ;;
  navigation) probe=Checks/HistoryNavigationProbe.swift ;;
  scale) probe=Checks/HistoryScaleProbe.swift ;;
  reads) probe=Checks/HistoryReadProbe.swift ;;
  writes|burst) probe=Checks/HistoryWriteProbe.swift ;;
  soak) probe=Checks/HistorySoakProbe.swift ;;
  scroll) probe=Checks/LongImageProbe.swift ;;
  stress|stress-clip)
    probe=Checks/StressProbe.swift
    xcrun clang -O2 -Wall -Wextra Checks/Footprint.c -o "$work/footprint"
    xcrun swiftc -O -swift-version 6 OCR/main.swift -o "$work/PinKitOCR"
    ;;
  *) echo "Usage: Checks/run-workload.sh [interactive|history|navigation|scale|reads|writes|burst|soak|scroll|stress|stress-clip]" >&2; exit 2 ;;
esac
xcrun swiftc -O -whole-module-optimization -swift-version 6 -parse-as-library \
  "${sources[@]}" "$probe" -o "$work/probe"
if [[ -x "$work/footprint" ]]; then
  if [[ "$1" == stress-clip ]]; then set -- --clip; else set --; fi
  "$work/probe" "$@" &
  pid=$!
  "$work/footprint" "$pid" &
  sampler=$!
  result=0
  wait "$pid" || result=$?
  wait "$sampler" || result=$?
  exit "$result"
fi
if [[ "${1:-}" == burst ]]; then
  "$work/probe" --burst
else
  "$work/probe"
fi
