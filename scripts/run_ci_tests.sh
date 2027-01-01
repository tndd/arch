#!/usr/bin/env bash
set -euo pipefail

# テストの 3 層実行スクリプト（ローカル verify.sh と GitHub Actions CI で共通利用）:
#   --unit : Pure スイート（並列・共有状態なし）のみ
#   --fast : Pure（並列）+ Integration（直列）。Heavy 層は ARCH_SKIP_SLOW_TESTS=1 でスキップ
#   --full : Pure（並列）+ Integration / Heavy（直列）をすべて実行
#   引数なし: 従来の ARCH_SKIP_SLOW_TESTS 環境変数に従って実行

MODE="${1:-}"
case "$MODE" in
    --unit)
        export ARCH_SKIP_SLOW_TESTS="1"
        ;;
    --fast)
        export ARCH_SKIP_SLOW_TESTS="1"
        ;;
    --full)
        unset ARCH_SKIP_SLOW_TESTS 2>/dev/null || true
        ;;
    "")
        MODE="compat"
        ;;
    *)
        echo "Usage: $0 [--unit|--fast|--full]" >&2
        exit 2
        ;;
esac

# AppKit のウィンドウ、クリップボード、WebKit のルールストア等の共有状態を操作しない
# 純粋なテストスイート一覧（ここにあるスイートは --parallel で高速実行する）。
# 新規の純粋スイートを追加する場合はここへスイート型名を 1 つ足すだけでよい。
pure_suites='AdBlockEngineTests|AdjustmentSliderTests|CommandBarModeStateTests|DarkModeTests|LocalizationTests|MediaCompatibilityTests|ScriptEngineTests|SearchSuggestionTests|SettingsDecodingTests|ThemedContextMenuTests|URLResolverTests|UpdateCheckServiceTests|WebAuthnAndCBORTests'
pure_filter="^ArchCoreTests\.(${pure_suites})/"

# パイプ先では出力がまとめて書き出され、異常終了の行がテスト出力より前に出る。
# どのテストの実行中に落ちたかを追えるよう、都度書き出させる (#180)。
export NSUnbufferedIO=YES

# 同じビルド済みバイナリを使う。SwiftPM のロックを避けるためグループ同士は順番に実行する。
status=0
/usr/bin/time -p swift test --skip-build --parallel --filter "$pure_filter" || status=$?
if [[ "$MODE" != "--unit" ]]; then
    /usr/bin/time -p swift test --skip-build --no-parallel --skip "$pure_filter" || status=$?
fi
exit "$status"
