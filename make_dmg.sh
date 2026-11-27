#!/bin/bash
set -euo pipefail

ROOT="/Users/marcosmondoni/.gemini/antigravity/scratch/novela-qc"
APP="$ROOT/NovelaQC.app"
BG="$ROOT/build_tmp/dmg_bg.png"
STAGING="$ROOT/dmg_staging"
RW_DMG="$ROOT/build_tmp/NovelaQC_rw.dmg"
FINAL_DMG="$ROOT/NovelaQC-v1.2.1-Universal.dmg"
VOL_NAME="Novela QC v1.2.1"

rm -rf "$STAGING" "$RW_DMG" "$FINAL_DMG"
mkdir -p "$STAGING/.background"

cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
cp "$BG" "$STAGING/.background/background.png"

# Create temporary read-write DMG
hdiutil create -srcfolder "$STAGING" -volname "$VOL_NAME" -fs HFS+ -fsargs "-c c=64,a=16,e=16" -format UDRW -size 30m "$RW_DMG"

# Mount it
MOUNT_OUT=$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")
DEV=$(echo "$MOUNT_OUT" | grep -E '/dev/disk' | head -n 1 | awk '{print $1}')
MOUNT_DIR="/Volumes/$VOL_NAME"
sleep 1

# Configure Finder window layout with background image + icon positions
osascript << EOF
tell application "Finder"
    tell disk "$VOL_NAME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 140, 800, 540}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 96
        set text size of viewOptions to 13
        set background picture of viewOptions to file ".background:background.png"
        set position of item "NovelaQC.app" of container window to {165, 195}
        set position of item "Applications" of container window to {435, 195}
        close
        open
        update without registering applications
        delay 2
        close
    end tell
end tell
EOF

sync
hdiutil detach "$DEV" -quiet || hdiutil detach "$MOUNT_DIR" -force -quiet
sleep 1

# Convert to compressed read-only DMG
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$FINAL_DMG"
rm -rf "$STAGING" "$ROOT/build_tmp"
ls -lh "$FINAL_DMG"
echo "DMG ready: $FINAL_DMG"
