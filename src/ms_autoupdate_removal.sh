#!/bin/bash
#
# ms_autoupdate_removal.sh  -  v2.2
#
# Turns off Microsoft AutoUpdate (MAU) on macOS by stopping its background
# services and moving its four components into a backup folder.
# Nothing is deleted unless you ask for it with --no-backup, so the change
# can be undone at any time with --restore.
#
# Usage:
#   ./ms_autoupdate_removal.sh                Friendly menu (also what double-click opens)
#   ./ms_autoupdate_removal.sh --remove       Remove (with backup)
#   ./ms_autoupdate_removal.sh --remove --dry-run   Show what would happen, change nothing
#   ./ms_autoupdate_removal.sh --restore      Put the components back, turn updates on again
#   ./ms_autoupdate_removal.sh --no-backup    Remove permanently (no undo)
#
# Monthly reminder (run WITHOUT sudo):
#   ./ms_autoupdate_removal.sh --remind       Pop-up on the 2nd Wednesday of each month
#   ./ms_autoupdate_removal.sh --remind-off   Remove the reminder
#   ./ms_autoupdate_removal.sh --update-cycle Guided update: restore > update > remove
#
#   ./ms_autoupdate_removal.sh --help
#
# Written for the bash 3.2 that ships with macOS.

set -u

VERSION="2.2"
UPDATE_URL="https://learn.microsoft.com/en-us/officeupdates/update-history-office-for-mac"

# Test hook only: prefixes every path so the script can be tried on a fake
# folder tree. Leave unset in normal use.
ROOT="${MAU_TEST_ROOT:-}"
BACKUP_BASE="${ROOT}/Users/Shared/MAU_Backup"

# ---------------------------------------------------------------------------
# The four components
# ---------------------------------------------------------------------------
PATHS=(
  "/Library/Application Support/Microsoft/MAU2.0/Microsoft AutoUpdate.app"
  "/Library/LaunchAgents/com.microsoft.update.agent.plist"
  "/Library/LaunchDaemons/com.microsoft.autoupdate.helper.plist"
  "/Library/PrivilegedHelperTools/com.microsoft.autoupdate.helper"
)
NAMES=(
  "Microsoft AutoUpdate.app"
  "com.microsoft.update.agent.plist"
  "com.microsoft.autoupdate.helper.plist"
  "com.microsoft.autoupdate.helper"
)
DESCS=(
  "The updater app itself. It checks for, downloads and installs Office updates."
  "Starts the update check in the background every time you log in."
  "Registers the privileged helper below as a system service at startup."
  "Runs with administrator rights so updates install without asking you."
)
STATUS=()
SIZE=()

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
fail()  { printf '%sError: %s%s\n' "$RED" "$*" "$RST" >&2; exit 1; }

# Ask for Enter (continue) or Esc (cancel). Returns 0 for Enter, 1 for Esc.
# Space and other keys are ignored so nothing proceeds by accident.
ask_enter_or_esc() {
  local key
  # Inside --update-cycle the user has already agreed once; don't ask again.
  [ "$ASSUME_YES" -eq 1 ] && return 0
  printf '\n%s%s%s ' "$CYN" "$1" "$RST"
  while :; do
    IFS= read -rsn1 key </dev/tty || return 1
    if [ "$key" = $'\e' ]; then
      # Swallow the rest of arrow/function key sequences.
      while IFS= read -rsn1 -t 1 _ </dev/tty; do :; done
      printf '\n'
      return 1
    elif [ -z "$key" ]; then
      printf '\n'
      return 0
    fi
  done
}

cancelled() {
  say ""
  say "Cancelled. Nothing was changed."
  exit 2
}

size_of() {
  local s
  s=$(du -sh "$1" 2>/dev/null | awk '{print $1}')
  printf '%s' "${s:--}"
}

# Status cell padded BEFORE colouring, so the columns stay aligned.
status_cell() {
  local cell
  cell=$(printf '%-13s' "$1")
  case "$1" in
    Exists|Removed|Restored|"Would remove"|"Would restore") printf '%s%s%s' "$GRN" "$cell" "$RST" ;;
    Failed)                                                 printf '%s%s%s' "$RED" "$cell" "$RST" ;;
    *)                                                      printf '%s%s%s' "$DIM" "$cell" "$RST" ;;
  esac
}

print_table() {
  local w=4 i p dashes
  for p in "${PATHS[@]}"; do [ "${#p}" -gt "$w" ] && w=${#p}; done
  dashes=$(printf '%*s' "$w" '' | tr ' ' '-')
  printf '%-3s | %-*s | %-13s | %6s\n' "No" "$w" "File" "Status" "Size"
  printf -- '----+-%s-+---------------+-------\n' "$dashes"
  for i in "${!PATHS[@]}"; do
    printf '%-3s | %-*s | %s | %6s\n' "$((i + 1))" "$w" "${PATHS[$i]}" \
      "$(status_cell "${STATUS[$i]}")" "${SIZE[$i]}"
  done
}

# ---------------------------------------------------------------------------
# System helpers
# ---------------------------------------------------------------------------
DRY_RUN=0
ASSUME_YES=0
SUDO=""

run() {
  if [ "$DRY_RUN" -eq 1 ]; then
    say "${DIM}  [dry-run] $*${RST}"
    return 0
  fi
  $SUDO "$@"
}

get_admin_rights() {
  [ "$DRY_RUN" -eq 1 ] && return 0
  [ -n "$ROOT" ] && return 0
  [ "$(id -u)" -eq 0 ] && return 0
  say ""
  say "Administrator rights are needed to change files in /Library."
  say "macOS will now ask for your login password (nothing appears as you type)."
  sudo -v || fail "Could not get administrator rights. Nothing was changed."
  SUDO="sudo"
}

console_uid() {
  local user
  user=$(stat -f %Su /dev/console 2>/dev/null) || return 1
  [ -n "$user" ] && [ "$user" != "root" ] && id -u "$user" 2>/dev/null
}

can_manage_services() { [ -z "$ROOT" ] && command -v launchctl >/dev/null 2>&1; }

stop_services() {
  can_manage_services || return 0
  local uid
  say "Stopping the update services..."
  run launchctl bootout system/com.microsoft.autoupdate.helper >/dev/null 2>&1
  uid=$(console_uid) && run launchctl bootout "gui/$uid/com.microsoft.update.agent" >/dev/null 2>&1
  run pkill -x "Microsoft AutoUpdate" >/dev/null 2>&1
  run pkill -x "Microsoft Update Assistant" >/dev/null 2>&1
  run pkill -f "com.microsoft.autoupdate.helper" >/dev/null 2>&1
  return 0
}

start_services() {
  can_manage_services || return 0
  local uid
  say "Starting the update services again..."
  run launchctl bootstrap system /Library/LaunchDaemons/com.microsoft.autoupdate.helper.plist >/dev/null 2>&1
  uid=$(console_uid) && run launchctl bootstrap "gui/$uid" /Library/LaunchAgents/com.microsoft.update.agent.plist >/dev/null 2>&1
  return 0
}

office_running() {
  [ -n "$ROOT" ] && return 1
  local app found=""
  for app in "Microsoft Word" "Microsoft Excel" "Microsoft PowerPoint" "Microsoft Outlook" "Microsoft OneNote"; do
    pgrep -x "$app" >/dev/null 2>&1 && found="$found ${app#Microsoft }"
  done
  [ -n "$found" ] && { warn "These Office apps are open:$found"; warn "Quitting them first is safest, though not required."; }
  return 0
}

scan() {
  EXISTING=0
  local i full
  for i in "${!PATHS[@]}"; do
    full="${ROOT}${PATHS[$i]}"
    if [ -e "$full" ] || [ -L "$full" ]; then
      STATUS[i]="Exists"; SIZE[i]=$(size_of "$full"); EXISTING=$((EXISTING + 1))
    else
      STATUS[i]="Not found"; SIZE[i]="-"
    fi
  done
}

# ---------------------------------------------------------------------------
# Screens
# ---------------------------------------------------------------------------
show_help() {
  awk 'NR > 2 && /^#/ { sub(/^# ?/, ""); print; next } NR > 2 { exit }' "$0"
  exit 0
}

mau_installed() { [ -e "${ROOT}${PATHS[0]}" ]; }

# Newest backup folder that has a manifest (names are date-times, so the
# alphabetical glob order is also the time order).
latest_backup() {
  local d last=""
  for d in "$BACKUP_BASE"/*/; do
    [ -f "${d}manifest.txt" ] && last="${d%/}"
  done
  [ -n "$last" ] && printf '%s' "$last"
}

show_intro() {
  [ "$ASSUME_YES" -eq 1 ] && { title "Turning automatic updates off again..."; return; }
  title "Microsoft AutoUpdate Removal  (v$VERSION)"
  [ "$DRY_RUN" -eq 1 ] && say "${YEL}DRY RUN: nothing will be changed.${RST}"
  say ""
  say "${BOLD}What this does${RST}"
  say "  Stops Microsoft AutoUpdate (MAU) from checking for and installing"
  say "  Office updates on this Mac. Word, Excel, PowerPoint and Outlook keep"
  if [ "$NO_BACKUP" -eq 1 ]; then
    say "  working. ${RED}--no-backup is on: the components are deleted for good.${RST}"
  else
    say "  working. The components are moved to a backup folder, not deleted:"
    say "  ${DIM}$BACKUP_BASE/<date-time>${RST}"
  fi
  say ""
  say "${BOLD}The trade-off${RST}"
  say "  Office will no longer receive security fixes on its own. Plan to"
  say "  update manually from time to time."
  say ""
  say "${BOLD}How to turn updates back on later${RST}"
  say "  1. Run this script again with --restore  (puts everything back), or"
  say "  2. Download the latest Office update from Microsoft:"
  say "     ${CYN}$UPDATE_URL${RST}"
  say "  ${DIM}Note: installing or updating Office from Microsoft's installer also${RST}"
  say "  ${DIM}puts AutoUpdate back, so you may need to run this script again after.${RST}"
  say ""
  say "${BOLD}The components that make automatic updates work${RST}"
  local i
  for i in "${!NAMES[@]}"; do
    say "  $((i + 1)). ${NAMES[$i]}"
    say "     ${DIM}${DESCS[$i]}${RST}"
  done
}

# ---------------------------------------------------------------------------
# Remove
# ---------------------------------------------------------------------------
do_remove() {
  show_intro
  ask_enter_or_esc "Press Enter to check this Mac, or Esc to cancel." || cancelled

  scan
  title "Microsoft Update Components Check List:"
  print_table
  say ""
  say "Summary:"
  say "  Total components:    ${#PATHS[@]}"
  say "  Existing components: $EXISTING"

  if [ "$EXISTING" -eq 0 ]; then
    say ""
    say "${GRN}Nothing to remove. Automatic updates are already off.${RST}"
    exit 0
  fi

  say ""
  office_running
  if [ "$NO_BACKUP" -eq 1 ]; then
    ask_enter_or_esc "Permanently delete these $EXISTING components? There is no undo. Enter = delete, Esc = cancel." || cancelled
  else
    ask_enter_or_esc "Are you sure you want to remove these $EXISTING components? Enter = remove, Esc = cancel." || cancelled
  fi

  get_admin_rights
  trap 'say ""; warn "Interrupted. Some items may already be moved. Run --restore to undo."; exit 130' INT

  local ts backup_dir manifest i full dest removed=0 failed=0 skipped=0
  ts=$(date +%Y-%m-%d_%H%M%S)
  backup_dir="$BACKUP_BASE/$ts"
  manifest="$backup_dir/manifest.txt"

  say ""
  stop_services
  if [ "$NO_BACKUP" -eq 0 ]; then
    run mkdir -p "$backup_dir" || fail "Could not create the backup folder. Nothing was removed."
  fi

  say "Removing components..."
  for i in "${!PATHS[@]}"; do
    full="${ROOT}${PATHS[$i]}"
    if [ "${STATUS[$i]}" != "Exists" ]; then
      skipped=$((skipped + 1)); continue
    fi
    if [ "$NO_BACKUP" -eq 1 ]; then
      run rm -rf "$full"
    else
      dest="$backup_dir${PATHS[$i]}"
      run mkdir -p "$(dirname "$dest")" && run mv "$full" "$dest"
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
      STATUS[i]="Would remove"; removed=$((removed + 1))
    elif [ ! -e "$full" ] && [ ! -L "$full" ]; then
      STATUS[i]="Removed"; removed=$((removed + 1))
      [ "$NO_BACKUP" -eq 0 ] && printf '%s\n' "${PATHS[$i]}" | $SUDO tee -a "$manifest" >/dev/null
    else
      STATUS[i]="Failed"; failed=$((failed + 1))
    fi
  done
  trap - INT

  title "Result:"
  print_table
  say ""
  if [ "$DRY_RUN" -eq 1 ]; then
    say "  Would be removed:     $removed"
  else
    say "  Successfully removed: $removed"
  fi
  [ "$skipped" -gt 0 ] && say "  Already absent:       $skipped"
  [ "$failed"  -gt 0 ] && say "  ${RED}Failed:               $failed${RST}"

  if [ "$DRY_RUN" -eq 1 ]; then
    say ""
    say "Dry run finished. Nothing was changed."
  else
    say ""
    if [ "$NO_BACKUP" -eq 0 ] && [ "$removed" -gt 0 ]; then
      say "Backup saved in:  ${CYN}$backup_dir${RST}"
      say "To undo:          ${CYN}'$0' --restore${RST}"
    fi
    say "To update manually: ${CYN}$UPDATE_URL${RST}"
    if [ ! -f "$REMIND_PLIST" ] && [ "$ASSUME_YES" -eq 0 ]; then
      say ""
      say "Tip: get a monthly reminder to update Office safely:"
      say "     ${CYN}'$0' --remind${RST}   (or choose it from the menu)"
    fi
    if [ "$failed" -gt 0 ]; then
      warn "Some items could not be removed. If Terminal lacks Full Disk Access,"
      warn "grant it in System Settings > Privacy & Security, then run again."
    fi
  fi
  say ""
  say "Thank you."
  [ "$failed" -eq 0 ]
}

# ---------------------------------------------------------------------------
# Restore
# ---------------------------------------------------------------------------
do_restore() {
  local backup_dir manifest i full src restored=0 failed=0 found=0

  backup_dir=$(latest_backup)
  manifest="$backup_dir/manifest.txt"
  [ -n "$backup_dir" ] || fail "No backup found in $BACKUP_BASE.
To turn updates back on, install the latest Office update from:
$UPDATE_URL"

  title "Restore Microsoft AutoUpdate  (v$VERSION)"
  [ "$DRY_RUN" -eq 1 ] && say "${YEL}DRY RUN: nothing will be changed.${RST}"
  say "Using the most recent backup: ${CYN}$backup_dir${RST}"
  say ""

  for i in "${!PATHS[@]}"; do
    full="${ROOT}${PATHS[$i]}"
    src="$backup_dir${PATHS[$i]}"
    if [ -e "$full" ]; then
      STATUS[i]="Already there"; SIZE[i]=$(size_of "$full")
    elif grep -Fxq "${PATHS[$i]}" "$manifest" && [ -e "$src" ]; then
      STATUS[i]="In backup"; SIZE[i]=$(size_of "$src"); found=$((found + 1))
    else
      STATUS[i]="Not in backup"; SIZE[i]="-"
    fi
  done
  print_table

  [ "$found" -eq 0 ] && { say ""; say "Nothing to restore."; exit 0; }

  ask_enter_or_esc "Restore these $found components and turn automatic updates back on? Enter = restore, Esc = cancel." || cancelled
  get_admin_rights

  for i in "${!PATHS[@]}"; do
    [ "${STATUS[$i]}" = "In backup" ] || continue
    full="${ROOT}${PATHS[$i]}"
    src="$backup_dir${PATHS[$i]}"
    run mkdir -p "$(dirname "$full")" && run mv "$src" "$full"
    if [ "$DRY_RUN" -eq 1 ]; then
      STATUS[i]="Would restore"; restored=$((restored + 1))
    elif [ -e "$full" ]; then
      [ -z "$ROOT" ] && run chown -R root:wheel "$full"
      STATUS[i]="Restored"; restored=$((restored + 1))
    else
      STATUS[i]="Failed"; failed=$((failed + 1))
    fi
  done
  start_services

  title "Result:"
  print_table
  say ""
  if [ "$DRY_RUN" -eq 1 ]; then
    say "  Would be restored:     $restored"
  else
    say "  Successfully restored: $restored"
  fi
  [ "$failed" -gt 0 ] && say "  ${RED}Failed:                $failed${RST}"

  if [ "$DRY_RUN" -eq 0 ] && [ "$failed" -eq 0 ]; then
    run rm -rf "$backup_dir"
    say ""
    say "Automatic updates are back on. Open any Office app and choose"
    say "Help > Check for Updates to confirm."
  fi
  say ""
  say "Thank you."
  [ "$failed" -eq 0 ]
}

# ---------------------------------------------------------------------------
# Monthly reminder
#
# A small per-user schedule (LaunchAgent) runs this script with
# --reminder-check every day at 10:00 and at each login. The check stays
# silent unless ALL of these are true:
#   - automatic updates are off (AutoUpdate.app is not in place),
#   - today is on or after the 2nd Wednesday of the month,
#   - you have not done this month's update yet.
# So a Mac that was off or asleep on the day still gets the reminder later.
# ---------------------------------------------------------------------------
REMIND_LABEL="local.office-update-reminder"
REMIND_DIR="${HOME}/Library/Application Support/MAU-Reminder"
REMIND_SCRIPT="$REMIND_DIR/ms_autoupdate_removal.sh"
REMIND_STATE="$REMIND_DIR/last_done"
REMIND_PLIST="${HOME}/Library/LaunchAgents/${REMIND_LABEL}.plist"
REMIND_HOUR=10

today() { printf '%s' "${MAU_TEST_TODAY:-$(date +%Y-%m-%d)}"; }

# Day of week (1 = Monday ... 7 = Sunday). BSD date on macOS, GNU elsewhere.
dow() { date -j -f %Y-%m-%d "$1" +%u 2>/dev/null || date -d "$1" +%u; }

# $1 = YYYY-MM. Prints the day of the month of its 2nd Wednesday.
second_wednesday() {
  local d1
  d1=$(dow "$1-01")
  printf '%s' $(( 1 + (3 - d1 + 7) % 7 + 7 ))
}

this_month() { local t; t=$(today); printf '%s' "${t%-*}"; }

done_this_month() { [ "$(cat "$REMIND_STATE" 2>/dev/null)" = "$(this_month)" ]; }

mark_done() {
  [ "$DRY_RUN" -eq 1 ] && return 0
  mkdir -p "$REMIND_DIR" && this_month > "$REMIND_STATE"
}

reminder_due() {
  local t day
  t=$(today); day=${t##*-}
  [ $((10#$day)) -ge "$(second_wednesday "$(this_month)")" ] && ! done_this_month
}

next_reminder_text() {
  local t y m day sw
  t=$(today); y=${t%%-*}; m=${t#*-}; m=${m%%-*}; day=${t##*-}
  sw=$(second_wednesday "$y-$m")
  if ! done_this_month; then
    if [ $((10#$day)) -lt "$sw" ]; then
      printf '%s-%s-%02d at %s:00' "$y" "$m" "$sw" "$REMIND_HOUR"; return
    fi
    printf 'due now (it will pop up at %s:00 or your next login)' "$REMIND_HOUR"; return
  fi
  m=$((10#$m + 1)); [ "$m" -gt 12 ] && { m=1; y=$((y + 1)); }
  m=$(printf '%02d' "$m")
  printf '%s-%s-%02d at %s:00' "$y" "$m" "$(second_wednesday "$y-$m")" "$REMIND_HOUR"
}

can_use_mac_gui() { [ -z "$ROOT" ] && command -v osascript >/dev/null 2>&1; }

do_reminder_check() {
  mau_installed && exit 0        # automatic updates are on; nothing to remind
  reminder_due   || exit 0

  local answer cmd
  if can_use_mac_gui; then
    answer=$(osascript \
      -e 'display dialog "Time for this month'"'"'s Office security update." & return & return & "Click Start update to open Terminal and walk through it (about 10 minutes)." with title "Office update reminder" buttons {"Already done", "Remind me tomorrow", "Start update"} default button "Start update" with icon caution giving up after 3600' \
      2>/dev/null)
  else
    say "[test] Reminder dialog would appear now."
    answer="button returned:${MAU_TEST_BUTTON:-}"
  fi

  case "$answer" in
    *"Start update"*)
      cmd="'$REMIND_SCRIPT' --update-cycle"
      if can_use_mac_gui; then
        osascript -e 'on run argv' -e 'tell application "Terminal"' -e 'activate' \
                  -e 'do script (item 1 of argv)' -e 'end tell' -e 'end run' "$cmd" >/dev/null
      else
        say "[test] Terminal would open and run: $cmd"
      fi ;;
    *"Already done"*) mark_done ;;
    *) : ;;                       # "Remind me tomorrow" or no answer within an hour
  esac
  exit 0
}

do_remind_install() {
  if [ -z "$ROOT" ] && [ "$(id -u)" -eq 0 ]; then
    fail "Run --remind WITHOUT sudo, so the reminder belongs to your user account."
  fi

  title "Monthly Office update reminder  (v$VERSION)"
  [ "$DRY_RUN" -eq 1 ] && say "${YEL}DRY RUN: nothing will be changed.${RST}"
  say ""
  say "${BOLD}What you get${RST}"
  say "  On the 2nd Wednesday of each month at ${REMIND_HOUR}:00 a pop-up appears with"
  say "  three buttons:"
  say "    ${BOLD}Start update${RST}        opens Terminal and guides you: restore > update > remove"
  say "    ${BOLD}Remind me tomorrow${RST}  asks again the next day"
  say "    ${BOLD}Already done${RST}        stays quiet until next month"
  say ""
  say "  If your Mac is off or asleep that day, the pop-up appears at the next"
  say "  login or ${REMIND_HOUR}:00 instead. It only appears while automatic updates"
  say "  are off."
  say ""
  say "${BOLD}What gets installed (in your user folder only, no password needed)${RST}"
  say "  ${DIM}$REMIND_SCRIPT${RST}"
  say "  ${DIM}$REMIND_PLIST${RST}"
  [ -f "$REMIND_PLIST" ] && say "" && say "${YEL}A reminder is already set up. Continuing will refresh it.${RST}"

  ask_enter_or_esc "Press Enter to set up the reminder, or Esc to cancel." || cancelled

  local uid
  uid=$(id -u)
  run mkdir -p "$REMIND_DIR" "$(dirname "$REMIND_PLIST")" || fail "Could not create $REMIND_DIR"
  if [ "$SELF" != "$REMIND_SCRIPT" ]; then
    run cp "$SELF" "$REMIND_SCRIPT" || fail "Could not copy the script."
  fi
  run chmod 755 "$REMIND_SCRIPT"

  if [ "$DRY_RUN" -eq 0 ]; then
    cat > "$REMIND_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$REMIND_LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$REMIND_SCRIPT</string>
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
  <string>$REMIND_DIR/reminder.log</string>
</dict>
</plist>
EOF
  else
    say "${DIM}  [dry-run] write $REMIND_PLIST${RST}"
  fi

  if can_manage_services; then
    run launchctl bootout "gui/$uid/$REMIND_LABEL" >/dev/null 2>&1
    run launchctl bootstrap "gui/$uid" "$REMIND_PLIST" || fail "Could not turn on the reminder schedule."
  fi

  say ""
  say "${GRN}Reminder is set.${RST}"
  say "  Next reminder: ${BOLD}$(next_reminder_text)${RST}"
  say ""
  say "  The first time you click Start update, macOS may ask to let the"
  say "  reminder control Terminal. Click ${BOLD}OK${RST}, or the button cannot open Terminal."
  say ""
  say "  To run the update any time:  ${CYN}'$REMIND_SCRIPT' --update-cycle${RST}"
  say "  To remove the reminder:      open the menu and choose 4"
  say "  ${DIM}(the reminder keeps its own copy, so you can eject the disk image)${RST}"
  say ""
  say "Thank you."
}

do_remind_off() {
  title "Remove the monthly Office update reminder"
  if [ ! -f "$REMIND_PLIST" ] && [ ! -d "$REMIND_DIR" ]; then
    say "No reminder is set up. Nothing to do."
    exit 0
  fi
  say "This removes:"
  say "  ${DIM}$REMIND_PLIST${RST}"
  say "  ${DIM}$REMIND_DIR${RST}"
  say "Your AutoUpdate backup in $BACKUP_BASE is not touched."
  ask_enter_or_esc "Press Enter to remove the reminder, or Esc to cancel." || cancelled

  can_manage_services && run launchctl bootout "gui/$(id -u)/$REMIND_LABEL" >/dev/null 2>&1
  run rm -f "$REMIND_PLIST"
  run rm -rf "$REMIND_DIR"
  say ""
  say "${GRN}Reminder removed.${RST} Remember to update Office yourself:"
  say "  ${CYN}$UPDATE_URL${RST}"
  say ""
  say "Thank you."
}

do_update_cycle() {
  local flags="" rc
  [ "$DRY_RUN" -eq 1 ] && flags="--dry-run"

  title "Monthly Office update  (3 steps, about 10 minutes)"
  say "  1. Turn automatic updates back on (restore from backup)"
  say "  2. Install the latest Office updates"
  say "  3. Turn automatic updates off again"
  say ""
  say "  Save your work and quit Word, Excel, PowerPoint and Outlook first."
  ask_enter_or_esc "Press Enter to start, or Esc to cancel." || cancelled

  # Step 1
  title "Step 1 of 3: Turn automatic updates back on"
  if mau_installed; then
    say "AutoUpdate is already in place. Skipping."
  elif [ -n "$(latest_backup)" ]; then
    bash "$SELF" --restore --yes $flags; rc=$?
    [ "$rc" -ne 0 ] && fail "Restore did not finish. Nothing else was changed."
  else
    warn "No backup found, so AutoUpdate cannot be switched back on."
    say "Download and install the latest update from Microsoft instead:"
    say "  ${CYN}$UPDATE_URL${RST}"
    can_use_mac_gui && open "$UPDATE_URL"
    ask_enter_or_esc "Press Enter once the update is installed, or Esc to stop." || cancelled
    mark_done
    say ""
    say "${GRN}Done for this month.${RST} Next reminder: $(next_reminder_text)"
    exit 0
  fi

  # Step 2
  title "Step 2 of 3: Install the updates"
  if can_use_mac_gui && [ "$DRY_RUN" -eq 0 ]; then
    open "${ROOT}${PATHS[0]}" 2>/dev/null
  fi
  say "  The Microsoft AutoUpdate window is opening."
  say "  Click ${BOLD}Update${RST} (or ${BOLD}Update All${RST}) and wait until every app says it is up to date."
  say "  It may update itself first and ask you to check again. That is normal."
  local saved_yes=$ASSUME_YES; ASSUME_YES=0
  if ! ask_enter_or_esc "Press Enter when the updates have finished, or Esc to stop here."; then
    warn "Stopped. Automatic updates are ON right now."
    say "To turn them off again, run:  ${CYN}'$SELF' --remove${RST}"
    exit 2
  fi
  ASSUME_YES=$saved_yes
  mark_done

  # Step 3
  title "Step 3 of 3: Turn automatic updates off again"
  bash "$SELF" --remove --yes $flags; rc=$?

  say ""
  if [ "$rc" -eq 0 ]; then
    say "${GRN}All done for this month.${RST}"
  else
    warn "Office is updated, but turning updates off again did not fully finish."
    say "Run this to try again:  ${CYN}'$SELF' --remove${RST}"
  fi
  [ -f "$REMIND_PLIST" ] && say "Next reminder: $(next_reminder_text)"
  exit "$rc"
}

# ---------------------------------------------------------------------------
# Friendly menu (no options given, e.g. double-clicked from Finder)
# ---------------------------------------------------------------------------
read_choice() {
  local key
  IFS= read -rsn1 key </dev/tty || { CHOICE="q"; return; }
  if [ "$key" = $'\e' ]; then
    while IFS= read -rsn1 -t 1 _ </dev/tty; do :; done
    key="q"
  fi
  CHOICE=$(printf '%s' "$key" | tr 'Q' 'q')
}

pause_for_menu() {
  printf '\n%sPress any key to return to the menu.%s' "$DIM" "$RST"
  IFS= read -rsn1 _ </dev/tty
  printf '\n'
}

show_menu() {
  local updates reminder line
  if mau_installed; then updates="${YEL}ON${RST}  (Office updates itself)"
  else                   updates="${GRN}OFF${RST} (components are in backup)"; fi
  if [ -f "$REMIND_PLIST" ]; then reminder="set, next: $(next_reminder_text)"
  else                           reminder="${DIM}not set${RST}"; fi
  line="=================================================================="

  printf '\n%s%s%s\n' "$BOLD" "$line" "$RST"
  printf '%s   Microsoft AutoUpdate Remover   v%s%s\n' "$BOLD" "$VERSION" "$RST"
  printf '%s%s%s\n' "$BOLD" "$line" "$RST"
  say "   Automatic updates:  $updates"
  say "   Monthly reminder:   $reminder"
  say ""
  say "   ${BOLD}1${RST}  Turn OFF automatic updates      (backup kept, can be undone)"
  say "   ${BOLD}2${RST}  Turn ON automatic updates       (restore from backup)"
  say "   ${BOLD}3${RST}  Update Office now               (on > update > off, ~10 min)"
  if [ -f "$REMIND_PLIST" ]; then
    say "   ${BOLD}4${RST}  Remove the monthly reminder"
  else
    say "   ${BOLD}4${RST}  Set up a monthly reminder       (2nd Wednesday, 10:00)"
  fi
  say "   ${BOLD}5${RST}  Preview option 1 only           (dry run, changes nothing)"
  say "   ${BOLD}6${RST}  Help"
  say "   ${BOLD}Q${RST}  Quit"
  printf '\n%sPress 1-6, or Q / Esc to quit.%s ' "$CYN" "$RST"
}

do_menu() {
  local help_file
  help_file="$(dirname "$SELF")/Help.txt"
  if [ "$(id -u)" -eq 0 ] && [ -z "$ROOT" ]; then
    warn "You started this with sudo. That is not needed: the script asks for"
    warn "your password only when a step needs it. The reminder (option 4)"
    warn "will not work under sudo."
  fi
  while :; do
    show_menu
    read_choice
    printf '%s\n' "$CHOICE"
    case "$CHOICE" in
      1) bash "$SELF" --remove ;;
      2) bash "$SELF" --restore ;;
      3) bash "$SELF" --update-cycle ;;
      4) if [ -f "$REMIND_PLIST" ]; then bash "$SELF" --remind-off; else bash "$SELF" --remind; fi ;;
      5) bash "$SELF" --remove --dry-run ;;
      6) if [ -f "$help_file" ] && can_use_mac_gui; then
           open "$help_file"; say "Help opened in TextEdit."
         else
           show_help_inline
         fi ;;
      q|"")
         [ "$CHOICE" = "" ] && continue
         say ""
         say "Goodbye. You can close this window."
         exit 0 ;;
      *) continue ;;
    esac
    pause_for_menu
  done
}

show_help_inline() {
  awk 'NR > 2 && /^#/ { sub(/^# ?/, ""); print; next } NR > 2 { exit }' "$SELF"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
MODE="menu"
NO_BACKUP=0
for arg in "$@"; do
  case "$arg" in
    --dry-run)        DRY_RUN=1 ;;
    --remove)         MODE="remove" ;;
    --restore)        MODE="restore" ;;
    --no-backup)      NO_BACKUP=1 ;;
    --remind)         MODE="remind" ;;
    --remind-off)     MODE="remind-off" ;;
    --update-cycle)   MODE="cycle" ;;
    --reminder-check) MODE="check" ;;     # used by the schedule, not by you
    --yes)            ASSUME_YES=1 ;;     # used by --update-cycle, not by you
    -h|--help)        show_help ;;
    *)                fail "Unknown option: $arg  (try --help)" ;;
  esac
done

[ "$MODE" = "restore" ] && [ "$NO_BACKUP" -eq 1 ] && fail "--restore and --no-backup cannot be used together."
if [ -z "$ROOT" ] && [ "$(uname -s)" != "Darwin" ]; then
  fail "This script is for macOS only."
fi
if [ "$MODE" != "check" ]; then
  { : </dev/tty; } 2>/dev/null || fail "This script needs an interactive Terminal (it asks you to confirm)."
fi

case "$MODE" in
  restore)    do_restore ;;
  remind)     do_remind_install ;;
  remind-off) do_remind_off ;;
  cycle)      do_update_cycle ;;
  check)      do_reminder_check ;;
  remove)     do_remove ;;
  *)          do_menu ;;
esac
