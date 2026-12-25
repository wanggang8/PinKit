#!/bin/bash
# XCTest injects test-only rights into target entitlements. An inherited sandbox requires exactly two.
set -euo pipefail
tool="$SCRIPT_OUTPUT_FILE_0"
mkdir -p "$(dirname "$tool")"
cp "$SCRIPT_INPUT_FILE_0" "$tool"
codesign --force --sign - --identifier io.github.wanggang8.PinKit.OCR --options runtime \
  --entitlements "$SCRIPT_INPUT_FILE_1" --timestamp=none "$tool"
