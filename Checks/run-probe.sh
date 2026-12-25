#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/pinkit-probe.XXXXXX")"
trap 'rm -f "$work/NativeProbe"; rmdir "$work"' EXIT
xcrun swiftc -O -whole-module-optimization -swift-version 6 -parse-as-library \
  PinKit/Language.swift PinKit/WindowLevels.swift PinKit/Renderer.swift PinKit/Selection.swift PinKit/TextLayout.swift PinKit/ScreenCapture.swift \
  PinKit/Clipboard.swift PinKit/SmartPaste.swift PinKit/HistoryService.swift PinKit/HistoryStore.swift \
  Checks/NativeProbe.swift -o "$work/NativeProbe"
"$work/NativeProbe"
