#!/usr/bin/env bash
set -euo pipefail

# Arch ローカル検証スクリプト
# GitHub Actions の macOS ランナー待ちを避け、ローカルで日常の品質チェックを高速に完結させる。
#
# 使い方:
#   ./scripts/verify.sh                 # デフォルト: fast（ビルド + Pure並列 + Integration直列 + Python）
#   ./scripts/verify.sh --only <名前>   # 作業中の確認: 名前（正規表現）に当たるテストだけ
#   ./scripts/verify.sh --unit          # 超高速: Pure ユニットテストのみ（並列）+ Python
#   ./scripts/verify.sh --fast          # 日常検証: Heavy テストを除いた全テスト + Python
#   ./scripts/verify.sh --full          # 完全検証: Heavy（15万件 AdBlock / YouTube監査）含む全テスト + Python
#   ./scripts/verify.sh --release       # --full に加えて release .app バンドルをビルド
#   ./scripts/verify.sh --install       # --release 相当 + /Applications/Arch.app へ直接インストール
#
# 追加オプション:
#   --skip-build                        # テストバイナリの再ビルドを省略（直前にビルド済みの場合）
#   --skip-python                       # Python テスト（uv run pytest）を省略
#   -h, --help                          # ヘルプ表示

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

MODE="fast"
MODE_EXPLICIT=0
RUN_RELEASE=0
INSTALL_APP=0
SKIP_BUILD=0
SKIP_PYTHON=0
ONLY=""

usage() {
    sed -n '3,20p' "$0" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --only)
            if [[ $# -lt 2 || -z "$2" ]]; then
                echo "--only にはテスト名かスイート名を指定してください" >&2
                exit 2
            fi
            ONLY="$2"
            shift
            ;;
        --unit)
            MODE="unit"
            MODE_EXPLICIT=1
            ;;
        --fast)
            MODE="fast"
            MODE_EXPLICIT=1
            ;;
        --full)
            MODE="full"
            MODE_EXPLICIT=1
            ;;
        --release)
            if [[ "$MODE_EXPLICIT" -eq 0 ]]; then
                MODE="full"
            fi
            RUN_RELEASE=1
            ;;
        --install)
            if [[ "$MODE_EXPLICIT" -eq 0 ]]; then
                MODE="full"
            fi
            RUN_RELEASE=1
            INSTALL_APP=1
            ;;
        --skip-build) SKIP_BUILD=1 ;;
        --skip-python) SKIP_PYTHON=1 ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
    shift
done

if [[ -n "$ONLY" && ( "$MODE_EXPLICIT" -eq 1 || "$RUN_RELEASE" -eq 1 ) ]]; then
    echo "--only は --unit / --fast / --full / --release / --install と併用できません" >&2
    exit 2
fi

START_SECONDS=$SECONDS

echo "==> [Arch Local Verify] mode=${MODE} release=${RUN_RELEASE} install=${INSTALL_APP}"

if [[ "$SKIP_BUILD" -eq 0 ]]; then
    echo "==> Building Swift test targets..."
    swift build --build-tests --disable-index-store
fi

if [[ -n "$ONLY" ]]; then
    echo "==> Running Swift tests matching '${ONLY}'..."
    log=".build/test-only.log"
    swift test --skip-build --no-parallel --filter "$ONLY" 2>&1 | tee "$log"
    if ! grep -qE 'Test run with [1-9][0-9]* tests?' "$log"; then
        echo "'${ONLY}' に当たるテストがありません。" >&2
        exit 1
    fi
    echo "==> [Arch Local Verify] PASSED in $((SECONDS - START_SECONDS))s (一部のテストのみ。仕上げは verify.sh で全体を確認)"
    exit 0
fi

echo "==> Running Swift tests (${MODE})..."
"$ROOT_DIR/scripts/run_ci_tests.sh" "--${MODE}"

if [[ "$SKIP_PYTHON" -eq 0 ]]; then
    if command -v uv >/dev/null 2>&1; then
        echo "==> Running Python script tests..."
        uv run pytest
    else
        echo "==> Skipping Python tests (uv not found)."
    fi
fi

if [[ "$RUN_RELEASE" -eq 1 ]]; then
    if [[ "$INSTALL_APP" -eq 1 ]]; then
        echo "==> Building and installing /Applications/Arch.app..."
        "$ROOT_DIR/scripts/bundle_app.sh" release --install
    else
        echo "==> Building release bundle (dist/Arch.app)..."
        "$ROOT_DIR/scripts/bundle_app.sh" release
    fi
fi

ELAPSED=$((SECONDS - START_SECONDS))
echo "==> [Arch Local Verify] PASSED in ${ELAPSED}s"
