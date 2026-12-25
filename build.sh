#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

APP_NAME="DigitalPaperController"
APP_BUNDLE="$SCRIPT_DIR/${APP_NAME}.app"

echo "==> 1. Compiling ${APP_NAME} (Release)..."
swift build --disable-sandbox -c release

BIN_PATH="$SCRIPT_DIR/.build/release/${APP_NAME}"
if [[ ! -x "$BIN_PATH" ]]; then
  echo "Error: compiled binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> 2. Packaging ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
chmod +x "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
printf "APPL????" > "$APP_BUNDLE/Contents/PkgInfo"

cat > "$APP_BUNDLE/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>Digital Paper 翻页控制器</string>
    <key>CFBundleExecutable</key>
    <string>DigitalPaperController</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.DigitalPaperController</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>DigitalPaperController</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key>
        <true/>
    </dict>
</dict>
</plist>
PLIST

echo "==> 3. Generating macOS AppIcon.icns..."
ICON_SWIFT="$SCRIPT_DIR/.build/gen_icon.swift"
cat > "$ICON_SWIFT" << 'SWIFT_ICON'
import AppKit
import Foundation

func renderPNG(px: Int) -> Data {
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
    rep.size = NSSize(width: px, height: px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)

    let pad = s * 0.08
    let bgRect = NSRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: s * 0.22, yRadius: s * 0.22)
    let grad = NSGradient(colors: [
        NSColor(calibratedRed: 0.13, green: 0.17, blue: 0.24, alpha: 1.0),
        NSColor(calibratedRed: 0.22, green: 0.30, blue: 0.42, alpha: 1.0)
    ])!
    grad.draw(in: bgPath, angle: 90)

    let paperW = s * 0.50
    let paperH = s * 0.64
    let paperRect = NSRect(x: (s - paperW) / 2, y: (s - paperH) / 2, width: paperW, height: paperH)
    let paperPath = NSBezierPath(roundedRect: paperRect, xRadius: s * 0.05, yRadius: s * 0.05)
    NSColor(calibratedRed: 0.96, green: 0.96, blue: 0.94, alpha: 1.0).setFill()
    paperPath.fill()

    NSColor(calibratedRed: 0.68, green: 0.71, blue: 0.75, alpha: 1.0).setFill()
    for i in 0..<4 {
        let lineW = (i == 3) ? paperW * 0.45 : paperW * 0.68
        let lineH = max(1.0, s * 0.032)
        let lineY = paperRect.maxY - s * 0.14 - CGFloat(i) * (s * 0.095)
        let lineRect = NSRect(x: paperRect.minX + paperW * 0.16, y: lineY, width: lineW, height: lineH)
        NSBezierPath(roundedRect: lineRect, xRadius: lineH / 2, yRadius: lineH / 2).fill()
    }

    let badgeSize = s * 0.30
    let badgeRect = NSRect(x: paperRect.maxX - badgeSize * 0.55, y: paperRect.minY - badgeSize * 0.25, width: badgeSize, height: badgeSize)
    let badgePath = NSBezierPath(ovalIn: badgeRect)
    NSColor(calibratedRed: 0.15, green: 0.52, blue: 0.98, alpha: 1.0).setFill()
    badgePath.fill()

    let chev = NSBezierPath()
    let cx = badgeRect.midX
    let cy = badgeRect.midY
    let r = badgeSize * 0.22
    chev.move(to: NSPoint(x: cx - r * 0.45, y: cy + r))
    chev.line(to: NSPoint(x: cx + r * 0.65, y: cy))
    chev.line(to: NSPoint(x: cx - r * 0.45, y: cy - r))
    chev.lineWidth = max(1.5, s * 0.038)
    chev.lineCapStyle = .round
    chev.lineJoinStyle = .round
    NSColor.white.setStroke()
    chev.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

func u32be(_ v: UInt32) -> Data {
    var be = v.bigEndian
    return Data(bytes: &be, count: 4)
}

let chunks: [(String, Int)] = [
    ("ic07", 128),
    ("ic08", 256),
    ("ic09", 512),
    ("ic10", 1024),
]

var body = Data()
for (tag, px) in chunks {
    let png = renderPNG(px: px)
    body.append(tag.data(using: .ascii)!)
    body.append(u32be(UInt32(png.count + 8)))
    body.append(png)
}

var icns = Data()
icns.append("icns".data(using: .ascii)!)
icns.append(u32be(UInt32(body.count + 8)))
icns.append(body)

try icns.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
SWIFT_ICON

swift "$ICON_SWIFT" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
rm -f "$ICON_SWIFT"

echo "==> 4. Signing ${APP_BUNDLE}..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> Build succeeded: $APP_BUNDLE"
