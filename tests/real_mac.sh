#!/bin/bash
# Real end-to-end check for CI's throwaway Macs. It installs Microsoft Word and
# deletes it again, so it refuses to run anywhere else.
set -euo pipefail
[ "${CI:-}" = "true" ] || { echo "CI only: this changes /Applications and /Library." >&2; exit 1; }

S="$(cd "$(dirname "$0")/.." && pwd)/src/ms_autoupdate_removal.sh"
APP="/Applications/Microsoft Word.app"
MAU="/Library/Application Support/Microsoft/MAU2.0/Microsoft AutoUpdate.app"
AGENT="gui/$(id -u)/local.office-update-reminder"
[ ! -e "$APP" ] || { echo "Word is already installed here." >&2; exit 1; }

echo "== 1. An out-of-date Word is replaced, without AutoUpdate"
# The package must still offer AutoUpdate as an optional part. Then a stand-in
# app with an old version number gives the script something to update.
curl -fsSL --proto '=https' -o "$RUNNER_TEMP/word.pkg" "https://go.microsoft.com/fwlink/p/?linkid=525134"
choices=$(installer -showChoicesXML -pkg "$RUNNER_TEMP/word.pkg" -target /)
case "$choices" in *com.microsoft.autoupdate*) ;; *) echo "AutoUpdate is no longer an optional part." >&2; exit 1 ;; esac
sudo mkdir -p "$APP/Contents"
sudo defaults write "$APP/Contents/Info" CFBundleVersion 16.100.0
sudo chmod -R a+rX "$APP"
rm -f "$RUNNER_TEMP/word.pkg"
bash "$S" --update --yes
[ ! -e "$MAU" ]
codesign --verify --strict "$APP"
bash "$S" --status

echo "== 2. AutoUpdate can be put back, and removed again"
bash "$S" --enable-updates --yes
[ -e "$MAU" ]
bash "$S" --remove --yes
[ ! -e "$MAU" ]
if sudo launchctl print system/com.microsoft.autoupdate.helper >/dev/null 2>&1; then
  echo "The AutoUpdate helper is still loaded." >&2; exit 1
fi

echo "== 3. The reminder really loads and unloads"
bash "$S" --remind --yes
launchctl print "$AGENT" >/dev/null
bash "$S" --remind --yes           # refreshing must work too
bash "$S" --remind-off --yes
if launchctl print "$AGENT" >/dev/null 2>&1; then echo "Still loaded." >&2; exit 1; fi

sudo rm -rf "$APP"
echo "All real-Mac checks passed."
