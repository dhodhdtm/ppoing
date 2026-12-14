#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
WORKSPACE_ROOT="$(cd "$ROOT_DIR/../.." && pwd)"
APP_NAME="QuickAsk"
DIST_DIR="$ROOT_DIR/dist"
ARCH="$(uname -m)"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT_DIR/Resources/Info.plist")"

echo "==> Packaging ${APP_NAME} v${VERSION} (${ARCH})..."

if [[ -f "$WORKSPACE_ROOT/.swift-format" ]]; then
    echo "==> Running swift-format lint..."
    xcrun swift-format lint --configuration "$WORKSPACE_ROOT/.swift-format" -r "$ROOT_DIR/Sources"
fi

echo "==> Running build.sh --test..."
bash "$ROOT_DIR/build.sh" --test

STAGE_DIR="$(mktemp -d)"
DMG_SRC="$STAGE_DIR/dmg-root"
trap 'rm -rf "$STAGE_DIR"' EXIT
mkdir -p "$DMG_SRC" "$DIST_DIR"

ditto --norsrc "$ROOT_DIR/build/${APP_NAME}.app" "$DMG_SRC/${APP_NAME}.app"
xattr -cr "$DMG_SRC/${APP_NAME}.app" 2>/dev/null || true

# Optional: Sign with Apple Developer ID & notarize when credentials are configured.
if [[ -n "${DEVELOPER_ID:-}" ]]; then
    echo "==> Signing with Developer ID: $DEVELOPER_ID"
    codesign --force --deep --options runtime --timestamp \
        --sign "$DEVELOPER_ID" \
        "$DMG_SRC/${APP_NAME}.app"
fi

codesign --verify --deep --strict "$DMG_SRC/${APP_NAME}.app"

ln -s /Applications "$DMG_SRC/Applications"

DMG_NAME="${APP_NAME}-v${VERSION}-${ARCH}.dmg"
ZIP_NAME="${APP_NAME}-v${VERSION}-${ARCH}.zip"
DMG_PATH="$DIST_DIR/$DMG_NAME"
ZIP_PATH="$DIST_DIR/$ZIP_NAME"

rm -f "$DMG_PATH" "$ZIP_PATH"

echo "==> Creating DMG: $DMG_NAME"
hdiutil create \
    -volname "${APP_NAME} ${VERSION}" \
    -srcfolder "$DMG_SRC" \
    -ov \
    -format UDZO \
    "$DMG_PATH" >/dev/null

echo "==> Creating ZIP: $ZIP_NAME"
ditto -c -k --sequesterRsrc --keepParent "$DMG_SRC/${APP_NAME}.app" "$ZIP_PATH"

if [[ -n "${DEVELOPER_ID:-}" && -n "${NOTARY_PROFILE:-}" ]]; then
    echo "==> Submitting DMG for Apple Notarization ($NOTARY_PROFILE)..."
    xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG_PATH"
fi

echo "==> Generating SHA256SUMS.txt..."
(
    cd "$DIST_DIR"
    shasum -a 256 "$DMG_NAME" "$ZIP_NAME" > SHA256SUMS.txt
)

echo ""
echo "==> Release artifacts ready in: $DIST_DIR"
ls -lh "$DMG_PATH" "$ZIP_PATH" "$DIST_DIR/SHA256SUMS.txt"
cat "$DIST_DIR/SHA256SUMS.txt"
