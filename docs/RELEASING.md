# Releasing a new version

1. **Change the version** in `src/ms_autoupdate_removal.sh`:
   - the header line `# ms_autoupdate_removal.sh  -  vX.Y`
   - `VERSION="X.Y"`
2. **Add an entry** at the top of `CHANGELOG.md`.
3. **Check locally**:
   ```bash
   shellcheck -s bash src/ms_autoupdate_removal.sh build_dmg.sh tests/real_mac.sh
   python3 -m unittest discover -s tests -v
   bash build_dmg.sh        # then open dist/*.dmg and try it
   ```
4. **Commit and push**:
   ```bash
   git add -A
   git commit -m "Release vX.Y.Z"
   git push
   ```
5. **Wait for CI to pass**: the repository's **Actions** tab shows a green tick.
6. **Tag the release** (this triggers the release job):
   ```bash
   git tag -a vX.Y.Z -m "vX.Y.Z"
   git push origin vX.Y.Z
   ```
7. The **Releases** page then shows `vX.Y.Z` with the `.dmg` attached.

## Version numbers

- **Patch** (2.2.1): a fix that changes no behaviour you'd notice.
- **Minor** (2.3.0): a new option or menu item; old ones still work.
- **Major** (3.0.0): something that used to work now works differently. Example: v2.2 needed `--remove` where earlier versions removed by default.

## About signing

Release `.dmg` files are **not signed or notarized**, so on another Mac Gatekeeper asks the user to allow them once (System Settings → Privacy & Security → Open Anyway). Signing would remove that step, but it needs a paid Apple Developer membership. For personal use, building locally with `bash build_dmg.sh` avoids the prompt entirely.
