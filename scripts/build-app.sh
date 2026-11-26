#!/bin/bash
# Build the release binary and assemble GameMode.app. No Xcode project, no dependencies.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

swift build -c release --product GameMode
BIN="$(swift build -c release --show-bin-path)"

APP="$ROOT/dist/GameMode.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/GameMode" "$APP/Contents/MacOS/GameMode"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# A folder synced by iCloud or a FileProvider tags copied files with FinderInfo/fileprovider xattrs,
# and codesign then refuses them: "resource fork, Finder information, or similar detritus not
# allowed". Without this the bundle silently keeps the linker's ad-hoc signature, which has the
# binary name as its identifier and no bound Info.plist.
xattr -cr "$APP"

# Ad-hoc: personal use, no notarisation. A stable identity would be needed only for TCC grants.
codesign --force --sign - "$APP"

# A syncing folder re-adds FinderInfo/fpfs xattrs within seconds. Strict verification rejects them
# as detritus even though the seal is intact (non-strict passes in place), so verify a stripped copy
# in /tmp, where nothing re-applies them.
TMP=$(mktemp -d)
ditto "$APP" "$TMP/GameMode.app"
xattr -cr "$TMP/GameMode.app"
codesign --verify --strict "$TMP/GameMode.app"
rm -rf "$TMP"

echo "built: $APP"
echo "arch: $(lipo -archs "$APP/Contents/MacOS/GameMode")"
echo "signature: valid ($(codesign -dv "$APP" 2>&1 | grep -E '^Identifier='))"
