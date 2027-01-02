#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION_FILE="$ROOT_DIR/Resources/version.env"
if [[ -f "$VERSION_FILE" ]]; then
    # shellcheck disable=SC1090
    source "$VERSION_FILE"
fi
APP_SHORT_VERSION="${APP_SHORT_VERSION:-0.4.0}"
APP_BUILD_NUMBER="${APP_BUILD_NUMBER:-8}"

CONFIG="${1:-release}"
INSTALL_FLAG="${2:-}"
APP_NAME="Arch"
if [[ "$INSTALL_FLAG" == "--install" || "$CONFIG" == "--install" ]]; then
    if [[ "$CONFIG" == "--install" ]]; then
        CONFIG="release"
    fi
    DIST_DIR="/Applications"
else
    DIST_DIR="$ROOT_DIR/dist"
fi
# ビルド元のコミット。インストール済みアプリがどの内容かを後から確かめられるようにする。
GIT_COMMIT="$(git -C "$ROOT_DIR" rev-parse --short HEAD 2>/dev/null || echo unknown)"
if [[ -n "$(git -C "$ROOT_DIR" status --porcelain --untracked-files=no 2>/dev/null)" ]]; then
    GIT_COMMIT="${GIT_COMMIT}-dirty"
fi

# 古いブランチからのインストールは、main に入った修正を巻き戻す (#186)。
if [[ "$DIST_DIR" == "/Applications" && "${ARCH_ALLOW_STALE_INSTALL:-0}" != "1" ]]; then
    git -C "$ROOT_DIR" fetch --quiet origin main 2>/dev/null \
        || echo "Warning: origin/main を取得できないため、手元の情報で確認します" >&2
    if git -C "$ROOT_DIR" rev-parse --verify --quiet origin/main >/dev/null \
        && ! git -C "$ROOT_DIR" merge-base --is-ancestor origin/main HEAD; then
        echo "Error: HEAD が最新の origin/main を含んでいないため、インストールを中断します。" >&2
        echo "       main を取り込んでから実行してください（意図する場合は ARCH_ALLOW_STALE_INSTALL=1）。" >&2
        exit 1
    fi
fi

APP_BUNDLE="$DIST_DIR/${APP_NAME}.app"
if [[ "$DIST_DIR" == "/Applications" ]]; then
    rm -rf "$ROOT_DIR/dist/${APP_NAME}.app"
fi
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "==> Building ${APP_NAME} (${CONFIG})..."
cd "$ROOT_DIR"
swift build -c "$CONFIG"

BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)/${APP_NAME}"
if [[ ! -x "$BIN_PATH" ]]; then
    echo "Error: Built executable not found at $BIN_PATH" >&2
    exit 1
fi

echo "==> Packaging ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/${APP_NAME}"
RESOURCE_BUNDLE="$(dirname "$BIN_PATH")/Arch_ArchCore.bundle"
if [[ -d "$RESOURCE_BUNDLE" ]]; then
    cp -R "$RESOURCE_BUNDLE" "$RESOURCES_DIR/Arch_ArchCore.bundle"
fi
if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
    cp "$ROOT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi

cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>ja</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>ja</string>
        <string>en</string>
    </array>
    <key>CFBundleExecutable</key>
    <string>Arch</string>
    <key>CFBundleIdentifier</key>
    <string>dev.arch.browser</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Arch</string>
    <key>CFBundleDisplayName</key>
    <string>Arch</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_SHORT_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${APP_BUILD_NUMBER}</string>
    <key>ArchGitCommit</key>
    <string>${GIT_COMMIT}</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSCameraUsageDescription</key>
    <string>Arch requests camera access for websites that use video conferencing or media capture.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Arch requests microphone access for websites that use voice or video calls.</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>Web site URL</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>http</string>
                <string>https</string>
            </array>
        </dict>
    </array>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>HTML Document</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.html</string>
                <string>public.xhtml</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Internet Location</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.url</string>
                <string>com.apple.web-internet-location</string>
            </array>
        </dict>
    </array>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoadsInWebContent</key>
        <true/>
    </dict>
</dict>
</plist>
PLIST

SIGN_IDENTITY="${ARCH_CODESIGN_IDENTITY:-}"
if [[ -z "$SIGN_IDENTITY" ]] && security find-identity -v -p codesigning 2>/dev/null | grep -q '"Arch Local Signing"'; then
    SIGN_IDENTITY="Arch Local Signing"
fi
if [[ -n "$SIGN_IDENTITY" ]]; then
    echo "==> Signing ${APP_BUNDLE} with '${SIGN_IDENTITY}' + Hardened Runtime..."
else
    echo "==> Ad-hoc signing ${APP_BUNDLE} + Hardened Runtime..."
fi
# Hardened Runtime は、ほかのプロセスがアプリへコードを差し込むのを防ぐ。署名に失敗したら止める。
codesign --force --deep --options runtime --entitlements "$ROOT_DIR/Resources/Arch.entitlements" \
    --sign "${SIGN_IDENTITY:--}" "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> Refreshing LaunchServices icon cache..."
touch "$APP_BUNDLE" "$CONTENTS_DIR/Info.plist" "$RESOURCES_DIR/AppIcon.icns" 2>/dev/null || true
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$LSREGISTER" ]]; then
    "$LSREGISTER" -f -R -trusted "$APP_BUNDLE" >/dev/null 2>&1 || "$LSREGISTER" -f "$APP_BUNDLE" >/dev/null 2>&1 || true
fi

echo "==> Done! Launch with:"
echo "    open \"$APP_BUNDLE\""
