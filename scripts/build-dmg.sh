#!/bin/zsh
# Builds a universal macOS drag-and-drop .dmg installer + .zip archive + SHA256SUMS.txt
# under build.noindex/ without modifying the user's installed ~/Applications bundle.
set -euo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"

VOL_NAME="Prompt Optimizer Model Bar"
APP_NAME="Codex Model Bar.app"
OUT="${CODEX_MODEL_BAR_BUILD_ROOT:-$ROOT}/build.noindex"
STAGING="$OUT/dmg-staging"
BG_DIR="$OUT/dmg-bg"
# Finder records the writable image's path in the background alias.
# Keep both the checkout and the developer's home out of the shipped metadata.
[[ ! -e "/Volumes/$VOL_NAME" ]] || { echo "Eject the existing $VOL_NAME volume first" >&2; exit 1; }
IMAGE_WORK="$(mktemp -d /private/tmp/PromptOptimizer.XXXXXXXX)"
RW_DMG="$IMAGE_WORK/installer.dmg"
DEV=""
cleanup_image() {
  if [[ -n "${DEV:-}" ]] && hdiutil info | grep -q "^$DEV[[:space:]]"; then
    hdiutil detach "$DEV" >/dev/null 2>&1 || return 1
  fi
  rm -f "$RW_DMG"
  rmdir "$IMAGE_WORK" 2>/dev/null || true
}
trap cleanup_image EXIT
FINAL_DMG="$OUT/PromptOptimizerModelBar-macOS-universal.dmg"
FINAL_ZIP="$OUT/PromptOptimizerModelBar-macOS-universal.zip"
CHECKSUMS="$OUT/SHA256SUMS.txt"

echo "==> Building universal release app bundle (--no-install)"
CODEX_MODEL_BAR_ARCH=universal CODEX_MODEL_BAR_SIGN_ID="${DMG_SIGN_ID:--}" zsh scripts/build-app.sh --no-install

APP_BUNDLE="$OUT/$APP_NAME"
BIN_PATH="$APP_BUNDLE/Contents/MacOS/CodexModelBar"
[[ -d "$APP_BUNDLE" ]] || { echo "Missing built app at $APP_BUNDLE" >&2; exit 1; }

ARCH_INFO="$(file "$BIN_PATH")"
echo "==> Verifying universal binary slices: $ARCH_INFO"
[[ "$ARCH_INFO" == *"x86_64"* && "$ARCH_INFO" == *"arm64"* ]] || {
  echo "Expected both x86_64 and arm64 slices in $BIN_PATH" >&2
  exit 1
}
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> Generating Retina DMG Finder background"
rm -rf "$BG_DIR" "$STAGING" "$RW_DMG" "$FINAL_DMG" "$FINAL_ZIP"
mkdir -p "$BG_DIR" "$STAGING/.background"
python3 scripts/make-dmg-background.py --out-dir "$BG_DIR"
tiffutil -cathidpicheck "$BG_DIR/dmg-bg@1x.png" "$BG_DIR/dmg-bg@2x.png" -out "$STAGING/.background/dmg-background.tiff"

echo "==> Preparing clean DMG staging directory"
ditto "$APP_BUNDLE" "$STAGING/$APP_NAME"
ln -s /Applications "$STAGING/Applications"
if [[ -f "$OUT/AppIcon.icns" ]]; then
  cp "$OUT/AppIcon.icns" "$STAGING/.VolumeIcon.icns"
fi

echo "==> Creating temporary writable HFS+ disk image"
hdiutil create -volname "$VOL_NAME" -srcfolder "$STAGING" -ov -format UDRW -fs HFS+ "$RW_DMG" >/dev/null

ATTACH_OUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")"
DEV="$(printf '%s\n' "$ATTACH_OUT" | awk '/^\/dev\// {print $1; exit}')"
MOUNT="$(printf '%s\n' "$ATTACH_OUT" | awk -F'\t' '/\/Volumes\// {print $NF; exit}')"
[[ -n "$DEV" && -d "$MOUNT" ]] || { echo "Failed to attach $RW_DMG" >&2; exit 1; }

chflags hidden "$MOUNT/.background" 2>/dev/null || true
if [[ -f "$MOUNT/.VolumeIcon.icns" && -x /usr/bin/SetFile ]]; then
  /usr/bin/SetFile -c icnC "$MOUNT/.VolumeIcon.icns" 2>/dev/null || true
  /usr/bin/SetFile -a C "$MOUNT" 2>/dev/null || true
  /usr/bin/SetFile -a V "$MOUNT/.VolumeIcon.icns" 2>/dev/null || true
fi

echo "==> Configuring Finder drag-and-drop window layout"
osascript <<APPLESCRIPT
tell application "Finder"
  tell disk "$VOL_NAME"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set bounds of container window to {240, 180, 900, 620}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 112
    set text size of viewOptions to 13
    set background picture of viewOptions to file ".background:dmg-background.tiff"
    set position of item "$APP_NAME" of container window to {175, 224}
    set position of item "Applications" of container window to {485, 224}
    update without registering applications
    delay 1.5
    close
  end tell
end tell
APPLESCRIPT

sync
# Check Finder metadata before compressing the image.
python3 - "$MOUNT/.DS_Store" <<'PYTHON'
from pathlib import Path
import sys
data = Path(sys.argv[1]).read_bytes()
for path in ("Users/", "Users:"):
    if any(path.encode(codec) in data for codec in ("utf-8", "utf-16-le", "utf-16-be")):
        raise SystemExit("Local home directory found in disk image metadata")
if b"dmg-background.tiff" not in data:
    raise SystemExit("The installer background is missing from Finder metadata")
PYTHON
hdiutil detach "$DEV" >/dev/null
DEV=""

echo "==> Compressing & verifying final UDZO DMG"
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -ov -o "$FINAL_DMG" >/dev/null
hdiutil verify "$FINAL_DMG" >/dev/null

echo "==> Creating universal ZIP archive & SHA-256 checksums"
ditto -c -k --keepParent "$APP_BUNDLE" "$FINAL_ZIP"
(
  cd "$OUT"
  shasum -a 256 "$(basename "$FINAL_DMG")" "$(basename "$FINAL_ZIP")" > "$CHECKSUMS"
)

ls -lh "$FINAL_DMG" "$FINAL_ZIP" "$CHECKSUMS"
cat "$CHECKSUMS"
