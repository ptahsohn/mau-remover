"""
Tests for src/ms_autoupdate_removal.sh

They run the real script against a fake folder tree (MAU_TEST_ROOT) and a
fake home folder, and drive it through a pseudo-terminal so the Enter / Esc
prompts behave exactly as in Terminal. macOS-only commands (launchctl,
osascript, open) are skipped automatically in this test mode, so the tests
run on Linux and macOS alike.

Run:  python3 -m unittest discover -s tests -v
"""

import os
import pty
import select
import shutil
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent.parent / "src" / "ms_autoupdate_removal.sh"

COMPONENTS = [
    "Library/Application Support/Microsoft/MAU2.0/Microsoft AutoUpdate.app",
    "Library/LaunchAgents/com.microsoft.update.agent.plist",
    "Library/LaunchDaemons/com.microsoft.autoupdate.helper.plist",
    "Library/PrivilegedHelperTools/com.microsoft.autoupdate.helper",
]

KEYS = {"ENTER": b"\r", "ESC": b"\x1b", "SPACE": b" "}


class ScriptTestCase(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="mau-test-"))
        self.root = self.tmp / "root"
        self.home = self.tmp / "home"
        self.home.mkdir()
        self.install_components()

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    # -- helpers -------------------------------------------------------------
    def install_components(self):
        for rel in COMPONENTS:
            p = self.root / rel
            if rel.endswith(".app"):
                (p / "Contents").mkdir(parents=True, exist_ok=True)
                (p / "Contents" / "bin").write_bytes(b"x" * 2048)
            else:
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_text("x")

    def present(self):
        return [(self.root / rel).exists() for rel in COMPONENTS]

    @property
    def backup_base(self):
        return self.root / "Users" / "Shared" / "MAU_Backup"

    @property
    def remind_dir(self):
        return self.home / "Library" / "Application Support" / "MAU-Reminder"

    def env(self, today="2026-12-04", **extra):
        e = dict(os.environ)
        e.update(MAU_TEST_ROOT=str(self.root), HOME=str(self.home),
                 MAU_TEST_TODAY=today, NO_COLOR="1")
        e.update(extra)
        return e

    def run_tty(self, args, keys=(), env=None, settle=0.5):
        """Run the script in a pseudo-terminal, typing `keys` one by one.
        Returns (output, exit_code)."""
        env = env or self.env()
        pid, fd = pty.fork()
        if pid == 0:  # child
            os.execvpe("bash", ["bash", str(SCRIPT), *args], env)
        out = bytearray()

        def drain(seconds):
            end = time.time() + seconds
            while time.time() < end:
                r, _, _ = select.select([fd], [], [], 0.05)
                if r:
                    try:
                        chunk = os.read(fd, 4096)
                    except OSError:
                        return
                    if not chunk:
                        return
                    out.extend(chunk)

        for k in keys:
            drain(settle)
            os.write(fd, KEYS.get(k, k.encode() if isinstance(k, str) else k))
        drain(settle * 3)
        _, status = os.waitpid(pid, 0)
        os.close(fd)
        code = os.waitstatus_to_exitcode(status)
        return out.decode(errors="replace"), code

    def run_plain(self, args, env=None):
        """Run without a terminal (as the background schedule does)."""
        p = subprocess.run(["bash", str(SCRIPT), *args], env=env or self.env(),
                           stdin=subprocess.DEVNULL, capture_output=True, text=True,
                           start_new_session=True, timeout=30)
        return p.stdout + p.stderr, p.returncode


class TestRemoveAndRestore(ScriptTestCase):
    def test_esc_at_intro_changes_nothing(self):
        out, code = self.run_tty(["--remove"], ["ESC"])
        self.assertIn("Cancelled. Nothing was changed.", out)
        self.assertEqual(code, 2)
        self.assertEqual(self.present(), [True] * 4)

    def test_space_is_ignored_and_esc_cancels_at_confirm(self):
        out, code = self.run_tty(["--remove"], ["ENTER", "SPACE", "ESC"])
        self.assertIn("Existing components: 4", out)
        self.assertEqual(code, 2)
        self.assertEqual(self.present(), [True] * 4)

    def test_full_removal_moves_everything_to_backup(self):
        out, code = self.run_tty(["--remove"], ["ENTER", "ENTER"])
        self.assertEqual(code, 0, out)
        self.assertIn("Successfully removed: 4", out)
        self.assertEqual(self.present(), [False] * 4)
        backups = list(self.backup_base.iterdir())
        self.assertEqual(len(backups), 1)
        manifest = (backups[0] / "manifest.txt").read_text().splitlines()
        self.assertEqual(manifest, ["/" + rel for rel in COMPONENTS])
        for rel in COMPONENTS:
            self.assertTrue((backups[0] / rel).exists(), rel)

    def test_nothing_to_remove(self):
        self.run_tty(["--remove"], ["ENTER", "ENTER"])
        out, code = self.run_tty(["--remove"], ["ENTER"])
        self.assertIn("Nothing to remove", out)
        self.assertEqual(code, 0)

    def test_partial_install_reports_not_found(self):
        (self.root / COMPONENTS[1]).unlink()
        out, code = self.run_tty(["--remove"], ["ENTER", "ENTER"])
        self.assertIn("Not found", out)
        self.assertIn("Successfully removed: 3", out)
        self.assertIn("Already absent:       1", out)

    def test_dry_run_changes_nothing(self):
        out, code = self.run_tty(["--remove", "--dry-run"], ["ENTER", "ENTER"])
        self.assertIn("Would be removed:     4", out)
        self.assertEqual(self.present(), [True] * 4)
        self.assertFalse(self.backup_base.exists())

    def test_no_backup_deletes_permanently(self):
        out, code = self.run_tty(["--remove", "--no-backup"], ["ENTER", "ENTER"])
        self.assertIn("Successfully removed: 4", out)
        self.assertEqual(self.present(), [False] * 4)
        self.assertFalse(self.backup_base.exists())

    def test_restore_puts_everything_back(self):
        self.run_tty(["--remove"], ["ENTER", "ENTER"])
        out, code = self.run_tty(["--restore"], ["ENTER"])
        self.assertEqual(code, 0, out)
        self.assertIn("Successfully restored: 4", out)
        self.assertEqual(self.present(), [True] * 4)
        self.assertEqual(list(self.backup_base.iterdir()), [])

    def test_restore_without_backup_explains(self):
        out, code = self.run_tty(["--restore"])
        self.assertIn("No backup found", out)
        self.assertEqual(code, 1)


class TestReminder(ScriptTestCase):
    def remove_first(self):
        self.run_tty(["--remove"], ["ENTER", "ENTER"])

    def test_install_writes_plist_and_copy(self):
        out, code = self.run_tty(["--remind"], ["ENTER"])
        self.assertEqual(code, 0, out)
        self.assertIn("Next reminder: 2026-12-09 at 10:00", out)
        plist = self.home / "Library" / "LaunchAgents" / "local.office-update-reminder.plist"
        self.assertIn("--reminder-check", plist.read_text())
        self.assertTrue((self.remind_dir / "ms_autoupdate_removal.sh").exists())

    def test_second_wednesday_dates(self):
        cases = {"2026-12": "2026-12-09", "2027-01": "2027-01-13",
                 "2027-02": "2027-02-10", "2027-09": "2027-09-08"}
        for month, expected in cases.items():
            out, _ = self.run_tty(["--remind", "--dry-run"], ["ENTER"],
                                  env=self.env(today=month + "-01"))
            self.assertIn(f"Next reminder: {expected}", out, month)

    def test_silent_while_updates_are_on(self):
        out, code = self.run_plain(["--reminder-check"], self.env(today="2026-12-10"))
        self.assertEqual((out.strip(), code), ("", 0))

    def test_silent_before_second_wednesday(self):
        self.remove_first()
        out, code = self.run_plain(["--reminder-check"], self.env(today="2026-12-08"))
        self.assertEqual((out.strip(), code), ("", 0))

    def test_due_and_remind_tomorrow_does_not_mark_done(self):
        self.remove_first()
        out, _ = self.run_plain(["--reminder-check"],
                                self.env(today="2026-12-10", MAU_TEST_BUTTON="Remind me tomorrow"))
        self.assertIn("Reminder dialog would appear", out)
        self.assertFalse((self.remind_dir / "last_done").exists())

    def test_already_done_silences_until_next_month(self):
        self.remove_first()
        self.run_plain(["--reminder-check"],
                       self.env(today="2026-12-10", MAU_TEST_BUTTON="Already done"))
        self.assertEqual((self.remind_dir / "last_done").read_text().strip(), "2026-12")
        out, _ = self.run_plain(["--reminder-check"], self.env(today="2026-12-20"))
        self.assertEqual(out.strip(), "")
        out, _ = self.run_plain(["--reminder-check"], self.env(today="2027-01-13"))
        self.assertIn("Reminder dialog would appear", out)

    def test_start_update_launches_cycle(self):
        self.remove_first()
        out, _ = self.run_plain(["--reminder-check"],
                                self.env(today="2026-12-10", MAU_TEST_BUTTON="Start update"))
        self.assertIn("--update-cycle", out)

    def test_remind_off_removes_everything(self):
        self.run_tty(["--remind"], ["ENTER"])
        out, code = self.run_tty(["--remind-off"], ["ENTER"])
        self.assertIn("Reminder removed", out)
        self.assertFalse(self.remind_dir.exists())


class TestUpdateCycle(ScriptTestCase):
    def test_full_cycle(self):
        self.run_tty(["--remove"], ["ENTER", "ENTER"])
        out, code = self.run_tty(["--update-cycle"], ["ENTER", "ENTER"],
                                 env=self.env(today="2026-12-10"))
        self.assertEqual(code, 0, out)
        self.assertIn("Successfully restored: 4", out)
        self.assertIn("Successfully removed: 4", out)
        self.assertIn("All done for this month", out)
        self.assertEqual(self.present(), [False] * 4)
        self.assertEqual((self.remind_dir / "last_done").read_text().strip(), "2026-12")

    def test_esc_at_step_two_leaves_updates_on(self):
        self.run_tty(["--remove"], ["ENTER", "ENTER"])
        out, code = self.run_tty(["--update-cycle"], ["ENTER", "ESC"])
        self.assertIn("Automatic updates are ON right now", out)
        self.assertEqual(code, 2)
        self.assertEqual(self.present(), [True] * 4)


class TestMenuAndSafety(ScriptTestCase):
    def test_menu_shows_status_and_quits(self):
        out, code = self.run_tty([], ["q"])
        self.assertIn("Microsoft AutoUpdate Remover", out)
        self.assertIn("Automatic updates:  ON", out)
        self.assertIn("Goodbye", out)
        self.assertEqual(code, 0)

    def test_menu_option_1_then_status_off(self):
        out, code = self.run_tty([], ["1", "ENTER", "ENTER", "SPACE", "ESC"])
        self.assertIn("Successfully removed: 4", out)
        self.assertIn("Automatic updates:  OFF", out)

    def test_unknown_option(self):
        out, code = self.run_plain(["--bogus"])
        self.assertIn("Unknown option", out)
        self.assertEqual(code, 1)

    def test_refuses_without_terminal(self):
        out, code = self.run_plain(["--remove"])
        self.assertIn("needs an interactive Terminal", out)
        self.assertEqual(code, 1)

    def test_help(self):
        out, code = self.run_plain(["--help"])
        self.assertIn("Usage:", out)
        self.assertEqual(code, 0)


if __name__ == "__main__":
    unittest.main()
