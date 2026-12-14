#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
WORKSPACE_ROOT="$(cd "$ROOT_DIR/../.." && pwd)"
APP_NAME="Ppoing"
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

# Ensure open-source dmgbuild (al45tair/dmgbuild) is available in a local cache venv
DMGBUILD_VENV="$HOME/.cache/daily-tools/dmgbuild-venv"
if [[ ! -x "$DMGBUILD_VENV/bin/dmgbuild" ]]; then
    echo "==> Installing dmgbuild into $DMGBUILD_VENV..."
    mkdir -p "$(dirname "$DMGBUILD_VENV")"
    python3 -m venv "$DMGBUILD_VENV"
    "$DMGBUILD_VENV/bin/pip" install --quiet --upgrade pip dmgbuild
fi

STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT
mkdir -p "$DIST_DIR"

STAGED_APP="$STAGE_DIR/${APP_NAME}.app"
ditto --norsrc "$ROOT_DIR/build/${APP_NAME}.app" "$STAGED_APP"
xattr -cr "$STAGED_APP" 2>/dev/null || true

# Optional: Sign with Apple Developer ID & notarize when credentials are configured.
if [[ -n "${DEVELOPER_ID:-}" ]]; then
    echo "==> Signing with Developer ID: $DEVELOPER_ID"
    codesign --force --deep --options runtime --timestamp \
        --sign "$DEVELOPER_ID" \
        "$STAGED_APP"
fi

codesign --verify --deep --strict "$STAGED_APP"

# Render crisp 600x360 Retina-ready macOS drag-to-Applications DMG background image.
BG_PNG="$STAGE_DIR/dmg-bg.png"
BG_SWIFT="$STAGE_DIR/render_dmg_bg.swift"
cat > "$BG_SWIFT" <<'EOF'
import AppKit
import CoreGraphics
import Foundation

let outPath = CommandLine.arguments[1]
let appName = CommandLine.arguments[2]
let w = 600
let h = 360
let cs = CGColorSpaceCreateDeviceRGB()
let ctx = CGContext(
    data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
)!
let colors = [
    CGColor(red: 0.96, green: 0.97, blue: 0.99, alpha: 1),
    CGColor(red: 0.90, green: 0.93, blue: 0.98, alpha: 1),
] as CFArray
let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: CGFloat(h)), end: CGPoint(x: 0, y: 0), options: [])

ctx.saveGState()
ctx.translateBy(x: 0, y: CGFloat(h))
ctx.scaleBy(x: 1, y: -1)
let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = nsCtx

// Clean centered arrow pointing from App (left) to Applications (right)
if let arrowIcon = NSImage(systemSymbolName: "arrow.right", accessibilityDescription: nil) {
    let cfg = NSImage.SymbolConfiguration(pointSize: 34, weight: .regular)
    let configured = arrowIcon.withSymbolConfiguration(cfg) ?? arrowIcon
    let tinted = NSImage(size: NSSize(width: 44, height: 44), flipped: true) { r in
        configured.draw(in: r)
        NSColor(calibratedRed: 0.32, green: 0.40, blue: 0.56, alpha: 0.55).set()
        r.fill(using: .sourceAtop)
        return true
    }
    tinted.draw(in: NSRect(x: (CGFloat(w) - 44) / 2, y: 146, width: 44, height: 44))
}

let hintAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 13.5, weight: .medium),
    .foregroundColor: NSColor(calibratedRed: 0.28, green: 0.34, blue: 0.46, alpha: 0.85),
]
let hint = "Drag \(appName) into Applications to install" as NSString
let hintSize = hint.size(withAttributes: hintAttrs)
hint.draw(at: NSPoint(x: (CGFloat(w) - hintSize.width) / 2, y: 306), withAttributes: hintAttrs)

NSGraphicsContext.restoreGraphicsState()
ctx.restoreGState()

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: outPath))
EOF

swift "$BG_SWIFT" "$BG_PNG" "$APP_NAME"

SETTINGS_PY="$STAGE_DIR/dmg_settings.py"
cat > "$SETTINGS_PY" <<EOF
format = "UDZO"
files = ["${STAGED_APP}"]
symlinks = {"Applications": "/Applications"}
background = "${BG_PNG}"
window_rect = ((240, 160), (600, 360))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
icon_size = 112
text_size = 13
icon_locations = {
    "${APP_NAME}.app": (160, 168),
    "Applications": (440, 168),
}
EOF

DMG_NAME="${APP_NAME}-v${VERSION}-${ARCH}.dmg"
ZIP_NAME="${APP_NAME}-v${VERSION}-${ARCH}.zip"
DMG_PATH="$DIST_DIR/$DMG_NAME"
ZIP_PATH="$DIST_DIR/$ZIP_NAME"

rm -f "$DMG_PATH" "$ZIP_PATH"

echo "==> Building drag-to-Applications DMG with dmgbuild: $DMG_NAME"
"$DMGBUILD_VENV/bin/dmgbuild" -s "$SETTINGS_PY" "${APP_NAME}" "$DMG_PATH"

echo "==> Creating ZIP: $ZIP_NAME"
ditto -c -k --sequesterRsrc --keepParent "$STAGED_APP" "$ZIP_PATH"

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
