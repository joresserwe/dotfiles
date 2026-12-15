import json
from pathlib import Path
import resource
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parent
PROFILE = ROOT / "tmux-profile.json"
LIGHT = ROOT / "light-globals.json"


class TerminalSettingsTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / "settings.json"
        self.original = json.dumps({
            "profiles": {"list": [{"name": "개인 설정"}], "defaults": {"cursorShape": "bar"}},
            "schemes": [{"name": "Custom"}],
            "actions": [{"id": "User.copy", "command": "copy"}],
            "keybindings": [{"keys": "ctrl+c", "id": "User.copy"}, {"keys": "f13", "id": "old"}],
        }, ensure_ascii=False).encode()
        self.path.write_bytes(self.original)

    def apply(self, *fragments, **kwargs):
        return subprocess.run(
            [sys.executable, ROOT / "apply-settings.py", self.path, *fragments],
            capture_output=True, text=True, **kwargs,
        )

    def test_open_reader_keeps_original_until_reopened(self):
        with self.path.open("rb") as reader:
            self.apply(PROFILE, check=True)
            self.assertEqual(reader.read(), self.original)
        updated = json.loads(self.path.read_bytes())
        self.assertEqual(updated["profiles"]["list"][-1]["name"], "Terminal")

    def test_light_overrides_profile_and_preserves_unmanaged_settings(self):
        fragment = json.loads(PROFILE.read_bytes())
        self.apply(PROFILE, LIGHT, check=True)
        updated = json.loads(self.path.read_bytes())
        personal, terminal = updated["profiles"]["list"]
        self.assertEqual(personal, {"name": "개인 설정"})
        self.assertEqual(terminal, {**fragment["profile"], "opacity": 100})
        self.assertEqual(updated["profiles"]["defaults"], {"cursorShape": "bar", **fragment["defaults"]})
        self.assertEqual(updated["schemes"], [{"name": "Custom"}, *fragment["schemes"]])
        self.assertEqual(updated["actions"], [{"id": "User.copy", "command": "copy"}, *fragment["actions"]])
        self.assertEqual(updated["keybindings"], [{"keys": "ctrl+c", "id": "User.copy"}])
        self.assertTrue(updated["disableAnimations"])
        self.assertTrue(updated["experimental.rendering.software"])

    def test_reapplying_identical_settings_skips_write(self):
        self.apply(PROFILE, LIGHT, check=True)
        first = self.path.stat()
        self.apply(PROFILE, LIGHT, check=True)
        self.assertEqual(self.path.stat().st_ino, first.st_ino)
        self.assertEqual(self.path.stat().st_mtime_ns, first.st_mtime_ns)

    def test_link_and_target_permissions_survive_replacement(self):
        target = self.path.rename(self.path.with_name("linked.json"))
        target.chmod(0o640)
        self.path.symlink_to(target.name)
        self.apply(PROFILE, check=True)
        self.assertTrue(self.path.is_symlink())
        self.assertEqual(target.stat().st_mode & 0o777, 0o640)
        self.assertEqual(json.loads(target.read_bytes())["profiles"]["list"][-1]["name"], "Terminal")

    def test_invalid_later_fragment_does_not_publish_base_profile(self):
        bad = self.path.with_name("bad.json")
        bad.write_text("{", encoding="utf-8")
        result = self.apply(PROFILE, bad)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.path.read_bytes(), self.original)

    def test_write_failure_preserves_original_and_removes_temp_file(self):
        def limit_file_size():
            resource.setrlimit(resource.RLIMIT_FSIZE, (512, 512))

        result = self.apply(PROFILE, preexec_fn=limit_file_size)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.path.read_bytes(), self.original)
        self.assertEqual(list(self.path.parent.iterdir()), [self.path])


if __name__ == "__main__":
    unittest.main()
