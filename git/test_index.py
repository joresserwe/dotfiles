import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class GitIndexTest(unittest.TestCase):
    def test_index_checksum_for_powerlevel10k(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            shutil.copyfile(Path(__file__).with_name("config"), repo / ".gitconfig")
            env = {"PATH": os.environ["PATH"], "HOME": tmp, "GIT_CONFIG_NOSYSTEM": "1"}
            subprocess.run(
                ["git", "init", "-q", "--object-format=sha1"], cwd=repo, env=env, check=True
            )
            for content in ("before", "after"):
                (repo / "file").write_text(content)
                subprocess.run(["git", "add", "file"], cwd=repo, env=env, check=True)
                index = (repo / ".git/index").read_bytes()
                self.assertEqual(index[-20:], hashlib.sha1(index[:-20]).digest())


if __name__ == "__main__":
    unittest.main()
