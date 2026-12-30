#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

mode="${1:-all}"
set --
case "$mode" in
  core)
    for suite in InteractionTests HistoryCommandTests SmartPasteTests LoginItemTests AutoScrollTests StitchingTests ScrollCompatibilityTests PrivacyRegressionTests ToolTests/testRecognitionWithSyntheticText LanguageTests EditorTests RendererTests PermissionTests ClipboardPolicyTests HistoryTextTests HistoryRepairTests HistoryWriteBufferTests HistoryPressureTests HistoryLibraryTests HistoryTests HistoryPersistenceTests \
      GlassTests/testIconResources \
      HistorySearchTests/testPreviewChangesOnlyExplicitlyAndClickCopiesItsOwnRow \
      HistorySearchTests/testImageRecognitionKeepsSourceUntilSuccessfulWrite \
      HistorySearchTests/testReviewPreservesTheOriginalAndDoesNotCopyOrDismiss \
      HistorySearchTests/testClosingHistoryCancelsPendingReviewAndDoesNotWrite \
      HistorySearchTests/testConfirmDuringFullTextSearchUsesTheRequestedResult \
      HistorySearchTests/testDeferredHistoryKeysCannotCopyAfterChanges \
      HistorySearchTests/testHistoryThumbnailSizesAndRemovalNeverReplaceTheOriginal \
      ToolTests/testColorSampling ToolTests/testFormattingPreservesTokensAndDrafts \
      ToolTests/testUnicodeEscapesAndFragmentsNeverChangeStrings; do
      set -- "$@" "-only-testing:PinKitTests/$suite"
    done ;;
  history)
    for suite in InteractionTests HistoryCommandTests HistoryTextTests HistoryRepairTests HistoryWriteBufferTests HistoryPressureTests HistoryLibraryTests HistoryTests HistorySearchTests HistoryPersistenceTests \
      PanelInteractionTests/testHistoryClearCancelAndConfirm \
      PanelInteractionTests/testSmartPasteUsesOnlyExplicitConfirmationAndHonorsOption \
      PanelInteractionTests/testClipboardOptionsEditExclusionsAndRapidMode \
      GlassRenderingTests/testHistoryLibraryInBothLanguages GlassRenderingTests/testPanelMaterials; do
      set -- "$@" "-only-testing:PinKitTests/$suite"
    done ;;
  all) ;;
  *) echo 'Usage: scripts/test.sh [all|core|history]' >&2; exit 2 ;;
esac
if [[ "$mode" != core && -n "${GITHUB_ACTIONS:-}" ]]; then
  set -- "$@" -test-timeouts-enabled YES -default-test-execution-time-allowance 120
fi
xcodebuild -project PinKit.xcodeproj -scheme PinKit -configuration Debug \
  -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$PWD/build/Tests" \
  -parallel-testing-enabled NO "$@" test
