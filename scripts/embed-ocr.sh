#!/bin/bash
set -euo pipefail
# codesign creates a sibling .cstemp file. Only the finished helper belongs in the app bundle.
stage=$(mktemp -d "${TMPDIR:-/tmp}/pinkit-ocr.XXXXXX")
trap 'rm -rf "$stage"' EXIT
tool="$stage/PinKitOCR"
cp "$SCRIPT_INPUT_FILE_0" "$tool"
codesign --force --sign - --identifier io.github.wanggang8.PinKit.OCR --options runtime \
  --entitlements "$SCRIPT_INPUT_FILE_1" --timestamp=none "$tool"
mkdir -p "$(dirname "$SCRIPT_OUTPUT_FILE_0")"
cp "$tool" "$SCRIPT_OUTPUT_FILE_0"
