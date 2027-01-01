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

# 直列グループのうち時間のかかるスイートを、別プロセスに切り出すための分け方。
# 直列グループは CPU より WebKit とタイマーの待ちが大半なので、プロセスを分けると縮む。
# どれにも当たらないスイート（新しく足したものを含む）は rest がまとめて実行する。
# クリップボードやキーウィンドウを触るスイートは同時に走らせられないので、切り出さず rest に置く。
color_suites='PageColorFrameTests|DarkColorTests|LightColorTests|DarkModeRenderingTests'
tab_suites='FavoriteWarmupTests|ManagedWebTabTests|YouTubeLayoutAuditTests'
adblock_suites='AdBlockRuleStoreTests|AdBlockBundledRulesTests'

# プロセス分割は、テストの実行ファイルを SwiftPM を通さず直接起動して行う（`swift test` は
# .build を排他ロックするので同時に走らない）。Command Line Tools 以外の環境（CI の Xcode を含む）、
# または `ARCH_TEST_SHARDS=0` のときは、従来どおり `swift test` で順番に実行する。
helper=""
if [[ "${ARCH_TEST_SHARDS:-1}" != "0" && -z "${CI:-}" && "$(xcode-select -p 2>/dev/null)" == */CommandLineTools ]]; then
    candidate="$(xcode-select -p)/usr/libexec/swift/pm/swiftpm-testing-helper"
    [[ -x "$candidate" ]] && helper="$candidate"
fi

status=0
if [[ -z "$helper" ]]; then
    # 同じビルド済みバイナリを使う。SwiftPM のロックを避けるためグループ同士は順番に実行する。
    /usr/bin/time -p swift test --skip-build --parallel --filter "$pure_filter" || status=$?
    if [[ "$MODE" != "--unit" ]]; then
        /usr/bin/time -p swift test --skip-build --no-parallel --skip "$pure_filter" || status=$?
    fi
    exit "$status"
fi

bin="$(swift build --show-bin-path)/ArchPackageTests.xctest/Contents/MacOS/ArchPackageTests"
if [[ ! -x "$bin" ]]; then
    echo "テストがビルドされていません。先に swift build --build-tests を実行してください。" >&2
    exit 1
fi
log_dir=".build/test-logs"
rm -rf "$log_dir"
mkdir -p "$log_dir"

names=()
pids=()
start() {
    local name="$1"
    shift
    "$helper" --test-bundle-path "$bin" "$@" "$bin" --testing-library swift-testing \
        >"$log_dir/$name.log" 2>&1 &
    names+=("$name")
    pids+=($!)
}
# 中断されたときに、裏で走っているテストを残さない。
trap 'kill "${pids[@]}" 2>/dev/null || true' INT TERM

start pure --parallel --filter "$pure_filter"
if [[ "$MODE" != "--unit" ]]; then
    start color --no-parallel --filter "^ArchCoreTests\.(${color_suites})/"
    start tabs --no-parallel --filter "^ArchCoreTests\.(${tab_suites})/"
    start adblock --no-parallel --filter "^ArchCoreTests\.(${adblock_suites})/"
    start rest --no-parallel --skip "^ArchCoreTests\.(${pure_suites}|${color_suites}|${tab_suites}|${adblock_suites})/"
fi

for i in "${!pids[@]}"; do
    name="${names[$i]}"
    log="$log_dir/$name.log"
    code=0
    wait "${pids[$i]}" || code=$?
    summary="$(grep -E 'Test run with [1-9][0-9]* tests?' "$log" | tail -1 || true)"
    # 要約の行が無いのは、異常終了か、1 件も実行されなかったとき。成功扱いにしない。
    if [[ "$code" -ne 0 || -z "$summary" ]]; then
        echo "===== ${name}: 失敗 (exit ${code}) ====="
        cat "$log"
        status=1
    else
        echo "${name}: ${summary}"
    fi
done
echo "テストのログ: ${log_dir}/"
exit "$status"
