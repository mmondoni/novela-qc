#!/bin/bash
set -euo pipefail

ROOT="/Users/marcosmondoni/.gemini/antigravity/scratch/novela-qc"
SRC="$ROOT/app"
APP="$ROOT/NovelaQC.app"
ICON_TMP="$ROOT/icon_build"

rm -rf "$APP" "$ICON_TMP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$ICON_TMP"

# 1. Generate macOS AppIcon.icns + logo.png
swiftc -O -suppress-warnings "$ROOT/make_icon.swift" -o "$ICON_TMP/make_icon" -framework CoreGraphics -framework CoreText -framework ImageIO -framework UniformTypeIdentifiers
"$ICON_TMP/make_icon" "$ICON_TMP"
cp "$ICON_TMP/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$ICON_TMP/logo.png" "$APP/Contents/Resources/logo.png"

# 2. Info.plist (v1.1 with AppIcon)
cat > "$APP/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>pt_BR</string>
    <key>CFBundleExecutable</key>
    <string>NovelaQC</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.marcosmondoni.novelaqc</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Novela QC</string>
    <key>CFBundleDisplayName</key>
    <string>Novela QC</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.1</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.video</string>
</dict>
</plist>
EOF

# 3. Compile standalone SwiftUI + PDFKit binary
swiftc -O -suppress-warnings \
    -parse-as-library \
    "$SRC/QCEngine.swift" \
    "$SRC/ReportGenerator.swift" \
    "$SRC/NovelaQCApp.swift" \
    -o "$APP/Contents/MacOS/NovelaQC" \
    -framework SwiftUI \
    -framework AppKit \
    -framework PDFKit \
    -framework AVFoundation \
    -framework CoreImage \
    -framework CoreGraphics \
    -framework CoreText \
    -framework Vision \
    -framework UniformTypeIdentifiers

codesign --force --deep --sign - "$APP" 2>/dev/null || true
rm -rf "$ICON_TMP"
echo "Built standalone app v1.1: $APP"
