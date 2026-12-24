# Microsoft AutoUpdate Remover

Keeps Office for Mac up to date **without** Microsoft AutoUpdate (MAU). It removes the updater, tells you when Office is really out of date, and installs Microsoft's own packages with AutoUpdate left out.

![The disk image window](docs/images/dmg-window.png)

> **Read this first.** Without AutoUpdate, Office gets security fixes only when you run an update. Set up the reminder (menu option 4). AutoUpdate also serves Microsoft Defender, Company Portal and Windows App; this tool does not update those.

---

## Contents

- [What it does](#what-it-does)
- [Quick start](#quick-start)
- [The menu](#the-menu)
- [Command-line options](#command-line-options)
- [Requirements](#requirements)
- [How it works](#how-it-works)
- [Turning automatic updates back on](#turning-automatic-updates-back-on)
- [Troubleshooting](#troubleshooting)
- [Development](#development)
- [Project layout](#project-layout)
- [Disclaimer](#disclaimer)
- [License](#license)

## What it does

- **Checks** your Word, Excel, PowerPoint, Outlook and OneNote versions against Microsoft's latest.
- **Updates** the ones that are behind, using Microsoft's signed packages, without installing AutoUpdate.
- **Removes AutoUpdate**: its background services and its four components.
- **Reminds you** only when a newer main Office release exists.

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
   Microsoft AutoUpdate Remover   v3.0
==================================================================
   Microsoft AutoUpdate:  not installed
   Update reminder:       running

   1  Check Office versions           (changes nothing)
   2  Update Office now               (without AutoUpdate)
   3  Remove Microsoft AutoUpdate
   4  Remove the update reminder
   5  Put Microsoft AutoUpdate back   (fresh copy from Microsoft)
   6  Help
   Q  Quit
```

Everything that changes your Mac asks first: **Enter** continues, **Esc** cancels.

## Command-line options

| Option | What it does |
|---|---|
| *(none)* | Opens the menu |
| `--status` | Compare installed and latest versions |
| `--update` | Update the Office apps that are behind |
| `--remove` | Remove Microsoft AutoUpdate |
| `--enable-updates` | Install a fresh AutoUpdate from Microsoft |
| `--remind` / `--remind-off` | Set up or remove the reminder (run without sudo) |
| `--dry-run` | With `--update`, `--remove` or `--enable-updates`: change nothing |
| `--help` | Show usage |

## Requirements

- macOS 15 or later (current Office builds need it).
- Office installed from Microsoft: Microsoft 365, Office 2024, or Office LTSC for Mac 2024 or 2021. Microsoft uses [the same installer](https://learn.microsoft.com/deployoffice/mac/deployment-options-for-office-for-mac) for subscriptions and LTSC. Your license is not touched.
- Apps from the Mac App Store are skipped, because the App Store updates them.

## How it works

**Update**
1. Reads each app's version and asks Microsoft's permanent download links for the latest one.
2. Downloads the packages over HTTPS, from Microsoft addresses only.
3. Copies each package to a folder only root can write to, then checks that Microsoft signed it.
4. Runs Apple's `installer` with the `com.microsoft.autoupdate` part switched off.
5. Reads the versions again. An update counts only if the version on disk changed. If a package brought AutoUpdate back, it is removed.

**Remove** stops the services and deletes these four items:

| File | Role |
|---|---|
| `/Library/Application Support/Microsoft/MAU2.0/Microsoft AutoUpdate.app` | The updater app |
| `/Library/LaunchAgents/com.microsoft.update.agent.plist` | Starts update checks at login |
| `/Library/LaunchDaemons/com.microsoft.autoupdate.helper.plist` | Starts the helper as a system service |
| `/Library/PrivilegedHelperTools/com.microsoft.autoupdate.helper` | Installs updates with administrator rights |

**Reminder** installs a per-user LaunchAgent and a copy of the script in `~/Library/Application Support/MAU-Reminder/`. It checks daily at 10:00 and at login. The pop-up appears only when AutoUpdate is absent and a main release is newer than yours (16.117 → 16.118). Microsoft also ships small builds almost weekly. Those stay silent, but `--update` installs them.

## Turning automatic updates back on

Menu option **5** (or `--enable-updates`) downloads the current AutoUpdate from Microsoft.

Installing Office yourself with Microsoft's installer also brings AutoUpdate back. Choose option 3 afterwards to remove it.

## Troubleshooting

| Problem | Fix |
|---|---|
| *"cannot be opened because it is from an unidentified developer"* | System Settings → Privacy & Security → **Open Anyway** |
| *Could not remove* or an app shows **Failed** | Allow Terminal under System Settings → Privacy & Security → App Management (or Full Disk Access), then try again |
| *macOS did not load the reminder* | Check System Settings → General → Login Items & Extensions, then set it up again |
| *Some versions could not be checked* | Check your connection. The tool needs `go.microsoft.com` and `res.public.onecdn.static.microsoft` |
| `build_dmg.sh` says Finder could not arrange the window | The `.dmg` still works. Allow Terminal to control Finder (Privacy & Security → Automation) and build again for the styled window |

## Development

Requirements: bash 3.2 or later (the macOS default), Python 3.9 or later for the tests, and [ShellCheck](https://www.shellcheck.net/) for linting.

```bash
# Lint
shellcheck -s bash src/ms_autoupdate_removal.sh build_dmg.sh tests/real_mac.sh

# Tests (run on Linux or macOS; they never touch the real /Library)
python3 -m unittest discover -s tests -v

# Build the disk image (macOS only)
bash build_dmg.sh

# Regenerate icons and background (needs Pillow and the DejaVu fonts)
python3 tools/make_assets.py
```

The tests replace every macOS command that could change the system with a stand-in, and redirect `/Applications` and `/Library` to a temporary folder. `tests/real_mac.sh` does the real thing on a throwaway CI Mac: it installs Word, puts AutoUpdate back, removes it, and loads the reminder.

GitHub Actions ([`.github/workflows/ci.yml`](.github/workflows/ci.yml)) runs all of this, then builds the `.dmg`. Pushing a `v*` tag publishes a release. See [docs/RELEASING.md](docs/RELEASING.md).

## Project layout

```
.
├── src/
│   ├── ms_autoupdate_removal.sh   # the tool (becomes "Open friendly script.command")
│   └── Help.txt                   # shipped inside the disk image
├── assets/                        # icons and the disk image background
├── build_dmg.sh                   # builds dist/Microsoft AutoUpdate Remover.dmg
├── tests/
│   ├── test_script.py             # automated tests
│   └── real_mac.sh                # end-to-end check, CI only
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
