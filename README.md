# Microsoft AutoUpdate Remover

A friendly, **reversible** way to turn off Microsoft AutoUpdate (MAU) for Office on macOS, with a monthly reminder so you still install security fixes on your own schedule.

![The disk image window](docs/images/dmg-window.png)

> **Read this first.** With automatic updates off, Word, Excel, PowerPoint and Outlook stop receiving security fixes on their own. This tool is built around updating *on your terms*, not never. Use the monthly reminder (menu option 4).

---

## Contents

- [What it does](#what-it-does)
- [Quick start](#quick-start)
- [The menu](#the-menu)
- [Command-line options](#command-line-options)
- [The four components](#the-four-components)
- [How it works](#how-it-works)
- [Turning updates back on](#turning-updates-back-on)
- [Troubleshooting](#troubleshooting)
- [Development](#development)
- [Project layout](#project-layout)
- [Disclaimer](#disclaimer)
- [License](#license)

## What it does

- **Turns off** automatic Office updates by stopping MAU's background services and **moving** its four components into a backup folder (`/Users/Shared/MAU_Backup/<date-time>/`). Nothing is deleted unless you ask for it.
- **Turns updates back on** at any time from that backup (`--restore`).
- **Updates Office when you choose**: one guided routine turns updates on, opens the updater, then turns them off again.
- **Reminds you monthly**: a pop-up on the 2nd Wednesday of each month (the week Microsoft usually ships fixes), with a *Start update* button.

Office itself keeps working normally the whole time.

## Quick start

### Option A: disk image (double-click)

1. Get **Microsoft AutoUpdate Remover.dmg**:
   - from the [Releases](../../releases) page, or
   - build it yourself on your Mac: `bash build_dmg.sh` (output goes to `dist/`).
2. Open the `.dmg` and double-click **Open friendly script** (or right-click → Open).
3. Terminal opens with a menu. Press a number.

> A `.dmg` you build yourself opens straight away. One downloaded from Releases is unsigned, so the first time macOS may block it: open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**.

### Option B: run the script directly

```bash
bash src/ms_autoupdate_removal.sh
```

**Do not use `sudo`.** The script asks for your password only for the steps that need it, and the monthly reminder must belong to your own user account.

## The menu

```
==================================================================
   Microsoft AutoUpdate Remover   v2.2
==================================================================
   Automatic updates:  ON  (Office updates itself)
   Monthly reminder:   not set

   1  Turn OFF automatic updates      (backup kept, can be undone)
   2  Turn ON automatic updates       (restore from backup)
   3  Update Office now               (on > update > off, ~10 min)
   4  Set up a monthly reminder       (2nd Wednesday, 10:00)
   5  Preview option 1 only           (dry run, changes nothing)
   6  Help
   Q  Quit
```

Every action shows you what it will change and waits for **Enter**. **Esc** cancels at any question.

## Command-line options

| Option | What it does |
|---|---|
| *(none)* | Opens the menu |
| `--remove` | Turn off automatic updates (components moved to backup) |
| `--remove --dry-run` | Show what would change, change nothing |
| `--remove --no-backup` | Delete permanently, with no undo |
| `--restore` | Put the newest backup back and restart the services |
| `--update-cycle` | Guided update: restore → update → remove |
| `--remind` | Install the monthly reminder (run without sudo) |
| `--remind-off` | Remove the reminder |
| `--help` | Show usage |

## The four components

| # | File | Role |
|---|---|---|
| 1 | `/Library/Application Support/Microsoft/MAU2.0/Microsoft AutoUpdate.app` | The updater app |
| 2 | `/Library/LaunchAgents/com.microsoft.update.agent.plist` | Starts update checks at each login |
| 3 | `/Library/LaunchDaemons/com.microsoft.autoupdate.helper.plist` | Starts the helper as a system service |
| 4 | `/Library/PrivilegedHelperTools/com.microsoft.autoupdate.helper` | Installs updates with administrator rights |

## How it works

**Removal**
1. Stops the services (`launchctl bootout`) and any running updater processes. Deleting the files alone would leave them running until the next restart.
2. Moves each component into `/Users/Shared/MAU_Backup/<date-time>/`, keeping its original folder structure, and writes a `manifest.txt` listing what was moved.
3. Checks that each item is really gone and reports *Removed*, *Not found* or *Failed*.

**Restore** moves the items from the newest backup back into place, sets their ownership back to `root:wheel`, and starts the services again.

**Reminder** installs a per-user LaunchAgent (`~/Library/LaunchAgents/local.office-update-reminder.plist`) and a copy of the script in `~/Library/Application Support/MAU-Reminder/`, so the reminder keeps working after you eject the disk image. It checks daily at 10:00 and at each login, and shows the pop-up only if:
- automatic updates are off, **and**
- today is on or after the 2nd Wednesday of the month, **and**
- you haven't done this month's update yet.

So a Mac that was off on the day still gets reminded later.

## Turning updates back on

- Menu option **2** (or `--restore`), or
- download the latest update from Microsoft: <https://learn.microsoft.com/en-us/officeupdates/update-history-office-for-mac>

Installing or updating Office with Microsoft's own installer puts AutoUpdate back. Run option 1 again afterwards if you want it off.

## Troubleshooting

| Problem | Fix |
|---|---|
| *"cannot be opened because it is from an unidentified developer"* | System Settings → Privacy & Security → **Open Anyway** |
| An item shows **Failed** | Give Terminal Full Disk Access (System Settings → Privacy & Security → Full Disk Access), then try again |
| The reminder's *Start update* button does nothing | System Settings → Privacy & Security → Automation → allow control of **Terminal** |
| You pressed Esc during *Update Office now* | Updates are **on**. Choose option 1 to turn them off again |
| `build_dmg.sh` says Finder could not arrange the window | The `.dmg` still works. Allow Terminal to control Finder (Privacy & Security → Automation) and build again for the styled window |

## Development

Requirements: bash 3.2 or later (the macOS default), Python 3.9 or later for the tests, and [ShellCheck](https://www.shellcheck.net/) for linting.

```bash
# Lint
shellcheck -s bash src/ms_autoupdate_removal.sh build_dmg.sh

# Tests (run on Linux or macOS; they never touch the real /Library)
python3 -m unittest discover -s tests -v

# Build the disk image (macOS only)
bash build_dmg.sh

# Regenerate icons and background (needs Pillow and the DejaVu fonts)
python3 tools/make_assets.py
```

The tests set `MAU_TEST_ROOT` (a fake folder tree) and `HOME`, and drive the script through a pseudo-terminal, so the Enter/Esc prompts behave as they do in Terminal. macOS-only commands are skipped in that mode.

GitHub Actions ([`.github/workflows/ci.yml`](.github/workflows/ci.yml)) runs the lint and the tests on Linux and macOS, then builds the `.dmg` on every push. Pushing a `v*` tag publishes a release. See [docs/RELEASING.md](docs/RELEASING.md).

## Project layout

```
.
├── src/
│   ├── ms_autoupdate_removal.sh   # the tool (becomes "Open friendly script.command")
│   └── Help.txt                   # shipped inside the disk image
├── assets/                        # icons and the disk image background
├── build_dmg.sh                   # builds dist/Microsoft AutoUpdate Remover.dmg
├── tests/test_script.py           # automated tests
├── tools/make_assets.py           # regenerates the artwork
├── docs/
│   ├── RELEASING.md
│   └── images/dmg-window.png
├── .github/workflows/ci.yml
├── CHANGELOG.md
└── LICENSE
```

## Disclaimer

This is an independent personal tool. It is not affiliated with, endorsed by, or supported by Microsoft. "Microsoft", "Office" and "Microsoft AutoUpdate" are trademarks of Microsoft Corporation. You use it at your own risk; keep Office updated.

> *Don't ever back an opponent into a corner. You'll never know what one is willing to do once they realize they have nothing to lose. Always provide an exit by design.*

## License

[MIT](LICENSE)
