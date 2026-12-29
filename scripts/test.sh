#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

mode="${1:-all}"
set --
case "$mode" in
  core)
    for suite in SmartPasteTests LoginItemTests AutoScrollTests StitchingTests ScrollCompatibilityTests PrivacyRegressionTests ToolTests/testRecognitionWithSyntheticText LanguageTests EditorTests RendererTests PermissionTests ClipboardPolicyTests HistoryLibraryTests HistoryTests HistoryPersistenceTests \
      GlassTests/testIconResources \
      HistorySearchTests/testConfirmDuringFullTextSearchUsesTheRequestedResult \
      HistorySearchTests/testDeferredHistoryKeysCannotCopyAfterChanges \
      HistorySearchTests/testHistoryThumbnailSizesAndRemovalNeverReplaceTheOriginal \
      ToolTests/testColorSampling ToolTests/testFormattingPreservesTokensAndDrafts \
      ToolTests/testUnicodeEscapesAndFragmentsNeverChangeStrings; do
      set -- "$@" "-only-testing:PinKitTests/$suite"
    done ;;
  all) ;;
  *) echo 'Usage: scripts/test.sh [all|core]' >&2; exit 2 ;;
esac
xcodebuild -project PinKit.xcodeproj -scheme PinKit -configuration Debug \
  -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$PWD/build/Tests" \
  -parallel-testing-enabled NO "$@" test
