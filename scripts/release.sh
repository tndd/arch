#!/usr/bin/env bash
set -euo pipefail

# Release packaging pipeline for Arch (#86):
#   1. Reads centralized version from Resources/version.env
#   2. Builds release Arch.app via scripts/bundle_app.sh
#   3. Applies Developer ID Application signing + Hardened Runtime (when configured)
#   4. Creates a compressed UDZO DMG with /Applications shortcut
#   5. Submits to Apple Notary Service via `xcrun notarytool` & staples (when configured)
#   6. Emits SHA256SUMS.txt
#
# Usage:
#   ./scripts/release.sh                 # Full release build + DMG (+ sign/notarize if env set)
#   ./scripts/release.sh --skip-notarize # Build + sign + DMG without notarization
#   ./scripts/release.sh --dry-run       # Validate configuration and print steps only

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION_FILE="$ROOT_DIR/Resources/version.env"
ENTITLEMENTS_FILE="$ROOT_DIR/Resources/Arch.entitlements"

if [[ -f "$VERSION_FILE" ]]; then
    # shellcheck disable=SC1090
    source "$VERSION_FILE"
fi
APP_SHORT_VERSION="${APP_SHORT_VERSION:-0.4.0}"
APP_BUILD_NUMBER="${APP_BUILD_NUMBER:-8}"
APP_NAME="Arch"

SKIP_NOTARIZE=0
DRY_RUN=0
for arg in "$@"; do
    case "$arg" in
        --skip-notarize) SKIP_NOTARIZE=1 ;;
        --dry-run) DRY_RUN=1 ;;
        *)
            echo "Unknown option: $arg" >&2
            exit 2
            ;;
    esac
done

DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/${APP_NAME}.app"
DMG_NAME="${APP_NAME}-${APP_SHORT_VERSION}.dmg"
DMG_PATH="$DIST_DIR/$DMG_NAME"
CHECKSUM_PATH="$DIST_DIR/SHA256SUMS.txt"

echo "==> Arch Release Pipeline v${APP_SHORT_VERSION} (build ${APP_BUILD_NUMBER})"

if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "[dry-run] Would build $APP_BUNDLE"
    echo "[dry-run] Would create DMG at $DMG_PATH"
    echo "[dry-run] Signing identity: ${ARCH_DEVELOPER_ID_APPLICATION:-<ad-hoc/local>}"
    echo "[dry-run] Notary profile: ${ARCH_NOTARY_KEYCHAIN_PROFILE:-<not configured>}"
    exit 0
fi

# 1. Build .app bundle
"$ROOT_DIR/scripts/bundle_app.sh" release

# 2. Developer ID signing with Hardened Runtime + secure timestamp when provided
DEV_ID="${ARCH_DEVELOPER_ID_APPLICATION:-}"
if [[ -n "$DEV_ID" ]]; then
    echo "==> Signing ${APP_BUNDLE} with Developer ID (${DEV_ID}) + Hardened Runtime..."
    SIGN_ARGS=(--force --deep --options runtime --timestamp --sign "$DEV_ID")
    if [[ -f "$ENTITLEMENTS_FILE" ]]; then
        SIGN_ARGS+=(--entitlements "$ENTITLEMENTS_FILE")
    fi
    codesign "${SIGN_ARGS[@]}" "$APP_BUNDLE"
    codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
else
    echo "==> ARCH_DEVELOPER_ID_APPLICATION not set; keeping bundle_app.sh signature."
fi

# 3. Create compressed DMG with /Applications drag-install symlink
STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/arch-dmg-stage.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT

cp -R "$APP_BUNDLE" "$STAGE_DIR/${APP_NAME}.app"
ln -s /Applications "$STAGE_DIR/Applications"

rm -f "$DMG_PATH"
echo "==> Creating DMG at ${DMG_PATH}..."
hdiutil create \
    -volname "${APP_NAME} ${APP_SHORT_VERSION}" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

if [[ -n "$DEV_ID" ]]; then
    echo "==> Signing DMG..."
    codesign --force --timestamp --sign "$DEV_ID" "$DMG_PATH"
fi

# 4. Notarize & staple DMG when credentials are configured
NOTARY_PROFILE="${ARCH_NOTARY_KEYCHAIN_PROFILE:-}"
if [[ "$SKIP_NOTARIZE" -eq 0 ]]; then
    if [[ -n "$NOTARY_PROFILE" ]]; then
        echo "==> Submitting ${DMG_NAME} to Apple Notary Service (profile: ${NOTARY_PROFILE})..."
        xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
        echo "==> Stapling notarization ticket..."
        xcrun stapler staple "$DMG_PATH"
        xcrun stapler validate "$DMG_PATH"
    elif [[ -n "${APPLE_ID:-}" && -n "${APPLE_TEAM_ID:-}" && -n "${APPLE_APP_SPECIFIC_PASSWORD:-}" ]]; then
        echo "==> Submitting ${DMG_NAME} to Apple Notary Service (Apple ID env)..."
        xcrun notarytool submit "$DMG_PATH" \
            --apple-id "$APPLE_ID" \
            --team-id "$APPLE_TEAM_ID" \
            --password "$APPLE_APP_SPECIFIC_PASSWORD" \
            --wait
        echo "==> Stapling notarization ticket..."
        xcrun stapler staple "$DMG_PATH"
        xcrun stapler validate "$DMG_PATH"
    else
        echo "==> Notary credentials not set; skipping notarization (set ARCH_NOTARY_KEYCHAIN_PROFILE to enable)."
    fi
fi

# 5. Generate SHA-256 checksum
(cd "$DIST_DIR" && shasum -a 256 "$DMG_NAME" > "$CHECKSUM_PATH")
echo "==> Release artifacts ready:"
echo "    DMG:      $DMG_PATH"
echo "    Checksum: $CHECKSUM_PATH"
