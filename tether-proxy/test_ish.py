import errno
import os
from pathlib import Path
import runpy
import signal
import subprocess
import sys
import tempfile
import textwrap
import threading
import time
import unittest


ROOT = Path(__file__).resolve().parents[1]


class IshTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name)
        self.env = dict(HOME=folder.name, DOTFILES_PATH=str(ROOT), PATH=os.environ["PATH"])
        self.script = self.home / "tether.sh"
        self.guard = self.home / "tether-guard.py"
        self.installer = subprocess.check_output(
            [ROOT / "bin/tether-proxy", "ish"], env=self.env, text=True,
        )
        self.assertEqual(list(self.home.iterdir()), [])

    def install(self, success=True):
        result = subprocess.run(["/bin/sh"], input=self.installer, env=self.env,
                                capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode == 0, success, result.stderr)

    def test_installer_preserves_phone_files_and_does_not_start_proxy(self):
        self.script.write_text("echo running > \"$HOME/started\"\n")
        self.install()
        self.assertEqual(self.guard.read_bytes(), (ROOT / "tether-proxy/ish.py").read_bytes())
        self.assertFalse((self.home / "started").exists())
        self.guard.write_text("prior content")
        self.install(success=False)
        self.assertEqual(self.guard.read_text(), "prior content")
        self.assertEqual(self.script.read_text(), "echo running > \"$HOME/started\"\n")

    def test_missing_paste_line_cannot_install_a_partial_guard(self):
        lines = self.installer.splitlines(keepends=True)
        del lines[len(lines) // 2]
        self.installer = "".join(lines)
        self.install(success=False)
        self.assertFalse(self.guard.exists())

    def test_restart_after_real_asyncio_accept_ebadf_only(self):
        self.install()
        self.script.write_text(textwrap.dedent("""\
            echo start >> "$HOME/runs"
            if [ -f "$HOME/attempt" ]; then exit 17; fi
            touch "$HOME/attempt"
            exec "$PYTHON" - <<'PY'
            import asyncio, socket
            loop = asyncio.new_event_loop()
            sock = socket.socket()
            sock.close()
            loop.call_soon(loop._accept_connection, None, sock)
            loop.call_later(4, loop.stop)
            loop.run_forever()
            PY
        """))
        result = subprocess.run([sys.executable, self.guard], env=dict(self.env, PYTHON=sys.executable),
                                capture_output=True, text=True, timeout=8)
        self.assertEqual(result.returncode, 17, result.stderr)
        self.assertIn("Bad file descriptor", result.stderr)
        self.assertEqual((self.home / "runs").read_text(), "start\nstart\n")

    def test_repeated_listener_failure_stops_after_three_retries(self):
        self.install()
        self.script.write_text('echo start >> "$HOME/runs"\n'
                               'echo "Exception in callback BaseSelectorEventLoop._accept_connection(...)" >&2\n'
                               'echo "OSError: [Errno 9] Bad file descriptor" >&2\n')
        result = subprocess.run([sys.executable, self.guard], env=self.env, timeout=15,
                                capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Repeated listener failures", result.stderr)
        self.assertEqual((self.home / "runs").read_text(), "start\n" * 4)

    def test_location_requires_a_read_and_never_prints_coordinates(self):
        self.install()
        device = self.home / "location"
        for data in ("", "+12.345678,-98.765432\n" * 20):
            device.write_text(data)
            result = subprocess.run(
                [sys.executable, "-B", "-c", "import runpy; runpy.run_path('tether-guard.py')"
                 "['keep_location_active']('location')"],
                cwd=self.home, env=self.env, capture_output=True, text=True, check=True, timeout=5,
            )
            self.assertEqual(result.stdout.count("iSH location active"), int(bool(data)))
            self.assertNotIn("12.345678", result.stdout + result.stderr)
            self.assertIn("Location unavailable", result.stderr)

    def test_renewal_releases_a_blocked_reader_and_stops_with_the_guard(self):
        self.install()
        renew = runpy.run_path(str(self.guard))["renew_location"]
        path = self.home / "location"
        os.mkfifo(path)
        stop = threading.Event()
        worker = threading.Thread(target=renew, args=(path, stop, 0.5), daemon=True)

        def writer():
            deadline = time.monotonic() + 3
            while time.monotonic() < deadline:
                try:
                    fd = os.open(path, os.O_WRONLY | os.O_NONBLOCK)
                except OSError as error:
                    if error.errno != errno.ENXIO:
                        raise
                    time.sleep(0.01)
                else:
                    self.addCleanup(os.close, fd)
                    return fd
            self.fail("Location reader did not open")

        worker.start()
        try:
            first = writer()
            path.rename(self.home / "old")
            os.mkfifo(path)
            second = writer()
            with self.assertRaises(BrokenPipeError):
                os.write(first, b"x")
            self.assertEqual(os.write(second, b"x"), 1)
        finally:
            stop.set()
            worker.join(timeout=2)
        self.assertFalse(worker.is_alive())
        with self.assertRaises(BrokenPipeError):
            os.write(second, b"x")

    @unittest.skipIf(Path("/dev/location").exists(), "never request real location in a test")
    def test_guard_replaces_only_the_existing_location_reader_during_execution(self):
        self.install()
        original = textwrap.dedent("""\
            cat /dev/location >/dev/null &
            loc=$!
            trap 'kill "$loc" 2>/dev/null || :' EXIT
            test -z "$loc" || exit 91
            PYTHONPATH="$HOME/tether-lib" sh -c 'echo "$PYTHONPATH"'
        """)
        self.script.write_text(original)
        result = subprocess.run([sys.executable, self.guard, "--location"], env=self.env,
                                capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(str(self.home / "tether-lib"), result.stdout)
        self.assertNotIn("cat: /dev/location", result.stderr)
        self.assertEqual(self.script.read_text(), original)

    @unittest.skipIf(Path("/dev/location").exists(), "never request real location in a test")
    def test_unrecognized_location_setup_is_left_alone(self):
        self.install()
        self.script.write_text('echo start > "$HOME/runs"\ncat /dev/location >/dev/null\n')
        result = subprocess.run([sys.executable, self.guard, "--location"], env=self.env,
                                capture_output=True, text=True, timeout=5)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("without --location", result.stderr)
        self.assertFalse((self.home / "runs").exists())

    def test_unrelated_error_does_not_restart_or_read_location(self):
        self.install()
        self.script.write_text('echo start >> "$HOME/runs"\n'
                               'echo "OSError: [Errno 9] Bad file descriptor" >&2\nexit 23\n')
        result = subprocess.run([sys.executable, self.guard], env=self.env, timeout=5,
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 23, result.stderr)
        self.assertNotIn("location", result.stderr)
        self.assertEqual((self.home / "runs").read_text(), "start\n")

    def test_interrupt_stops_only_the_launched_group(self):
        self.install()
        self.script.write_text('echo $$\nexec sleep 15\n')
        command = ["/bin/sh", "-c", "trap '' INT; exec \"$@\"", "sh", sys.executable, self.guard]
        with subprocess.Popen(command, env=self.env, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, text=True) as proc:
            child = int(proc.stdout.readline())
            self.assertEqual(os.getpgid(child), child)
            proc.send_signal(signal.SIGINT)
            try:
                _, stderr = proc.communicate(timeout=5)
            finally:
                if proc.poll() is None:
                    proc.terminate()
            self.assertEqual(proc.returncode, 130)
            self.assertNotIn("Traceback", stderr)
            with self.assertRaises(ProcessLookupError):
                os.kill(child, 0)


if __name__ == "__main__":
    unittest.main()
