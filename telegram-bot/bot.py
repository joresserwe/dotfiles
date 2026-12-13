# /// script
# requires-python = ">=3.12"
# dependencies = [
#   "python-telegram-bot>=22,<23",
#   "psutil>=6",
#   "mss>=10",
#   "pillow>=11",
#   "pyobjc-framework-Cocoa; sys_platform == 'darwin'",
# ]
# ///
import asyncio
import base64
import ctypes
import datetime as dt
import fnmatch
import html
import io
import ipaddress
import json
import logging
import os
import re
import socket
import subprocess
import sys
import time
import uuid
from functools import wraps
from logging.handlers import RotatingFileHandler
from pathlib import Path

import psutil
from telegram import (
    BotCommand,
    BotCommandScopeChat,
    InlineKeyboardButton,
    InlineKeyboardMarkup,
    InputMediaPhoto,
    Update,
)
from telegram.constants import ChatAction, ParseMode
from telegram.error import BadRequest
from telegram.ext import (
    Application,
    CallbackQueryHandler,
    CommandHandler,
    ContextTypes,
    MessageHandler,
    filters,
)

MAC = sys.platform == "darwin"
if MAC:
    import macos
    APP_DIR = macos.STATE
    CONFIG_FILE = macos.CONFIG
else:
    APP_DIR = Path(os.environ["LOCALAPPDATA"]) / "telegram-bot"
    CONFIG_FILE = APP_DIR / "config.json"
    GUARD_SETUP = APP_DIR.parent / "guard" / "setup.json"
    GUARD_VIEWS = {
        "": ["brief"],
        "status": ["status"],
        "report": ["report", "--days", "7"],
        "check": ["check"],
        "help": ["guide"],
    }
STATE_FILE = APP_DIR / "state.json"
MIRROR = Path(__file__).resolve().parent.parent
AHK = Path(r"C:\Program Files\AutoHotkey\v2\AutoHotkey64.exe")
SECRET_TYPE = MIRROR / "winget" / "secret-type.ahk"
VOLUME_SCRIPT = Path(__file__).resolve().parent / "volume.ahk"
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)
HOLD_SECONDS = 300
AGY_TIMEOUT = 900
AGENT_WATCH_TIMEOUT = 1800
AGENT_POLL_SECONDS = 2.5
DOWNLOAD_LIMIT = 20 * 1024 * 1024
UPLOAD_LIMIT = 50 * 1024 * 1024
MESSAGE_LIMIT = 4000
EXIT_NO_CONFIG = 3
WSL_TTL = 600
WAKE_PORT = 9
WAKE_REPEATS = 10

log = logging.getLogger("telegram-bot")
agy_lock = asyncio.Lock()
held_slots: list[subprocess.Popen] = []
pending_targets: dict[int, str] = {}
active_watches: dict[tuple[int, str], asyncio.Task] = {}
WSL: dict = {}
_instance_mutex = None
_reload_task: asyncio.Task | None = None
BOOT_MTIME = Path(__file__).stat().st_mtime if Path(__file__).is_file() else 0.0


def load_json(path: Path) -> dict:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


def save_state(state: dict) -> None:
    STATE_FILE.write_text(json.dumps(state, ensure_ascii=False, indent=2), encoding="utf-8")


CFG = load_json(CONFIG_FILE)


def wsl_to_windows(path: str) -> Path:
    m = re.match(r"^/mnt/([a-zA-Z])(?:/(.*))?$", path)
    if m:
        return Path(f"{m[1].upper()}:\\") / (m[2] or "")
    return Path(rf"\\wsl.localhost\{CFG['wsl_distro']}\\") / path.lstrip("/")


def wsl_script(name: str, *args: str) -> list[str]:
    return [
        "wsl.exe", "-d", CFG["wsl_distro"], "-e", "zsh", "-lc", 'exec "$0" "$@"',
        f"{CFG['wsl_dotfiles']}/telegram-bot/{name}", *args,
    ]


async def wsl_env() -> dict:
    if WSL and time.monotonic() - WSL["loaded"] < WSL_TTL:
        return WSL
    try:
        rc, out, err = await run(*wsl_script("env.sh"), timeout=90)
        if rc != 0:
            raise RuntimeError((err or out).decode("utf-8", "replace").strip() or f"exit {rc}")
        env = json.loads(out.decode("utf-8"))
    except (OSError, TimeoutError, RuntimeError, ValueError) as e:
        if WSL:
            log.warning("env.sh failed, keeping previous WSL env: %s", e)
            return WSL
        raise RuntimeError(f"WSL 환경을 못 읽었어요: {e}") from e
    env["blocked_roots"] = tuple(
        os.path.normcase(str(wsl_to_windows(p))).rstrip("\\") for p in env["blocked"]["paths"]
    )
    env["blocked_names"] = tuple(n.lower() for n in env["blocked"]["names"])
    env["loaded"] = time.monotonic()
    WSL.clear()
    WSL.update(env)
    return WSL


def resolve_user_path(raw: str) -> Path:
    raw = raw.strip().strip("'\"")
    if re.match(r"^[A-Za-z]:[\\/]", raw) or raw.startswith("\\\\"):
        return Path(raw)
    if raw == "~" or raw.startswith("~/"):
        raw = WSL["home"] + raw[1:]
    elif not raw.startswith("/"):
        raw = f"{WSL['home']}/{raw}"
    return wsl_to_windows(raw)


def is_blocked(path: Path) -> bool:
    if not WSL:
        return True
    roots, names = WSL["blocked_roots"], WSL["blocked_names"]
    forms = {os.path.normcase(str(path))}
    try:
        forms.add(os.path.normcase(str(path.resolve())))
    except OSError:
        pass
    for form in forms:
        if any(form == r or form.startswith(r + "\\") for r in roots):
            return True
    parts = [p.lower() for p in path.parts]
    return any(fnmatch.fnmatch(p, n) for p in parts for n in names)


def windows_to_display(path: Path) -> str:
    unc = rf"\\wsl.localhost\{CFG['wsl_distro']}"
    s = str(path)
    if s.lower().startswith(unc.lower()):
        s = s[len(unc):].replace("\\", "/") or "/"
        home = WSL.get("home")
        if home and (s == home or s.startswith(home + "/")):
            s = "~" + s[len(home):]
    return s


async def run(*args: str, stdin: bytes | None = None, timeout: float = 60, cwd: Path | str | None = None) -> tuple[int, bytes, bytes]:
    proc = await asyncio.create_subprocess_exec(
        *args,
        stdin=subprocess.PIPE if stdin is not None else subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        cwd=cwd,
        creationflags=NO_WINDOW,
    )
    try:
        out, err = await asyncio.wait_for(proc.communicate(stdin), timeout)
    except TimeoutError:
        proc.kill()
        raise
    return proc.returncode, out, err


async def powershell(script: str, timeout: float = 60) -> tuple[int, str]:
    rc, out, err = await run(
        "powershell.exe", "-NoProfile", "-NonInteractive", "-STA", "-Command",
        "[Console]::OutputEncoding=[Text.Encoding]::UTF8;" + script,
        timeout=timeout,
    )
    text = out.decode("utf-8", "replace").strip()
    if rc != 0:
        text = text or err.decode("utf-8", "replace").strip()
    return rc, text


def owner_only(handler):
    @wraps(handler)
    async def wrapper(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
        user = update.effective_user
        if not user or user.id != CFG["user_id"]:
            return
        if MAC and (not update.effective_chat or update.effective_chat.id != user.id):
            return
        return await handler(update, ctx)

    return wrapper


def chunks(text: str, size: int = MESSAGE_LIMIT):
    while text:
        if len(text) <= size:
            yield text
            return
        cut = text.rfind("\n", 0, size)
        cut = cut if cut > size // 2 else size
        yield text[:cut]
        text = text[cut:].lstrip("\n")


async def reply_long(update: Update, text: str) -> None:
    for part in chunks(text.strip() or "(빈 응답)"):
        await update.effective_message.reply_text(part)


async def keep_typing(update: Update, ctx: ContextTypes.DEFAULT_TYPE, action=ChatAction.TYPING):
    while True:
        try:
            await ctx.bot.send_chat_action(update.effective_chat.id, action)
        except Exception:
            pass
        await asyncio.sleep(4)


async def edit(query, text: str, **kwargs) -> None:
    try:
        await query.edit_message_text(text, **kwargs)
    except BadRequest as e:
        if "not modified" not in str(e):
            raise


def bar(pct: float, width: int = 12) -> str:
    filled = max(0, min(width, round(pct / 100 * width)))
    return "█" * filled + "░" * (width - filled)


def human_duration(seconds: float) -> str:
    seconds = int(seconds)
    days, rem = divmod(seconds, 86400)
    hours, rem = divmod(rem, 3600)
    minutes = rem // 60
    if days:
        return f"{days}일 {hours}시간"
    if hours:
        return f"{hours}시간 {minutes}분"
    return f"{minutes}분"


def collect_status() -> dict:
    if MAC:
        disks = [("/", psutil.disk_usage("/"))]
    else:
        disks = []
        for part in psutil.disk_partitions(all=False):
            if "fixed" not in part.opts:
                continue
            try:
                usage = psutil.disk_usage(part.mountpoint)
            except OSError:
                continue
            disks.append((part.mountpoint.rstrip("\\"), usage))
    return {
        "cpu": psutil.cpu_percent(interval=0.7),
        "mem": psutil.virtual_memory(),
        "disks": disks,
        "uptime": time.time() - psutil.boot_time(),
    }


async def collect_gpu() -> list[tuple[str, ...]]:
    try:
        rc, out, _ = await run(
            "nvidia-smi.exe",
            "--query-gpu=name,utilization.gpu,temperature.gpu,memory.used,memory.total",
            "--format=csv,noheader,nounits",
            timeout=10,
        )
    except (OSError, TimeoutError):
        return []
    if rc != 0:
        return []
    return [tuple(x.strip() for x in line.split(",")) for line in out.decode().splitlines() if line.strip()]


async def render_status() -> str:
    s = await asyncio.to_thread(collect_status)
    gpus = [] if MAC else await collect_gpu()
    gb = 1024**3
    rows = [
        f"CPU   {bar(s['cpu'])} {s['cpu']:3.0f}%",
        f"RAM   {bar(s['mem'].percent)} {s['mem'].percent:3.0f}%  {s['mem'].used / gb:.1f}/{s['mem'].total / gb:.0f}G",
    ]
    for name, util, temp, used, total in gpus:
        mem_pct = float(used) / float(total) * 100
        rows.append(f"GPU   {bar(float(util))} {float(util):3.0f}%  {temp}°C")
        rows.append(f"VRAM  {bar(mem_pct)} {mem_pct:3.0f}%  {float(used) / 1024:.1f}/{float(total) / 1024:.0f}G")
    for mount, usage in s["disks"]:
        rows.append(f"{mount:<5} {bar(usage.percent)} {usage.percent:3.0f}%  {usage.free / gb:.0f}G 남음")
    host = html.escape(os.uname().nodename if MAC else os.environ.get("COMPUTERNAME", "PC"))
    return (
        f"🖥 <b>{host}</b> · 켜진 지 {human_duration(s['uptime'])}\n"
        f"<pre>{html.escape(chr(10).join(rows))}</pre>\n"
        f"<i>{dt.datetime.now():%H:%M:%S} 기준</i>"
    )


STATUS_KEYS = InlineKeyboardMarkup([[InlineKeyboardButton("🔄 새로고침", callback_data="status")]])


@owner_only
async def cmd_status(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    await update.effective_message.reply_text(
        await render_status(), parse_mode=ParseMode.HTML, reply_markup=STATUS_KEYS
    )


POWER = macos.POWER if MAC else {
    "off": ("끌까요", "⏻ 10초 후 꺼져요", ["shutdown.exe", "/s", "/t", "10"]),
    "restart": ("재시작할까요", "🔁 10초 후 재시작해요", ["shutdown.exe", "/r", "/t", "10"]),
    "sleep": ("절전 모드로 보낼까요", "🌙 절전 모드로 들어가요", None),
}


def power_prompt(action: str):
    question = POWER[action][0]
    keys = InlineKeyboardMarkup([[
        InlineKeyboardButton("확인", callback_data=f"power:{action}"),
        InlineKeyboardButton("취소", callback_data="cancel"),
    ]])
    host = "Mac을" if MAC else "PC를"
    return f"{host} {question}?", keys


def power_command(action: str):
    @owner_only
    async def handler(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
        text, keys = power_prompt(action)
        await update.effective_message.reply_text(text, reply_markup=keys)

    return handler


async def do_power(action: str, query) -> None:
    _, done, argv = POWER[action]
    if MAC:
        await edit(query, done)
        await macos.checked(run, *argv, timeout=60)
        return
    if argv:
        rc, out, err = await run(*argv, timeout=15)
        if rc != 0:
            await edit(query, f"⚠️ 실패: {(err or out).decode('utf-8', 'replace').strip()}")
            return
        abort = InlineKeyboardMarkup([[InlineKeyboardButton("멈추기", callback_data="abort")]])
        await edit(query, done, reply_markup=abort)
        return
    await edit(query, done)
    await asyncio.sleep(2)
    await powershell(
        "Add-Type -AssemblyName System.Windows.Forms;"
        "[void][System.Windows.Forms.Application]::SetSuspendState('Suspend', $false, $false)"
    )


@owner_only
async def cmd_lock(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    if MAC:
        await macos.checked(run, "/usr/bin/osascript", "-e",
                            'tell application "System Events" to keystroke "q" using {control down, command down}')
    else:
        await run("rundll32.exe", "user32.dll,LockWorkStation", timeout=10)
    await update.effective_message.reply_text("🔒 화면을 잠갔어요")


def magic_packet(mac: str) -> bytes | None:
    digits = re.sub(r"[:-]", "", mac)
    if not re.fullmatch(r"[0-9A-Fa-f]{12}", digits):
        return None
    return b"\xff" * 6 + bytes.fromhex(digits) * 16


def wake_target(ip: str, mac: str) -> dict | None:
    try:
        ipaddress.IPv4Address(ip)
    except ValueError:
        return None
    return {"ip": ip, "mac": mac} if magic_packet(mac) else None


@owner_only
async def cmd_wakemac(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    state = load_json(STATE_FILE)
    if ctx.args:
        target = wake_target(*ctx.args) if len(ctx.args) == 2 else None
        if not target:
            await update.effective_message.reply_text("사용법: /wakemac 192.168.0.17 aa:bb:cc:dd:ee:ff")
            return
        state["wake_mac"] = target
        save_state(state)
    target = state.get("wake_mac")
    if not target:
        await update.effective_message.reply_text("처음 한 번 Mac을 등록하세요: /wakemac <Mac IP> <MAC 주소>")
        return
    msg = await update.effective_message.reply_text(f"⏰ {target['ip']} Mac을 깨우는 중...")
    packet = magic_packet(target["mac"])
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        for _ in range(WAKE_REPEATS):
            sock.sendto(packet, (target["ip"], WAKE_PORT))
            await asyncio.sleep(1)
    await msg.edit_text("⏰ 깨우기 신호를 보냈어요. 이제 RustDesk로 접속하세요")


HWND_BROADCAST = 0xFFFF
WM_SYSCOMMAND = 0x0112
SC_MONITORPOWER = 0xF170
MONITOR_OFF = 2


@owner_only
async def cmd_screenoff(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    await update.effective_message.reply_text("🌑 화면을 꺼요 (마우스나 키보드를 쓰면 다시 켜져요)")
    await asyncio.sleep(1)
    if MAC:
        await macos.checked(run, "/usr/bin/pmset", "displaysleepnow")
        return
    ctypes.windll.user32.PostMessageW(HWND_BROADCAST, WM_SYSCOMMAND, SC_MONITORPOWER, MONITOR_OFF)


async def set_volume(arg: str = "get") -> tuple[int, bool, str]:
    if MAC:
        return await macos.volume(run, arg)
    rc, out, err = await run(str(AHK), str(VOLUME_SCRIPT), arg, timeout=10)
    if rc != 0:
        raise RuntimeError((err or out).decode("utf-8", "replace").strip() or f"exit {rc}")
    level, muted, device = out.decode("utf-8", "replace").strip().split(" ", 2)
    return int(level), muted == "1", device


def volume_view(level: int, muted: bool, device: str):
    head = f"🔇 <b>음소거</b> ({level}%)" if muted else f"🔊 <b>{level}%</b>"
    text = f"{head}\n<pre>{bar(0 if muted else level)}</pre>\n<i>{html.escape(device)}</i>"
    keys = InlineKeyboardMarkup([
        [InlineKeyboardButton(label, callback_data=f"vol:{arg}") for label, arg in
         (("−10", "-10"), ("−2", "-2"), ("+2", "+2"), ("+10", "+10"))],
        [InlineKeyboardButton(f"{n}", callback_data=f"vol:{n}") for n in (0, 20, 40, 60, 80)],
        [InlineKeyboardButton("🔊 음소거 해제" if muted else "🔇 음소거", callback_data="vol:toggle"),
         InlineKeyboardButton("🔄", callback_data="vol:get")],
    ])
    return text, keys


@owner_only
async def cmd_volume(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    try:
        text, keys = volume_view(*await set_volume(ctx.args[0] if ctx.args else "get"))
    except RuntimeError as e:
        await update.effective_message.reply_text(f"⚠️ {e}")
        return
    await update.effective_message.reply_text(text, parse_mode=ParseMode.HTML, reply_markup=keys)


async def winos_guard(arg: str) -> str:
    view = GUARD_VIEWS.get(arg.strip().lower())
    if view is None:
        raise RuntimeError("사용법: /guard [status|report|check|help]")
    exe = Path(sys.executable)
    py = exe.with_name("python.exe") if not MAC and exe.name.lower() == "pythonw.exe" else exe
    sides = [("Windows", [str(py if py.exists() else exe), "-I", "-B", str(MIRROR / "guard/winos/windows.py"), *view])]
    if view != ["guide"]:
        sides.append(("WSL", [
            "wsl.exe", "-d", CFG["wsl_distro"], "-e", "/usr/bin/python3", "-I", "-B",
            f"{CFG['wsl_dotfiles']}/guard/winos/linux.py", *view,
        ]))
    results = await asyncio.gather(*(run(*argv, timeout=300) for _, argv in sides), return_exceptions=True)
    parts = []
    for (label, _), result in zip(sides, results):
        if isinstance(result, BaseException):
            text = f"⚠️ {result or '시간이 너무 오래 걸려 멈췄어요'}"
        else:
            rc, out, err = result
            text = (out or err).decode("utf-8", "replace").strip() or f"exit {rc}"
        parts.append(text if view == ["brief"] or len(sides) == 1 else f"■ {label}\n{text}")
    return "\n\n".join(parts)


@owner_only
async def cmd_guard(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    typing = asyncio.create_task(keep_typing(update, ctx))
    try:
        text = await (macos.guard(run, " ".join(ctx.args)) if MAC else winos_guard(" ".join(ctx.args)))
    except (RuntimeError, TimeoutError) as e:
        await update.effective_message.reply_text(f"⚠️ {e or '시간이 너무 오래 걸려 멈췄어요'}")
        return
    finally:
        typing.cancel()
    await reply_long(update, text)


SESSION_STATES = {
    "busy": (0, "🔵", "작업 중"),
    "waiting": (1, "🟠", "응답 필요"),
    "idle": (2, "💤", "대기"),
    "shell": (3, "⌨️", "셸"),
    "running": (3, "🟢", "실행 중"),
}
TOOL_LABELS = {"claude": "Claude", "codex": "Codex", "agy": "AGY"}
SESSIONS_KEYS = InlineKeyboardMarkup([[InlineKeyboardButton("🔄 새로고침", callback_data="btw")]])
REPLY_SESSION_RE = re.compile(r"🔗\s*세션:\s*(\S+)")
REPLY_CWD_RE = re.compile(r"📁\s*([^\n]+)")


def ago(since: float) -> str:
    seconds = time.time() - since
    return "방금" if seconds < 60 else human_duration(seconds)


def sessions_argv(*extra: str) -> list[str]:
    if MAC:
        return [sys.executable, str(MIRROR / "telegram-bot/sessions.py"), *extra]
    return [
        "wsl.exe", "-d", CFG["wsl_distro"], "-e", "/usr/bin/python3", "-I", "-B",
        f"{CFG['wsl_dotfiles']}/telegram-bot/sessions.py", *extra,
    ]


def get_active_agent() -> dict | None:
    active = load_json(STATE_FILE).get("active_agent")
    if isinstance(active, dict) and active.get("id"):
        return active
    return None


def set_active_agent(session: dict | None) -> None:
    state = load_json(STATE_FILE)
    if session and session.get("id"):
        state["active_agent"] = {
            "id": str(session["id"]),
            "name": str(session.get("name") or session["id"]),
            "tool": str(session.get("tool") or "agy"),
            "cwd": str(session.get("cwd") or ""),
        }
    else:
        state.pop("active_agent", None)
    save_state(state)


def render_session(s: dict, active_id: str = "") -> str:
    _, icon, label = SESSION_STATES.get(s["status"], (9, "❔", s["status"]))
    tool = TOOL_LABELS.get(s["tool"], s["tool"].upper())
    model = (s.get("model") or "").removeprefix("claude-")
    sid = s.get("id") or ""
    badges = []
    if sid and sid == active_id:
        badges.append("🎯 연결 중")
    if not s.get("remote_allowed", True):
        badges.append("🔒 원격 잠김")
    suffix = (" · " + " · ".join(badges)) if badges else ""
    lines = [
        f"{icon} <b>{tool} · {html.escape(s['name'] or '새 세션')}</b> — {label} {ago(s['since'])}{suffix}",
        f"<i>{html.escape(s['cwd'])}{' · ' + html.escape(model) if model else ''}{' · ' + html.escape(sid) if sid else ''}</i>",
    ]
    if s.get("prompt"):
        lines.append(f"💬 {html.escape(s['prompt'])}")
    if s.get("activity") and s["status"] in ("busy", "waiting"):
        lines.append(f"🔧 {html.escape(s['activity'])}")
    if s.get("reply"):
        lines.append(f"↩️ {html.escape(s['reply'])}")
    return "\n".join(lines)


def build_sessions_keys(sessions: list[dict], active_id: str = "") -> InlineKeyboardMarkup:
    rows = []
    shown = 0
    for s in sessions:
        if not s.get("remote_allowed", True):
            continue
        sid = str(s.get("id") or "")
        if not sid or len(f"ag_askclose:{sid}".encode("utf-8")) > 64:
            continue
        _, _, label = SESSION_STATES.get(s["status"], (9, "❔", s["status"]))
        tool = TOOL_LABELS.get(s["tool"], s["tool"].upper())
        short_name = (s.get("name") or sid)[:18]
        is_cur = sid == active_id
        use_label = f"{'✅' if is_cur else '🔗'} {tool} · {short_name}" if is_cur else f"🔗 {tool} · {short_name} ({label})"
        rows.append([
            InlineKeyboardButton(use_label, callback_data=f"ag_use:{sid}"),
            InlineKeyboardButton("💬 1회", callback_data=f"to:{sid}"),
            InlineKeyboardButton("✖", callback_data=f"ag_askclose:{sid}"),
        ])
        shown += 1
        if shown >= 6:
            break
    if active_id:
        rows.append([InlineKeyboardButton("🔌 연결 해제 (기본 봇으로 복귀)", callback_data="ag_back")])
    rows.append([
        InlineKeyboardButton("➕ 새 세션 열기", callback_data="ag_newmenu:agy"),
        InlineKeyboardButton("🔄 새로고침", callback_data="btw"),
    ])
    return InlineKeyboardMarkup(rows)


async def render_sessions_view() -> tuple[str, InlineKeyboardMarkup]:
    active = get_active_agent()
    active_id = str(active["id"]) if active else ""
    rc, out, err = await run(*sessions_argv(), timeout=60)
    if rc != 0:
        return (
            f"⚠️ 세션 정보를 못 읽었어요\n{html.escape((err or out).decode('utf-8', 'replace').strip()[-1000:])}",
            build_sessions_keys([], active_id),
        )
    sessions = json.loads(out.decode("utf-8").strip().splitlines()[-1])
    if active_id and not any(s.get("id") == active_id for s in sessions):
        set_active_agent(None)
        active = None
        active_id = ""
    if active:
        a_tool = TOOL_LABELS.get(active.get("tool", ""), active.get("tool", "agy").upper())
        banner = f"🎯 <b>현재 대화 연결:</b> {a_tool} · {html.escape(active['name'])} (<code>{html.escape(active_id)}</code>)\n"
    else:
        banner = "🤖 <b>현재 대화 연결:</b> 기본 봇 (agy)\n"
    if not sessions:
        return banner + "\n실행 중인 Claude·Codex·AGY 세션이 없어요", build_sessions_keys([], active_id)
    sessions.sort(key=lambda s: (SESSION_STATES.get(s["status"], (9,))[0], -s["since"]))
    head = (
        f"{banner}🧠 세션 {len(sessions)}개 · {dt.datetime.now():%H:%M}\n"
        "<i>🔗 연결 전환 · 💬 1회 지시 · ✖ 세션 닫기</i>"
    )
    text = head
    for i, s in enumerate(sessions):
        block = "\n\n" + render_session(s, active_id)
        if len(text) + len(block) > MESSAGE_LIMIT - 100:
            text += f"\n\n…외 {len(sessions) - i}개"
            break
        text += block
    return text, build_sessions_keys(sessions, active_id)


async def render_sessions() -> str:
    text, _ = await render_sessions_view()
    return text


@owner_only
async def cmd_btw(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    pending_targets.pop(update.effective_chat.id, None)
    text, keys = await render_sessions_view()
    await update.effective_message.reply_text(text, parse_mode=ParseMode.HTML, reply_markup=keys)


async def send_chat_long(bot_obj, chat_id: int, text: str) -> None:
    for part in chunks(text.strip() or "(빈 응답)"):
        await bot_obj.send_message(chat_id, part)


def start_agent_watch(
    ctx: ContextTypes.DEFAULT_TYPE,
    chat_id: int,
    session_id: str,
    initial_state: str,
    base_user_seq: int,
    base_reply_seq: int,
    *,
    mail_id: int = 0,
) -> None:
    key = (chat_id, session_id)
    prev = active_watches.pop(key, None)
    if prev and not prev.done():
        prev.cancel()

    async def watcher() -> None:
        waiting_to_wake = initial_state == "queued_busy"
        saw_turn = False
        u_base, r_base = base_user_seq, base_reply_seq
        deadline = time.monotonic() + AGENT_WATCH_TIMEOUT
        get_args = ("get", session_id, "--reply-to", str(mail_id)) if mail_id > 0 else ("get", session_id)
        try:
            while time.monotonic() < deadline:
                await asyncio.sleep(AGENT_POLL_SECONDS)
                try:
                    rc, out, _ = await run(*sessions_argv(*get_args), timeout=15)
                except (OSError, TimeoutError):
                    continue
                try:
                    res = json.loads(out.decode("utf-8", "replace").strip().splitlines()[-1])
                except (ValueError, IndexError):
                    res = {"ok": False}
                mail_reply = res.get("mail_reply")
                if isinstance(mail_reply, dict) and str(mail_reply.get("body") or "").strip():
                    cur = res.get("session") or {}
                    tool_key = str(cur.get("tool") or mail_reply.get("from_agent") or "")
                    tool = TOOL_LABELS.get(tool_key, tool_key.upper() or "AGENT")
                    name = str(cur.get("name") or mail_reply.get("from_name") or session_id)
                    sid_label = str(cur.get("id") or mail_reply.get("from_session") or session_id)
                    cwd_line = f"\n📁 {cur['cwd']}" if cur.get("cwd") else ""
                    header = f"↩️ {tool} · {name}{cwd_line}\n🔗 세션: {sid_label}\n\n"
                    await send_chat_long(ctx.bot, chat_id, header + str(mail_reply["body"]).strip())
                    return
                if rc != 0 or not res.get("ok"):
                    await ctx.bot.send_message(chat_id, f"ℹ️ {session_id} 세션이 종료되었어요.")
                    return
                cur = res["session"]
                tool = TOOL_LABELS.get(cur["tool"], cur["tool"].upper())

                if waiting_to_wake:
                    if cur["status"] == "waiting":
                        await ctx.bot.send_message(
                            chat_id,
                            f"🟠 {tool} · {cur['name']} 세션이 터미널 승인 대기 상태로 멈췄어요.\n📁 {cur['cwd']}\n🔗 세션: {cur['id']}",
                        )
                        return
                    if cur["status"] in ("idle", "shell"):
                        u_base = int(cur.get("user_seq") or 0)
                        r_base = int(cur.get("reply_seq") or 0)
                        await run(*sessions_argv("wake", session_id), timeout=15)
                        waiting_to_wake = False
                        saw_turn = False
                    continue

                u_seq = int(cur.get("user_seq") or 0)
                r_seq = int(cur.get("reply_seq") or 0)
                if cur["status"] == "busy" or u_seq > u_base:
                    saw_turn = True
                if cur["status"] == "waiting" and saw_turn:
                    act = f"\n🔧 {cur['activity']}" if cur.get("activity") else ""
                    await ctx.bot.send_message(
                        chat_id,
                        f"🟠 {tool} · {cur['name']} 세션이 터미널에서 승인/입력을 기다리고 있어요.{act}\n📁 {cur['cwd']}\n🔗 세션: {cur['id']}",
                    )
                    return
                if cur["status"] in ("idle", "shell") and r_seq > r_base and (u_seq > u_base or saw_turn):
                    await asyncio.sleep(0.4)
                    try:
                        rc2, out2, _ = await run(*sessions_argv(*get_args), timeout=15)
                        if rc2 == 0:
                            res2 = json.loads(out2.decode("utf-8", "replace").strip().splitlines()[-1])
                            mail_reply2 = res2.get("mail_reply")
                            if isinstance(mail_reply2, dict) and str(mail_reply2.get("body") or "").strip():
                                cur2 = res2.get("session") or cur
                                header = f"↩️ {tool} · {cur2['name']}\n📁 {cur2['cwd']}\n🔗 세션: {cur2['id']}\n\n"
                                await send_chat_long(ctx.bot, chat_id, header + str(mail_reply2["body"]).strip())
                                return
                            if res2.get("ok"):
                                cur = res2["session"]
                    except (OSError, TimeoutError, ValueError, IndexError):
                        pass
                    body = (cur.get("full_reply") or cur.get("reply") or "(응답 텍스트 없음)").strip()
                    header = f"↩️ {tool} · {cur['name']}\n📁 {cur['cwd']}\n🔗 세션: {cur['id']}\n\n"
                    await send_chat_long(ctx.bot, chat_id, header + body)
                    return
            await ctx.bot.send_message(chat_id, f"⏱ {session_id} 세션 응답 대기 시간(30분)을 넘겼어요. /btw로 상태를 확인해 주세요.")
        except asyncio.CancelledError:
            raise
        finally:
            if active_watches.get(key) is asyncio.current_task():
                active_watches.pop(key, None)

    active_watches[key] = asyncio.create_task(watcher())


async def send_to_live_session(
    update: Update,
    ctx: ContextTypes.DEFAULT_TYPE,
    target: str,
    prompt: str,
    *,
    fallback_cwd: str = "",
    quoted: str = "",
    clear_active_on_missing: bool = False,
) -> None:
    msg = update.effective_message
    try:
        rc, out, err = await run(*sessions_argv("send", target), stdin=prompt.encode("utf-8"), timeout=30)
        res = json.loads(out.decode("utf-8", "replace").strip().splitlines()[-1])
    except (OSError, TimeoutError, ValueError, IndexError) as e:
        res = {"ok": False, "reason": "error", "error": str(e)}
        rc = 1

    if rc != 0 or not res.get("ok"):
        err_text = str(res.get("error") or "")
        is_missing = res.get("reason") in (None, "not_found") and "보안 정책상" not in err_text
        if is_missing and clear_active_on_missing:
            set_active_agent(None)
        if is_missing and fallback_cwd:
            await msg.reply_text(f"ℹ️ {target} 세션은 이미 종료되어 연결을 해제하고 기본 봇(agy)이 {fallback_cwd} 기준으로 이어서 처리할게요.")
            context_parts = [f"[작업 폴더 힌트: {fallback_cwd}]"]
            if quoted:
                context_parts.append(f"[이전 알림]\n{quoted}")
            context_parts.append(f"[사용자 요청]\n{prompt}")
            await ask_agy(update, ctx, "\n\n".join(context_parts))
            return
        await msg.reply_text(f"⚠️ {err_text or '세션에 전달하지 못했어요'}")
        return

    s = res["session"]
    state = res["state"]
    tool = TOOL_LABELS.get(s["tool"], s["tool"].upper())
    footer = f"\n📁 {s['cwd']}\n🔗 세션: {s['id']}"
    mail_id = int(res.get("mail_id") or 0)
    if state == "woken":
        await msg.reply_text(f"📨 {tool} · {s['name']} 세션에 전달했어요. 작업이 끝나면 답장을 보내드릴게요.{footer}")
        start_agent_watch(ctx, msg.chat_id, s["id"], state, int(s.get("user_seq") or 0), int(s.get("reply_seq") or 0), mail_id=mail_id)
    elif state == "queued_busy":
        await msg.reply_text(f"⏳ {tool} · {s['name']} 세션이 작업 중이라 우편함에 넣어뒀어요. 현재 턴이 끝나면 이어서 실행할게요.{footer}")
        start_agent_watch(ctx, msg.chat_id, s["id"], state, int(s.get("user_seq") or 0), int(s.get("reply_seq") or 0), mail_id=mail_id)
    elif state == "queued_waiting":
        await msg.reply_text(f"🟠 {tool} · {s['name']} 세션이 터미널 승인/입력 대기 중이라 우편함에 저장해뒀어요.{footer}")
    else:
        await msg.reply_text(f"📬 {tool} · {s['name']} 우편함에 저장했어요 (터미널 자동 깨우기 미연결).{footer}")


def prompt_for_target(chat_id: int, target: str) -> tuple[str, InlineKeyboardMarkup]:
    pending_targets[chat_id] = target
    keys = InlineKeyboardMarkup([[InlineKeyboardButton("취소", callback_data="to_cancel")]])
    text = f"🎯 <b>{html.escape(target)}</b> 세션에 보낼 지시를 입력하세요.\n<i>(다음 메시지 1건을 해당 세션으로 전달해요)</i>"
    return text, keys


@owner_only
async def cmd_to(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    msg = update.effective_message
    raw = (msg.text or "").partition(" ")[2].strip()
    if not raw:
        text, keys = await render_sessions_view()
        await msg.reply_text(text, parse_mode=ParseMode.HTML, reply_markup=keys)
        return
    target, _, body = raw.partition(" ")
    body = body.strip()
    if not body and msg.reply_to_message:
        body = (msg.reply_to_message.text or msg.reply_to_message.caption or "").strip()
    if not body:
        text, keys = prompt_for_target(msg.chat_id, target)
        await msg.reply_text(text, parse_mode=ParseMode.HTML, reply_markup=keys)
        return
    pending_targets.pop(msg.chat_id, None)
    await send_to_live_session(update, ctx, target, body)


AGENT_CONNECTED_KEYS = InlineKeyboardMarkup([
    [
        InlineKeyboardButton("🔌 기본 봇으로 복귀", callback_data="ag_back"),
        InlineKeyboardButton("📋 세션 목록", callback_data="btw"),
    ]
])


async def fetch_workspace_projects() -> list[dict]:
    rc, out, _ = await run(*sessions_argv("projects"), timeout=15)
    if rc != 0:
        return []
    try:
        items = json.loads(out.decode("utf-8", "replace").strip().splitlines()[-1])
        return items if isinstance(items, list) else []
    except (ValueError, IndexError):
        return []


async def render_new_session_menu(tool: str = "agy") -> tuple[str, InlineKeyboardMarkup]:
    eff_tool = tool if tool in ("agy", "claude", "codex") else "agy"
    projects = await fetch_workspace_projects()
    tool_row = [
        InlineKeyboardButton(
            f"{'✅ ' if k == eff_tool else ''}{TOOL_LABELS[k]}",
            callback_data=f"ag_newmenu:{k}",
        )
        for k in ("agy", "claude", "codex")
    ]
    rows = [tool_row]
    for idx, p in enumerate(projects[:10]):
        rel = str(p.get("target") or "")
        label = str(p.get("label") or rel)
        direct_cb = f"ag_new:{eff_tool}:{rel}"
        cb = direct_cb if len(direct_cb.encode("utf-8")) <= 64 else f"ag_newi:{eff_tool}:{idx}"
        rows.append([InlineKeyboardButton(f"📁 {label}", callback_data=cb)])
    rows.append([InlineKeyboardButton("⬅ 세션 목록으로", callback_data="btw")])
    if projects:
        text = (
            f"➕ <b>새 터미널 세션 열기 ({TOOL_LABELS[eff_tool]})</b>\n"
            "에이전트 종류와 프로젝트 폴더를 골라주세요.\n"
            "<i>직접 입력: /agent new [agy|claude|codex] 폴더 [첫 지시]</i>"
        )
    else:
        text = (
            "➕ <b>새 터미널 세션 열기</b>\n"
            "워크스페이스 폴더를 찾지 못했어요.\n"
            "<i>직접 입력: /agent new 폴더</i>"
        )
    return text, InlineKeyboardMarkup(rows)


async def resolve_live_session(target: str) -> dict:
    try:
        rc, out, err = await run(*sessions_argv("resolve", target), timeout=15)
        return json.loads(out.decode("utf-8", "replace").strip().splitlines()[-1])
    except (OSError, TimeoutError, ValueError, IndexError) as e:
        return {"ok": False, "error": str(e)}


def close_confirm_view(s: dict) -> tuple[str, InlineKeyboardMarkup]:
    tool_label = TOOL_LABELS.get(s["tool"], s["tool"].upper())
    sid = str(s["id"])
    text = (
        f"⚠️ <b>{tool_label} · {html.escape(s['name'])}</b> 세션을 닫을까요?\n"
        f"📁 {html.escape(s['cwd'])}\n🔗 세션: <code>{html.escape(sid)}</code>"
    )
    keys = InlineKeyboardMarkup([
        [
            InlineKeyboardButton("✖ 세션 닫기", callback_data=f"ag_close:{sid}"),
            InlineKeyboardButton("취소", callback_data="btw"),
        ]
    ])
    return text, keys


async def start_and_connect_session(
    chat_id: int,
    ctx: ContextTypes.DEFAULT_TYPE,
    tool: str,
    target_dir: str,
    prompt: str = "",
) -> tuple[bool, str, InlineKeyboardMarkup | None]:
    extra = ["start", *(["--tool", tool] if tool else []), target_dir]
    try:
        rc, out, _ = await run(*sessions_argv(*extra), stdin=prompt.encode("utf-8"), timeout=30)
        res = json.loads(out.decode("utf-8", "replace").strip().splitlines()[-1])
    except (OSError, TimeoutError, ValueError, IndexError) as e:
        res = {"ok": False, "error": str(e)}
        rc = 1

    if rc != 0 or not res.get("ok"):
        return False, f"⚠️ {res.get('error') or '새 세션을 열지 못했어요'}", None

    s = res["session"]
    pending_targets.pop(chat_id, None)
    set_active_agent(s)
    tool_label = TOOL_LABELS.get(s["tool"], s["tool"].upper())
    footer = f"\n📁 {s['cwd']}\n🔗 세션: {s['id']}"
    if res.get("prompted"):
        start_agent_watch(ctx, chat_id, s["id"], "woken", 0, 0)
        return (
            True,
            f"🚀 {tool_label} · {s['name']} 새 세션을 열고 대화를 연결했어요. 첫 지시가 끝나면 답장을 보내드릴게요.{footer}",
            AGENT_CONNECTED_KEYS,
        )
    return (
        True,
        f"🚀 {tool_label} · {s['name']} 새 세션을 열고 대화를 연결했어요.\n이제 그냥 메시지를 보내면 이 세션으로 전달돼요.{footer}",
        AGENT_CONNECTED_KEYS,
    )


async def switch_active_session(chat_id: int, target: str) -> tuple[bool, str, InlineKeyboardMarkup | None]:
    res = await resolve_live_session(target)
    if not res.get("ok"):
        return False, f"⚠️ {res.get('error') or '세션을 찾지 못했어요'}", None
    s = res["session"]
    pending_targets.pop(chat_id, None)
    set_active_agent(s)
    tool_label = TOOL_LABELS.get(s["tool"], s["tool"].upper())
    return (
        True,
        f"🔗 {tool_label} · {s['name']} 세션으로 대화를 전환했어요.\n"
        f"이제 그냥 메시지를 보내면 이 세션으로 전달돼요.\n📁 {s['cwd']}\n🔗 세션: {s['id']}",
        AGENT_CONNECTED_KEYS,
    )


async def execute_close_session(chat_id: int, target: str) -> tuple[bool, str, InlineKeyboardMarkup | None]:
    try:
        rc, out, _ = await run(*sessions_argv("close", target), timeout=15)
        res = json.loads(out.decode("utf-8", "replace").strip().splitlines()[-1])
    except (OSError, TimeoutError, ValueError, IndexError) as e:
        res = {"ok": False, "error": str(e)}
        rc = 1

    if rc != 0 or not res.get("ok"):
        return False, f"⚠️ {res.get('error') or '세션을 닫지 못했어요'}", None

    s = res["session"]
    sid = str(s["id"])
    prev_watch = active_watches.pop((chat_id, sid), None)
    if prev_watch and not prev_watch.done():
        prev_watch.cancel()
    if pending_targets.get(chat_id) == sid:
        pending_targets.pop(chat_id, None)
    extra = ""
    active = get_active_agent()
    if active and active.get("id") == sid:
        set_active_agent(None)
        extra = "\n🔌 연결도 해제되어 기본 봇(agy)으로 돌아왔어요."
    tool_label = TOOL_LABELS.get(s["tool"], s["tool"].upper())
    keys = InlineKeyboardMarkup([[InlineKeyboardButton("📋 세션 목록", callback_data="btw")]])
    return True, f"✖ {tool_label} · {s['name']} ({s['cwd']}) 세션을 닫았어요.{extra}", keys


AGENT_HELP_TEXT = (
    "터미널 AI 세션 관리 (/agent)\n\n"
    "/agent — 실행 중인 세션 목록·전환·닫기 버튼\n"
    "/agent new [agy|claude|codex] <폴더> [첫 지시] — 새 터미널 탭에 세션 열기 및 연결\n"
    "/agent use <세션> — 해당 세션으로 대화 상대 고정 전환\n"
    "/agent back — 연결 해제 (기본 봇으로 복귀)\n"
    "/agent close <세션> — 워크스페이스 세션 탭 닫기 (확인 후 종료)"
)


async def handle_agent_subcommand(update: Update, ctx: ContextTypes.DEFAULT_TYPE, raw: str) -> None:
    msg = update.effective_message
    chat_id = update.effective_chat.id
    sub, _, rest = raw.strip().partition(" ")
    sub_low = sub.lower()
    rest = rest.strip()

    if sub_low in ("", "list", "ls", "status"):
        pending_targets.pop(chat_id, None)
        text, keys = await render_sessions_view()
        await msg.reply_text(text, parse_mode=ParseMode.HTML, reply_markup=keys)
        return

    if sub_low in ("help", "-h", "--help", "도움말"):
        await msg.reply_text(AGENT_HELP_TEXT)
        return

    if sub_low in ("back", "off", "disconnect", "none", "bot", "default", "해제", "복귀"):
        pending_targets.pop(chat_id, None)
        set_active_agent(None)
        await msg.reply_text("🔌 터미널 세션 연결을 해제했어요. 이제부터 일반 메시지는 기본 봇(agy)이 처리해요.")
        return

    if sub_low in ("use", "switch", "connect", "select", "전환", "연결"):
        if not rest:
            text, keys = await render_sessions_view()
            await msg.reply_text(text, parse_mode=ParseMode.HTML, reply_markup=keys)
            return
        _, reply_text, keys = await switch_active_session(chat_id, rest)
        await msg.reply_text(reply_text, reply_markup=keys)
        return

    if sub_low in ("close", "kill", "stop", "rm", "닫기", "종료"):
        if not rest:
            await msg.reply_text("사용법: /agent close <세션>")
            return
        res = await resolve_live_session(rest)
        if not res.get("ok"):
            await msg.reply_text(f"⚠️ {res.get('error') or '세션을 찾지 못했어요'}")
            return
        c_text, c_keys = close_confirm_view(res["session"])
        await msg.reply_text(c_text, parse_mode=ParseMode.HTML, reply_markup=c_keys)
        return

    if sub_low in ("new", "start"):
        if not rest:
            m_text, m_keys = await render_new_session_menu("agy")
            await msg.reply_text(m_text, parse_mode=ParseMode.HTML, reply_markup=m_keys)
            return
        first, _, tail = rest.partition(" ")
        if first.lower() in ("agy", "claude", "codex"):
            tool = first.lower()
            target_dir, _, body = tail.strip().partition(" ")
            if not target_dir:
                m_text, m_keys = await render_new_session_menu(tool)
                await msg.reply_text(m_text, parse_mode=ParseMode.HTML, reply_markup=m_keys)
                return
        else:
            tool = ""
            target_dir, body = first, tail
        target_dir, body = target_dir.strip(), body.strip()
        if not body and msg.reply_to_message:
            body = (msg.reply_to_message.text or msg.reply_to_message.caption or "").strip()
        _, reply_text, keys = await start_and_connect_session(chat_id, ctx, tool, target_dir, body)
        await msg.reply_text(reply_text, reply_markup=keys)
        return

    await msg.reply_text(AGENT_HELP_TEXT)


@owner_only
async def cmd_agent(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    msg = update.effective_message
    raw = (msg.text or "").partition(" ")[2].strip()
    await handle_agent_subcommand(update, ctx, raw)


def grab_screens() -> list[bytes]:
    import mss
    from PIL import Image

    shots = []
    with getattr(mss, "MSS", mss.mss)() as sct:
        for mon in sct.monitors[1:]:
            raw = sct.grab(mon)
            img = Image.frombytes("RGB", raw.size, raw.bgra, "raw", "BGRX")
            buf = io.BytesIO()
            img.save(buf, "JPEG", quality=88)
            shots.append(buf.getvalue())
    return shots


@owner_only
async def cmd_screenshot(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    await ctx.bot.send_chat_action(update.effective_chat.id, ChatAction.UPLOAD_PHOTO)
    if MAC:
        macos.check_screen_access()
    shots = await asyncio.to_thread(grab_screens)
    if len(shots) == 1:
        await update.effective_message.reply_photo(shots[0])
    else:
        await update.effective_message.reply_media_group([InputMediaPhoto(s) for s in shots[:10]])


CLIP_SCRIPT = r"""
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$c = [System.Windows.Forms.Clipboard]
if ($c::ContainsFileDropList()) {
  'FILES'; $c::GetFileDropList() | ForEach-Object { $_ }
} elseif ($c::ContainsImage()) {
  $p = Join-Path $env:TEMP 'telegram-bot-clip.png'
  $c::GetImage().Save($p, [System.Drawing.Imaging.ImageFormat]::Png)
  'IMAGE'; $p
} elseif ($c::ContainsText()) {
  'TEXT'; [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($c::GetText()))
} else { 'EMPTY' }
"""


@owner_only
async def cmd_clip(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    if MAC:
        if not await macos.confirm_sharing(run, "현재 클립보드 내용을 Telegram의 내 개인 대화로 보낼까요?"):
            await update.effective_message.reply_text("Mac에서 클립보드 공유가 승인되지 않았어요")
            return
        kind, content = macos.clipboard()
        if kind == "FILES":
            for path in content:
                await send_path(update, path)
        elif kind == "IMAGE":
            await update.effective_message.reply_document(content, filename="clipboard.png")
        else:
            await reply_long(update, content or "클립보드가 비어 있어요")
        return
    rc, out = await powershell(CLIP_SCRIPT)
    if rc != 0:
        await update.effective_message.reply_text(f"⚠️ 클립보드를 못 읽었어요: {out}")
        return
    kind, *rest = out.splitlines() or ["EMPTY"]
    msg = update.effective_message
    if kind == "TEXT":
        await reply_long(update, base64.b64decode(rest[0]).decode("utf-8", "replace"))
    elif kind == "IMAGE":
        await msg.reply_document(Path(rest[0]), filename="clipboard.png")
    elif kind == "FILES":
        for f in rest:
            await send_path(update, Path(f))
    else:
        await msg.reply_text("클립보드가 비어 있어요")


async def send_path(update: Update, path: Path) -> None:
    msg = update.effective_message
    if MAC:
        path = await macos.share_path(run, path)
        shown = str(path)
    else:
        await wsl_env()
        shown = windows_to_display(path)
        if is_blocked(path):
            log.warning("blocked send: %s", path)
            await msg.reply_text(f"🚫 {shown}: 보호된 경로라 보낼 수 없어요")
            return
    try:
        if path.is_dir():
            entries = sorted(path.iterdir(), key=lambda p: (not p.is_dir(), p.name.lower()))
            lines = [f"{'📁' if p.is_dir() else '📄'} {p.name}" for p in entries[:80]]
            more = f"\n… 외 {len(entries) - 80}개" if len(entries) > 80 else ""
            await reply_long(update, f"{shown}\n\n" + "\n".join(lines) + more)
            return
        size = path.stat().st_size
    except OSError as e:
        await msg.reply_text(f"⚠️ {shown}: {e.strerror or e}")
        return
    if size > UPLOAD_LIMIT:
        await msg.reply_text(f"⚠️ {shown}: {size / 1024**2:.0f}MB라 보낼 수 없어요 (봇 업로드 한도 50MB)")
        return
    with path.open("rb") as fh:
        await msg.reply_document(fh, filename=path.name, caption=shown)


@owner_only
async def cmd_get(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    if not ctx.args:
        usage = "/get ~/Documents/파일" if MAC else "/get ~/경로  또는  /get C:\\경로"
        await update.effective_message.reply_text(f"사용법: {usage}")
        return
    await ctx.bot.send_chat_action(update.effective_chat.id, ChatAction.UPLOAD_DOCUMENT)
    raw = " ".join(ctx.args)
    if MAC:
        await send_path(update, macos.INBOX / Path(raw).expanduser())
    else:
        await wsl_env()
        await send_path(update, resolve_user_path(raw))


async def hold_for_hyper_v(text: str) -> bool:
    proc = subprocess.Popen(
        [str(AHK), "/ErrorStdOut", str(SECRET_TYPE), str(HOLD_SECONDS)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        creationflags=NO_WINDOW,
    )
    proc.stdin.write(base64.b64encode(text.encode("utf-8")) + b"\n")
    proc.stdin.close()
    try:
        line = await asyncio.wait_for(asyncio.to_thread(proc.stdout.readline), 5)
    except TimeoutError:
        proc.kill()
        return False
    held_slots[:] = [p for p in held_slots if p.poll() is None] + [proc]
    return line.startswith(b"ready")


async def offer_hyper_v(ctx: ContextTypes.DEFAULT_TYPE, chat_id: int, text: str) -> bool:
    if MAC:
        if not await macos.stage_text(run, text, HOLD_SECONDS):
            await ctx.bot.send_message(chat_id, "⚠️ Hyper+V 입력 슬롯을 열지 못했어요")
            return False
        await ctx.bot.send_message(chat_id, f"⌨️ {HOLD_SECONDS // 60}분 안에 Mac에서 Hyper+V를 누르세요")
        return True
    if not await hold_for_hyper_v(text):
        await ctx.bot.send_message(chat_id, "⚠️ Hyper+V 슬롯을 못 열었어요 (AutoHotkey 확인)")
        return False
    await ctx.bot.send_message(
        chat_id, f"⌨️ {HOLD_SECONDS // 60}분 안에 PC에서 Hyper+V로 입력돼요 (Esc 누르면 취소)"
    )
    return True


@owner_only
async def cmd_v(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    msg = update.effective_message
    text = msg.text.partition(" ")[2] if msg.text else ""
    if not text and msg.reply_to_message:
        text = msg.reply_to_message.text or msg.reply_to_message.caption or ""
    if not text:
        await msg.reply_text("사용법: /v 텍스트  (또는 메시지에 답장으로 /v)")
        return
    if not await offer_hyper_v(ctx, msg.chat_id, text):
        return
    try:
        await msg.delete()
    except BadRequest:
        pass


def safe_name(name: str) -> str:
    name = re.sub(r'[\\/:*?"<>|\x00-\x1f]', "_", name).strip(" .")
    return name[:120] or "file"


def extract_reply_context(msg) -> tuple[str, str, str]:
    reply = getattr(msg, "reply_to_message", None)
    if not reply:
        return "", "", ""
    quoted = (reply.text or reply.caption or "").strip()
    if not quoted:
        return "", "", ""
    m_sess = REPLY_SESSION_RE.search(quoted)
    m_cwd = REPLY_CWD_RE.search(quoted)
    return (
        m_sess.group(1).strip() if m_sess else "",
        m_cwd.group(1).strip() if m_cwd else "",
        quoted,
    )


async def route_user_prompt(update: Update, ctx: ContextTypes.DEFAULT_TYPE, text: str) -> None:
    msg = update.effective_message
    reply_sid, reply_cwd, quoted = extract_reply_context(msg)
    if reply_sid:
        pending_targets.pop(msg.chat_id, None)
        await send_to_live_session(update, ctx, reply_sid, text, fallback_cwd=reply_cwd, quoted=quoted)
        return
    if msg.chat_id in pending_targets:
        target = pending_targets.pop(msg.chat_id)
        await send_to_live_session(update, ctx, target, text)
        return
    active = get_active_agent()
    if active:
        await send_to_live_session(
            update,
            ctx,
            str(active["id"]),
            with_reply_context(msg, text),
            fallback_cwd=str(active.get("cwd") or ""),
            clear_active_on_missing=True,
        )
        return
    await ask_agy(update, ctx, text)


async def send_agy_file_mac(update: Update, path: Path) -> None:
    msg = update.effective_message
    try:
        resolved = path.expanduser().resolve(strict=True)
        size = resolved.stat().st_size
    except OSError as e:
        await msg.reply_text(f"⚠️ {path}: {e.strerror or e}")
        return
    if not resolved.is_file():
        await msg.reply_text(f"⚠️ {resolved}: 일반 파일만 보낼 수 있어요")
        return
    if size > UPLOAD_LIMIT:
        await msg.reply_text(f"⚠️ {resolved}: {size / 1024**2:.0f}MB라 보낼 수 없어요 (봇 업로드 한도 50MB)")
        return
    with resolved.open("rb") as fh:
        await msg.reply_document(fh, filename=resolved.name, caption=str(resolved))


@owner_only
async def on_file(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    msg = update.effective_message
    stamp = dt.datetime.now()
    if msg.photo:
        media, name = msg.photo[-1], "photo.jpg"
    elif msg.document:
        media, name = msg.document, msg.document.file_name or "file"
    elif msg.video:
        media, name = msg.video, msg.video.file_name or "video.mp4"
    elif msg.audio:
        media, name = msg.audio, msg.audio.file_name or "audio"
    elif msg.voice:
        media, name = msg.voice, "voice.ogg"
    elif msg.video_note:
        media, name = msg.video_note, "video_note.mp4"
    else:
        return
    if media.file_size and media.file_size > DOWNLOAD_LIMIT:
        await msg.reply_text("⚠️ 봇은 20MB 넘는 파일을 받을 수 없어요. 큰 파일은 저장한 메시지나 다른 방법을 써주세요.")
        return
    if MAC:
        dest = macos.INBOX / f"{stamp:%Y-%m-%d}" / f"{msg.message_id}_{safe_name(name)}"
        dest.parent.mkdir(parents=True, exist_ok=True)
        if dest.resolve().parent != (macos.INBOX / f"{stamp:%Y-%m-%d}") or dest.is_symlink():
            raise ValueError("수신 폴더에 심볼릭 링크가 있어요")
        await (await media.get_file()).download_to_drive(dest)
        if msg.caption:
            await route_user_prompt(update, ctx, f"사용자가 휴대폰에서 파일을 보냈다: {dest}\n\n요청: {msg.caption}")
        else:
            await msg.reply_text(f"📥 {dest}")
        return
    env = await wsl_env()
    wsl_path = f"{env['inbox']}/{stamp:%Y-%m-%d}/{stamp:%H%M%S}_{safe_name(name)}"
    dest = wsl_to_windows(wsl_path)
    dest.parent.mkdir(parents=True, exist_ok=True)
    tg_file = await media.get_file()
    await tg_file.download_to_drive(dest)
    if msg.caption:
        await route_user_prompt(update, ctx, f"사용자가 휴대폰에서 파일을 보냈다: {wsl_path}\n\n요청: {msg.caption}")
    else:
        await msg.reply_text(f"📥 {windows_to_display(dest)}")


def with_reply_context(msg, prompt: str) -> str:
    if "[이전 알림]\n" in prompt:
        return prompt
    quoted = msg and msg.reply_to_message and (msg.reply_to_message.text or msg.reply_to_message.caption)
    if not quoted:
        return prompt
    return f"[답장한 이전 메시지]\n{quoted}\n\n[사용자 메시지]\n{prompt}"


async def ask_agy(update: Update, ctx: ContextTypes.DEFAULT_TYPE, prompt: str) -> None:
    prompt = with_reply_context(update.effective_message, prompt)
    typing = asyncio.create_task(keep_typing(update, ctx))
    try:
        async with agy_lock:
            state = load_json(STATE_FILE)
            session = state.get("agy_session", "")
            model = state.get("agy_model", DEFAULT_MODEL)
            run_id = uuid.uuid4().hex
            if MAC:
                argv = [str(MIRROR / "telegram-bot/agy-run.sh"), run_id, session or "-", model or "-"]
            else:
                argv = wsl_script("agy-run.sh", run_id, session or "-", model or "-")
            try:
                rc, out, err = await run(*argv, stdin=prompt.encode("utf-8"), timeout=AGY_TIMEOUT)
            except TimeoutError:
                await update.effective_message.reply_text(f"⚠️ agy가 {AGY_TIMEOUT // 60}분 안에 끝내지 못했어요")
                return
            try:
                result = json.loads(out.decode("utf-8", "replace").strip().splitlines()[-1])
            except (ValueError, IndexError):
                detail = (err or out).decode("utf-8", "replace").strip()[-1500:]
                if session:
                    state.pop("agy_session", None)
                    save_state(state)
                await update.effective_message.reply_text(f"⚠️ agy 실행 실패 (대화는 새로 시작돼요)\n{detail}")
                return
            if result.get("status") not in (None, "SUCCESS"):
                detail = (result.get("error") or err.decode("utf-8", "replace")).strip()[-1500:]
                if session:
                    state.pop("agy_session", None)
                    save_state(state)
                await update.effective_message.reply_text(f"⚠️ agy 실행 실패 (대화는 새로 시작돼요)\n{detail}")
                return
            if result.get("conversation_id"):
                state["agy_session"] = result["conversation_id"]
            save_state(state)
    finally:
        typing.cancel()
    if result.get("prompt_reset"):
        await update.effective_message.reply_text("🆕 봇 기능이 바뀌어서 agy 대화를 새로 시작했어요")
    await reply_long(update, result.get("response") or "")
    for f in result.get("files", []):
        if MAC:
            await send_agy_file_mac(update, Path(f))
        else:
            await send_path(update, wsl_to_windows(f))
    for action in result.get("actions", []):
        await run_chat_action(update, ctx, action.get("cmd", ""), [str(a) for a in action.get("args", [])])


@owner_only
async def on_text(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    await route_user_prompt(update, ctx, update.effective_message.text)


@owner_only
async def cmd_new(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    pending_targets.pop(update.effective_chat.id, None)
    state = load_json(STATE_FILE)
    had_active = bool(state.pop("active_agent", None))
    state.pop("agy_session", None)
    save_state(state)
    note = " (터미널 세션 연결도 해제했어요)" if had_active else ""
    await update.effective_message.reply_text(f"🆕 agy 대화를 새로 시작해요{note}")


DEFAULT_MODEL = "gemini-4-neon-medium"
MODELS = [
    ("gemini-4-neon-low", "Neon Low", "가장 빠름"),
    ("gemini-4-neon-medium", "Neon Medium", "기본 · 균형"),
    ("gemini-4-neon-high", "Neon High", "복잡한 추론"),
    ("gemini-4-neon-xhigh", "Neon XHigh", "최대 추론"),
    ("gemini-pro-orchestrator-neon", "Orchestrator (Neon)", "계획·실행 분업"),
    ("", "계정 기본값", ""),
]


def default_model_desc() -> str:
    return f"agy 설정: {WSL['agy_default']}" if WSL.get("agy_default") else "agy 기본 설정"


def model_menu(state: dict):
    current = state.get("agy_model", DEFAULT_MODEL)
    rows = [[InlineKeyboardButton(
        f"{'✅ ' if key == current else ''}{label} · {desc or default_model_desc()}", callback_data=f"model:{key}"
    )] for key, label, desc in MODELS]
    label = next((label for key, label, _ in MODELS if key == current), current)
    if not current:
        label += f" ({default_model_desc()})"
    return f"🧠 지금 모델: {label}\n바꿀 모델을 골라주세요 (대화는 이어져요)", InlineKeyboardMarkup(rows)


@owner_only
async def cmd_model(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    if MAC:
        WSL["agy_default"] = load_json(Path.home() / ".gemini/antigravity-cli/settings.json").get("model")
    else:
        try:
            await wsl_env()
        except RuntimeError:
            pass
    text, keys = model_menu(load_json(STATE_FILE))
    await update.effective_message.reply_text(text, reply_markup=keys)


DEFAULT_QUIET = [0, 8]
QUIET_PRESETS = [
    ([23, 7], "23:00~07:00"),
    ([0, 8], "00:00~08:00"),
    ([1, 9], "01:00~09:00"),
    ([22, 7], "22:00~07:00"),
]


def get_quiet_hours(state: dict) -> list[int] | None:
    if "quiet_hours" not in state:
        return list(DEFAULT_QUIET)
    qh = state["quiet_hours"]
    if qh is None:
        return None
    if (
        isinstance(qh, list)
        and len(qh) == 2
        and all(isinstance(v, int) and not isinstance(v, bool) and 0 <= v <= 23 for v in qh)
        and qh[0] != qh[1]
    ):
        return qh
    return list(DEFAULT_QUIET)


def parse_quiet_arg(raw: str) -> tuple[bool, list[int] | None]:
    s = raw.strip().lower()
    if s in ("off", "none", "disable", "끄기", "해제"):
        return True, None
    m = re.fullmatch(r"(\d{1,2})(?::00)?\s*(?:[-~]|\s)\s*(\d{1,2})(?::00)?", s)
    if not m:
        return False, None
    start, end = int(m[1]), int(m[2])
    if start == 24:
        start = 0
    if end == 24:
        end = 0
    if not (0 <= start <= 23 and 0 <= end <= 23 and start != end):
        return False, None
    return True, [start, end]


def quiet_menu(state: dict):
    current = get_quiet_hours(state)
    label = f"{current[0]:02d}:00~{current[1]:02d}:00" if current else "꺼짐 (항상 울림)"
    rows = []
    for i in range(0, len(QUIET_PRESETS), 2):
        row = []
        for pair, text in QUIET_PRESETS[i:i + 2]:
            mark = "✅ " if current == pair else ""
            row.append(InlineKeyboardButton(f"{mark}{text}", callback_data=f"quiet:{pair[0]}-{pair[1]}"))
        rows.append(row)
    off_mark = "✅ " if current is None else ""
    rows.append([InlineKeyboardButton(f"{off_mark}끄기 (항상 울림)", callback_data="quiet:off")])
    return (
        f"🔕 무음 시간: {label}\n"
        "이 시간대 자동 알림은 소리·진동 없이 도착해요.\n"
        "직접 설정: /quiet 23-7 또는 /quiet off",
        InlineKeyboardMarkup(rows),
    )


@owner_only
async def cmd_quiet(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    raw = " ".join(ctx.args or []).strip()
    if raw:
        ok, value = parse_quiet_arg(raw)
        if not ok:
            await update.effective_message.reply_text("사용법: /quiet 23-7, /quiet 0-8, /quiet off (0~23시, 시작≠끝)")
            return
        state = load_json(STATE_FILE)
        state["quiet_hours"] = value
        save_state(state)
    text, keys = quiet_menu(load_json(STATE_FILE))
    await update.effective_message.reply_text(text, reply_markup=keys)


def chat_actions() -> dict:
    return {
        "status": cmd_status, "screenshot": cmd_screenshot, "clip": cmd_clip, "btw": cmd_btw,
        "model": cmd_model, "new": cmd_new, "volume": cmd_volume, "quiet": cmd_quiet, "lock": cmd_lock,
        "screenoff": cmd_screenoff, **{a: power_command(a) for a in POWER},
        **({} if MAC else {"wakemac": cmd_wakemac}),
    }


async def run_chat_action(update: Update, ctx: ContextTypes.DEFAULT_TYPE, cmd: str, args: list[str]) -> None:
    if cmd == "v":
        await offer_hyper_v(ctx, update.effective_chat.id, " ".join(args))
        return
    if cmd == "to" and len(args) >= 2:
        await send_to_live_session(update, ctx, args[0], " ".join(args[1:]))
        return
    if cmd == "agent":
        await handle_agent_subcommand(update, ctx, " ".join(args))
        return
    if cmd == "watch_agent" and len(args) >= 4:
        mail_id = int(args[4]) if len(args) >= 5 else 0
        start_agent_watch(ctx, update.effective_chat.id, args[0], args[1], int(args[2]), int(args[3]), mail_id=mail_id)
        return
    handler = chat_actions().get(cmd)
    if not handler:
        log.warning("unknown chat action: %s", cmd)
        return
    ctx.args = args
    await handler(update, ctx)


COMMANDS = [
    ("status", "PC 상태"),
    ("screenshot", "화면 캡처"),
    ("clip", "PC 클립보드 받기"),
    ("get", "파일 받기 (/get ~/경로)"),
    ("v", "Hyper+V로 입력할 텍스트 (/v 텍스트)"),
    ("volume", "볼륨 조절 (/volume 30, +10, mute)"),
    ("quiet", "알림 무음 시간 (/quiet 23-7, off)"),
    ("new", "agy 대화 새로 시작"),
    ("model", "agy 모델 선택"),
    ("agent", "터미널 AI 세션 열기·전환·닫기 (/agent help)"),
    ("btw", "실행 중인 AI 에이전트 현황·조종"),
    ("to", "실행 중인 에이전트에 1회 지시 (/to 세션 내용)"),
    ("lock", "화면 잠금"),
    ("screenoff", "화면 끄기"),
    ("sleep", "절전"),
    ("restart", "재시작"),
    ("off", "끄기"),
]


if MAC:
    COMMANDS = [(c, d.replace("PC", "Mac")) for c, d in COMMANDS]
    COMMANDS.extend([("start", "시작 안내"), ("help", "명령 목록"), ("vol", "볼륨 조절")])
    if macos.GUARD.exists():
        COMMANDS.append(("guard", "보안 상태 (/guard report, check, help)"))
else:
    COMMANDS.append(("wakemac", "Mac 깨우기 (처음엔 /wakemac IP MAC)"))
    if GUARD_SETUP.exists():
        COMMANDS.append(("guard", "보안 상태 (/guard report, check, help)"))


@owner_only
async def cmd_start(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    lines = "\n".join(f"/{c} — {d}" for c, d in COMMANDS)
    if MAC:
        await update.effective_message.reply_text(
            "Mac 명령 목록\n\n" + lines +
            "\n\n일반 메시지는 agy가 처리하며 이미지 생성(나노바나나), ~/Workspace 프로젝트 수정·배포, 터미널 에이전트 조종이 가능해요. "
            "/agent에서 터미널 세션을 새로 열거나 연결 전환·종료할 수 있고, 작업 완료 알림에 답장(Reply)해 바로 이어서 시킬 수 있어요."
        )
        return
    await update.effective_message.reply_text(
        "그냥 보낸 텍스트는 agy가 처리하며 이미지 생성(나노바나나), 워크스페이스 프로젝트 수정·배포, 터미널 에이전트 조종이 가능해요.\n"
        "/agent에서 WSL tmux 세션을 새로 열거나 연결 전환·종료할 수 있고, 작업 완료 알림에 답장(Reply)해 바로 이어서 시킬 수 있어요.\n"
        "사진·파일은 Documents/telegram-inbox에 저장되고, 설명을 붙이면 agy(또는 연결·답장 대상 세션)가 그 파일로 작업해요.\n\n"
        + lines
    )


@owner_only
async def on_callback(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    query = update.callback_query
    data = query.data or ""
    if data.startswith("model:") and data.split(":", 1)[1] == load_json(STATE_FILE).get("agy_model", DEFAULT_MODEL):
        await query.answer("이미 선택된 모델이에요")
        return
    if data.startswith("quiet:"):
        ok, value = parse_quiet_arg(data.split(":", 1)[1])
        if not ok:
            await query.answer()
            return
        state = load_json(STATE_FILE)
        if get_quiet_hours(state) == value:
            await query.answer("이미 선택된 설정이에요")
            return
        await query.answer()
        state["quiet_hours"] = value
        save_state(state)
        text, keys = quiet_menu(state)
        await edit(query, text, reply_markup=keys)
        return
    await query.answer()
    if data == "status":
        await edit(query, await render_status(), parse_mode=ParseMode.HTML, reply_markup=STATUS_KEYS)
    elif data == "btw":
        text, keys = await render_sessions_view()
        await edit(query, text, parse_mode=ParseMode.HTML, reply_markup=keys)
    elif data.startswith("ag_use:"):
        target = data.split(":", 1)[1]
        ok, reply_text, keys = await switch_active_session(query.message.chat_id, target)
        if ok:
            view_text, view_keys = await render_sessions_view()
            await edit(query, view_text, parse_mode=ParseMode.HTML, reply_markup=view_keys)
        else:
            await query.message.reply_text(reply_text, reply_markup=keys)
    elif data == "ag_back":
        pending_targets.pop(query.message.chat_id, None)
        set_active_agent(None)
        cur_txt = query.message.text or ""
        if "🧠 세션" in cur_txt or "현재 대화 연결:" in cur_txt:
            view_text, view_keys = await render_sessions_view()
            await edit(query, view_text, parse_mode=ParseMode.HTML, reply_markup=view_keys)
        else:
            await edit(query, "🔌 터미널 세션 연결을 해제했어요. 이제부터 일반 메시지는 기본 봇(agy)이 처리해요.")
    elif data.startswith("ag_newmenu:"):
        tool = data.split(":", 1)[1] or "agy"
        m_text, m_keys = await render_new_session_menu(tool)
        await edit(query, m_text, parse_mode=ParseMode.HTML, reply_markup=m_keys)
    elif data.startswith(("ag_new:", "ag_newi:")):
        parts = data.split(":", 2)
        tool = parts[1] if len(parts) > 1 else "agy"
        target_dir = ""
        if data.startswith("ag_new:") and len(parts) == 3:
            target_dir = parts[2]
        elif data.startswith("ag_newi:") and len(parts) == 3 and parts[2].isdigit():
            projects = await fetch_workspace_projects()
            idx = int(parts[2])
            if 0 <= idx < len(projects):
                target_dir = str(projects[idx].get("target") or "")
        if not target_dir:
            await edit(query, "⚠️ 열 폴더 정보를 찾지 못했어요.")
            return
        await edit(query, f"⏳ {TOOL_LABELS.get(tool, tool.upper())} 새 세션을 여는 중이에요… ({target_dir})")
        _, reply_text, keys = await start_and_connect_session(query.message.chat_id, ctx, tool, target_dir)
        await edit(query, reply_text, reply_markup=keys)
    elif data.startswith("ag_askclose:"):
        target = data.split(":", 1)[1]
        res = await resolve_live_session(target)
        if not res.get("ok"):
            await edit(query, f"⚠️ {res.get('error') or '세션을 찾지 못했어요'}")
            return
        c_text, c_keys = close_confirm_view(res["session"])
        await edit(query, c_text, parse_mode=ParseMode.HTML, reply_markup=c_keys)
    elif data.startswith("ag_close:"):
        target = data.split(":", 1)[1]
        _, reply_text, keys = await execute_close_session(query.message.chat_id, target)
        await edit(query, reply_text, reply_markup=keys)
    elif data.startswith("to:"):
        target = data.split(":", 1)[1]
        text, keys = prompt_for_target(query.message.chat_id, target)
        await query.message.reply_text(text, parse_mode=ParseMode.HTML, reply_markup=keys)
    elif data == "to_cancel":
        pending_targets.pop(query.message.chat_id, None)
        await edit(query, "취소했어요")
    elif data.startswith("power:"):
        await do_power(data.split(":", 1)[1], query)
    elif data.startswith("vol:"):
        try:
            text, keys = volume_view(*await set_volume(data.split(":", 1)[1]))
        except RuntimeError as e:
            await edit(query, f"⚠️ {e}")
            return
        await edit(query, text, parse_mode=ParseMode.HTML, reply_markup=keys)
    elif data == "abort" and not MAC:
        rc, _, _ = await run("shutdown.exe", "/a", timeout=10)
        await edit(query, "✋ 멈췄어요" if rc == 0 else "⚠️ 이미 진행됐거나 멈출 수 없어요")
    elif data.startswith("model:"):
        key = data.split(":", 1)[1]
        if key not in {k for k, _, _ in MODELS}:
            return
        state = load_json(STATE_FILE)
        state["agy_model"] = key
        save_state(state)
        text, keys = model_menu(state)
        await edit(query, text, reply_markup=keys)
    elif data == "cancel":
        await edit(query, "취소했어요")


async def on_error(update: object, ctx: ContextTypes.DEFAULT_TYPE):
    log.error("handler failed", exc_info=ctx.error)
    if isinstance(update, Update) and update.effective_message and update.effective_user \
            and update.effective_user.id == CFG.get("user_id") \
            and (not MAC or update.effective_chat and update.effective_chat.id == update.effective_user.id):
        await update.effective_message.reply_text(f"⚠️ 오류: {ctx.error}")


async def watch_self_update(app: Application) -> None:
    self_file = Path(__file__)
    while True:
        await asyncio.sleep(15)
        try:
            mtime = self_file.stat().st_mtime
        except OSError:
            continue
        if BOOT_MTIME and mtime != BOOT_MTIME and not agy_lock.locked() and not active_watches:
            try:
                (APP_DIR / "reloaded").write_text("1", encoding="utf-8")
            except OSError:
                pass
            log.info("bot.py updated on disk; stopping for supervisor restart")
            app.stop_running()
            return


async def post_init(app: Application) -> None:
    global _reload_task
    if MAC:
        await app.bot.set_my_commands([BotCommand(c, d) for c, d in COMMANDS],
                                      scope=BotCommandScopeChat(CFG["user_id"]))
        log.info("Mac command menu registered")
        return
    try:
        await wsl_env()
    except RuntimeError as e:
        log.warning("%s", e)
    reloaded_marker = APP_DIR / "reloaded"
    was_reloaded = reloaded_marker.is_file()
    reloaded_marker.unlink(missing_ok=True)
    await app.bot.set_my_commands([BotCommand(c, d) for c, d in COMMANDS])
    if not was_reloaded:
        await app.bot.send_message(
            CFG["user_id"], f"🤖 {os.environ.get('COMPUTERNAME', 'PC')} 봇 연결됨", disable_notification=True
        )
    if app.running:
        _reload_task = asyncio.create_task(watch_self_update(app))


async def post_shutdown(app: Application) -> None:
    global _reload_task
    if _reload_task and not _reload_task.done():
        _reload_task.cancel()
    _reload_task = None


def register_handlers(app: Application) -> None:
    app.add_handler(CommandHandler(["start", "help"], cmd_start))
    app.add_handler(CommandHandler("status", cmd_status))
    app.add_handler(CommandHandler("screenshot", cmd_screenshot))
    app.add_handler(CommandHandler("clip", cmd_clip))
    app.add_handler(CommandHandler("get", cmd_get))
    app.add_handler(CommandHandler("v", cmd_v))
    app.add_handler(CommandHandler(["volume", "vol"], cmd_volume))
    app.add_handler(CommandHandler("quiet", cmd_quiet))
    app.add_handler(CommandHandler("new", cmd_new))
    app.add_handler(CommandHandler("model", cmd_model))
    app.add_handler(CommandHandler("lock", cmd_lock))
    app.add_handler(CommandHandler("screenoff", cmd_screenoff))
    app.add_handler(CommandHandler("agent", cmd_agent))
    app.add_handler(CommandHandler("btw", cmd_btw))
    app.add_handler(CommandHandler("to", cmd_to))
    if not MAC:
        app.add_handler(CommandHandler("wakemac", cmd_wakemac))
        if GUARD_SETUP.exists():
            app.add_handler(CommandHandler("guard", cmd_guard))
    elif macos.GUARD.exists():
        app.add_handler(CommandHandler("guard", cmd_guard))
    for action in POWER:
        app.add_handler(CommandHandler(action, power_command(action)))
    app.add_handler(CallbackQueryHandler(on_callback))
    app.add_handler(MessageHandler(
        filters.PHOTO | filters.Document.ALL | filters.VIDEO | filters.AUDIO | filters.VOICE | filters.VIDEO_NOTE,
        on_file,
    ))
    app.add_handler(MessageHandler(filters.TEXT & ~filters.COMMAND, on_text))
    app.add_error_handler(on_error)


def main() -> int:
    global _instance_mutex
    if "--print-pythonw" in sys.argv[1:]:
        exe = Path(sys.executable)
        pyw = exe.with_name("pythonw.exe")
        print(pyw if pyw.exists() else exe)
        return 0
    if not MAC:
        import ctypes.wintypes as wt
        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel32.CreateMutexW.restype = wt.HANDLE
        kernel32.CreateMutexW.argtypes = [ctypes.c_void_p, wt.BOOL, wt.LPCWSTR]
        _instance_mutex = kernel32.CreateMutexW(None, False, "Local\\dotfiles-telegram-bot")
        if ctypes.get_last_error() == 183:
            return 0
    APP_DIR.mkdir(parents=True, exist_ok=True)
    handler = RotatingFileHandler(APP_DIR / "bot.log", maxBytes=1_000_000, backupCount=3, encoding="utf-8")
    logging.basicConfig(level=logging.INFO, handlers=[handler], format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    logging.getLogger("httpx").setLevel(logging.WARNING)
    required = {"token", "user_id"} if MAC else {"token", "user_id", "wsl_distro", "wsl_dotfiles"}
    if not required <= CFG.keys():
        log.error("config missing or incomplete: %s (run telegram-bot/setup.sh)", CONFIG_FILE)
        return EXIT_NO_CONFIG

    app = (
        Application.builder()
        .token(CFG["token"])
        .concurrent_updates(not MAC)
        .post_init(post_init)
        .post_shutdown(post_shutdown)
        .build()
    )
    register_handlers(app)
    log.info("starting")
    app.run_polling(timeout=30, allowed_updates=["message", "callback_query"])
    return 0


if __name__ == "__main__":
    sys.exit(main())
