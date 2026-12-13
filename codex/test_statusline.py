import json
import os
from pathlib import Path
import subprocess
import tempfile
import tomllib
import unittest

if __package__:
    from . import statusline
else:
    import statusline

ROOT = Path(__file__).resolve().parent


def plain(node):
    if isinstance(node, str):
        return node
    return "".join(plain(child) for child in node["children"])


def snapshot(cwd):
    return {
        "thread": {
            "model": {"display_name": "GPT-6.3-Astra", "reasoning_level": "high"},
            "agent": {"state": "ready"},
            "workspace": {"cwd": str(cwd)},
            "usage": {"context": {"used_percentage": 55, "used_tokens": 110000,
                                   "context_window_size": 200000}},
        },
        "account": {"rate_limits": [{
            "limit_id": "codex",
            "primary_limit": {"window_minutes": 10080, "used_percent": 85},
            "secondary_limit": {"window_minutes": 300, "used_percent": 24},
        }]},
    }


class StatuslineTest(unittest.TestCase):
    def test_configured_provider(self):
        config = tomllib.loads((ROOT / "config.toml").read_text())
        self.assertTrue(config["features"]["tui_extensions_statusline"])
        provider = config["tui"]["status_line_provider"]
        server = config["mcp_servers"][provider["server"]]
        with tempfile.TemporaryDirectory() as cwd:
            subprocess.run(["git", "init", "-q", "-b", "demo", cwd], check=True)
            with subprocess.Popen(
                [server["command"], *server["args"]], cwd=cwd,
                env={"PATH": os.environ["PATH"], "DOTFILES_PATH": str(ROOT.parent)},
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, start_new_session=True,
            ) as process:
                def call(method, **params):
                    data = {"jsonrpc": "2.0", "method": method, "id": 1, "params": params}
                    print(json.dumps(data), file=process.stdin, flush=True)
                    return json.loads(process.stdout.readline())["result"]

                call("initialize")
                tool, = call("tools/list")["tools"]
                self.assertEqual(tool["name"], provider["tool"])
                entry, = tool["_meta"]["openai/ui"]["entrypoints"]
                self.assertEqual(entry["type"], "statusline")

                def read(state):
                    result = call("resources/read", uri=entry["resourceUri"],
                                  _meta={"com.openai/codex-statusline-state": state})
                    return json.loads(result["contents"][0]["text"])

                tree = read(snapshot(cwd))
                other = read({"thread": {"model": {"display_name": "Sol"}}})
                process.stdin.close()
                process.wait(timeout=3)
            self.assertEqual(tree["type"], "row")
            self.assertTrue(plain(tree).startswith(""))
            self.assertIn("  demo", plain(tree))
            self.assertEqual(plain(other), "󰫢  Sol ")

    def test_agy_glyphs_and_usage(self):
        state = snapshot("/")
        state["thread"]["usage"]["cost"] = {"total_cost_usd": 1.23}
        tree = statusline.render(state, 150)
        line = plain(tree)
        for field in ("󰫢  GPT-6.3-Astra  high ", "  / ",
                      "󰍛  ━━━━──── 55% 110k/200k ", "󰇁  $1.23 ",
                      "󰊚  5h 24% · 7d 85% "):
            self.assertIn(field, line)
        colors = json.dumps(tree)
        for rgb in ("#cba6f7", "#313244", "#f9e2af", "#f38ba8", "#a6e3a1"):
            self.assertIn(rgb, colors)

    def test_narrow_both_limits(self):
        tree = statusline.render(snapshot("/long-path-to-trim"), 76)
        line = plain(tree)
        self.assertIn("GPT-6.3-Astra  high", line)
        self.assertIn("━━━━──── 55%", line)
        self.assertIn("5h 24% · 7d 85%", line)
        self.assertLessEqual(len(line) + len(tree["children"]) - 1, 72)

    def test_shared_server_without_terminal(self):
        tree = statusline.render(snapshot("/long-path-to-trim"), None)
        line = plain(tree)
        self.assertLess(line.index("55%"), line.index(""))
        self.assertLess(line.index("7d 85%"), line.index(""))
        self.assertEqual(tree["props"]["wrap"], "wrap")

    def test_narrow_weekly_only(self):
        state = snapshot("/long-path-to-trim")
        state["account"]["rate_limits"][0]["secondary_limit"] = None
        state["thread"]["agent"]["state"] = "waiting"
        state["thread"]["usage"]["context"]["used_percentage"] = 0
        tree = statusline.render(state, 70)
        line = plain(tree)
        self.assertIn("", line)
        self.assertIn("──────── 0%", line)
        self.assertIn("7d 85%", line)
        self.assertNotIn("5h", line)
        self.assertLessEqual(len(line) + len(tree["children"]) - 1, 66)


if __name__ == "__main__":
    unittest.main()
