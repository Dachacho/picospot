#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-release}"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST_APP="$ROOT_DIR/dist/PicoSpot.app"

if [[ "$MODE" != "debug" && "$MODE" != "release" ]]; then
    echo "Usage: $0 [debug|release]"
    exit 1
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "==> [1/3] Building Swift AppKit shell ($MODE)..."
rm -f "$ROOT_DIR/app/.build/$MODE/PicoSpot"
(cd "$ROOT_DIR/app" && swift build -c "$MODE")

echo "==> [2/3] Assembling $DIST_APP..."
rm -rf "$DIST_APP"
mkdir -p "$DIST_APP/Contents/MacOS" "$DIST_APP/Contents/Resources"
cp "$ROOT_DIR/app/.build/$MODE/PicoSpot" "$DIST_APP/Contents/MacOS/PicoSpot"
cp "$ROOT_DIR/app/Resources/Info.plist" "$DIST_APP/Contents/Info.plist"

echo "==> [3/3] Generating AppIcon.icns..."
ICONSET_DIR="$TMP_DIR/AppIcon.iconset"
ICON_SCRIPT="$TMP_DIR/make_icon.swift"
mkdir -p "$ICONSET_DIR"

cat > "$ICON_SCRIPT" <<'SWIFT'
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

func makeIcon(size: Int) -> CGImage? {
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
              data: nil,
              width: size,
              height: size,
              bitsPerComponent: 8,
              bytesPerRow: 0,
              space: colorSpace,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else { return nil }

    let scale = CGFloat(size) / 1024.0
    ctx.scaleBy(x: scale, y: scale)
    ctx.setShouldAntialias(true)

    let tileColor = CGColor(colorSpace: colorSpace, components: [0x14 / 255.0, 0x14 / 255.0, 0x14 / 255.0, 1.0])!
    let borderColor = CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.10])!
    let lightBar = CGColor(colorSpace: colorSpace, components: [0xF5 / 255.0, 0xF5 / 255.0, 0xF4 / 255.0, 1.0])!
    let accentBar = CGColor(colorSpace: colorSpace, components: [0xFF / 255.0, 0x96 / 255.0, 0x65 / 255.0, 1.0])!

    let tileRect = CGRect(x: 72, y: 72, width: 880, height: 880)
    ctx.setFillColor(tileColor)
    ctx.addPath(CGPath(roundedRect: tileRect, cornerWidth: 200, cornerHeight: 200, transform: nil))
    ctx.fillPath()

    ctx.setStrokeColor(borderColor)
    ctx.setLineWidth(10)
    ctx.addPath(CGPath(roundedRect: tileRect.insetBy(dx: 5, dy: 5), cornerWidth: 195, cornerHeight: 195, transform: nil))
    ctx.strokePath()

    let barWidth: CGFloat = 88
    let gap: CGFloat = 52
    let heights: [CGFloat] = [252, 588, 420, 210]
    let totalWidth = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * gap
    let startX = (1024 - totalWidth) / 2

    for (index, height) in heights.enumerated() {
        let x = startX + CGFloat(index) * (barWidth + gap)
        let rect = CGRect(x: x, y: 512 - height / 2, width: barWidth, height: height)
        ctx.setFillColor(index == 1 ? accentBar : lightBar)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil))
        ctx.fillPath()
    }

    return ctx.makeImage()
}

let outputDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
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

for (name, pixels) in specs {
    guard let image = makeIcon(size: pixels) else {
        fputs("Failed to render \(name)\n", stderr)
        exit(1)
    }
    let url = outputDir.appendingPathComponent(name)
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        fputs("Failed to create PNG destination for \(name)\n", stderr)
        exit(1)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        fputs("Failed to write \(name)\n", stderr)
        exit(1)
    }
}
SWIFT

swift "$ICON_SCRIPT" "$ICONSET_DIR"
iconutil -c icns "$ICONSET_DIR" -o "$DIST_APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET_DIR"

if [[ "$MODE" == "release" ]]; then
    strip -x "$DIST_APP/Contents/MacOS/PicoSpot" || true
fi

# Ad-hoc sign so macOS MediaPlayer APIs work locally
codesign --force --deep --sign - "$DIST_APP"

BUNDLE_KB=$(du -sk "$DIST_APP" | awk '{print $1}')
BINARY_KB=$(du -sk "$DIST_APP/Contents/MacOS/PicoSpot" | awk '{print $1}')
BUNDLE_SIZE=$(awk -v kb="$BUNDLE_KB" 'BEGIN { printf "%.1f MB", kb / 1024 }')
BINARY_SIZE=$(awk -v kb="$BINARY_KB" 'BEGIN { printf "%.1f MB", kb / 1024 }')
echo "==> Bundle size: $BUNDLE_SIZE (binary $BINARY_SIZE)"

echo "==> Done! Built $DIST_APP"
