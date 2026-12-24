"""
Tests for src/ms_autoupdate_removal.sh

They run the real script, but every macOS command that could reach the network
or change the system (curl, installer, sudo, launchctl, ...) is replaced by a
small stand-in placed first on PATH. /Applications and /Library are redirected
to a temporary folder. The stand-ins log their calls, so the tests can check
the exact installer options used.

The real installer and launchd are covered by the "Real Mac" job in CI.

Run:  python3 -m unittest discover -s tests -v
"""

import os
import plistlib
import pty
import select
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent.parent / "src" / "ms_autoupdate_removal.sh"
BASH = os.environ.get("TEST_BASH", "bash")
CDN = "https://res.public.onecdn.static.microsoft/pr/MacAutoupdate/"
MAU = [
    "Library/Application Support/Microsoft/MAU2.0/Microsoft AutoUpdate.app",
    "Library/LaunchAgents/com.microsoft.update.agent.plist",
    "Library/LaunchDaemons/com.microsoft.autoupdate.helper.plist",
    "Library/PrivilegedHelperTools/com.microsoft.autoupdate.helper",
]
OLD, NEW = "16.107.26030819", "16.118.26121929"
KEYS = {"ENTER": b"\r", "ESC": b"\x1b"}

STUB = r'''
import os, plistlib, re, sys
from pathlib import Path
name, args = Path(sys.argv[1]).name, sys.argv[2:]
root, state = Path(os.environ["MAU_TEST_ROOT"]), Path(os.environ["STUB_STATE"])
flag = lambda f: (state / f).exists()
with open(state / "calls.log", "a") as log:
    log.write(name + " " + " ".join(args) + "\n")
MAU = %r

def set_app(app, version):
    c = root / "Applications" / f"Microsoft {app}.app" / "Contents"
    c.mkdir(parents=True, exist_ok=True)
    (c / "Info.plist").write_bytes(plistlib.dumps({"CFBundleVersion": version}))

if name == "uname": print("Darwin")
elif name == "sw_vers": print(os.environ.get("STUB_MACOS", "27.4"))
elif name == "id": print("501")
elif name == "stat": print("tester")
elif name == "sudo":
    if args == ["-v"]: sys.exit(0)
    os.execvp(args[0], args)
elif name == "defaults":
    try: print(plistlib.loads(Path(args[1] + ".plist").read_bytes())[args[2]])
    except (OSError, KeyError): sys.exit(1)
elif name == "curl":
    if flag("offline"): sys.exit(6)
    url = args[-1]
    if "-o" in args and "/dev/null" in args:
        link = url.split("=")[-1]
        v = os.environ.get("STUB_LATEST", "%s")
        host = os.environ.get("STUB_CDN", "%s")
        files = {"525133": f"Microsoft_365_and_Office_{v}_Installer.pkg",
                 "525134": f"Microsoft_Word_{v}_Installer.pkg",
                 "525135": f"Microsoft_Excel_{v}_Installer.pkg",
                 "525136": f"Microsoft_PowerPoint_{v}_Installer.pkg",
                 "525137": f"Microsoft_Outlook_{v}_Installer.pkg",
                 "830196": "Microsoft_AutoUpdate_4.87.26121439_Updater.pkg"}
        print(host + files[link], end="")
    else:
        Path(args[args.index("-o") + 1]).write_text(url)
elif name == "pkgutil":
    mode = os.environ.get("STUB_SIGNATURE", "good")
    if mode == "none": print("   Status: no signature"); sys.exit(1)
    who = {"other": "Someone Else (ABCDE12345)"}.get(mode, "Microsoft Corporation (UBF8T346G9)")
    status = "signed by untrusted certificate" if mode == "untrusted" else \
             "signed by a developer certificate issued by Apple for distribution"
    print(f"   Status: {status}\n   Certificate Chain:\n    1. Developer ID Installer: {who}\n"
          "       ------\n    2. Developer ID Certification Authority")
elif name == "installer":
    if flag("installer_fails"): sys.exit(1)
    pkg = Path(args[args.index("-pkg") + 1]).name
    m = re.match(r"Microsoft_(\w+?)_([\d.]+)_", pkg)
    skip = "-applyChoiceChangesXML" in args
    if skip:
        c = plistlib.loads(Path(args[args.index("-applyChoiceChangesXML") + 1]).read_bytes())
        assert c == [{"choiceIdentifier": "com.microsoft.autoupdate",
                      "choiceAttribute": "selected", "attributeSetting": 0}], c
    if m[1] != "AutoUpdate" and not flag("installer_lies"): set_app(m[1], m[2])
    if not skip or flag("package_adds_mau"):
        for p in MAU:
            (root / p).parent.mkdir(parents=True, exist_ok=True); (root / p).write_text("mau")
elif name == "launchctl":
    loaded = state / "loaded"
    if args[0] == "bootstrap" and not flag("launchd_refuses"): loaded.touch()
    elif args[0] == "bootout" and "reminder" in args[1]: loaded.unlink(missing_ok=True)
    elif args[0] == "print": sys.exit(0 if loaded.exists() else 113)
elif name == "osascript":
    sys.stdin.read(); print("button returned:" + os.environ.get("STUB_BUTTON", ""))
elif name == "pgrep": sys.exit(0 if flag("running_" + args[-1].split()[-1]) else 1)
''' % (MAU, NEW, CDN)
COMMANDS = ("uname sw_vers id stat sudo defaults curl pkgutil installer launchctl "
            "osascript open pgrep pkill").split()


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="mau test & "))    # awkward on purpose
        self.root, self.home, self.state = (self.tmp / d for d in ("root", "home", "state"))
        self.bin = self.tmp / "bin"
        for d in (self.root, self.home, self.state, self.bin):
            d.mkdir()
        (self.tmp / "stub.py").write_text(STUB)
        for c in COMMANDS:
            f = self.bin / c
            f.write_text(f'#!/bin/sh\nexec "{sys.executable}" "{self.tmp}/stub.py" "$0" "$@"\n')
            f.chmod(0o755)
        self.remind_dir = self.home / "Library/Application Support/MAU-Reminder"

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def app(self, name, version, store=False):
        c = self.root / "Applications" / f"Microsoft {name}.app" / "Contents"
        c.mkdir(parents=True, exist_ok=True)
        (c / "Info.plist").write_bytes(plistlib.dumps({"CFBundleVersion": version}))
        if store:
            (c / "_MASReceipt").mkdir()

    def version(self, name):
        f = self.root / "Applications" / f"Microsoft {name}.app/Contents/Info.plist"
        return plistlib.loads(f.read_bytes())["CFBundleVersion"]

    def add_mau(self):
        for p in MAU:
            (self.root / p).parent.mkdir(parents=True, exist_ok=True)
            (self.root / p).write_text("mau")

    def mau(self):
        return [(self.root / p).exists() for p in MAU]

    def flag(self, name):
        (self.state / name).touch()

    def calls(self, name):
        log = self.state / "calls.log"
        lines = log.read_text().splitlines() if log.exists() else []
        return [x for x in lines if x.startswith(name + " ")]

    def env(self, **extra):
        e = dict(os.environ, MAU_TEST_ROOT=str(self.root), HOME=str(self.home), NO_COLOR="1",
                 STUB_STATE=str(self.state), TMPDIR=str(self.tmp),
                 PATH=f"{self.bin}:{os.environ['PATH']}")
        e.update(extra)
        return e

    def run_plain(self, *args, **env):
        p = subprocess.run([BASH, str(SCRIPT), *args], env=self.env(**env), text=True,
                           stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT, start_new_session=True, timeout=60)
        return p.stdout, p.returncode

    def run_tty(self, args, steps, **env):
        """steps: (text to wait for, key to press) pairs."""
        pid, fd = pty.fork()
        if pid == 0:
            try:
                os.execvpe(BASH, [BASH, str(SCRIPT), *args], self.env(**env))
            finally:
                os._exit(127)
        out, seen, steps, end = b"", 0, list(steps), time.time() + 45
        while time.time() < end:
            if select.select([fd], [], [], 0.1)[0]:
                try:
                    chunk = os.read(fd, 4096)
                except OSError:
                    break
                if not chunk:
                    break
                out += chunk
            if steps and steps[0][0].encode() in out[seen:]:
                seen = len(out)
                key = steps.pop(0)[1]
                time.sleep(0.1)
                os.write(fd, KEYS.get(key, key.encode()))
        else:
            os.kill(pid, 9)
        code = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
        os.close(fd)
        self.assertEqual(steps, [], out.decode(errors="replace"))
        return out.decode(errors="replace"), code


class TestUpdate(Base):
    def test_updates_only_what_is_behind_without_autoupdate(self):
        self.app("Word", OLD); self.app("Excel", NEW); self.app("OneNote", OLD)
        out, code = self.run_plain("--update", "--yes")
        self.assertEqual(code, 0, out)
        self.assertEqual([self.version(a) for a in ("Word", "Excel", "OneNote")], [NEW] * 3)
        installs = self.calls("installer")
        self.assertEqual(len(installs), 2)
        self.assertTrue(all("-applyChoiceChangesXML" in c for c in installs))
        self.assertIn(f"Microsoft_OneNote_{NEW}_Updater.pkg", installs[1])
        self.assertEqual(self.mau(), [False] * 4)

    def test_confirm_with_enter_and_cancel_with_esc(self):
        self.app("Word", OLD)
        out, code = self.run_tty(["--update"], [("Esc = cancel.", "ESC")])
        self.assertEqual((code, self.version("Word")), (2, OLD), out)
        out, code = self.run_tty(["--update"], [("Esc = cancel.", "ENTER")])
        self.assertEqual((code, self.version("Word")), (0, NEW), out)

    def test_dry_run_downloads_nothing(self):
        self.app("Word", OLD)
        out, code = self.run_plain("--update", "--dry-run", "--yes")
        self.assertEqual((code, self.version("Word")), (0, OLD), out)
        self.assertEqual(self.calls("installer") + self.calls("sudo"), [])

    def test_bad_signatures_are_never_installed(self):
        for mode in ("none", "other", "untrusted"):
            with self.subTest(mode):
                self.app("Word", OLD)
                out, code = self.run_plain("--update", "--yes", STUB_SIGNATURE=mode)
                self.assertEqual(code, 1, out)
                self.assertIn("not signed by Microsoft", out)
                self.assertEqual(self.calls("installer"), [])

    def test_success_needs_the_version_to_change(self):
        self.app("Word", OLD); self.flag("installer_lies")
        out, code = self.run_plain("--update", "--yes")
        self.assertEqual(code, 1, out)
        self.assertIn("Failed", out)

    def test_installer_error_is_reported(self):
        self.app("Word", OLD); self.flag("installer_fails")
        self.assertEqual(self.run_plain("--update", "--yes")[1], 1)

    def test_autoupdate_added_by_a_package_is_removed(self):
        self.app("Word", OLD); self.flag("package_adds_mau")
        out, code = self.run_plain("--update", "--yes")
        self.assertEqual((code, self.mau()), (0, [False] * 4), out)

    def test_existing_autoupdate_is_left_alone(self):
        self.app("Word", OLD); self.add_mau()
        out, code = self.run_plain("--update", "--yes")
        self.assertEqual((code, self.mau()), (0, [True] * 4), out)

    def test_open_app_blocks_the_install(self):
        self.app("Word", OLD); self.flag("running_Word")
        out, code = self.run_plain("--update", "--yes")
        self.assertEqual((code, self.calls("installer")), (1, []), out)

    def test_offline_is_not_reported_as_up_to_date(self):
        self.app("Word", OLD); self.flag("offline")
        out, code = self.run_plain("--update", "--yes")
        self.assertEqual(code, 1, out)
        self.assertNotIn("Nothing to update", out)
        self.assertEqual(self.run_plain("--status")[1], 1)

    def test_links_outside_microsoft_are_refused(self):
        for bad in ("https://evil.example/", "https://evilmicrosoft.com/",
                    "http://res.public.onecdn.static.microsoft/",
                    "https://www.microsoft.com@evil.example/"):
            with self.subTest(bad):
                self.app("Word", OLD)
                out, code = self.run_plain("--update", "--yes", STUB_CDN=bad)
                self.assertEqual((code, self.calls("installer")), (1, []), out)

    def test_old_macos_is_refused(self):
        self.app("Word", OLD)
        out, code = self.run_plain("--update", "--yes", STUB_MACOS="14.8")
        self.assertEqual((code, self.calls("installer")), (1, []), out)

    def test_app_store_apps_are_skipped(self):
        self.app("Word", OLD, store=True)
        out, code = self.run_plain("--update", "--yes")
        self.assertIn("App Store", out)
        self.assertEqual((code, self.calls("installer")), (0, []))

    def test_temporary_files_are_removed(self):
        self.app("Word", OLD)
        before = set(Path("/tmp").glob("office-update.*"))
        self.run_plain("--update", "--yes")
        self.assertEqual(set(Path("/tmp").glob("office-update.*")), before)
        self.assertEqual(list(self.tmp.glob("office-download.*")), [])


class TestAutoUpdate(Base):
    def test_remove(self):
        self.add_mau()
        out, code = self.run_tty(["--remove"], [("Esc = cancel.", "ENTER")])
        self.assertEqual((code, self.mau()), (0, [False] * 4), out)
        self.assertTrue(any("bootout system/" in c for c in self.calls("launchctl")))

    def test_remove_cancel_and_dry_run_change_nothing(self):
        self.add_mau()
        self.assertEqual(self.run_tty(["--remove"], [("Esc = cancel.", "ESC")])[1], 2)
        self.assertEqual(self.run_plain("--remove", "--dry-run", "--yes")[1], 0)
        self.assertEqual(self.mau(), [True] * 4)

    def test_old_backup_is_mentioned_but_never_touched(self):
        b = self.root / "Users/Shared/MAU_Backup/2026-12-04_100000"
        b.mkdir(parents=True)
        out, code = self.run_plain("--remove", "--yes")
        self.assertIn("no longer used", out)
        self.assertTrue(b.exists())

    def test_enable_updates_installs_a_verified_copy(self):
        out, code = self.run_plain("--enable-updates", "--yes")
        self.assertEqual((code, self.mau()), (0, [True] * 4), out)
        self.assertEqual(len(self.calls("pkgutil")), 1)


class TestReminder(Base):
    def test_install_is_verified_and_plist_is_valid(self):
        self.remind_dir.mkdir(parents=True)
        (self.remind_dir / "last_done").write_text("2026-12")
        out, code = self.run_plain("--remind", "--yes")
        self.assertEqual(code, 0, out)
        p = plistlib.loads((self.home / "Library/LaunchAgents/local.office-update-reminder.plist").read_bytes())
        self.assertEqual(p["ProgramArguments"][1:],
                         [str(self.remind_dir / "ms_autoupdate_removal.sh"), "--reminder-check"])
        self.assertFalse((self.remind_dir / "last_done").exists())

    def test_install_fails_loudly_when_launchd_refuses(self):
        self.flag("launchd_refuses")
        out, code = self.run_plain("--remind", "--yes")
        self.assertEqual(code, 1)
        self.assertIn("will NOT run", out)

    def check(self, button="", **env):
        before = len(self.calls("osascript"))
        out, code = self.run_plain("--reminder-check", STUB_BUTTON=button, **env)
        self.assertEqual(code, 0, out)
        return len(self.calls("osascript")) > before

    def test_alerts_on_main_release_only(self):
        self.app("Word", "16.118.26121000")
        self.assertFalse(self.check())
        self.app("Word", "16.117.26111000")
        self.assertTrue(self.check("Start update"))
        self.assertIn("Update Office.command", self.calls("open")[0])

    def test_silent_when_offline_or_autoupdate_is_on(self):
        self.app("Word", OLD); self.flag("offline")
        self.assertFalse(self.check())
        (self.state / "offline").unlink(); self.add_mau()
        self.assertFalse(self.check())

    def test_snooze_expires(self):
        self.app("Word", OLD)
        self.assertTrue(self.check("Next week"))
        until = int((self.remind_dir / "snooze_until").read_text())
        self.assertAlmostEqual(until - time.time(), 7 * 86400 - 7200, delta=60)
        self.assertFalse(self.check())
        (self.remind_dir / "snooze_until").write_text("1")
        self.assertTrue(self.check("Tomorrow"))

    def test_remind_off(self):
        self.run_plain("--remind", "--yes")
        self.assertEqual(self.run_plain("--remind-off", "--yes")[1], 0)
        self.assertFalse(self.remind_dir.exists() or (self.state / "loaded").exists())


class TestMenuAndOptions(Base):
    def test_menu(self):
        self.app("Word", OLD)
        out, code = self.run_tty([], [("to quit.", "1"), ("return to the menu.", " "), ("to quit.", "q")])
        self.assertEqual(code, 0, out)
        self.assertIn("Behind", out)

    def test_old_options_explain_themselves(self):
        for opt in ("--restore", "--no-backup", "--update-cycle", "--bogus"):
            self.assertEqual(self.run_plain(opt)[1], 1, opt)

    def test_refuses_without_terminal(self):
        out, code = self.run_plain("--remove")
        self.assertIn("needs an interactive Terminal", out)

    def test_help(self):
        out, code = self.run_plain("--help")
        self.assertIn("Usage:", out)
        self.assertNotIn("set -u", out)


if __name__ == "__main__":
    unittest.main()
