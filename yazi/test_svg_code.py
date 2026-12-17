import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest


ROOT = Path(__file__).resolve().parent


class SvgCodeTest(unittest.TestCase):
    def test_svg_source_preview(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        base = Path(tmp.name)
        config = base / "config"
        (config / "plugins").mkdir(parents=True)
        (config / "plugins/svg-code.yazi").symlink_to(ROOT / "plugins/svg-code.yazi")
        (config / "yazi.toml").symlink_to(ROOT / "yazi.toml")
        folder = base / "files"
        folder.mkdir()
        (folder / "sample.svg").write_text(
            '<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24">\r\n'
            '\t<rect width="24" height="24" fill="red"/>\r\n'
            '</svg>\r\n'
        )

        env = dict(os.environ, YAZI_CONFIG_HOME=str(config), XDG_CACHE_HOME=str(base / "cache"),
                   XDG_STATE_HOME=str(base / "state"))
        tmux = ["tmux", "-S", str(base / "socket"), "-f", "/dev/null"]

        def run(*args):
            return subprocess.check_output([*tmux, *args], env=env, text=True)

        run("new-session", "-d", "-x", "180", "-y", "40", "yazi", str(folder))
        self.addCleanup(subprocess.run, [*tmux, "kill-server"], stderr=subprocess.DEVNULL)
        # Image driver detection in detached tmux can take over five seconds.
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            pane = run("capture-pane", "-p")
            self.assertNotIn("Lua error during peek", pane)
            if '<rect width="24" height="24" fill="red"/>' in pane and "</svg>" in pane:
                return
            time.sleep(0.05)
        self.fail(f"Missing SVG source in preview\n{pane}")


if __name__ == "__main__":
    unittest.main()
