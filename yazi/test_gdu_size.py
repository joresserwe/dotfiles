import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest


ROOT = Path(__file__).resolve().parent


@unittest.skipUnless(sys.platform == "linux", "WSL size sorting")
class GduSizeTest(unittest.TestCase):
    def test_sort_then_go_home(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        base = Path(tmp.name)
        config = base / "config"
        (config / "plugins").mkdir(parents=True)
        (config / "plugins/gdu-size.yazi").symlink_to(ROOT / "plugins/gdu-size.yazi")
        (config / "keymap.toml").symlink_to(ROOT / "keymap.toml")
        (config / "init.lua").write_text('require("gdu-size"):setup()\n')

        for folder in ("start", "home"):
            for name, kb in [("a-mid", 32), ("b-big", 64), ("c-small", 16)]:
                directory = base / folder / f"{folder}-{name}" / "nested"
                directory.mkdir(parents=True)
                (directory / "file").write_bytes(bytes(kb * 1024))

        gdu = shutil.which("gdu-go")
        self.assertIsNotNone(gdu)
        tracer = base / "gdu-go"
        tracer.write_text('#!/bin/bash\nset -o pipefail\n"$GDU" "$@" | tee -a "$SCANS"\n')
        tracer.chmod(0o700)
        scans = base / "scans"
        env = dict(os.environ, HOME=str(base / "home"), YAZI_CONFIG_HOME=str(config),
                   XDG_STATE_HOME=str(base / "state"), XDG_CACHE_HOME=str(base / "cache"),
                   PATH=f"{base}:{os.environ['PATH']}", WSL_DISTRO_NAME="Ubuntu",
                   SCANS=str(scans), GDU=gdu, YAZI_LOG="debug")
        tmux = ["tmux", "-S", str(base / "socket"), "-f", "/dev/null"]

        def run(*args):
            return subprocess.check_output([*tmux, *args], env=env, text=True)

        run("new-session", "-d", "-x", "150", "-y", "30", "yazi", str(base / "start"))
        self.addCleanup(subprocess.run, [*tmux, "kill-server"], stderr=subprocess.DEVNULL)

        def wait_for(folder, order):
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                pane = run("capture-pane", "-p")
                positions = [pane.find(f"{folder}-{name}") for name in order]
                if min(positions) >= 0 and positions == sorted(positions):
                    return
                time.sleep(0.05)
            self.fail(f"Expected {order} in {folder}\n{pane}")

        wait_for("start", ["a-mid", "b-big", "c-small"])
        run("send-keys", "-l", ",s")
        wait_for("start", ["c-small", "a-mid", "b-big"])
        run("send-keys", "-l", "gh")
        wait_for("home", ["c-small", "a-mid", "b-big"])
        run("send-keys", "-l", ",S")
        wait_for("home", ["b-big", "a-mid", "c-small"])
        self.assertCountEqual(
            [line.split(maxsplit=1)[1] for line in scans.read_text().splitlines()],
            [str(base / "start"), *(str(p) for p in (base / "start").iterdir())],
        )


if __name__ == "__main__":
    unittest.main()
