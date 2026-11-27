#!/bin/bash
set -euo pipefail

ROOT="/Users/marcosmondoni/.gemini/antigravity/scratch/novela-qc"
SRC="$ROOT/app"
APP="$ROOT/NovelaQC.app"
BUILD_TMP="$ROOT/build_tmp"
DMG_FINAL="$ROOT/NovelaQC-v1.1-Universal.dmg"

rm -rf "$APP" "$BUILD_TMP" "$DMG_FINAL"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$BUILD_TMP"

# 1. Generate macOS AppIcon.icns + logo.png + DMG background
swiftc -O -suppress-warnings "$ROOT/make_icon.swift" -o "$BUILD_TMP/make_icon" -framework CoreGraphics -framework CoreText -framework ImageIO -framework UniformTypeIdentifiers
"$BUILD_TMP/make_icon" "$BUILD_TMP"
cp "$BUILD_TMP/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$BUILD_TMP/logo.png" "$APP/Contents/Resources/logo.png"

swiftc -O -suppress-warnings "$ROOT/make_dmg_bg.swift" -o "$BUILD_TMP/make_dmg_bg" -framework CoreGraphics -framework CoreText -framework ImageIO -framework UniformTypeIdentifiers
"$BUILD_TMP/make_dmg_bg" "$BUILD_TMP/dmg_bg.png"

# 2. Info.plist (v1.1 Universal, macOS 13.0+)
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
    <string>1.2.1</string>
    <key>CFBundleVersion</key>
    <string>5</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.video</string>
</dict>
</plist>
EOF

# 3. Compile Universal Binary (arm64 + x86_64 targeting macOS 13.0)
SWIFT_FILES=(
    "$SRC/AIAuditor.swift"
    "$SRC/QCEngine.swift"
    "$SRC/ReportGenerator.swift"
    "$SRC/NovelaQCApp.swift"
)
FRAMEWORKS=(
    -framework SwiftUI
    -framework AppKit
    -framework PDFKit
    -framework AVFoundation
    -framework CoreImage
    -framework CoreGraphics
    -framework CoreText
    -framework Vision
    -framework UniformTypeIdentifiers
)

echo "Compiling arm64 (macOS 13.0+)..."
swiftc -O -suppress-warnings -parse-as-library -target arm64-apple-macos13.0 "${SWIFT_FILES[@]}" -o "$BUILD_TMP/NovelaQC_arm64" "${FRAMEWORKS[@]}"

echo "Compiling x86_64 (macOS 13.0+)..."
swiftc -O -suppress-warnings -parse-as-library -target x86_64-apple-macos13.0 "${SWIFT_FILES[@]}" -o "$BUILD_TMP/NovelaQC_x86_64" "${FRAMEWORKS[@]}"

echo "Creating Universal Binary with lipo..."
lipo -create "$BUILD_TMP/NovelaQC_arm64" "$BUILD_TMP/NovelaQC_x86_64" -output "$APP/Contents/MacOS/NovelaQC"
codesign --force --deep --sign - "$APP" 2>/dev/null || true

file "$APP/Contents/MacOS/NovelaQC"
echo "Universal NovelaQC.app built successfully!"
