#!/usr/bin/env bash
set -euo pipefail

# このグループのテストは AppKit のウィンドウ、クリップボード、WebKit の
# ルールストアなどの共有状態を操作しない。その他のテストは直列に実行する。
# AdBlock は WebKit を使う検証も同じスイートにあるため、純粋な演算だけを列挙する。
pure_suites='DarkModeTests|LocalizationTests|MediaCompatibilityTests|ScriptEngineTests|SearchSuggestionTests|SettingsDecodingTests|ThemedContextMenuTests|URLResolverTests|UpdateCheckServiceTests|WebAuthnAndCBORTests'
pure_adblock='avoidsHoneypot|avoidsIdlePolling|avoidsNetworkCanaries|buildsAreDeterministic|buildsBundledScaleRules|bundledListsCoverRepresentativeDomains|collapsesParentWrappers|combinedJSONDerivedFromChunks|encodesUnlessDomainWhitelist|excludesMuseAuthAndExemptsHeavySPAsFromGlobalCSS|generalCosmeticAvoidsContinuousSubtreeSweeps|noTriggerCombinesIfAndUnlessDomain|parsesDomainAnchorCustomRule|parsesDomainCosmeticFilter|parsesGlobalCosmeticFilter|scriptIncludesYouTubePruneAndSkip|whitelistCheckActive|whitelistCheckDisabled'
pure_tests="^ArchCoreTests\.(${pure_suites})/|^ArchCoreTests\.AdBlockEngineTests/(${pure_adblock})\\("

# 同じビルド済みバイナリを使う。SwiftPM のロックを避けるためグループ同士は順番に実行する。
# 相補的なフィルタにより、どちらか一方だけの失敗でもCIは失敗する。
status=0
/usr/bin/time -p swift test --skip-build --parallel --filter "$pure_tests" || status=$?
/usr/bin/time -p swift test --skip-build --no-parallel --skip "$pure_tests" || status=$?
exit "$status"
