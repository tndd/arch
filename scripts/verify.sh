#!/usr/bin/env bash
set -euo pipefail

# Arch ローカル検証スクリプト
# GitHub Actions の macOS ランナー待ちを避け、ローカルで日常の品質チェックを高速に完結させる。
#
# 使い方:
#   ./scripts/verify.sh                 # デフォルト: fast（ビルド + Pure並列 + Integration直列 + Python）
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

usage() {
    sed -n '3,19p' "$0" | sed 's/^# \{0,1\}//'
}

for arg in "$@"; do
    case "$arg" in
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
            echo "Unknown option: $arg" >&2
            usage >&2
            exit 2
            ;;
    esac
done

START_SECONDS=$SECONDS

echo "==> [Arch Local Verify] mode=${MODE} release=${RUN_RELEASE} install=${INSTALL_APP}"

if [[ "$SKIP_BUILD" -eq 0 ]]; then
    echo "==> Building Swift test targets..."
    swift build --build-tests --disable-index-store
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
