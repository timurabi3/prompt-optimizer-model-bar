#!/usr/bin/env bash
set -euo pipefail

APP_NAME="Prompt Optimizer Model Bar"
REPO="timurabi3/prompt-optimizer-model-bar"
ASSET="PromptOptimizerModelBar-macOS-universal.zip"
INSTALL_DIR="${INSTALL_DIR:-/Applications}"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: ${APP_NAME} is a macOS application." >&2
  exit 1
fi

APP_BASE="Codex Model Bar.app"
BUNDLE_ID="com.ethansk.codex-model-bar"
FALLBACK_URL="https://github.com/${REPO}/releases/download/v1.2.98/${ASSET}"
FALLBACK_SHA256="5e776b7b0c242f3e444a56426b07ca0f2dc05c4301e0a435aaf3bb3ae2dd7170"
fail() { printf '%s\n' "$1" >&2; exit 1; }

# Only replace a known copy of this app. A folder with the same name is not
# sufficient, and a symlink can point outside the intended installation.
is_app() {
  local plist="$1/Contents/Info.plist"
  [[ -d "$1" && ! -L "$1" && -f "$plist" && ! -L "$plist" ]] &&
    [[ "$(plutil -extract CFBundleIdentifier raw -o - "$plist")" == "$BUNDLE_ID" ]]
}
mkdir -p "$INSTALL_DIR"
PARENT="$(cd "$INSTALL_DIR" && pwd -P)"
DEST="$PARENT/$APP_BASE"
# Serialise installs for this destination, including downloads and rollback.
LOCK="$PARENT/.$(basename "$DEST").install-lock"
if ! mkdir "$LOCK" 2>/dev/null; then
  fail "Cannot acquire $LOCK. Check for an installation already in progress."
fi
TMP=""
BACKUP=""

# Plain mv silently nests the new directory inside a racing destination.
# Use an exact-path rename on macOS and Linux, including on rollback.
move_exact() {
  [[ ! -e "$2" && ! -L "$2" ]] || return 1
  if command -v python3 >/dev/null 2>&1; then
    python3 -c 'import os, sys; os.rename(sys.argv[1], sys.argv[2])' "$1" "$2"
  elif command -v perl >/dev/null 2>&1; then
    perl -e 'rename($ARGV[0], $ARGV[1]) or die "$!\n"' "$1" "$2"
  else
    mv -T "$1" "$2"
  fi
}
cleanup() {
  if [[ -n "$BACKUP" && -d "$BACKUP/previous" && ! -e "$DEST" && ! -L "$DEST" ]]; then
    move_exact "$BACKUP/previous" "$DEST" || printf 'Previous installation remains at %s\n' "$BACKUP/previous" >&2
  fi
  if [[ -n "$TMP" ]]; then rm -rf "$TMP"; fi
  rmdir "$LOCK"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

directory_id() {
  stat -c '%d:%i' "$1" 2>/dev/null || stat -f '%d:%i' "$1"
}
existing_folder=""
if [[ -e "$DEST" || -L "$DEST" ]]; then
  is_app "$DEST" || fail "An unrelated folder or link exists at $DEST."
  existing_folder="$(directory_id "$DEST")"
fi

TMP="$(mktemp -d "$PARENT/.$APP_BASE.install.XXXXXXXX")"
URL="$FALLBACK_URL"
EXPECTED="$FALLBACK_SHA256"
# Pair the URL and digest from the same release asset. If the API or parser
# is unavailable, the fallback is also a fixed URL with a known checksum.
if command -v python3 >/dev/null 2>&1; then
  if metadata="$(curl -q -fsSL --proto '=https' --max-time 12 \
    "https://api.github.com/repos/$REPO/releases/latest" 2>/dev/null |
    python3 -c '
import json, re, sys
try:
    release = json.load(sys.stdin)
    for asset in release.get("assets", []):
        name = asset["name"]
        url = asset["browser_download_url"]
        digest = asset.get("digest") or ""
        if (re.fullmatch(r"PromptOptimizerModelBar\-macOS\-universal\.zip", name)
                and url.startswith("https://github.com/" + sys.argv[1] + "/releases/download/")
                and url.endswith("/" + name) and not re.search(r"\s", url)
                and re.fullmatch(r"sha256:[0-9a-f]{64}", digest)):
            print(url, digest[7:])
            break
    else:
        sys.exit(1)
except (ValueError, KeyError, TypeError, AttributeError):
    sys.exit(1)
' "$REPO")"; then
    read -r URL EXPECTED <<< "$metadata"
  fi
fi

echo "Downloading ${APP_NAME}..."
curl -q -fsSL --proto '=https' --max-time 180 "$URL" -o "$TMP/download"
if command -v sha256sum >/dev/null 2>&1; then
  computed="$(sha256sum < "$TMP/download")"
else
  computed="$(shasum -a 256 < "$TMP/download")"
fi
[[ "${computed%% *}" == "$EXPECTED" ]] || fail "Downloaded installer did not match its SHA-256 checksum."

mkdir "$TMP/extract"
ditto -x -k "$TMP/download" "$TMP/extract"
SOURCE="$TMP/extract/$APP_BASE"

# Stage and verify the full bundle on the destination volume before replacing
# anything. Keep the existing app when copying or validation fails.
is_app "$SOURCE" || fail "The download does not contain the expected $APP_BASE."
STAGE="$TMP/$APP_BASE"
ditto "$SOURCE" "$STAGE"
is_app "$STAGE" || fail "Staged bundle is incomplete."
codesign --verify --deep --strict "$STAGE"

if [[ -n "$existing_folder" ]]; then
  is_app "$DEST" && [[ "$(directory_id "$DEST")" == "$existing_folder" ]] ||
    fail "Destination changed during the download."
  old_build="$(plutil -extract CFBundleVersion raw -o - "$DEST/Contents/Info.plist")"
  new_build="$(plutil -extract CFBundleVersion raw -o - "$STAGE/Contents/Info.plist")"
  # Compare dot-separated build components numerically, including internal
  # builds that share a marketing version with the public release.
  if ! awk -v old="$old_build" -v new="$new_build" '
    BEGIN {
      if (old !~ /^[0-9]+([.][0-9]+)*$/ || new !~ /^[0-9]+([.][0-9]+)*$/) exit 1
      a = split(old, before, "[.]"); b = split(new, after, "[.]")
      for (i = 1; i <= a || i <= b; i++) {
        if (before[i] + 0 > after[i] + 0) exit 1
        if (before[i] + 0 < after[i] + 0) exit 0
      }
    }
  '; then
    fail "The installed build is newer or cannot be compared. Leaving it unchanged."
  fi
  BACKUP="$(mktemp -d "$PARENT/$APP_BASE.backup.XXXXXXXX")"
  mv "$DEST" "$BACKUP/previous"
  printf 'Previous app saved at %s\n' "$BACKUP/previous"
fi
move_exact "$STAGE" "$DEST" || fail "Could not install into $DEST. No existing files were overwritten."

echo "Installed ${APP_BASE} -> ${DEST}"
if [[ "${NO_OPEN:-0}" != "1" ]]; then
  open "$DEST" || true
fi
