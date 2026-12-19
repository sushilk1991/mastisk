#!/usr/bin/env bash
# Runs a built Debug app on TEST DATA, as its own app, in front of you.
#
#   COREADER_LIBRARY=~/coreader-test/library COREADER_CACHES=~/coreader-test/caches \
#   COREADER_SUPPORT=~/coreader-test/support COREADER_MASTISK_LOCAL=http://127.0.0.1:59666 \
#   scripts/dev_visible.sh [path/to/Coreader.app]
#
# The three folders must exist and be outside ~/Library, so isolation cannot be half on.
# COREADER_MASTISK_LOCAL, if given, must be a loopback address (a throwaway Mastisk).
# The app argument defaults to the newest Debug build under build/DerivedData.
#
# What it does to this Mac: the app is copied to a temp folder and the copy is given its
# own bundle id (com.sushil.coreader.test) and no URL or document claims, then re-signed
# ad hoc. The installed Coreader, its coreader:// links, "Open With", its preferences, web
# storage and permissions are not shared or changed. The copy is unregistered from
# LaunchServices and deleted when the app quits. The app shows a TEST DATA marker and a
# Dock badge, and switches off updates, the `mastisk` command, Tailscale lookups and
# anything else that would reach outside the three folders (see Sources/CoreaderApp/Support/AppPaths.swift).
#
# Off-screen, for scripted checks: add COREADER_OFFSCREEN=1 COREADER_DEBUG_LOG=<file>
# COREADER_COMMANDS=<file> and run it in the background (docs/driving-the-app.md).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
die() { echo "dev_visible: $*" >&2; exit 1; }

# Each folder: set, present, and not under ~/Library once symlinks are resolved.
LIB_HOME="$(cd -P "$HOME" && pwd)/Library"
for name in COREADER_LIBRARY COREADER_CACHES COREADER_SUPPORT; do
  value="${!name:-}"
  [[ -n "$value" ]] || die "$name is not set. All of COREADER_LIBRARY, COREADER_CACHES and COREADER_SUPPORT are required."
  [[ -d "$value" ]] || die "$name=$value does not exist. Create the folder first."
  real="$(cd -P "$value" && pwd)"
  case "$real/" in
    "$LIB_HOME"/*|/Library/*) die "$name=$value is inside a Library folder, where the installed app keeps its data. Use a folder elsewhere." ;;
  esac
  export "$name=$real"
done
if [[ -n "${COREADER_MASTISK_LOCAL:-}" ]]; then
  [[ "$COREADER_MASTISK_LOCAL" =~ ^https?://(127\.0\.0\.1|localhost|\[::1\])(:[0-9]+)?/?$ ]] \
    || die "COREADER_MASTISK_LOCAL=$COREADER_MASTISK_LOCAL is not a loopback address."
fi

SRC="${1:-}"
if [[ -z "$SRC" ]]; then
  SRC="$(ls -dt "$ROOT"/build/DerivedData/*/Build/Products/Debug/Coreader.app 2>/dev/null | head -1 || true)"
fi
[[ -n "$SRC" && -d "$SRC" ]] || die "no Coreader.app found. Build one (make build) or pass its path."

LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
WORK="$(mktemp -d /tmp/coreader-test.XXXXXX)"
APP="$WORK/Coreader Test.app"
# macOS writes a small preferences file for the test bundle id (window positions); remove it too.
cleanup() {
  "$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true
  /usr/bin/defaults delete com.sushil.coreader.test >/dev/null 2>&1 || true
  rm -f "$HOME/Library/Preferences/com.sushil.coreader.test.plist"
  rm -rf "$WORK"
}
trap cleanup EXIT

ditto "$SRC" "$APP"
xattr -cr "$APP"
PLIST="$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.sushil.coreader.test" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleName Coreader\ Test" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName Coreader\ Test" "$PLIST" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Add :CFBundleDisplayName string Coreader\ Test" "$PLIST"
/usr/libexec/PlistBuddy -c "Delete :CFBundleURLTypes" "$PLIST" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Delete :CFBundleDocumentTypes" "$PLIST" 2>/dev/null || true
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || die "could not re-sign the copy"

echo "Coreader Test: library $COREADER_LIBRARY"
echo "               Mastisk ${COREADER_MASTISK_LOCAL:-none (hub will say Not connected)}"
echo "Quit the app (⌘Q) to remove the temporary copy."
# The binary is run directly, in the foreground, so it ends with this script.
"$APP/Contents/MacOS/Coreader"
