# Changelog

All notable changes to this project. Format based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions follow [Semantic Versioning](https://semver.org/).

## [3.0.0] - Unreleased

Office is now updated **without** Microsoft AutoUpdate, instead of bringing it back every month.

### Added
- `--status`: compares the installed Office versions with Microsoft's latest.
- `--update`: downloads Microsoft's own packages, checks that Microsoft signed them, installs them with the AutoUpdate component left out, then reads the versions again to confirm.
- `--enable-updates`: installs a fresh AutoUpdate from Microsoft (the way back).
- A CI job that runs the real installer and `launchctl` on a Mac.

### Changed
- **Breaking:** `--remove` deletes AutoUpdate instead of moving it to a backup.
- The reminder appears only when a main Office release is newer than yours, not on a fixed date. Setup fails with a message if macOS did not load it.
- *Start update* no longer needs permission to control Terminal.

### Removed
- **Breaking:** `--restore`, `--no-backup` and `--update-cycle`. Each prints what replaces it.
- The "Already done" button and the `last_done` marker, which could record an update that never happened.

### Fixed
- The 2nd-Wednesday reminder could fire before that month's security fixes were released.
- Retrying a partly failed removal split the backup, and restore then reported success with 1 of 4 parts back.
- Restore trusted a folder that other programs could create first.

## [2.2.0] - 2026-12-04

### Added
- Friendly menu when the script is run with no options (what double-clicking opens).
- Disk image builder (`build_dmg.sh`) with a styled window, custom icons and `Help.txt`.
- Automated tests (`tests/test_script.py`) and GitHub Actions CI: ShellCheck, tests on Linux and macOS, `.dmg` build, and releases on version tags.
- Warning when started with `sudo` (not needed, and it breaks the reminder).

### Changed
- **Breaking:** removal now needs `--remove`; running with no options opens the menu.
- Cancelling now exits with code 2 instead of 0, so the guided update can tell a cancel from a success.
- The builder clears the "downloaded from the internet" flag so the launcher isn't blocked by Gatekeeper.

## [2.1.0] - 2026-12-04

### Added
- Monthly reminder (`--remind`, `--remind-off`): pop-up on the 2nd Wednesday of each month, with catch-up if the Mac was off on the day.
- Guided update routine (`--update-cycle`): restore → update → remove.

## [2.0.0] - 2026-12-04

### Added
- Reversible removal: components are moved into `/Users/Shared/MAU_Backup/<date-time>/` with a manifest; `--restore` puts them back.
- `--dry-run` and `--no-backup` options.
- Stops the services and processes before moving the files.
- Status tables before and after, with Exists / Removed / Not found / Failed.
- Enter to continue and Esc to cancel at every prompt; the password is asked for only after you confirm.

## [1.0.0]

- Original script: lists and deletes the four MAU components.
