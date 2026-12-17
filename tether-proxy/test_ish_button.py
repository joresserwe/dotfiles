import http.client
import importlib.util
import os
from pathlib import Path
import runpy
import secrets
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]


class IshButtonTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name)
        self.env = dict(HOME=folder.name, DOTFILES_PATH=str(ROOT), PATH=os.environ["PATH"])
        self.key = secrets.token_hex(16)
        self.button = self.home / "tp-button.py"
        self.backup = self.home / "tp-button.py.bak"
        self.button.write_text("# previous button\n")
        (self.home / ".tp-key").write_text(self.key + "\n")
        (self.home / ".profile").write_text(
            "python3 ~/tp-button.py </dev/null >~/tp-button.log 2>&1 &\n")
        (self.home / "tether.sh").write_text('echo start >> "$HOME/runs"\nexit 17\n')
        self.install(self.export("ish"))
        self.installer = self.export("ish-button")

    def export(self, action):
        return subprocess.check_output([ROOT / "bin/tether-proxy", action],
                                       env=self.env, text=True)

    def install(self, paste, success=True):
        result = subprocess.run(["/bin/sh"], input=paste, env=self.env,
                                capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode == 0, success, result.stderr)
        self.assertNotIn(self.key, result.stdout + result.stderr)

    def test_upgrade_keeps_shortcut_and_original_without_starting_it(self):
        original = self.button.read_bytes()
        before = {path: path.read_bytes() for path in self.home.iterdir() if path != self.button}
        for _ in range(2):
            self.install(self.installer)
            self.assertEqual(self.button.read_bytes(), (ROOT / "tether-proxy/ish-button.py").read_bytes())
            self.assertEqual(self.backup.read_bytes(), original)
            self.assertEqual({p: p.read_bytes() for p in self.home.iterdir()
                              if p not in (self.button, self.backup)}, before)

    def test_bad_paste_or_missing_setup_leaves_button_intact(self):
        lines = self.installer.splitlines(keepends=True)
        for index in (5, len(lines) // 2):
            self.install("".join(lines[:index] + lines[index + 1:]), success=False)
        (self.home / ".tp-key").write_text("\n")
        self.install(self.installer, success=False)
        self.assertEqual(self.button.read_text(), "# previous button\n")
        self.assertFalse(self.backup.exists())

    def test_install_preserves_local_guard_edits(self):
        guard = self.home / "tether-guard.py"
        guard.write_text("# custom\n")
        self.install(self.installer, success=False)
        self.assertEqual(guard.read_text(), "# custom\n")
        self.assertEqual(self.button.read_text(), "# previous button\n")

    def open_button(self):
        self.install(self.installer)
        server = runpy.run_path(str(self.button))["ButtonServer"](self.home, port=0)
        self.addCleanup(server.server_close)
        self.addCleanup(server.stop_guard)
        self.assertEqual(server.server_address[0], "127.0.0.1")
        return server

    def request(self, server, method="POST", key=None):
        client = http.client.HTTPConnection(*server.server_address, timeout=3)
        try:
            client.request(method, "/" + (key if key is not None else self.key))
            server.step()
            response = client.getresponse()
            return response.status, response.read().decode()
        finally:
            client.close()

    @unittest.skipIf(Path("/dev/location").exists(), "never request real location in a test")
    def test_closed_listener_reopens_same_port_and_still_checks_key(self):
        server = self.open_button()
        address = server.server_address
        server.socket.close()
        server.step()
        self.assertEqual(server.server_address, address)
        self.assertEqual(self.request(server, key="wrong")[0], 403)
        self.assertNotEqual(self.request(server, method="GET")[0], 200)
        self.assertFalse((self.home / "runs").exists())
        with patch.dict(os.environ, self.env):
            self.assertEqual(self.request(server), (200, "시작 실패"))
        self.assertEqual((self.home / "runs").read_text(), "start\n")

    def test_idle_listener_renews_only_after_a_gap(self):
        server = self.open_button()
        original = server.socket
        server.socket.settimeout(0.02)
        server.step()
        self.assertIs(server.socket, original)
        server.last_poll = time.time() - 60
        server.step()
        self.assertEqual(original.fileno(), -1)
        self.assertEqual(self.request(server, key="wrong")[0], 403)

    @unittest.skipIf(Path("/dev/location").exists(), "never request real location in a test")
    @unittest.skipUnless(importlib.util.find_spec("pproxy"), "requires the iSH pproxy package")
    def test_real_proxy_recovery_and_toggle_after_a_lost_listener(self):
        server = self.open_button()
        script = self.home / "tether.sh"
        script.write_text('echo running > "$HOME/started"\nexec sleep 30\n')
        with patch.dict(os.environ, self.env, PYTHON=sys.executable):
            stale = subprocess.Popen([sys.executable, server.guard, "--location"])
            server.proc = stale
            deadline = time.monotonic() + 5
            while not (self.home / "started").exists() and time.monotonic() < deadline:
                time.sleep(0.05)
            self.assertTrue((self.home / "started").exists())
            launcher = "-m pproxy"
            if sys.version_info >= (3, 14):
                # pproxy 2.7.9 expects the implicit main-thread loop removed in Python 3.14.
                launcher = ("-c 'import asyncio, runpy; asyncio.set_event_loop(asyncio.new_event_loop()); "
                            'runpy.run_module("pproxy", run_name="__main__")\'')
            script.write_text(f'exec "$PYTHON" {launcher} -l socks5://127.0.0.1:9876 '
                              '-l http://127.0.0.1:9877\n')
            server.socket.close()
            server.step()
            self.assertIsNone(stale.poll())
            self.assertEqual(self.request(server), (200, "프록시 복구됨"))
            self.assertIsNotNone(stale.poll())
            live = server.proc
            self.assertIn("--renew-location", live.args)
            server.socket.close()
            server.step()
            self.assertIs(server.proc, live)
            self.assertEqual(self.request(server), (200, "프록시 꺼짐"))
            self.assertIsNotNone(live.poll())
            self.assertEqual(self.request(server), (200, "프록시 켜짐"))
            self.assertEqual(self.request(server), (200, "프록시 꺼짐"))


if __name__ == "__main__":
    unittest.main()
