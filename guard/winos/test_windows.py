import hashlib
import json
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

WIN32 = sys.platform == "win32"

if WIN32:
    here = Path(__file__).resolve().parent
    sys.path.insert(0, str(here.parent))
    sys.path.insert(0, str(here))
    import windows as win_guard


class DummyFollower:
    def __init__(self):
        self.saved = False
        self.last_data = 0

    def save(self):
        self.saved = True


@unittest.skipUnless(WIN32, "Windows-only guard tests")
class TestWindowsGuard(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.block_file = self.root / "block.txt"
        self.fw_state = self.root / "firewall.json"
        self.inbox = self.root / "inbox"
        self.inbox.mkdir()
        self.block_file.write_text("1.2.3.4\n1.2.3.5\n", encoding="utf-8")

    def test_game_running_detects_process_and_ignores_normal(self):
        def fake_quns(ptr):
            ptr._obj.value = 5
            return 0

        with mock.patch.object(win_guard.shell32, "SHQueryUserNotificationState", side_effect=fake_quns):
            with mock.patch.object(win_guard, "processes", return_value={1: (0, "explorer.exe"), 2: (0, "League of Legends.exe")}):
                self.assertTrue(win_guard.game_running())
            with mock.patch.object(win_guard, "processes", return_value={1: (0, "explorer.exe"), 2: (0, "comet.exe")}):
                self.assertFalse(win_guard.game_running())

    def test_game_running_detects_d3d_fullscreen(self):
        def fake_quns(ptr):
            ptr._obj.value = win_guard.QUNS_RUNNING_D3D_FULL_SCREEN
            return 0

        with mock.patch.object(win_guard.shell32, "SHQueryUserNotificationState", side_effect=fake_quns), \
             mock.patch.object(win_guard, "processes", return_value={1: (0, "explorer.exe")}):
            self.assertTrue(win_guard.game_running())

    def test_apply_block_defers_while_gaming_then_syncs_when_idle(self):
        self.fw_state.write_text(json.dumps({"digest": "old", "generation": "b", "count": 2}), encoding="utf-8")
        ps_ok = mock.Mock(returncode=0, stdout="", stderr="")

        with mock.patch.object(win_guard.base, "BLOCK_FILE", self.block_file), \
             mock.patch.object(win_guard, "FIREWALL_STATE", self.fw_state), \
             mock.patch.object(win_guard.core, "STATE", self.root), \
             mock.patch.object(win_guard, "existing_firewall_rules", return_value={"dotfiles-guard-block-b": 1}), \
             mock.patch.object(win_guard, "is_admin", return_value=True), \
             mock.patch.object(win_guard, "powershell", return_value=ps_ok) as ps_mock:

            with mock.patch.object(win_guard, "game_running", return_value=True):
                self.assertTrue(win_guard.firewall_sync_needed())
                msg = win_guard.apply_block(True)
                self.assertIn("deferred", msg)
                ps_mock.assert_not_called()
                self.assertTrue(win_guard.firewall_sync_needed())

            with mock.patch.object(win_guard, "game_running", return_value=False):
                msg = win_guard.apply_block(False)
                self.assertIn("ok Windows firewall blocks", msg)
                ps_mock.assert_called_once()
                saved = json.loads(self.fw_state.read_text(encoding="utf-8"))
                self.assertEqual(saved["version"], win_guard.FIREWALL_SCHEMA)
                self.assertEqual(saved["digest"], hashlib.sha256(b"1.2.3.4\n1.2.3.5").hexdigest())
                self.assertFalse(win_guard.firewall_sync_needed())

    def _open_temp_db(self):
        with mock.patch.object(win_guard.core, "STATE", self.root), \
             mock.patch.object(win_guard.core, "DB_PATH", self.root / "guard.db"):
            db = win_guard.core.open_db()
        self.addCleanup(db.close)
        return db

    def test_watcher_tick_retries_deferred_firewall_only_when_not_gaming(self):
        db = self._open_temp_db()
        watcher = win_guard.Watcher(db, DummyFollower())
        started = []

        class FakeThread:
            def __init__(self, target, args=(), daemon=True):
                self.target = target
                self.args = args

            def start(self):
                started.append((self.target, self.args))

        with mock.patch.object(win_guard, "INBOX", self.inbox), \
             mock.patch.object(win_guard, "code_stamp", return_value=watcher._code_stamp), \
             mock.patch.object(win_guard, "firewall_sync_needed", return_value=True), \
             mock.patch.object(win_guard.threading, "Thread", FakeThread):

            with mock.patch.object(win_guard, "game_running", return_value=True):
                watcher.tick()
                self.assertEqual(started, [])

            watcher.timers.pop("firewall", None)
            with mock.patch.object(win_guard, "game_running", return_value=False):
                watcher.tick()
        self.assertEqual(len(started), 1)
        self.assertIs(started[0][0], win_guard.apply_block)

    def test_watcher_tick_reloads_only_when_code_changed_valid_and_unlocked(self):
        db = self._open_temp_db()
        src = self.root / "sample.py"
        src.write_text("x = 1\n", encoding="utf-8")

        with mock.patch.object(win_guard, "CODE_FILES", (src,)), \
             mock.patch.object(win_guard, "INBOX", self.inbox), \
             mock.patch.object(win_guard, "firewall_sync_needed", return_value=False):
            watcher = win_guard.Watcher(db, DummyFollower())
            watcher._code_stamp = win_guard.code_stamp((src,))

            with mock.patch.object(watcher, "reload_self") as reload_mock:
                src.write_text("def broken(:\n", encoding="utf-8")
                watcher.timers.pop("code", None)
                watcher.tick()
                reload_mock.assert_not_called()

                src.write_text("x = 2\n", encoding="utf-8")
                with win_guard._firewall_lock:
                    watcher.timers.pop("code", None)
                    watcher.tick()
                    reload_mock.assert_not_called()

                watcher.timers.pop("code", None)
                watcher.tick()
                reload_mock.assert_called_once()

    def test_reload_self_releases_mutex_and_spawns_new_watcher(self):
        db = self._open_temp_db()
        follower = DummyFollower()
        watcher = win_guard.Watcher(db, follower)

        with mock.patch.object(win_guard, "_watch_mutex", 999), \
             mock.patch.object(win_guard.kernel32, "CloseHandle") as close_mock, \
             mock.patch.object(win_guard.subprocess, "Popen") as popen_mock:
            with self.assertRaises(SystemExit) as ctx:
                watcher.reload_self()
            self.assertEqual(ctx.exception.code, 0)
            self.assertTrue(follower.saved)
            close_mock.assert_called_once_with(999)
            popen_mock.assert_called_once()
            cmd = popen_mock.call_args.args[0]
            self.assertEqual(cmd[-1], "watch")
            self.assertEqual(cmd[1:3], ["-I", "-B"])

    def test_watch_logs_to_file_when_restarted_with_discarded_output(self):
        stdout, stderr = sys.stdout, sys.stderr
        try:
            with open(self.root / "discarded", "w") as discarded, \
                 mock.patch.object(win_guard.core, "STATE", self.root), \
                 mock.patch.object(win_guard, "INBOX", self.inbox), \
                 mock.patch.object(win_guard.sys, "executable", r"C:\python\pythonw.exe"), \
                 mock.patch.object(win_guard.kernel32, "CreateMutexW", return_value=None), \
                 mock.patch.object(win_guard.ctypes, "get_last_error", return_value=0), \
                 mock.patch.object(win_guard, "signature_db"), \
                 mock.patch.object(win_guard, "EventSource"), \
                 mock.patch.object(win_guard, "Watcher") as watcher:
                sys.stdout = discarded
                watcher.return_value.run.side_effect = lambda: print("from the watcher")
                win_guard.cmd_watch(None)
                sys.stdout.close()
        finally:
            sys.stdout, sys.stderr = stdout, stderr
        self.assertEqual((self.root / "watch.log").read_text(encoding="utf-8"), "from the watcher\n")


if __name__ == "__main__":
    unittest.main()
