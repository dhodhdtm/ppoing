#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
WORKSPACE_ROOT="$(cd "$ROOT_DIR/../.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
APP_NAME="Ppoing"
BUNDLE_ID="com.local.Ppoing"
CERT_NAME="DailyTools Local Signing"

# Stage & sign inside a clean local temp directory outside iCloud Desktop so macOS FileProvider
# never injects FinderInfo/xattr detritus during codesign.
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT
APP_BUNDLE="$STAGE_DIR/${APP_NAME}.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$BUILD_DIR"

echo "==> Compiling ${APP_NAME}.app..."
swiftc -O \
    -target "$(uname -m)-apple-macosx14.0" \
    -framework AppKit \
    -framework Carbon \
    -framework QuartzCore \
    -framework Security \
    -framework ServiceManagement \
    -framework SwiftUI \
    "$ROOT_DIR/Sources/KeyCodeMap.swift" \
    "$ROOT_DIR/Sources/KeychainStore.swift" \
    "$ROOT_DIR/Sources/GeminiClient.swift" \
    "$ROOT_DIR/Sources/QuickAskConfig.swift" \
    "$ROOT_DIR/Sources/AgyStreamParser.swift" \
    "$ROOT_DIR/Sources/AgyClient.swift" \
    "$ROOT_DIR/Sources/CLIEngine.swift" \
    "$ROOT_DIR/Sources/HotKeyEngine.swift" \
    "$ROOT_DIR/Sources/QuickAskViewModel.swift" \
    "$ROOT_DIR/Sources/QuickAskPanelView.swift" \
    "$ROOT_DIR/Sources/QuickAskPanelController.swift" \
    "$ROOT_DIR/Sources/OnboardingWindowController.swift" \
    "$ROOT_DIR/Sources/SettingsWindowController.swift" \
    "$ROOT_DIR/Sources/AppDelegate.swift" \
    "$ROOT_DIR/Sources/main.swift" \
    -o "$MACOS_DIR/$APP_NAME"

cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
if [[ -x "$WORKSPACE_ROOT/scripts/generate_app_icon.sh" ]]; then
    "$WORKSPACE_ROOT/scripts/generate_app_icon.sh" \
        "$RESOURCES_DIR/AppIcon.icns" "bubble.left.fill" "#38BDF8" "#6366F1" 0.48
fi

# Strip macOS Finder/iCloud extended attributes so codesign never fails on Desktop/iCloud folders.
xattr -cr "$APP_BUNDLE" 2>/dev/null || true

# Sign with persistent local certificate so Designated Requirement stays constant across rebuilds.
if [[ -x "$WORKSPACE_ROOT/scripts/ensure_signing_cert.sh" ]]; then
    "$WORKSPACE_ROOT/scripts/ensure_signing_cert.sh" "$CERT_NAME" >/dev/null
fi

CERT_SHA="$(security find-identity -p codesigning "$HOME/Library/Keychains/login.keychain-db" 2>/dev/null \
    | grep "\"$CERT_NAME\"" | head -n 1 | awk '{print $2}')"

if [[ -n "$CERT_SHA" ]]; then
    echo "==> Code signing ${APP_NAME}.app with persistent certificate ($CERT_NAME)..."
    codesign --force --deep \
        --sign "$CERT_SHA" \
        -r="designated => identifier \"$BUNDLE_ID\" and certificate leaf = H\"$CERT_SHA\"" \
        "$APP_BUNDLE"
else
    echo "==> Warning: Persistent certificate not found; falling back to ad-hoc signing."
    codesign --force --deep --sign - "$APP_BUNDLE"
fi

rm -rf "$BUILD_DIR/${APP_NAME}.app"
ditto --norsrc "$APP_BUNDLE" "$BUILD_DIR/${APP_NAME}.app"
echo "==> Built: $BUILD_DIR/${APP_NAME}.app"

if [[ "${1:-}" == "--test" || "${2:-}" == "--test" ]]; then
    echo "==> Compiling & running QuickAskTests..."
    swiftc -O \
        -target "$(uname -m)-apple-macosx14.0" \
        -framework AppKit \
        -framework Carbon \
        -framework Foundation \
        -framework Security \
        "$ROOT_DIR/Sources/KeyCodeMap.swift" \
        "$ROOT_DIR/Sources/KeychainStore.swift" \
        "$ROOT_DIR/Sources/GeminiClient.swift" \
        "$ROOT_DIR/Sources/QuickAskConfig.swift" \
        "$ROOT_DIR/Sources/AgyStreamParser.swift" \
        "$ROOT_DIR/Sources/AgyClient.swift" \
        "$ROOT_DIR/Sources/CLIEngine.swift" \
        "$ROOT_DIR/Sources/QuickAskViewModel.swift" \
        "$ROOT_DIR/Tests/QuickAskTests.swift" \
        -o "$BUILD_DIR/QuickAskTests"
    "$BUILD_DIR/QuickAskTests"
fi

if [[ "${1:-}" == "--install" || "${2:-}" == "--install" ]]; then
    echo "==> Stopping running ${APP_NAME} (or legacy Bloop/QuickAsk) if any..."
    pkill -x "$APP_NAME" 2>/dev/null || true
    pkill -x "Bloop" 2>/dev/null || true
    pkill -x "QuickAsk" 2>/dev/null || true
    sleep 0.3
    echo "==> Installing to /Applications/${APP_NAME}.app..."
    rm -rf "/Applications/${APP_NAME}.app"
    ditto --norsrc "$APP_BUNDLE" "/Applications/${APP_NAME}.app"
    xattr -cr "/Applications/${APP_NAME}.app" 2>/dev/null || true
    echo "==> Installed: /Applications/${APP_NAME}.app"
fi
