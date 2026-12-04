#!/bin/bash
#
# build_dmg.sh - builds "Microsoft AutoUpdate Remover.dmg" on a Mac.
#
# Run from the repository folder, WITHOUT sudo:
#     bash build_dmg.sh
#
# The first time, macOS asks to let Terminal control Finder. Click OK:
# Finder is what lays out the window (background, icon positions).
# If that step fails, the disk image is still built and works; it just
# opens as a plain window.
#
# Output: dist/Microsoft AutoUpdate Remover.dmg

set -euo pipefail

NAME="Microsoft AutoUpdate Remover"
LAUNCHER="Open friendly script.command"
HELP="Help.txt"
WIN_W=660; WIN_H=400            # must match assets/background.png (1x size)
ICON_SIZE=96

HERE="$(cd "$(dirname "$0")" && pwd)"
DIST="$HERE/dist"
OUT="$DIST/$NAME.dmg"

say()  { printf '%s\n' "$*"; }
warn() { printf 'Warning: %s\n' "$*" >&2; }
fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || fail "Run this on a Mac."
[ "$(id -u)" -ne 0 ]         || fail "Run without sudo."
for f in src/ms_autoupdate_removal.sh src/Help.txt assets/background.png \
         assets/background@2x.png assets/remove_icon.png assets/help_icon.png; do
  [ -f "$HERE/$f" ] || fail "Missing $f. Run this from the repository folder."
done

WORK=$(mktemp -d)
MOUNT=""
# shellcheck disable=SC2329  # called through "trap ... EXIT"
cleanup() {
  if [ -n "$MOUNT" ]; then hdiutil detach "$MOUNT" -quiet -force 2>/dev/null || true; fi
  rm -rf "$WORK"
}
trap cleanup EXIT

STAGE="$WORK/$NAME"
mkdir -p "$STAGE/.background" "$DIST"

say "1/5  Preparing files..."
cp "$HERE/src/ms_autoupdate_removal.sh" "$STAGE/$LAUNCHER"
chmod 755 "$STAGE/$LAUNCHER"
cp "$HERE/src/Help.txt" "$STAGE/$HELP"
# One TIFF holding both sizes keeps the background sharp on Retina screens.
tiffutil -cathidpicheck "$HERE/assets/background.png" "$HERE/assets/background@2x.png" \
  -out "$STAGE/.background/background.tiff" >/dev/null

# Downloaded files carry the "downloaded from the internet" flag. Clear it
# (before adding icons, which also live in extended attributes) so that
# double-clicking the launcher isn't blocked by Gatekeeper.
xattr -cr "$STAGE"

say "2/5  Setting icons..."
cat > "$WORK/seticon.js" <<'EOF'
ObjC.import('AppKit');
function run(argv) {
  var img = $.NSImage.alloc.initWithContentsOfFile(argv[0]);
  if (!img || img.isNil()) { throw new Error('Cannot read image ' + argv[0]); }
  if (!$.NSWorkspace.sharedWorkspace.setIconForFileOptions(img, argv[1], 0)) {
    throw new Error('Cannot set icon on ' + argv[1]);
  }
}
EOF
osascript -l JavaScript "$WORK/seticon.js" "$HERE/assets/remove_icon.png" "$STAGE/$LAUNCHER" \
  || warn "Could not set the launcher icon. Continuing with the default icon."
osascript -l JavaScript "$WORK/seticon.js" "$HERE/assets/help_icon.png" "$STAGE/$HELP" \
  || warn "Could not set the help icon. Continuing with the default icon."

say "3/5  Creating the disk image..."
if [ -d "/Volumes/$NAME" ]; then
  hdiutil detach "/Volumes/$NAME" -quiet -force || fail "Eject the open \"$NAME\" disk first."
fi
hdiutil create -srcfolder "$STAGE" -volname "$NAME" -fs HFS+ \
  -format UDRW -size 20m -ov "$WORK/rw.dmg" -quiet
MOUNT=$(hdiutil attach "$WORK/rw.dmg" -readwrite -noverify -noautoopen \
          | awk -F'\t' '/\/Volumes\//{print $NF}')
[ -n "$MOUNT" ] || fail "Could not open the new disk image."
sleep 1

say "4/5  Arranging the window (Finder will flash open and closed)..."
if ! osascript <<EOF
tell application "Finder"
  tell disk "$NAME"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, $((200 + WIN_W)), $((120 + WIN_H + 22))}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to $ICON_SIZE
    set text size of opts to 13
    set background picture of opts to file ".background:background.tiff"
    set extension hidden of item "$LAUNCHER" to true
    set position of item "$LAUNCHER" of container window to {200, 200}
    set position of item "$HELP" of container window to {460, 200}
    close
    open
    update without registering applications
    delay 2
    close
  end tell
end tell
EOF
then
  warn "Finder could not arrange the window (permission or timeout)."
  warn "The disk image still works; it will open as a plain window."
fi

chmod -Rf go-w "$MOUNT" 2>/dev/null || true
rm -rf "$MOUNT/.fseventsd" 2>/dev/null || true
sync
hdiutil detach "$MOUNT" -quiet || { sleep 2; hdiutil detach "$MOUNT" -quiet -force; }
MOUNT=""

say "5/5  Compressing..."
hdiutil convert "$WORK/rw.dmg" -format UDZO -imagekey zlib-level=9 -ov -o "$OUT" -quiet

say ""
say "Done:  $OUT"
say "Double-click it to open. Then double-click \"Open friendly script\"."
# Show the file in Finder, except on build servers.
[ -z "${CI:-}" ] && open -R "$OUT"
exit 0
