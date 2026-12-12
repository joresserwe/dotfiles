import json
import os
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
            bot.save_state({"agy_session": "example", "agy_model": "gemini-4-neon-high"})
            await self.command("/new")
            self.assertEqual(bot.load_json(bot.STATE_FILE), {"agy_model": "gemini-4-neon-high"})

    async def test_quiet_command(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(bot, "STATE_FILE", Path(tmp) / "state.json"):
            [reply] = await self.command("/quiet")
            self.assertIn("00:00~08:00", reply["text"])
            self.assertIn("reply_markup", reply)

            [reply] = await self.command("/quiet 23-7")
            self.assertIn("23:00~07:00", reply["text"])
            self.assertEqual(bot.load_json(bot.STATE_FILE)["quiet_hours"], [23, 7])

            [reply] = await self.command("/quiet off")
            self.assertIn("꺼짐", reply["text"])
            self.assertIsNone(bot.load_json(bot.STATE_FILE)["quiet_hours"])

            [reply] = await self.command("/quiet 8-8")
            self.assertIn("사용법", reply["text"])

    async def test_agy_default_model_and_chat_flow(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(bot, "STATE_FILE", Path(tmp) / "state.json"):
            out_file = Path(tmp) / "report.txt"
            out_file.write_text("hello")
            text, _ = bot.model_menu(bot.load_json(bot.STATE_FILE))
            self.assertIn("Neon Medium", text)
            seen = []

            async def fake_run(*argv, **kwargs):
                seen.append((argv, kwargs))
                return 0, json.dumps({
                    "conversation_id": "conv-123",
                    "status": "SUCCESS",
                    "response": "안녕",
                    "files": [str(out_file)],
                    "actions": [],
                }).encode(), b""

            payload = {"update_id": 2, "message": {"message_id": 3, "date": 1, "text": "-leading dash",
                       "from": {"id": 42, "is_bot": False, "first_name": "Test"},
                       "chat": {"id": 42, "type": "private"}}}
            with patch.object(bot, "run", fake_run):
                self.transport.calls.clear()
                await self.app.process_update(Update.de_json(payload, self.app.bot))
                argv, kwargs = seen[-1]
                self.assertTrue(argv[0].endswith("telegram-bot/agy-run.sh"))
                self.assertEqual(argv[2], "-")
                self.assertEqual(argv[3], "gemini-4-neon-medium")
                self.assertEqual(kwargs["stdin"], b"-leading dash")
                self.assertEqual(bot.load_json(bot.STATE_FILE)["agy_session"], "conv-123")
                methods = [m for m, _ in self.transport.calls]
                self.assertIn("sendDocument", methods)

                await self.app.process_update(Update.de_json(payload, self.app.bot))
                argv2, _ = seen[-1]
                self.assertEqual(argv2[2], "conv-123")

                reply_payload = {
                    "update_id": 3,
                    "message": {
                        "message_id": 4,
                        "date": 2,
                        "text": "이거 무슨 뜻이야?",
                        "from": {"id": 42, "is_bot": False, "first_name": "Test"},
                        "chat": {"id": 42, "type": "private"},
                        "reply_to_message": {
                            "message_id": 1,
                            "date": 1,
                            "text": "🛡 guard 알림 내용",
                            "from": {"id": 10, "is_bot": True, "first_name": "Bot"},
                            "chat": {"id": 42, "type": "private"},
                        },
                    },
                }
                await self.app.process_update(Update.de_json(reply_payload, self.app.bot))
                _, kwargs3 = seen[-1]
                stdin3 = kwargs3["stdin"].decode()
                self.assertIn("🛡 guard 알림 내용", stdin3)
                self.assertIn("이거 무슨 뜻이야?", stdin3)

            async def failing_run(*argv, **kwargs):
                return 1, json.dumps({"conversation_id": "", "status": "ERROR", "error": "boom"}).encode(), b""

            with patch.object(bot, "run", failing_run):
                self.transport.calls.clear()
                await self.app.process_update(Update.de_json(payload, self.app.bot))
                self.assertNotIn("agy_session", bot.load_json(bot.STATE_FILE))

    async def test_live_session_control_and_reply_routing(self):
        bot.pending_targets.clear()
        for task in list(bot.active_watches.values()):
            task.cancel()
        bot.active_watches.clear()

        sample_sessions = [
            {
                "id": "agy-68613",
                "pid": 68613,
                "native_id": "conv-x2",
                "tool": "agy",
                "name": "agy-x2-theory",
                "cwd": "~/Workspace/x2-theory",
                "raw_cwd": "/tmp/x2-theory",
                "status": "idle",
                "since": 1000.0,
                "started": 900.0,
                "model": "gemini-4-carbon-high",
                "prompt": "이전 질문",
                "reply": "이전 답변",
                "full_reply": "이전 답변",
                "activity": "",
                "user_seq": 2,
                "reply_seq": 3,
                "controllable": True,
                "terminal": {"backend": "kitty", "socket": "unix:/tmp/k", "target": "40"},
            }
        ]
        dispatched = []
        poll_count = 0

        async def fake_run(*argv, **kwargs):
            nonlocal poll_count
            if len(argv) >= 2 and str(argv[1]).endswith("sessions.py"):
                sub = argv[2] if len(argv) > 2 else "list"
                if sub == "list":
                    return 0, json.dumps(sample_sessions, ensure_ascii=False).encode(), b""
                if sub == "send":
                    target = argv[3]
                    dispatched.append(("send", target, kwargs.get("stdin", b"").decode()))
                    if target == "dead-999":
                        return 1, json.dumps({"ok": False, "error": "not found"}).encode(), b""
                    return 0, json.dumps({
                        "ok": True,
                        "state": "woken",
                        "mail_id": 1,
                        "session": sample_sessions[0],
                    }, ensure_ascii=False).encode(), b""
                if sub == "get":
                    poll_count += 1
                    updated = dict(sample_sessions[0], user_seq=4, reply_seq=5, full_reply="수정 완료했어요")
                    return 0, json.dumps({"ok": True, "session": updated}, ensure_ascii=False).encode(), b""
            if str(argv[0]).endswith("agy-run.sh"):
                dispatched.append(("agy", kwargs.get("stdin", b"").decode()))
                return 0, json.dumps({
                    "conversation_id": "conv-bot",
                    "status": "SUCCESS",
                    "response": "봇 직접 처리 완료",
                    "files": [],
                    "actions": [],
                }, ensure_ascii=False).encode(), b""
            raise AssertionError(f"unexpected command: {argv}")

        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(bot, "STATE_FILE", Path(tmp) / "state.json"), \
                patch.object(bot, "AGENT_POLL_SECONDS", 0.02), \
                patch.object(bot, "run", fake_run):
            [btw_reply] = await self.command("/btw")
            self.assertIn("AGY · agy-x2-theory", btw_reply["text"])
            btn_data = [b["callback_data"] for row in btw_reply["reply_markup"]["inline_keyboard"] for b in row]
            self.assertIn("to:agy-68613", btn_data)

            cb_select = {
                "update_id": 10,
                "callback_query": {
                    "id": "cb1",
                    "from": {"id": 42, "is_bot": False, "first_name": "Test"},
                    "chat_instance": "ci1",
                    "data": "to:agy-68613",
                    "message": {"message_id": 11, "date": 1, "text": "세션", "chat": {"id": 42, "type": "private"}},
                },
            }
            await self.app.process_update(Update.de_json(cb_select, self.app.bot))
            self.assertEqual(bot.pending_targets.get(42), "agy-68613")

            cb_cancel = {
                "update_id": 11,
                "callback_query": {
                    "id": "cb2",
                    "from": {"id": 42, "is_bot": False, "first_name": "Test"},
                    "chat_instance": "ci1",
                    "data": "to_cancel",
                    "message": {"message_id": 12, "date": 1, "text": "대상", "chat": {"id": 42, "type": "private"}},
                },
            }
            await self.app.process_update(Update.de_json(cb_cancel, self.app.bot))
            self.assertNotIn(42, bot.pending_targets)

            await self.app.process_update(Update.de_json(cb_select, self.app.bot))
            msg_to_session = {
                "update_id": 12,
                "message": {
                    "message_id": 13, "date": 1, "text": "버튼 간격 넓혀줘",
                    "from": {"id": 42, "is_bot": False, "first_name": "Test"},
                    "chat": {"id": 42, "type": "private"},
                },
            }
            self.transport.calls.clear()
            await self.app.process_update(Update.de_json(msg_to_session, self.app.bot))
            self.assertEqual(dispatched[-1], ("send", "agy-68613", "버튼 간격 넓혀줘"))
            self.assertNotIn(42, bot.pending_targets)

            watch_task = bot.active_watches.get((42, "agy-68613"))
            self.assertIsNotNone(watch_task)
            await watch_task
            sent_texts = [p["text"] for m, p in self.transport.calls if m == "sendMessage"]
            self.assertTrue(any("수정 완료했어요" in t and "🔗 세션: agy-68613" in t for t in sent_texts))

            msg_normal_next = {
                "update_id": 13,
                "message": {
                    "message_id": 14, "date": 1, "text": "그다음 일반 대화",
                    "from": {"id": 42, "is_bot": False, "first_name": "Test"},
                    "chat": {"id": 42, "type": "private"},
                },
            }
            await self.app.process_update(Update.de_json(msg_normal_next, self.app.bot))
            self.assertEqual(dispatched[-1], ("agy", "그다음 일반 대화"))

            msg_reply_dead = {
                "update_id": 14,
                "message": {
                    "message_id": 15, "date": 1, "text": "이것도 마저 고쳐줘",
                    "from": {"id": 42, "is_bot": False, "first_name": "Test"},
                    "chat": {"id": 42, "type": "private"},
                    "reply_to_message": {
                        "message_id": 9, "date": 1,
                        "text": "✅ AGY 작업 끝 (3분 10초)\n📁 ~/Workspace/x2-theory\n🔗 세션: dead-999\n\n배포 완료",
                        "chat": {"id": 42, "type": "private"},
                    },
                },
            }
            await self.app.process_update(Update.de_json(msg_reply_dead, self.app.bot))
            self.assertEqual(dispatched[-2], ("send", "dead-999", "이것도 마저 고쳐줘"))
            self.assertEqual(dispatched[-1][0], "agy")
            self.assertIn("~/Workspace/x2-theory", dispatched[-1][1])

            msg_reply_guard = {
                "update_id": 15,
                "message": {
                    "message_id": 16, "date": 1, "text": "이 알림 괜찮은 거야?",
                    "from": {"id": 42, "is_bot": False, "first_name": "Test"},
                    "chat": {"id": 42, "type": "private"},
                    "reply_to_message": {
                        "message_id": 8, "date": 1,
                        "text": "🛡 guard MEDIUM: curl -> 1.1.1.1:443",
                        "chat": {"id": 42, "type": "private"},
                    },
                },
            }
            await self.app.process_update(Update.de_json(msg_reply_guard, self.app.bot))
            self.assertEqual(dispatched[-1][0], "agy")
            self.assertIn("🛡 guard MEDIUM", dispatched[-1][1])

    def test_sessions_mailbox_delivery(self):
        import importlib.util
        import subprocess
        spec = importlib.util.spec_from_file_location("tg_sessions", Path(__file__).parent / "sessions.py")
        sess_mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(sess_mod)

        with tempfile.TemporaryDirectory() as tmp:
            db_path = Path(tmp) / "mail.sqlite3"
            fake_session = {
                "id": "agy-77777",
                "pid": os.getpid(),
                "native_id": "conv-test-777",
                "tool": "agy",
                "name": "agy-demo-app",
                "cwd": "~/Workspace/demo-app",
                "raw_cwd": str(Path(tmp) / "demo-app"),
                "status": "idle",
                "since": 100.0,
            }
            env = dict(os.environ, AGENT_MAIL_DB=str(db_path))
            with patch.object(sess_mod, "MAIL_DB", db_path), patch.dict(os.environ, {"AGENT_MAIL_DB": str(db_path)}):
                resolved = sess_mod.resolve_session([fake_session], "demo-app")
                self.assertIsNotNone(resolved)
                self.assertEqual(resolved["id"], "agy-77777")
                mail_res = sess_mod.send_to_mailbox(fake_session, "타이틀 색상 수정해줘")
                self.assertFalse(mail_res["queued_until_seen"])

            hook_out = subprocess.check_output(
                [sys.executable, str(Path(__file__).resolve().parent.parent / "bin/agent-mail"), "hook", "agy"],
                input=json.dumps({
                    "hookEventName": "PreInvocation",
                    "invocationNum": 0,
                    "conversationId": "conv-test-777",
                    "cwd": str(Path(tmp) / "demo-app"),
                }),
                text=True,
                env=env,
            )
            injected = json.loads(hook_out)
            sys_msg = injected["injectSteps"][0]["systemMessage"]["systemMessage"]
            self.assertIn("타이틀 색상 수정해줘", sys_msg)

    def test_sessions_codex_app_server_and_kitty_wake(self):
        import importlib.util
        import io
        import sqlite3
        spec = importlib.util.spec_location if hasattr(importlib.util, "spec_location") else None
        spec = importlib.util.spec_from_file_location("tg_sessions_wake", Path(__file__).parent / "sessions.py")
        sess_mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(sess_mod)

        with tempfile.TemporaryDirectory() as tmp:
            cdir = Path(tmp) / "codex"
            sdir = cdir / "sessions/2026/12/12"
            sdir.mkdir(parents=True)
            tid = "01a26a0e-bc14-77a1-a288-bcab05b21e44"
            rollout = sdir / f"rollout-2026-12-12T20-41-20-{tid}.jsonl"
            work_cwd = str(Path(tmp) / "repo")
            Path(work_cwd).mkdir()
            rollout.write_text(
                "\n".join([
                    json.dumps({"timestamp": "2026-12-12T11:41:20Z", "type": "session_meta", "payload": {"cwd": work_cwd}}),
                    json.dumps({"timestamp": "2026-12-12T11:42:00Z", "type": "event_msg", "payload": {"type": "task_complete"}}),
                ]) + "\n"
            )
            db = sqlite3.connect(str(cdir / "state_5.sqlite"))
            db.execute(
                "CREATE TABLE threads (id TEXT PRIMARY KEY, cwd TEXT, source TEXT, created_at INTEGER, updated_at INTEGER, title TEXT, rollout_path TEXT)"
            )
            db.execute(
                "INSERT INTO threads VALUES (?, ?, 'vscode', 1797075680, 1797077505, 'mac 최적화 조사', ?)",
                (tid, work_cwd, str(rollout)),
            )
            db.commit()
            db.close()

            fake_procs = {
                30891: {"pid": 30891, "ppid": 1, "tty": "ttys007", "comm": "codex", "args": "codex --yolo"},
                31385: {"pid": 31385, "ppid": 1, "tty": "??", "comm": "codex", "args": "codex app-server --listen unix:// --managed-daemon"},
            }
            fake_terms = {
                30891: {"backend": "kitty", "socket": "unix:/tmp/kitty-1", "target": "7", "title": "repo", "tab_title": "repo", "cc_state": "", "cwd": work_cwd}
            }
            with patch.object(sess_mod, "codex_dir", return_value=cdir), \
                 patch.object(sess_mod, "open_codex_rollouts", return_value={31385: [rollout]}), \
                 patch.object(sess_mod, "proc_cwd", return_value=work_cwd), \
                 patch.object(sess_mod, "proc_start_epoch", return_value=1797075600.0):
                found = sess_mod.codex_sessions(
                    {30891: fake_procs[30891]},
                    fake_terms,
                    {},
                    {},
                    all_procs=fake_procs,
                )
            self.assertEqual(len(found), 1)
            self.assertEqual(found[0]["native_id"], tid)
            self.assertEqual(found[0]["status"], "idle")
            self.assertIn("mac 최적화 조사", found[0]["name"])

            run_calls = []
            def record_run(cmd, **kwargs):
                run_calls.append(cmd)
                class R:
                    returncode = 0
                return R()

            with patch.object(sess_mod, "kitten_bin", return_value="/mock/kitten"), \
                 patch.object(sess_mod.subprocess, "run", side_effect=record_run), \
                 patch.object(sess_mod.time, "sleep", return_value=None):
                ok = sess_mod.inject_terminal_wake(fake_terms[30891])
            self.assertTrue(ok)
            self.assertEqual(len(run_calls), 2)
            self.assertIn("send-text", run_calls[0])
            self.assertIn("--bracketed-paste=auto", run_calls[0])
            self.assertIn("send-key", run_calls[1])
            self.assertEqual(run_calls[1][-1], "enter")

            buf = io.StringIO()
            with patch.object(sess_mod, "all_sessions", return_value=found), \
                 patch.object(sess_mod, "send_to_mailbox", return_value={"id": 99, "woken": [{"session_id": "codex-30891", "method": "kitty_send_key"}]}), \
                 patch.object(sess_mod, "inject_terminal_wake") as mock_inject, \
                 patch("sys.stdout", buf):
                rc = sess_mod.cmd_send("codex-30891", "상태 알려줘")
            self.assertEqual(rc, 0)
            mock_inject.assert_not_called()
            self.assertEqual(json.loads(buf.getvalue())["state"], "woken")

    def test_agy_guard_policy(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location("agy_guard", Path(__file__).parent / "agy-guard.py")
        guard = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(guard)

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            secret_dir = root / ".ssh"
            secret_dir.mkdir()
            (secret_dir / "id_ed25519").write_text("secret")
            dotfiles_dir = root / ".config/.dotfiles"
            dotfiles_dir.mkdir(parents=True)
            (dotfiles_dir / "install.sh").write_text("echo hi")
            safe_dir = root / "Downloads"
            safe_dir.mkdir()
            safe_file = safe_dir / "report.pdf"
            safe_file.write_text("ok")
            escape_link = safe_dir / "escape"
            escape_link.symlink_to(secret_dir / "id_ed25519")

            ws_dir = root / "Workspace"
            app_dir = ws_dir / "app"
            app_dir.mkdir(parents=True)
            app_file = app_dir / "index.js"
            app_file.write_text("console.log(1)")
            ws_escape = app_dir / "dot_link"
            ws_escape.symlink_to(dotfiles_dir / "install.sh")

            blocked_paths = guard.expand_roots([str(secret_dir)])
            blocked_names = [".env", ".env.*", "*.pem", "*.key"]
            workspaces = guard.expand_roots([str(ws_dir)])
            ev = lambda name, args: guard.evaluate(
                {"toolCall": {"name": name, "args": args}, "cwd": str(root)},
                blocked_paths, blocked_names, workspaces, str(root),
            )["decision"]

            self.assertEqual(ev("read_file", {"Path": str(safe_file)}), "allow")
            self.assertEqual(ev("read_file", {"Path": str(secret_dir / "id_ed25519")}), "deny")
            self.assertEqual(ev("read_file", {"Path": str(escape_link)}), "deny")
            self.assertEqual(ev("read_file", {"Path": str(safe_dir / ".env.local")}), "deny")
            self.assertEqual(ev("read_file", {"Path": str(safe_dir / "cert.pem")}), "deny")

            self.assertEqual(ev("write_file", {"Path": str(safe_file)}), "deny")
            self.assertEqual(ev("edit_file", {"Path": str(dotfiles_dir / "install.sh")}), "deny")
            self.assertEqual(ev("write_file", {"Path": str(ws_escape)}), "deny")
            self.assertEqual(ev("write_file", {"Path": str(app_dir / ".env")}), "deny")
            self.assertEqual(ev("write_file", {"Path": str(app_file)}), "allow")
            self.assertEqual(ev("edit_file", {"Path": str(app_file)}), "allow")

            self.assertEqual(ev("run_command", {"CommandLine": f"tg-send {safe_file}"}), "allow")
            self.assertEqual(ev("run_command", {"CommandLine": 'tg-cmd v "hello & world"'}), "allow")
            self.assertEqual(ev("run_command", {"CommandLine": 'tg-agent send agy-123 "고쳐줘"'}), "allow")
            self.assertEqual(ev("run_command", {"CommandLine": f"ls {safe_dir}"}), "allow")

            self.assertEqual(
                ev("run_command", {"CommandLine": f'cd {app_dir} && npm test && git add index.js && git commit -m "fix" && git push'}),
                "allow",
            )
            self.assertEqual(ev("run_command", {"CommandLine": f"cd {app_dir} && echo ok > out.txt"}), "allow")
            self.assertEqual(ev("run_command", {"CommandLine": f"cd {app_dir} && echo bad > {safe_dir}/out.txt"}), "deny")
            self.assertEqual(ev("run_command", {"CommandLine": "npm test"}), "deny")
            self.assertEqual(ev("run_command", {"CommandLine": f'cd {dotfiles_dir} && git commit -m "nope"'}), "deny")

            self.assertEqual(ev("run_command", {"CommandLine": f"cd {app_dir} && rm -rf dist"}), "deny")
            self.assertEqual(ev("run_command", {"CommandLine": f"cd {app_dir} && rm index.js"}), "allow")
            self.assertEqual(ev("run_command", {"CommandLine": f"cd {app_dir} && git push --force"}), "deny")
            self.assertEqual(ev("run_command", {"CommandLine": f"cd {app_dir} && git reset --hard"}), "deny")
            self.assertEqual(ev("run_command", {"CommandLine": f"cd {app_dir} && git clean -fd"}), "deny")
            self.assertEqual(ev("run_command", {"CommandLine": f"cd {app_dir} && git branch -D feat"}), "deny")
            self.assertEqual(ev("run_command", {"CommandLine": f"cd {app_dir} && sudo ls"}), "deny")
            self.assertEqual(ev("run_command", {"CommandLine": f'cd {app_dir} && python3 -c "print(1)"'}), "deny")
            self.assertEqual(ev("run_command", {"CommandLine": f'cd {app_dir} && node -e "1"'}), "deny")
            self.assertEqual(ev("run_command", {"CommandLine": f"tg-send {safe_file}; rm -rf /"}), "deny")
            self.assertEqual(ev("run_command", {"CommandLine": "tg-send $(whoami)"}), "deny")
            self.assertEqual(ev("run_command", {"CommandLine": "/tmp/tg-send foo"}), "deny")
            self.assertEqual(ev("run_command", {"CommandLine": f"find {safe_dir} -exec sh -c id \\;"}), "deny")
            self.assertEqual(ev("run_command", {"CommandLine": f"fd -x rm {safe_dir}"}), "deny")
            self.assertEqual(ev("run_command", {"CommandLine": f"rg --pre=sh foo {safe_dir}"}), "deny")
            self.assertEqual(ev("run_command", {"CommandLine": f"ls {secret_dir}"}), "deny")
            self.assertEqual(ev("run_command", {"CommandLine": "rm -rf /tmp/x"}), "deny")

    def test_agy_run_bash_syntax(self):
        import subprocess
        script = Path(__file__).parent / "agy-run.sh"
        res = subprocess.run(["/bin/bash", "-n", str(script)], capture_output=True, text=True)
        self.assertEqual(res.returncode, 0, res.stderr)


if __name__ == "__main__":
    unittest.main()
