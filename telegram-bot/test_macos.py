import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

if sys.platform != "darwin":
    raise unittest.SkipTest("macOS command implementations")

from telegram import Update
from telegram.ext import Application
from telegram.request import BaseRequest

import bot


class LocalTelegram(BaseRequest):
    def __init__(self):
        self.calls = []

    @property
    def read_timeout(self):
        return 5

    async def initialize(self):
        pass

    async def shutdown(self):
        pass

    async def do_request(self, url, method, request_data=None, **kwargs):
        endpoint = url.rsplit("/", 1)[-1]
        params = request_data.parameters if request_data else {}
        self.calls.append((endpoint, params))
        if endpoint == "getMe":
            result = {"id": 10, "is_bot": True, "first_name": "Test", "username": "example_bot"}
        elif endpoint == "sendMessage":
            result = {"message_id": 7, "date": 1, "chat": {"id": params["chat_id"], "type": "private"},
                      "text": params["text"]}
        else:
            result = True
        return 200, json.dumps({"ok": True, "result": result}).encode()


class MacCommands(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.config = patch.object(bot, "CFG", {"token": "10:test", "user_id": 42})
        self.config.start()
        self.addCleanup(self.config.stop)
        self.transport = LocalTelegram()
        self.app = (Application.builder().token("10:test").request(self.transport)
                    .get_updates_request(self.transport).build())
        bot.register_handlers(self.app)
        await self.app.initialize()
        self.addAsyncCleanup(self.app.shutdown)

    async def command(self, text, user=42, chat=42):
        payload = {"update_id": 1, "message": {"message_id": 2, "date": 1, "text": text,
                   "entities": [{"type": "bot_command", "offset": 0, "length": len(text.split()[0])}],
                   "from": {"id": user, "is_bot": False, "first_name": "Test"},
                   "chat": {"id": chat, "type": "private" if chat > 0 else "group"}}}
        self.transport.calls.clear()
        await self.app.process_update(Update.de_json(payload, self.app.bot))
        return [params for method, params in self.transport.calls if method == "sendMessage"]

    async def test_menu_and_aliases(self):
        await bot.post_init(self.app)
        _, params = self.transport.calls[-1]
        commands = {c["command"] for c in params["commands"]}
        handled = set().union(*(getattr(h, "commands", ()) for h in self.app.handlers[0]))
        self.assertEqual(commands, handled)
        self.assertEqual(params["scope"]["chat_id"], 42)
        for cmd in ("/help", "/start"):
            [reply] = await self.command(cmd)
            self.assertIn("/screenshot", reply["text"])
            self.assertIn("/sleep", reply["text"])

    async def test_owner_private_chat(self):
        self.assertEqual(await self.command("/status", user=24, chat=24), [])
        self.assertEqual(await self.command("/status", chat=-42), [])

    async def test_read_only_mac_commands(self):
        for cmd, expected in [("/status", "RAM"), ("/btw", "세션"), ("/model", "모델")]:
            with self.subTest(cmd=cmd):
                [reply] = await self.command(cmd)
                self.assertIn(expected, reply["text"])
                self.assertIn("reply_markup", reply)
        for cmd in ("/vol", "/volume"):
            [reply] = await self.command(cmd)
            self.assertTrue("기본 출력 장치" in reply["text"] or "출력 장치가" in reply["text"])

    async def test_guard_views(self):
        if not bot.macos.GUARD.exists():
            self.skipTest("guard is not installed")
        seen = []

        async def fake_run(*argv, **kwargs):
            seen.append(argv[1:])
            return 0, "보안 요약".encode(), b""

        with patch.object(bot, "run", fake_run):
            for text, view in [("/guard", ("brief",)), ("/guard check", ("check",)), ("/guard help", ("guide",))]:
                [reply] = await self.command(text)
                self.assertEqual(reply["text"], "보안 요약")
                self.assertEqual(seen[-1], view)
            [reply] = await self.command("/guard rm")
            self.assertIn("사용법", reply["text"])
            self.assertEqual(len(seen), 3)

    async def test_power_requires_confirmation(self):
        for cmd in ("off", "restart", "sleep"):
            [reply] = await self.command("/" + cmd)
            keys = reply["reply_markup"]["inline_keyboard"][0]
            self.assertEqual([key["callback_data"] for key in keys], ["power:" + cmd, "cancel"])

    async def test_share_path(self):
        with tempfile.TemporaryDirectory(dir=Path.home()) as tmp:
            inbox = Path(tmp)
            with patch.object(bot.macos, "INBOX", inbox):
                path = inbox / "example.txt"
                path.write_text("example")
                self.assertEqual(await bot.macos.share_path(bot.run, path), path)
                (inbox / "link").symlink_to(Path.home() / ".config")
                with self.assertRaises(ValueError):
                    await bot.macos.share_path(bot.run, inbox / "link")

    async def test_reset_persists_model(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(bot, "STATE_FILE", Path(tmp) / "state.json"):
            bot.save_state({"claude_session": "example", "claude_model": "sonnet"})
            await self.command("/new")
            self.assertEqual(bot.load_json(bot.STATE_FILE), {"claude_model": "sonnet"})


if __name__ == "__main__":
    unittest.main()
