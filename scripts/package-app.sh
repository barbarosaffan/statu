#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Statu"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"

# Never silently change the identity used by macOS Accessibility.
IDENTITY="${STATU_SIGNING_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
    IDENTITY="$(security find-identity -v -p codesigning | awk '/"Apple Development:/ { print $2 }')"
    if [[ -z "$IDENTITY" || "$IDENTITY" == *$'\n'* ]]; then
        echo "Set STATU_SIGNING_IDENTITY to one Apple Development certificate SHA-1, or - for an explicit ad-hoc build." >&2
        exit 1
    fi
fi

echo "Building $APP_NAME (release)..."
cd "$ROOT_DIR"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/$APP_NAME"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Release binary not found at $BIN_PATH" >&2
    exit 1
fi

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>Statu</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>dev.statu.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Statu</string>
    <key>CFBundleDisplayName</key>
    <string>Statu</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>27.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticTermination</key>
    <false/>
</dict>
</plist>
PLIST

# Generate AppIcon.icns natively via CoreGraphics + iconutil
ICONSET_DIR="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"

swift - "$ICONSET_DIR" <<'SWIFT'
import AppKit
import Foundation

let outDir = CommandLine.arguments[1]
let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

func renderIcon(px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext

    let inset = s * 0.08
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let corner = rect.width * 0.225
    let bgPath = NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner)

    cg.saveGState()
    bgPath.addClip()
    let bgGrad = NSGradient(
        starting: NSColor(srgbRed: 0.14, green: 0.16, blue: 0.19, alpha: 1),
        ending: NSColor(srgbRed: 0.07, green: 0.09, blue: 0.11, alpha: 1)
    )!
    bgGrad.draw(in: rect, angle: -90)

    // Subtle radial emerald glow behind center pulse
    let center = CGPoint(x: s / 2, y: s / 2)
    let glowColors = [
        NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 0.32).cgColor,
        NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 0.0).cgColor
    ] as CFArray
    if let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: glowColors, locations: [0, 1]) {
        cg.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: rect.width * 0.48, options: [])
    }
    cg.restoreGState()

    // Subtle inner rim highlight
    NSColor.white.withAlphaComponent(0.12).setStroke()
    bgPath.lineWidth = max(1, s * 0.012)
    bgPath.stroke()

    let emerald = NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 1)

    // Outer concentric ring
    let outerR = rect.width * 0.30
    let outerPath = NSBezierPath(ovalIn: CGRect(x: center.x - outerR, y: center.y - outerR, width: outerR * 2, height: outerR * 2))
    emerald.withAlphaComponent(0.35).setStroke()
    outerPath.lineWidth = max(1.2, s * 0.036)
    outerPath.stroke()

    // Inner luminous core
    let coreR = rect.width * 0.165
    let coreRect = CGRect(x: center.x - coreR, y: center.y - coreR, width: coreR * 2, height: coreR * 2)
    let coreGrad = NSGradient(
        starting: NSColor(srgbRed: 0.34, green: 0.92, blue: 0.48, alpha: 1),
        ending: NSColor(srgbRed: 0.15, green: 0.74, blue: 0.30, alpha: 1)
    )!
    coreGrad.draw(in: NSBezierPath(ovalIn: coreRect), angle: -90)

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in specs {
    let data = renderIcon(px: px)
    try data.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(name))
}
SWIFT

iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"
rm -rf "$(dirname "$ICONSET_DIR")"

codesign --force --sign "$IDENTITY" "$APP_BUNDLE"
codesign --verify --strict --verbose=2 "$APP_BUNDLE"
codesign -dr - "$APP_BUNDLE"

echo "Packaged: $APP_BUNDLE"
du -sh "$APP_BUNDLE"
