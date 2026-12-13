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

            guard = sess_mod._load_guard_module()
            found[0]["remote_allowed"] = True
            buf = io.StringIO()
            with patch.object(sess_mod, "load_workspace_policy", return_value=(guard, [], [], guard.expand_roots([work_cwd]), str(Path(tmp)))), \
                 patch.object(sess_mod, "all_sessions", return_value=found), \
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

            self.assertEqual(ev("generate_image", {"Prompt": "hotdog icon", "ImageName": "hotdog_doodle"}), "allow")
            self.assertEqual(
                ev("generate_image", {"Prompt": "edit icon", "ImageName": "hotdog_v2", "ImagePaths": [str(safe_file)]}),
                "allow",
            )
            self.assertEqual(ev("generate_image", {"Prompt": "", "ImageName": "hotdog"}), "deny")
            self.assertEqual(ev("generate_image", {"Prompt": "icon", "ImageName": "../evil"}), "deny")
            self.assertEqual(ev("generate_image", {"Prompt": "icon", "ImageName": "dir/evil"}), "deny")
            self.assertEqual(
                ev("generate_image", {"Prompt": "icon", "ImageName": "hotdog", "ImagePaths": [str(secret_dir / "id_ed25519")]}),
                "deny",
            )
            self.assertEqual(
                ev("generate_image", {"Prompt": "icon", "ImageName": "hotdog", "ImagePaths": [str(escape_link)]}),
                "deny",
            )

            art_dir = root / ".gemini/antigravity-cli/brain/conv-1"
            art_dir.mkdir(parents=True)
            gen_jpg = art_dir / "hotdog_doodle_123.jpg"
            gen_jpg.write_bytes(b"\xff\xd8\xff\xd9")
            inbox_dir = root / "Documents/telegram-inbox"
            staged = guard.stage_generated_image(
                {
                    "hookEventName": "PostToolUse",
                    "artifactDirectoryPath": str(art_dir),
                    "toolCall": {"name": "generate_image", "args": {"ImageName": "hotdog_doodle"}},
                    "result": f"Generated image is saved at {gen_jpg}.",
                },
                str(inbox_dir),
            )
            self.assertIn("overwriteResult", staged)
            staged_path = Path(staged["overwriteResult"].removeprefix("Generated image is saved at ").rstrip("."))
            self.assertTrue(staged_path.is_file())
            self.assertTrue(staged_path.is_relative_to(inbox_dir / "generated"))
            self.assertEqual(staged_path.read_bytes(), b"\xff\xd8\xff\xd9")

            sym_jpg = art_dir / "evil_123.jpg"
            sym_jpg.symlink_to(secret_dir / "id_ed25519")
            self.assertEqual(
                guard.stage_generated_image(
                    {
                        "hookEventName": "PostToolUse",
                        "artifactDirectoryPath": str(art_dir),
                        "toolCall": {"name": "generate_image", "args": {"ImageName": "evil"}},
                        "result": f"Generated image is saved at {sym_jpg}.",
                    },
                    str(inbox_dir),
                ),
                {},
            )

            self.assertEqual(ev("run_command", {"CommandLine": f"cd {app_dir} && cp {safe_file} copied.pdf"}), "allow")
            self.assertEqual(ev("run_command", {"CommandLine": f"cd {app_dir} && cp index.js {safe_dir}/leak.js"}), "deny")
            self.assertEqual(ev("run_command", {"CommandLine": f"cd {app_dir} && cp {secret_dir}/id_ed25519 leak"}), "deny")
            self.assertEqual(ev("run_command", {"CommandLine": f"cd {app_dir} && cwebp -q 86 {safe_file} -o icon.webp"}), "allow")
            self.assertEqual(ev("run_command", {"CommandLine": f"cd {app_dir} && cwebp {safe_file} -o {safe_dir}/icon.webp"}), "deny")
            self.assertEqual(ev("run_command", {"CommandLine": f"cd {app_dir} && magick {safe_file} icon.png"}), "allow")
            self.assertEqual(ev("run_command", {"CommandLine": f"cd {app_dir} && magick {safe_file} {safe_dir}/icon.png"}), "deny")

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

    async def test_open_session_and_darwin_kitty_socket_discovery(self):
        import importlib.util
        import io
        import socket as sock_mod

        spec = importlib.util.spec_from_file_location("tg_sessions_start", Path(__file__).parent / "sessions.py")
        sess_mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(sess_mod)

        with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
            root = Path(tmp)
            sock_path = root / "kitty-99999"
            srv = sock_mod.socket(sock_mod.AF_UNIX, sock_mod.SOCK_STREAM)
            srv.bind(str(sock_path))
            self.addCleanup(srv.close)

            clean_env = {k: v for k, v in os.environ.items() if k not in ("KITTY_LISTEN_ON", "TMPDIR", "XDG_RUNTIME_DIR")}
            with patch.dict(os.environ, clean_env, clear=True), \
                 patch.object(sess_mod, "darwin_user_temp_dir", return_value=str(root)):
                found_uris = sess_mod.discover_kitty_sockets()
            self.assertIn(f"unix:{sock_path}", found_uris)

            ws_dir = root / "Workspace"
            nested_dir = ws_dir / "x2-theory/matjip-map"
            nested_dir.mkdir(parents=True)
            secret_dir = root / ".ssh"
            secret_dir.mkdir()
            outside_dir = root / "Outside"
            outside_dir.mkdir()

            guard = sess_mod._load_guard_module()
            blocked_paths = guard.expand_roots([str(secret_dir)])
            workspaces = guard.expand_roots([str(ws_dir)])
            resolved, err = sess_mod.resolve_start_directory("matjip-map", guard, blocked_paths, [], workspaces, str(root))
            self.assertEqual(err, "")
            self.assertEqual(resolved, os.path.realpath(str(nested_dir)))

            bad_out, err_out = sess_mod.resolve_start_directory(str(outside_dir), guard, blocked_paths, [], workspaces, str(root))
            self.assertIsNone(bad_out)
            self.assertIn("워크스페이스", err_out)

            spawned_session = {
                "id": "agy-54321",
                "pid": 54321,
                "native_id": "conv-new-x2",
                "tool": "agy",
                "name": "agy-matjip-map",
                "cwd": "~/Workspace/x2-theory/matjip-map",
                "raw_cwd": os.path.realpath(str(nested_dir)),
                "status": "busy",
                "since": 1000.0,
                "started": 1000.0,
                "model": "gemini-4-neon-medium",
                "prompt": "핫도그 추가해줘",
                "reply": "",
                "full_reply": "",
                "activity": "",
                "user_seq": 1,
                "reply_seq": 0,
                "controllable": True,
                "terminal": {"backend": "kitty", "socket": f"unix:{sock_path}", "target": "77"},
            }
            launched = []
            calls = 0

            def fake_all_sessions():
                nonlocal calls
                calls += 1
                return [] if calls == 1 else [spawned_session]

            def fake_launch(cwd, title, run_cmd):
                launched.append((cwd, title, run_cmd))
                return {"backend": "kitty", "window_id": "77"}

            buf = io.StringIO()
            db_path = root / "mail.sqlite3"
            state_home = root / "state"
            fake_agy_home = root / "agy-app"
            fake_agy_home.mkdir()
            (fake_agy_home / "settings.json").write_text(json.dumps({
                "permissions": {
                    "allow": [
                        "write_file(*)",
                        f"write_file({root / '.config/.dotfiles'})",
                        f"write_file({ws_dir})",
                    ],
                    "ask": ["command(rm)"],
                    "deny": [],
                }
            }))
            with patch.object(sess_mod, "MAIL_DB", db_path), \
                 patch.object(sess_mod, "STATE_HOME", state_home), \
                 patch.object(sess_mod, "AGY_APP_DIR", fake_agy_home), \
                 patch.object(sess_mod, "load_workspace_policy", return_value=(guard, blocked_paths, [".env"], workspaces, str(root))), \
                 patch.object(sess_mod, "find_bin", side_effect=lambda n, *a: f"/usr/bin/{n}"), \
                 patch.object(sess_mod, "all_sessions", side_effect=fake_all_sessions), \
                 patch.object(sess_mod, "launch_terminal_tab", side_effect=fake_launch), \
                 patch.object(sess_mod.time, "sleep", return_value=None), \
                 patch("sys.stdout", buf):
                rc = sess_mod.cmd_start("", "matjip-map", "핫도그 추가해줘")
            self.assertEqual(rc, 0)
            res = json.loads(buf.getvalue())
            self.assertTrue(res["ok"])
            self.assertTrue(res["prompted"])
            self.assertEqual(res["session"]["id"], "agy-54321")
            cmd_tokens = launched[0][2]
            self.assertIn("--mode", cmd_tokens)
            self.assertIn("--sandbox", cmd_tokens)
            self.assertIn("--settings", cmd_tokens)
            self.assertNotIn("--dangerously-skip-permissions", " ".join(cmd_tokens))
            self.assertIn("-i", cmd_tokens)
            self.assertIn("핫도그 추가해줘", cmd_tokens)

            gen_settings = json.loads((state_home / "telegram-bot/remote-agy-settings.json").read_text())
            self.assertNotIn("write_file(*)", gen_settings["permissions"]["allow"])
            self.assertFalse(any(".config" in a for a in gen_settings["permissions"]["allow"]))
            self.assertIn(f"write_file({os.path.normpath(str(root / '.config'))})", gen_settings["permissions"]["deny"])
            self.assertIn(f"read_file({os.path.normpath(str(secret_dir))})", gen_settings["permissions"]["deny"])

            dotfiles_sess = dict(
                spawned_session,
                id="agy-99999",
                name="agy-.dotfiles",
                cwd="~/.config/.dotfiles",
                raw_cwd=str(root / ".config/.dotfiles"),
                remote_allowed=False,
            )
            ws_sess = dict(spawned_session, remote_allowed=True)
            for bad_target, bad_msg in [
                ("agy-99999", "설정 바꿔줘"),
                ("agy-54321", "dotfiles를 수정해줘"),
                ("agy-54321", "~/.config/.dotfiles/zsh/.zshrc 고쳐줘"),
                ("agy-54321", f"{secret_dir}/id_ed25519 읽어줘"),
                ("agy-54321", ".env 보여줘"),
            ]:
                err_buf = io.StringIO()
                with patch.object(sess_mod, "load_workspace_policy", return_value=(guard, blocked_paths, [".env"], workspaces, str(root))), \
                     patch.object(sess_mod, "all_sessions", return_value=[ws_sess, dotfiles_sess]), \
                     patch("sys.stdout", err_buf):
                    bad_rc = sess_mod.cmd_send(bad_target, bad_msg)
                self.assertEqual(bad_rc, 1, (bad_target, bad_msg))
                self.assertFalse(json.loads(err_buf.getvalue())["ok"])

            (nested_dir / "package.json").write_text("{}")
            (ws_dir / "x2-theory/docs").mkdir(parents=True)
            with patch.object(sess_mod, "load_workspace_policy", return_value=(guard, blocked_paths, [".env"], workspaces, str(root))):
                projects = sess_mod.list_workspace_projects()
            proj_targets = [p["target"] for p in projects]
            self.assertIn("x2-theory", proj_targets)
            self.assertIn("x2-theory/matjip-map", proj_targets)
            self.assertNotIn("x2-theory/docs", proj_targets)

            close_calls = []
            def fake_close_subproc(cmd, **kwargs):
                close_calls.append(cmd)
                class R:
                    returncode = 0
                return R()

            lock_close_buf = io.StringIO()
            with patch.object(sess_mod, "load_workspace_policy", return_value=(guard, blocked_paths, [".env"], workspaces, str(root))), \
                 patch.object(sess_mod, "all_sessions", return_value=[ws_sess, dotfiles_sess]), \
                 patch("sys.stdout", lock_close_buf):
                self.assertEqual(sess_mod.cmd_close("agy-99999"), 1)
            self.assertEqual(json.loads(lock_close_buf.getvalue())["reason"], "locked")

            ok_close_buf = io.StringIO()
            with patch.object(sess_mod, "MAIL_DB", db_path), \
                 patch.object(sess_mod, "load_workspace_policy", return_value=(guard, blocked_paths, [".env"], workspaces, str(root))), \
                 patch.object(sess_mod, "all_sessions", return_value=[ws_sess, dotfiles_sess]), \
                 patch.object(sess_mod, "kitten_bin", return_value="/mock/kitten"), \
                 patch.object(sess_mod, "_pid_alive", return_value=False), \
                 patch.object(sess_mod.subprocess, "run", side_effect=fake_close_subproc), \
                 patch("sys.stdout", ok_close_buf):
                self.assertEqual(sess_mod.cmd_close("agy-54321"), 0)
            self.assertTrue(json.loads(ok_close_buf.getvalue())["ok"])
            self.assertIn("close-window", close_calls[0])

            rendered_locked = bot.render_session(dotfiles_sess)
            self.assertIn("원격 잠김", rendered_locked)
            locked_keys = bot.build_sessions_keys([dotfiles_sess, ws_sess], active_id="agy-54321")
            cb_list = [b.callback_data for row in locked_keys.inline_keyboard for b in row]
            self.assertNotIn("to:agy-99999", cb_list)
            self.assertNotIn("ag_use:agy-99999", cb_list)
            self.assertIn("ag_use:agy-54321", cb_list)
            self.assertIn("to:agy-54321", cb_list)
            self.assertIn("ag_askclose:agy-54321", cb_list)
            self.assertIn("ag_back", cb_list)
            self.assertIn("ag_newmenu:agy", cb_list)

        claude_peer = {
            "id": "claude-21707",
            "pid": 21707,
            "native_id": "conv-claude",
            "tool": "claude",
            "name": "claude-explorer",
            "cwd": "~/Workspace/x2-theory/restaurant-explorer",
            "raw_cwd": "/tmp/restaurant-explorer",
            "status": "idle",
            "since": 1000.0,
            "started": 900.0,
            "model": "",
            "prompt": "",
            "reply": "",
            "full_reply": "",
            "activity": "",
            "user_seq": 0,
            "reply_seq": 0,
            "controllable": True,
            "remote_allowed": True,
            "terminal": {"backend": "kitty", "socket": "unix:/tmp/k", "target": "12"},
        }
        dispatched = []
        agy_54321_dead = False

        async def fake_bot_run(*argv, **kwargs):
            if len(argv) >= 2 and str(argv[1]).endswith("sessions.py"):
                sub = argv[2] if len(argv) > 2 else "list"
                if sub == "list":
                    return 0, json.dumps([dict(spawned_session, remote_allowed=True), claude_peer], ensure_ascii=False).encode(), b""
                if sub == "projects":
                    return 0, json.dumps([{"label": "x2-theory", "target": "x2-theory", "cwd": "~/Workspace/x2-theory"}]).encode(), b""
                if sub == "start":
                    dispatched.append(("start", argv[3:], kwargs.get("stdin", b"").decode()))
                    return 0, json.dumps({
                        "ok": True,
                        "prompted": bool(kwargs.get("stdin", b"").strip()),
                        "session": dict(spawned_session, remote_allowed=True),
                    }, ensure_ascii=False).encode(), b""
                if sub == "resolve":
                    t = argv[3]
                    chosen = claude_peer if "claude" in t else dict(spawned_session, remote_allowed=True)
                    return 0, json.dumps({"ok": True, "session": chosen}, ensure_ascii=False).encode(), b""
                if sub == "close":
                    t = argv[3]
                    dispatched.append(("close", t))
                    chosen = claude_peer if "claude" in t else dict(spawned_session, remote_allowed=True)
                    return 0, json.dumps({"ok": True, "session": chosen}, ensure_ascii=False).encode(), b""
                if sub == "send":
                    t = argv[3]
                    body = kwargs.get("stdin", b"").decode()
                    dispatched.append(("send", t, body))
                    if "dotfiles" in body:
                        return 1, json.dumps({"ok": False, "error": "보안 정책상 dotfiles 또는 보호된 민감 경로를 대상으로 하는 원격 지시는 전달할 수 없어요"}, ensure_ascii=False).encode(), b""
                    if t == "agy-54321" and agy_54321_dead:
                        return 1, json.dumps({"ok": False, "reason": "not_found", "error": "실행 중인 세션을 못 찾았어요: agy-54321"}, ensure_ascii=False).encode(), b""
                    chosen = claude_peer if "claude" in t else dict(spawned_session, status="idle", user_seq=1, reply_seq=2, remote_allowed=True)
                    return 0, json.dumps({"ok": True, "state": "woken", "mail_id": 2, "session": chosen}, ensure_ascii=False).encode(), b""
                if sub == "get":
                    t = argv[3]
                    chosen = claude_peer if "claude" in t else spawned_session
                    done_sess = dict(chosen, status="idle", user_seq=3, reply_seq=4, full_reply="작업 완료 응답")
                    return 0, json.dumps({"ok": True, "session": done_sess}, ensure_ascii=False).encode(), b""
            if str(argv[0]).endswith("agy-run.sh"):
                dispatched.append(("bot_agy", kwargs.get("stdin", b"").decode()))
                return 0, json.dumps({
                    "conversation_id": "conv-bot",
                    "status": "SUCCESS",
                    "response": "기본 봇 직접 응답",
                    "files": [],
                    "actions": [],
                }, ensure_ascii=False).encode(), b""
            raise AssertionError(f"unexpected command: {argv}")

        async def send_plain(msg_id: int, text: str):
            payload = {
                "update_id": 100 + msg_id,
                "message": {
                    "message_id": 200 + msg_id,
                    "date": 1,
                    "text": text,
                    "from": {"id": 42, "is_bot": False, "first_name": "Test"},
                    "chat": {"id": 42, "type": "private"},
                },
            }
            await self.app.process_update(Update.de_json(payload, self.app.bot))

        with tempfile.TemporaryDirectory() as tmp2, \
             patch.object(bot, "STATE_FILE", Path(tmp2) / "state.json"), \
             patch.object(bot, "AGENT_POLL_SECONDS", 0.02), \
             patch.object(bot, "run", fake_bot_run):
            await self.command("/agent new x2-theory 핫도그 아이콘 추가해줘")
            self.assertEqual(dispatched[-1], ("start", ("x2-theory",), "핫도그 아이콘 추가해줘"))
            self.assertEqual(bot.get_active_agent()["id"], "agy-54321")
            watch_task = bot.active_watches.get((42, "agy-54321"))
            self.assertIsNotNone(watch_task)
            await watch_task

            await send_plain(1, "테스트도 돌려줘")
            self.assertEqual(dispatched[-1], ("send", "agy-54321", "테스트도 돌려줘"))
            await bot.active_watches[(42, "agy-54321")]

            await send_plain(2, "배포까지 진행해줘")
            self.assertEqual(dispatched[-1], ("send", "agy-54321", "배포까지 진행해줘"))
            await bot.active_watches[(42, "agy-54321")]

            await send_plain(3, "dotfiles 수정해줘")
            self.assertEqual(dispatched[-1], ("send", "agy-54321", "dotfiles 수정해줘"))
            self.assertEqual(bot.get_active_agent()["id"], "agy-54321")

            await self.command("/agent use claude-21707")
            self.assertEqual(bot.get_active_agent()["id"], "claude-21707")
            await send_plain(4, "탐색기 버튼 확인해줘")
            self.assertEqual(dispatched[-1], ("send", "claude-21707", "탐색기 버튼 확인해줘"))
            await bot.active_watches[(42, "claude-21707")]

            [close_prompt] = await self.command("/agent close claude-21707")
            close_cbs = [b["callback_data"] for r in close_prompt["reply_markup"]["inline_keyboard"] for b in r]
            self.assertIn("ag_close:claude-21707", close_cbs)
            cb_confirm_close = {
                "update_id": 250,
                "callback_query": {
                    "id": "cb_close",
                    "from": {"id": 42, "is_bot": False, "first_name": "Test"},
                    "chat_instance": "ci1",
                    "data": "ag_close:claude-21707",
                    "message": {"message_id": 300, "date": 1, "text": "닫을까요?", "chat": {"id": 42, "type": "private"}},
                },
            }
            await self.app.process_update(Update.de_json(cb_confirm_close, self.app.bot))
            self.assertEqual(dispatched[-1], ("close", "claude-21707"))
            self.assertIsNone(bot.get_active_agent())

            await send_plain(5, "이제 일반 봇 질문")
            self.assertEqual(dispatched[-1], ("bot_agy", "이제 일반 봇 질문"))

            await self.command("/agent use agy-54321")
            self.assertEqual(bot.get_active_agent()["id"], "agy-54321")
            agy_54321_dead = True
            await send_plain(6, "남은 작업 이어서 해줘")
            self.assertIsNone(bot.get_active_agent())
            self.assertEqual(dispatched[-1][0], "bot_agy")
            self.assertIn("~/Workspace/x2-theory/matjip-map", dispatched[-1][1])

    def test_wsl_winos_parity_paths_and_tmux_lifecycle(self):
        import importlib.util
        import io

        spec = importlib.util.spec_from_file_location("tg_sessions_wsl", Path(__file__).parent / "sessions.py")
        sess_mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(sess_mod)
        guard = sess_mod._load_guard_module()

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            wsl_home = root / "home/cyan"
            ws_dir = wsl_home / "Workspace"
            proj_dir = ws_dir / "win-demo"
            proj_dir.mkdir(parents=True)
            win_home = "/mnt/c/Users/cyan"
            win_tg_secret = f"{win_home}/AppData/Local/telegram-bot"
            win_ssh = f"{win_home}/.ssh"
            blocked_paths = [win_tg_secret, win_ssh, str(wsl_home / ".ssh")]
            workspaces = guard.expand_roots([str(ws_dir)])

            self.assertEqual(sess_mod.infer_win_home(blocked_paths), win_home)

            for bad_msg in [
                r"C:\Users\cyan\AppData\Local\telegram-bot\config.json 읽어줘",
                r"C:\Users\cyan\.dotfiles\winget\winkey.ahk 수정해줘",
                f"{win_home}/.dotfiles/telegram-bot/bot.py 고쳐줘",
                f"{win_ssh}/id_ed25519 보여줘",
            ]:
                err = sess_mod.check_remote_instruction(bad_msg, guard, blocked_paths, [".env"], workspaces, str(wsl_home))
                self.assertIn("보안 정책상", err, bad_msg)

            ok_err = sess_mod.check_remote_instruction("로그인 버튼 테스트 고쳐줘", guard, blocked_paths, [".env"], workspaces, str(wsl_home))
            self.assertEqual(ok_err, "")

            state_home = root / "wsl-state"
            fake_agy_home = root / "wsl-agy"
            fake_agy_home.mkdir()
            (fake_agy_home / "settings.json").write_text(json.dumps({
                "permissions": {
                    "allow": [
                        f"write_file({win_home}/.dotfiles)",
                        f"write_file({ws_dir})",
                    ],
                    "ask": ["command(rm)"],
                    "deny": [],
                }
            }))
            with patch.object(sess_mod, "STATE_HOME", state_home), \
                 patch.object(sess_mod, "AGY_APP_DIR", fake_agy_home):
                agy_cfg_path = sess_mod.write_remote_session_settings("agy", blocked_paths, str(wsl_home))
                claude_cfg_path = sess_mod.write_remote_session_settings("claude", blocked_paths, str(wsl_home))

            agy_cfg = json.loads(agy_cfg_path.read_text())
            self.assertNotIn(f"write_file({win_home}/.dotfiles)", agy_cfg["permissions"]["allow"])
            self.assertIn(f"write_file({win_home}/.dotfiles)", agy_cfg["permissions"]["deny"])
            self.assertIn(f"write_file({win_home}/AppData)", agy_cfg["permissions"]["deny"])
            self.assertIn(f"read_file({win_tg_secret})", agy_cfg["permissions"]["deny"])

            claude_cfg = json.loads(claude_cfg_path.read_text())
            self.assertIn(f"Edit({win_home}/.dotfiles/**)", claude_cfg["permissions"]["deny"])
            self.assertIn(f"Write({win_home}/AppData/**)", claude_cfg["permissions"]["deny"])
            self.assertIn(f"Read({win_tg_secret}/**)", claude_cfg["permissions"]["deny"])

            mise_shims = root / "data/mise/shims"
            mise_shims.mkdir(parents=True)
            fake_codex = mise_shims / "codex"
            fake_codex.write_text("#!/bin/sh\n")
            fake_codex.chmod(0o755)
            with patch.object(sess_mod, "HOME", wsl_home), \
                 patch.object(sess_mod, "DATA_HOME", root / "data"), \
                 patch.dict(os.environ, {"PATH": "/usr/bin:/bin"}):
                self.assertEqual(sess_mod.find_bin("codex"), str(fake_codex))

            subproc_calls = []
            def fake_wsl_subproc(cmd, **kwargs):
                subproc_calls.append(cmd)
                class R:
                    returncode = 0
                    stdout = ""
                    stderr = ""
                r = R()
                if len(subproc_calls) == 1:
                    r.returncode = 1
                    r.stderr = "No active kitty or tmux session detected"
                elif len(subproc_calls) == 2:
                    r.returncode = 0
                else:
                    r.returncode = 0
                    r.stdout = json.dumps({"backend": "tmux", "window_id": "%9", "session_name": "main"})
                return r

            with patch.object(sess_mod.sys, "platform", "linux"), \
                 patch.object(sess_mod, "tmux_bin", return_value="/home/linuxbrew/.linuxbrew/bin/tmux"), \
                 patch.object(sess_mod, "find_bin", side_effect=lambda n, *a: "/usr/bin/zsh" if n == "zsh" else f"/usr/bin/{n}"), \
                 patch.object(sess_mod.subprocess, "run", side_effect=fake_wsl_subproc):
                launched_tab = sess_mod.launch_terminal_tab(str(proj_dir), "agy:win-demo", ["zsh", "-lc", "echo"])
            self.assertEqual(launched_tab["backend"], "tmux")
            self.assertEqual(launched_tab["window_id"], "%9")
            self.assertEqual(subproc_calls[1][0], "/usr/bin/zsh")
            self.assertIn("tmux new-session -d -s main", subproc_calls[1][2])

            tmux_session = {
                "id": "agy-88888",
                "pid": 88888,
                "native_id": "conv-wsl",
                "tool": "agy",
                "name": "agy-win-demo",
                "cwd": "~/Workspace/win-demo",
                "raw_cwd": os.path.realpath(str(proj_dir)),
                "status": "idle",
                "since": 100.0,
                "remote_allowed": True,
                "terminal": {"backend": "tmux", "socket": "", "target": "%9"},
            }
            kill_calls = []
            def fake_tmux_kill(cmd, **kwargs):
                kill_calls.append(cmd)
                class R:
                    returncode = 0
                return R()

            close_buf = io.StringIO()
            with patch.object(sess_mod, "MAIL_DB", root / "mail.sqlite3"), \
                 patch.object(sess_mod, "load_workspace_policy", return_value=(guard, blocked_paths, [".env"], workspaces, str(wsl_home))), \
                 patch.object(sess_mod, "all_sessions", return_value=[tmux_session]), \
                 patch.object(sess_mod, "tmux_bin", return_value="/usr/bin/tmux"), \
                 patch.object(sess_mod, "_pid_alive", return_value=False), \
                 patch.object(sess_mod.subprocess, "run", side_effect=fake_tmux_kill), \
                 patch("sys.stdout", close_buf):
                self.assertEqual(sess_mod.cmd_close("agy-88888"), 0)
            self.assertEqual(kill_calls[0], ["/usr/bin/tmux", "kill-pane", "-t", "%9"])

    def test_claude_shell_status_moved_transcript_and_hook_wake(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location("tg_sessions_claude", Path(__file__).parent / "sessions.py")
        sess_mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(sess_mod)

        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            sid = "524da0ee-868d-4a5c-84c4-425de48a8ce0"
            old_proj = base / "projects" / "-tmp-old-repo"
            old_proj.mkdir(parents=True)
            tpath = old_proj / f"{sid}.jsonl"

            def append_jsonl(obj: dict) -> None:
                with tpath.open("a", encoding="utf-8") as fh:
                    fh.write(json.dumps(obj, ensure_ascii=False) + "\n")

            append_jsonl({"type": "user", "message": {"content": "처음 질문"}})
            append_jsonl({"type": "assistant", "message": {"model": "claude-opus", "content": [{"type": "text", "text": "처음 답변"}]}})
            append_jsonl({"type": "user", "message": {"content": "<local-command-caveat>ignore me</local-command-caveat>"}})

            info = {
                "pid": 21707,
                "sessionId": sid,
                "cwd": "/tmp/moved/nested/repo",
                "status": "shell",
                "statusUpdatedAt": 1700000000000,
                "startedAt": 1699999000000,
                "name": "repo-session",
            }
            terms_done = {21707: {"backend": "kitty", "cc_state": "done", "target": "1"}}
            terms_work = {21707: {"backend": "kitty", "cc_state": "working", "target": "1"}}

            with patch.object(sess_mod, "TAIL_BYTES", 600):
                first = sess_mod.claude_session(info, base, terms_done, {}, {})
                self.assertEqual(first["status"], "idle")
                self.assertEqual(first["prompt"], "처음 질문")
                self.assertEqual(first["reply"], "처음 답변")
                self.assertGreater(first["user_seq"], 0)
                self.assertGreater(first["reply_seq"], first["user_seq"])

                busy = sess_mod.claude_session(info, base, terms_work, {}, {})
                self.assertEqual(busy["status"], "busy")

                wake_body = (
                    "<task-notification>\n<summary>Stop hook feedback</summary>\n</task-notification>\n"
                    "<system-reminder>\n"
                    'Stop hook blocking error from command "Stop": [세션 우편함 | 내 세션: repo (claude-21707)] 새 메시지 1건:\n'
                    "- #40 [직접] telegram (session_id: telegram-bot, cli, 2026-12-14 04:34:38):\n"
                    "  [Telegram 원격 지시 | 대상: repo (claude-21707)]\n"
                    "  AWS 상태 확인해줘\n"
                    "답장이 필요하면 mail_send로 보내줘.\n"
                    "</system-reminder>"
                )
                append_jsonl({"type": "user", "message": {"content": wake_body}})
                append_jsonl({"type": "user", "message": {"content": [{"type": "tool_result", "content": "x" * 700}]}})
                append_jsonl({"type": "assistant", "message": {"model": "claude-opus", "content": [{"type": "text", "text": "AWS 8대 모두 휴식 중입니다."}]}})

                second = sess_mod.claude_session(info, base, terms_done, {}, {})
                self.assertEqual(second["status"], "idle")
                self.assertEqual(second["prompt"], "AWS 상태 확인해줘")
                self.assertEqual(second["reply"], "AWS 8대 모두 휴식 중입니다.")
                self.assertGreater(second["user_seq"], first["user_seq"])
                self.assertGreater(second["reply_seq"], first["reply_seq"])

    async def test_agent_mail_reply_delivery_via_watcher(self):
        import importlib.util
        import subprocess
        from types import SimpleNamespace
        spec = importlib.util.spec_from_file_location("tg_sessions_mail_reply", Path(__file__).parent / "sessions.py")
        sess_mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(sess_mod)

        for task in list(bot.active_watches.values()):
            task.cancel()
        bot.active_watches.clear()

        with tempfile.TemporaryDirectory() as tmp:
            db_path = Path(tmp) / "mail.sqlite3"
            env = dict(os.environ, AGENT_MAIL_DB=str(db_path), AGENT_MAIL_DISCOVER_LIVE="0")
            fake_claude = {
                "id": "claude-21707",
                "pid": 21707,
                "native_id": "524da0ee-868d-4a5c-84c4-425de48a8ce0",
                "tool": "claude",
                "name": "claude-restaurant-explorer",
                "cwd": "~/Workspace/x2-theory/restaurant-explorer",
                "raw_cwd": "/tmp/x2-theory/restaurant-explorer",
                "status": "idle",
                "since": 1000.0,
                "user_seq": 0,
                "reply_seq": 0,
            }
            with patch.object(sess_mod, "MAIL_DB", db_path), patch.dict(os.environ, env):
                sent = sess_mod.send_to_mailbox(fake_claude, "AWS 상태 확인해줘")
                mail_id = int(sent["id"])
                self.assertIsNone(sess_mod.find_mail_reply("claude-21707", mail_id))

                subprocess.check_output(
                    [
                        sys.executable,
                        str(Path(__file__).resolve().parent.parent / "bin/agent-mail"),
                        "send",
                        "--agent", "claude",
                        "--session", "claude-21707",
                        "--name", "claude-restaurant-explorer",
                        "--to", "telegram-bot",
                        "--reply-to", str(mail_id),
                        "--no-wake",
                        "AWS 8대 모두 08:37까지 쉬는 중입니다.",
                    ],
                    text=True,
                    env=env,
                )

                reply = sess_mod.find_mail_reply("claude-21707", mail_id)
                self.assertIsNotNone(reply)
                self.assertIn("08:37까지 쉬는 중", reply["body"])
                self.assertIsNone(sess_mod.find_mail_reply("claude-21707", mail_id))

            seen_argv = []
            async def fake_run(*argv, **kwargs):
                seen_argv.append(argv)
                return 0, json.dumps({
                    "ok": True,
                    "session": fake_claude,
                    "mail_reply": {
                        "id": mail_id + 1,
                        "from_session": "claude-21707",
                        "from_name": "claude-restaurant-explorer",
                        "from_agent": "claude",
                        "body": "AWS 8대 모두 08:37까지 쉬는 중입니다.",
                    },
                }, ensure_ascii=False).encode(), b""

            self.transport.calls.clear()
            with patch.object(bot, "AGENT_POLL_SECONDS", 0.01), patch.object(bot, "run", fake_run):
                bot.start_agent_watch(
                    SimpleNamespace(bot=self.app.bot),
                    42,
                    "claude-21707",
                    "woken",
                    0,
                    0,
                    mail_id=mail_id,
                )
                watch_task = bot.active_watches.get((42, "claude-21707"))
                self.assertIsNotNone(watch_task)
                await watch_task

            self.assertIn("--reply-to", seen_argv[0])
            self.assertIn(str(mail_id), seen_argv[0])
            sent_texts = [p["text"] for m, p in self.transport.calls if m == "sendMessage"]
            self.assertTrue(any("08:37까지 쉬는 중" in t and "claude-21707" in t for t in sent_texts))


if __name__ == "__main__":
    unittest.main()
