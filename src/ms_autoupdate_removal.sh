#!/bin/bash
#
# ms_autoupdate_removal.sh  -  v3.0
#
# Keeps Office for Mac up to date WITHOUT Microsoft AutoUpdate (MAU).
# It removes MAU, compares your Office versions with Microsoft's latest, and
# installs Microsoft's own packages with the AutoUpdate component left out.
#
# Usage:
#   ./ms_autoupdate_removal.sh                   Friendly menu (what double-click opens)
#   ./ms_autoupdate_removal.sh --status          Compare installed and latest versions
#   ./ms_autoupdate_removal.sh --update          Update the Office apps that are behind
#   ./ms_autoupdate_removal.sh --remove          Remove Microsoft AutoUpdate
#   ./ms_autoupdate_removal.sh --enable-updates  Install a fresh AutoUpdate from Microsoft
#   Add --dry-run to --update, --remove or --enable-updates to change nothing.
#
# Reminder (run WITHOUT sudo):
#   ./ms_autoupdate_removal.sh --remind          Pop-up only when Office is behind
#   ./ms_autoupdate_removal.sh --remind-off      Remove the reminder
#
#   ./ms_autoupdate_removal.sh --help
#
# Written for the bash 3.2 that ships with macOS.

set -u

VERSION="3.0"
LINK="https://go.microsoft.com/fwlink/p/?linkid="
SUITE_LINK=525133
MAU_LINK=830196
SIGNER="Developer ID Installer: Microsoft Corporation (UBF8T346G9)"
MIN_MACOS=15          # current Office builds need macOS 15 or later

# Test hook only: prefixes /Applications, /Library and /Users/Shared.
ROOT="${MAU_TEST_ROOT:-}"

# Office apps and Microsoft's permanent download links for their installers.
# OneNote has no installer link; its package sits beside the suite's.
APPS=(Word Excel PowerPoint Outlook OneNote)
LINKS=(525134 525135 525136 525137 "")

MAU_PATHS=(
  "/Library/Application Support/Microsoft/MAU2.0/Microsoft AutoUpdate.app"
  "/Library/LaunchAgents/com.microsoft.update.agent.plist"
  "/Library/LaunchDaemons/com.microsoft.autoupdate.helper.plist"
  "/Library/PrivilegedHelperTools/com.microsoft.autoupdate.helper"
)
OLD_BACKUPS="${ROOT}/Users/Shared/MAU_Backup"

REMIND_LABEL="local.office-update-reminder"
REMIND_DIR="${HOME}/Library/Application Support/MAU-Reminder"
REMIND_SCRIPT="$REMIND_DIR/ms_autoupdate_removal.sh"
REMIND_LAUNCHER="$REMIND_DIR/Update Office.command"
REMIND_SNOOZE="$REMIND_DIR/snooze_until"
REMIND_PLIST="${HOME}/Library/LaunchAgents/${REMIND_LABEL}.plist"
REMIND_HOUR=10

# ---------------------------------------------------------------------------
# Presentation helpers
# ---------------------------------------------------------------------------
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  BOLD=$'\033[1m'; DIM=$'\033[2m'; RED=$'\033[31m'; GRN=$'\033[32m'
  YEL=$'\033[33m'; CYN=$'\033[36m'; RST=$'\033[0m'
else
  BOLD=""; DIM=""; RED=""; GRN=""; YEL=""; CYN=""; RST=""
fi

say()   { printf '%s\n' "$*"; }
title() { printf '\n%s%s%s\n' "$BOLD" "$*" "$RST"; }
warn()  { printf '%s! %s%s\n' "$YEL" "$*" "$RST"; }
error() { printf '%sError: %s%s\n' "$RED" "$*" "$RST" >&2; }
fail()  { error "$*"; exit 1; }

# Enter = continue (0), Esc = cancel (1). Other keys are ignored.
ask_enter_or_esc() {
  local key
  [ "$ASSUME_YES" -eq 1 ] && return 0
  printf '\n%s%s%s ' "$CYN" "$1" "$RST"
  while :; do
    IFS= read -rsn1 key </dev/tty || return 1
    if [ "$key" = $'\e' ]; then
      while IFS= read -rsn1 -t 1 _ </dev/tty; do :; done   # rest of an arrow key
      printf '\n'; return 1
    elif [ -z "$key" ]; then
      printf '\n'; return 0
    fi
  done
}

cancelled() { say ""; say "Cancelled. Nothing was changed."; exit 2; }

# ---------------------------------------------------------------------------
# System helpers
# ---------------------------------------------------------------------------
DRY_RUN=0
ASSUME_YES=0
WORK=""      # downloads, owned by you
STAGE=""     # verified copies, owned by root

as_root() { if [ "$(id -u)" -eq 0 ]; then "$@"; else sudo "$@"; fi; }

get_admin_rights() {
  [ "$(id -u)" -eq 0 ] && return 0
  say ""
  say "Administrator rights are needed for the next step."
  say "Type your login password if asked (nothing appears as you type)."
  sudo -v || fail "Could not get administrator rights. Nothing was changed."
}

# shellcheck disable=SC2329  # called through "trap ... EXIT"
cleanup() {
  [ -n "$WORK" ] && rm -rf "$WORK"
  case "$STAGE" in /tmp/office-update.*) as_root rm -rf "$STAGE" ;; esac
}
trap cleanup EXIT
trap 'exit 130' INT TERM

console_uid() {
  local user
  user=$(stat -f %Su /dev/console 2>/dev/null) || return 1
  [ -n "$user" ] && [ "$user" != "root" ] && id -u "$user" 2>/dev/null
}

mau_present() {
  local p
  for p in "${MAU_PATHS[@]}"; do
    if [ -e "$ROOT$p" ] || [ -L "$ROOT$p" ]; then return 0; fi
  done
  return 1
}

# ---------------------------------------------------------------------------
# Versions
# ---------------------------------------------------------------------------
app_path() { printf '%s' "$ROOT/Applications/Microsoft $1.app"; }

installed_version() {
  defaults read "$(app_path "$1")/Contents/Info" CFBundleVersion 2>/dev/null
}

# True when version $1 is older than $2. Compares the first $3 parts (default 3).
older_than() {
  local parts=${3:-3} i x y a b
  IFS=. read -r -a a <<<"$1"
  IFS=. read -r -a b <<<"$2"
  for ((i = 0; i < parts; i++)); do
    x=${a[i]:-0}; y=${b[i]:-0}
    x=${x//[!0-9]/}; y=${y//[!0-9]/}
    x=$((10#${x:-0})); y=$((10#${y:-0}))
    [ "$x" -lt "$y" ] && return 0
    [ "$x" -gt "$y" ] && return 1
  done
  return 1
}

from_microsoft() {
  local host=${1#https://}
  [ "$host" != "$1" ] || return 1
  host=${host%%/*}
  case "$host" in
    *[!a-zA-Z0-9.-]*) return 1 ;;
    *.microsoft.com|*.static.microsoft) return 0 ;;
    *) return 1 ;;
  esac
}

# Follow one of Microsoft's permanent links to the real package address.
resolve_link() {
  local url
  url=$(curl -fsSIL --retry 2 --connect-timeout 20 --max-time 60 \
          --proto '=https' --proto-redir '=https' \
          -o /dev/null -w '%{url_effective}' "$LINK$1") || return 1
  from_microsoft "$url" || return 1
  case "$url" in *.pkg) printf '%s' "$url" ;; *) return 1 ;; esac
}

# "…/Microsoft_Word_16.118.26121929_Installer.pkg" -> "16.118.26121929"
version_in_url() {
  printf '%s' "${1##*/}" | sed -n -E 's/^.*_([0-9]+(\.[0-9]+)+)_(Installer|Updater)\.pkg$/\1/p'
}

package_url() {     # $1 = index in APPS
  local url v
  if [ -n "${LINKS[$1]}" ]; then resolve_link "${LINKS[$1]}"; return; fi
  url=$(resolve_link "$SUITE_LINK") || return 1
  v=$(version_in_url "$url"); [ -n "$v" ] || return 1
  printf '%s/Microsoft_%s_%s_Updater.pkg' "${url%/*}" "${APPS[$1]}" "$v"
}

# Fills HAVE, LATEST, URL and STATE for each app, and the counters.
HAVE=(); LATEST=(); URL=(); STATE=()
scan_office() {
  local i
  INSTALLED=0; BEHIND=0; UNKNOWN=0
  for i in "${!APPS[@]}"; do
    HAVE[i]=""; LATEST[i]=""; URL[i]=""; STATE[i]="Not installed"
    [ -d "$(app_path "${APPS[$i]}")" ] || continue
    INSTALLED=$((INSTALLED + 1))
    if [ -d "$(app_path "${APPS[$i]}")/Contents/_MASReceipt" ]; then
      STATE[i]="App Store"; HAVE[i]=$(installed_version "${APPS[$i]}"); continue
    fi
    HAVE[i]=$(installed_version "${APPS[$i]}")
    URL[i]=$(package_url "$i") && LATEST[i]=$(version_in_url "${URL[$i]}")
    if [ -z "${HAVE[$i]}" ] || [ -z "${LATEST[$i]}" ]; then
      STATE[i]="Unknown"; UNKNOWN=$((UNKNOWN + 1))
    elif older_than "${HAVE[$i]}" "${LATEST[$i]}"; then
      STATE[i]="Behind"; BEHIND=$((BEHIND + 1))
    else
      STATE[i]="Up to date"
    fi
  done
}

print_office() {
  local i colour
  printf '%-11s | %-16s | %-16s | %s\n' "App" "Installed" "Latest" "Status"
  printf -- '------------+------------------+------------------+--------------\n'
  for i in "${!APPS[@]}"; do
    case "${STATE[$i]}" in
      "Up to date"|Updated) colour=$GRN ;;
      Behind|Unknown)       colour=$YEL ;;
      Failed)               colour=$RED ;;
      *)                    colour=$DIM ;;
    esac
    printf '%-11s | %-16s | %-16s | %s%s%s\n' "${APPS[$i]}" "${HAVE[$i]:--}" \
      "${LATEST[$i]:--}" "$colour" "${STATE[$i]}" "$RST"
  done
}

macos_supported() {
  local major
  major=$(sw_vers -productVersion 2>/dev/null); major=${major%%.*}
  [ "${major:-0}" -ge "$MIN_MACOS" ] 2>/dev/null
}

do_status() {
  title "Office versions"
  say "Asking Microsoft for the latest versions..."
  scan_office
  print_office
  say ""
  if mau_present; then say "Microsoft AutoUpdate: ${YEL}installed${RST}"
  else                 say "Microsoft AutoUpdate: ${GRN}not installed${RST}"; fi
  macos_supported || warn "Current Office builds need macOS $MIN_MACOS or later."
  [ "$UNKNOWN" -eq 0 ] || { warn "Some versions could not be checked. Are you online?"; return 1; }
}

# ---------------------------------------------------------------------------
# Download, verify, install
# ---------------------------------------------------------------------------
download() {        # $1 = url, $2 = file
  from_microsoft "$1" || return 1
  curl -fL --retry 3 --connect-timeout 20 --proto '=https' --proto-redir '=https' \
    --progress-bar -o "$2" "$1"
}

signed_by_microsoft() {
  local out
  out=$(as_root pkgutil --check-signature "$1" 2>/dev/null) || return 1
  case "$out" in *"signed by a developer certificate issued by Apple"*) ;; *) return 1 ;; esac
  # The first certificate in the chain is the one that signed the package.
  printf '%s\n' "$out" | grep -E '^ *1\. ' | head -1 | grep -Fq "1. $SIGNER"
}

# The package is copied to a root-only folder BEFORE it is checked, so no other
# program can swap the file between the check and the install.
verify_and_install() {      # $1 = downloaded file, $2 = "skip-mau" or ""
  local pkg
  if [ -z "$STAGE" ]; then
    STAGE=$(as_root mktemp -d /tmp/office-update.XXXXXX) || { STAGE=""; return 1; }
  fi
  pkg="$STAGE/$(basename "$1")"
  as_root cp "$1" "$pkg" || return 1
  rm -f "$1"
  if ! signed_by_microsoft "$pkg"; then
    error "$(basename "$1") is not signed by Microsoft. It was NOT installed."
    return 1
  fi
  if [ "$2" = "skip-mau" ]; then
    as_root tee "$STAGE/choices.xml" >/dev/null <<'EOF' || return 1
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<array>
  <dict>
    <key>choiceIdentifier</key>
    <string>com.microsoft.autoupdate</string>
    <key>choiceAttribute</key>
    <string>selected</string>
    <key>attributeSetting</key>
    <integer>0</integer>
  </dict>
</array>
</plist>
EOF
    as_root installer -pkg "$pkg" -target / -applyChoiceChangesXML "$STAGE/choices.xml"
  else
    as_root installer -pkg "$pkg" -target /
  fi || return 1
  as_root rm -f "$pkg"
}

wait_until_quit() {
  local i open
  while :; do
    open=""
    for i in "${!APPS[@]}"; do
      [ "${STATE[$i]}" = "Behind" ] && pgrep -x "Microsoft ${APPS[$i]}" >/dev/null 2>&1 \
        && open="$open ${APPS[$i]}"
    done
    [ -z "$open" ] && return 0
    warn "Please save your work and quit:$open"
    [ "$ASSUME_YES" -eq 1 ] && fail "Office apps are open. Nothing was changed."
    ask_enter_or_esc "Press Enter once they are closed, or Esc to cancel." || cancelled
  done
}

do_update() {
  local i had_mau=0 file failed=0 updated=0 now
  title "Update Office  (v$VERSION)"
  [ "$DRY_RUN" -eq 1 ] && say "${YEL}DRY RUN: nothing will be changed.${RST}"
  say "Asking Microsoft for the latest versions..."
  scan_office
  print_office
  say ""
  [ "$INSTALLED" -gt 0 ] || fail "No Office apps were found in /Applications."
  [ "$UNKNOWN" -eq 0 ]   || warn "Some versions could not be checked. Those apps are skipped."
  if [ "$BEHIND" -eq 0 ]; then
    [ "$UNKNOWN" -eq 0 ] || fail "Could not check every app. Try again when you are online."
    say "${GRN}Nothing to update.${RST}"
    return 0
  fi
  macos_supported || fail "Current Office builds need macOS $MIN_MACOS or later. Update macOS first."
  if [ "$DRY_RUN" -eq 1 ]; then
    for i in "${!APPS[@]}"; do
      [ "${STATE[$i]}" = "Behind" ] && say "  [dry-run] download, verify and install ${URL[$i]}"
    done
    say "Dry run finished. Nothing was changed."
    return 0
  fi

  say "Each app is a full installer and can be over 1 GB. AutoUpdate is left out."
  ask_enter_or_esc "Update $BEHIND app(s)? Enter = download and install, Esc = cancel." || cancelled
  mau_present && had_mau=1

  WORK=$(mktemp -d "${TMPDIR:-/tmp}/office-download.XXXXXX") || fail "Could not create a temporary folder."
  for i in "${!APPS[@]}"; do
    [ "${STATE[$i]}" = "Behind" ] || continue
    say ""
    say "Downloading ${APPS[$i]} ${LATEST[$i]}..."
    download "${URL[$i]}" "$WORK/${URL[$i]##*/}" || fail "The download failed. Nothing was changed."
  done

  wait_until_quit
  get_admin_rights
  for i in "${!APPS[@]}"; do
    [ "${STATE[$i]}" = "Behind" ] || continue
    say ""
    say "Checking and installing ${APPS[$i]}..."
    file="$WORK/${URL[$i]##*/}"
    STATE[i]="Failed"
    if verify_and_install "$file" skip-mau; then
      # Trust the version on disk, not the installer's exit code.
      now=$(installed_version "${APPS[$i]}"); HAVE[i]=$now
      [ -n "$now" ] && ! older_than "$now" "${LATEST[$i]}" && STATE[i]="Updated"
    fi
    if [ "${STATE[$i]}" = "Updated" ]; then updated=$((updated + 1)); else failed=$((failed + 1)); fi
  done

  # If AutoUpdate was gone before, make sure no package brought it back.
  if [ "$had_mau" -eq 0 ] && mau_present; then
    warn "A package added AutoUpdate. Removing it again."
    remove_mau || failed=$((failed + 1))
  fi

  title "Result:"
  print_office
  say ""
  say "  Updated: $updated"
  [ "$failed" -eq 0 ] || say "  ${RED}Problems: $failed${RST}"
  if mau_present; then warn "Microsoft AutoUpdate is installed. Use --remove to remove it."
  else say "  Microsoft AutoUpdate: not installed"; fi
  [ "$failed" -eq 0 ] && [ "$UNKNOWN" -eq 0 ]
}

# ---------------------------------------------------------------------------
# Remove AutoUpdate, or put it back
# ---------------------------------------------------------------------------
remove_mau() {
  local uid p left=0
  as_root launchctl bootout system/com.microsoft.autoupdate.helper >/dev/null 2>&1
  uid=$(console_uid) && as_root launchctl bootout "gui/$uid/com.microsoft.update.agent" >/dev/null 2>&1
  as_root pkill -x "Microsoft AutoUpdate" >/dev/null 2>&1
  as_root pkill -x "Microsoft Update Assistant" >/dev/null 2>&1
  as_root pkill -f "com.microsoft.autoupdate.helper" >/dev/null 2>&1
  for p in "${MAU_PATHS[@]}"; do
    if [ ! -e "$ROOT$p" ] && [ ! -L "$ROOT$p" ]; then continue; fi
    as_root rm -rf "$ROOT$p"
    if [ -e "$ROOT$p" ] || [ -L "$ROOT$p" ]; then
      error "Could not remove $p"; left=1
    else
      say "  Removed $p"
    fi
  done
  [ "$left" -eq 0 ]
}

do_remove() {
  local p app
  title "Remove Microsoft AutoUpdate  (v$VERSION)"
  [ "$DRY_RUN" -eq 1 ] && say "${YEL}DRY RUN: nothing will be changed.${RST}"
  if ! mau_present; then
    say "${GRN}Nothing to remove. AutoUpdate is not installed.${RST}"
  else
    say "This stops AutoUpdate's background services and deletes:"
    for p in "${MAU_PATHS[@]}"; do
      if [ -e "$ROOT$p" ] || [ -L "$ROOT$p" ]; then say "  $p"; fi
    done
    say ""
    say "Office keeps working, but stops updating itself. Use --update for that."
    say "To undo: --enable-updates installs a fresh copy from Microsoft."
    for app in "Microsoft Defender" "Company Portal" "Windows App"; do
      [ -d "$ROOT/Applications/$app.app" ] \
        && warn "$app also gets its updates from AutoUpdate. This tool does not update it."
    done
    if [ "$DRY_RUN" -eq 1 ]; then
      say ""; say "Dry run finished. Nothing was changed."
      return 0
    fi
    ask_enter_or_esc "Remove AutoUpdate? Enter = remove, Esc = cancel." || cancelled
    get_admin_rights
    if ! remove_mau; then
      warn "Allow Terminal under System Settings > Privacy & Security > App Management"
      warn "(or Full Disk Access), then run this again."
      return 1
    fi
    say "${GRN}AutoUpdate is removed.${RST}"
  fi
  if [ -d "$OLD_BACKUPS" ]; then
    say ""
    say "Version 2 left backups in $OLD_BACKUPS."
    say "They are no longer used, and you can delete that folder."
  fi
  return 0
}

do_enable_updates() {
  local url file
  title "Install Microsoft AutoUpdate  (v$VERSION)"
  url=$(resolve_link "$MAU_LINK") || fail "Could not reach Microsoft. Nothing was changed."
  say "This downloads the current AutoUpdate from Microsoft and installs it:"
  say "  $url"
  if [ "$DRY_RUN" -eq 1 ]; then say "Dry run finished. Nothing was changed."; return 0; fi
  ask_enter_or_esc "Turn automatic updates back on? Enter = install, Esc = cancel." || cancelled
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/office-download.XXXXXX") || fail "Could not create a temporary folder."
  file="$WORK/${url##*/}"
  download "$url" "$file" || fail "The download failed. Nothing was changed."
  get_admin_rights
  verify_and_install "$file" "" || fail "AutoUpdate was not installed."
  [ -e "$ROOT${MAU_PATHS[0]}" ] || fail "The installer finished, but AutoUpdate is not in place."
  say "${GRN}AutoUpdate is installed. Office updates itself again.${RST}"
}

# ---------------------------------------------------------------------------
# Reminder
#
# A per-user LaunchAgent runs --reminder-check daily at 10:00 and at login. It
# alerts only when AutoUpdate is absent AND an app is behind by a main release
# (16.117 -> 16.118). Microsoft ships small builds almost weekly; in 2026 the
# listed security fixes came with main releases, so small builds stay silent.
# There is no "already done" button: only the installed version counts.
# ---------------------------------------------------------------------------
do_reminder_check() {
  local until i answer behind=""
  [ -e "$ROOT${MAU_PATHS[0]}" ] && exit 0
  macos_supported || exit 0
  until=$(cat "$REMIND_SNOOZE" 2>/dev/null); until=${until//[!0-9]/}
  [ "$(date +%s)" -lt "${until:-0}" ] && exit 0
  scan_office
  for i in "${!APPS[@]}"; do
    [ "${STATE[$i]}" = "Behind" ] && older_than "${HAVE[$i]}" "${LATEST[$i]}" 2 \
      && behind="$behind ${APPS[$i]}"
  done
  [ -n "$behind" ] || exit 0
  behind=${behind# }; behind=${behind// /, }

  answer=$(osascript - "$behind" 2>/dev/null <<'EOF'
on run argv
  try
    tell me to activate
  end try
  display dialog "A newer Office release is available for: " & (item 1 of argv) & "." & return & return & "Start update opens Terminal and walks you through it." with title "Office update" buttons {"Next week", "Tomorrow", "Start update"} default button "Start update" with icon caution giving up after 3600
end run
EOF
  )
  case "$answer" in
    *"Start update"*) open -a Terminal "$REMIND_LAUNCHER" ;;
    *"Next week"*)    snooze 7 ;;
    *)                snooze 1 ;;
  esac
  exit 0
}

# A little under N days, so the 10:00 check on that day still runs.
snooze() { mkdir -p "$REMIND_DIR" && printf '%s\n' $(( $(date +%s) + $1 * 86400 - 7200 )) > "$REMIND_SNOOZE"; }

xml_escape() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

reminder_loaded() { launchctl print "gui/$(id -u)/$REMIND_LABEL" >/dev/null 2>&1; }

do_remind_install() {
  local uid try
  uid=$(id -u)
  [ "$uid" -ne 0 ] || fail "Run --remind WITHOUT sudo, so the reminder belongs to your user account."
  title "Office update reminder  (v$VERSION)"
  say "Checks daily at ${REMIND_HOUR}:00 and at login. A pop-up appears only when a main"
  say "Office release (such as 16.118) is newer than yours. Installed for you only:"
  say "  $REMIND_DIR"
  say "  $REMIND_PLIST"
  ask_enter_or_esc "Press Enter to set it up, or Esc to cancel." || cancelled

  mkdir -p "$REMIND_DIR" "$(dirname "$REMIND_PLIST")" || fail "Could not create $REMIND_DIR"
  if [ "$SELF" != "$REMIND_SCRIPT" ]; then
    cp "$SELF" "$REMIND_SCRIPT" || fail "Could not copy the script."
  fi
  # shellcheck disable=SC2016  # expanded when the launcher runs
  printf '#!/bin/bash\nexec /bin/bash "$(dirname "$0")/ms_autoupdate_removal.sh" --update\n' > "$REMIND_LAUNCHER" \
    || fail "Could not write $REMIND_LAUNCHER"
  chmod 755 "$REMIND_SCRIPT" "$REMIND_LAUNCHER"
  rm -f "$REMIND_DIR/last_done" "$REMIND_SNOOZE"      # last_done: version 2's marker

  cat > "$REMIND_PLIST" <<EOF || fail "Could not write $REMIND_PLIST"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$REMIND_LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$(xml_escape "$REMIND_SCRIPT")</string>
    <string>--reminder-check</string>
  </array>
  <key>StartCalendarInterval</key>
  <dict>
    <key>Hour</key>
    <integer>$REMIND_HOUR</integer>
    <key>Minute</key>
    <integer>0</integer>
  </dict>
  <key>RunAtLoad</key>
  <true/>
  <key>StandardErrorPath</key>
  <string>$(xml_escape "$REMIND_DIR/reminder.log")</string>
</dict>
</plist>
EOF

  # launchd unloads the old copy in the background, so loading can need a retry.
  launchctl bootout "gui/$uid/$REMIND_LABEL" >/dev/null 2>&1
  for try in 1 2 3 4 5; do
    launchctl bootstrap "gui/$uid" "$REMIND_PLIST" >/dev/null 2>&1
    reminder_loaded && break
    [ "$try" -lt 5 ] && sleep 1
  done
  reminder_loaded || fail "macOS did not load the reminder, so it will NOT run.
Check System Settings > General > Login Items & Extensions, then try again."
  say "${GRN}The reminder is running.${RST} If Office is behind, it pops up now."
}

do_remind_off() {
  title "Remove the Office update reminder"
  if [ ! -f "$REMIND_PLIST" ] && [ ! -d "$REMIND_DIR" ] && ! reminder_loaded; then
    say "No reminder is set up."
    return 0
  fi
  ask_enter_or_esc "Press Enter to remove the reminder, or Esc to cancel." || cancelled
  launchctl bootout "gui/$(id -u)/$REMIND_LABEL" >/dev/null 2>&1
  rm -f "$REMIND_PLIST"
  rm -rf "$REMIND_DIR"
  say "${GRN}Reminder removed.${RST} Run --status now and then to stay current."
}

# ---------------------------------------------------------------------------
# Menu
# ---------------------------------------------------------------------------
show_help() { awk 'NR > 2 && /^#/ { sub(/^# ?/, ""); print; next } NR > 2 { exit }' "$SELF"; }

do_menu() {
  local key mau reminder help_file
  help_file="$(dirname "$SELF")/Help.txt"
  while :; do
    if mau_present; then mau="${YEL}installed${RST}"; else mau="${GRN}not installed${RST}"; fi
    if reminder_loaded; then reminder="${GRN}running${RST}"; else reminder="${DIM}not running${RST}"; fi
    title "=================================================================="
    say   "${BOLD}   Microsoft AutoUpdate Remover   v$VERSION${RST}"
    say   "${BOLD}==================================================================${RST}"
    say "   Microsoft AutoUpdate:  $mau"
    say "   Update reminder:       $reminder"
    say ""
    say "   ${BOLD}1${RST}  Check Office versions           (changes nothing)"
    say "   ${BOLD}2${RST}  Update Office now               (without AutoUpdate)"
    say "   ${BOLD}3${RST}  Remove Microsoft AutoUpdate"
    if reminder_loaded; then say "   ${BOLD}4${RST}  Remove the update reminder"
    else                     say "   ${BOLD}4${RST}  Set up the update reminder"; fi
    say "   ${BOLD}5${RST}  Put Microsoft AutoUpdate back   (fresh copy from Microsoft)"
    say "   ${BOLD}6${RST}  Help"
    say "   ${BOLD}Q${RST}  Quit"
    printf '\n%sPress 1-6, or Q / Esc to quit.%s ' "$CYN" "$RST"
    IFS= read -rsn1 key </dev/tty || return 0
    printf '%s\n' "${key//[!0-9a-zA-Z]/}"
    case "$key" in
      1) bash "$SELF" --status ;;
      2) bash "$SELF" --update ;;
      3) bash "$SELF" --remove ;;
      4) if reminder_loaded; then bash "$SELF" --remind-off; else bash "$SELF" --remind; fi ;;
      5) bash "$SELF" --enable-updates ;;
      6) if [ -f "$help_file" ]; then open "$help_file"; else show_help; fi ;;
      q|Q|$'\e') say "Goodbye. You can close this window."; return 0 ;;
      *) continue ;;
    esac
    printf '\n%sPress any key to return to the menu.%s' "$DIM" "$RST"
    IFS= read -rsn1 _ </dev/tty
    printf '\n'
  done
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
MODE="menu"
for arg in "$@"; do
  case "$arg" in
    --dry-run)        DRY_RUN=1 ;;
    --status)         MODE="status" ;;
    --update)         MODE="update" ;;
    --remove)         MODE="remove" ;;
    --enable-updates) MODE="enable" ;;
    --remind)         MODE="remind" ;;
    --remind-off)     MODE="remind-off" ;;
    --reminder-check) MODE="check" ;;     # used by the schedule
    --yes)            ASSUME_YES=1 ;;     # used by the automated tests
    --update-cycle)   fail "--update-cycle was replaced by --update in version 3." ;;
    --restore)        fail "--restore was replaced by --enable-updates in version 3." ;;
    --no-backup)      fail "--no-backup is gone: version 3 makes no backups. Use --remove." ;;
    -h|--help)        show_help; exit 0 ;;
    *)                fail "Unknown option: $arg  (try --help)" ;;
  esac
done

[ "$(uname -s)" = "Darwin" ] || fail "This script is for macOS only."
if [ "$DRY_RUN" -eq 1 ]; then
  case "$MODE" in update|remove|enable) ;; *) fail "--dry-run works with --update, --remove or --enable-updates." ;; esac
fi
case "$MODE" in
  check|status) ;;
  *) if [ "$ASSUME_YES" -eq 0 ] && ! { : </dev/tty; } 2>/dev/null; then
       fail "This script needs an interactive Terminal (it asks you to confirm)."
     fi ;;
esac

case "$MODE" in
  status)     do_status ;;
  update)     do_update ;;
  remove)     do_remove ;;
  enable)     do_enable_updates ;;
  remind)     do_remind_install ;;
  remind-off) do_remind_off ;;
  check)      do_reminder_check ;;
  *)          do_menu ;;
esac
