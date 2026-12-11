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
WSL: dict = {}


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
    disks = []
    for part in psutil.disk_partitions(all=False):
        if "fixed" not in part.opts:
            continue
        try:
            usage = psutil.disk_usage(part.mountpoint)
        except OSError:
            continue
        disks.append((part.mountpoint.rstrip("\\"), usage))
    if MAC:
        disks = [("/", psutil.disk_usage("/"))]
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
    sides = [("Windows", [sys.executable, "-I", "-B", str(MIRROR / "guard/winos/windows.py"), *view])]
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
SESSIONS_KEYS = InlineKeyboardMarkup([[InlineKeyboardButton("🔄 새로고침", callback_data="btw")]])


def ago(since: float) -> str:
    seconds = time.time() - since
    return "방금" if seconds < 60 else human_duration(seconds)


def render_session(s: dict) -> str:
    _, icon, label = SESSION_STATES.get(s["status"], (9, "❔", s["status"]))
    tool = "Claude" if s["tool"] == "claude" else "Codex"
    model = s["model"].removeprefix("claude-")
    lines = [
        f"{icon} <b>{tool} · {html.escape(s['name'] or '새 세션')}</b> — {label} {ago(s['since'])}",
        f"<i>{html.escape(s['cwd'])}{' · ' + html.escape(model) if model else ''}</i>",
    ]
    if s["prompt"]:
        lines.append(f"💬 {html.escape(s['prompt'])}")
    if s["activity"] and s["status"] in ("busy", "waiting"):
        lines.append(f"🔧 {html.escape(s['activity'])}")
    if s["reply"]:
        lines.append(f"↩️ {html.escape(s['reply'])}")
    return "\n".join(lines)


async def render_sessions() -> str:
    argv = [sys.executable, str(MIRROR / "telegram-bot/sessions.py")] if MAC else wsl_script("sessions.py")
    rc, out, err = await run(*argv, timeout=60)
    if rc != 0:
        return f"⚠️ 세션 정보를 못 읽었어요\n{html.escape((err or out).decode('utf-8', 'replace').strip()[-1000:])}"
    sessions = json.loads(out.decode("utf-8").strip().splitlines()[-1])
    if not sessions:
        return "실행 중인 Claude·Codex 세션이 없어요"
    sessions.sort(key=lambda s: (SESSION_STATES.get(s["status"], (9,))[0], -s["since"]))
    head = f"🧠 세션 {len(sessions)}개 · {dt.datetime.now():%H:%M}"
    text = head
    for i, s in enumerate(sessions):
        block = "\n\n" + render_session(s)
        if len(text) + len(block) > MESSAGE_LIMIT - 100:
            text += f"\n\n…외 {len(sessions) - i}개"
            break
        text += block
    return text


@owner_only
async def cmd_btw(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    await update.effective_message.reply_text(
        await render_sessions(), parse_mode=ParseMode.HTML, reply_markup=SESSIONS_KEYS
    )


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
        await msg.reply_text(f"📥 {dest}")
        return
    env = await wsl_env()
    wsl_path = f"{env['inbox']}/{stamp:%Y-%m-%d}/{stamp:%H%M%S}_{safe_name(name)}"
    dest = wsl_to_windows(wsl_path)
    dest.parent.mkdir(parents=True, exist_ok=True)
    tg_file = await media.get_file()
    await tg_file.download_to_drive(dest)
    if msg.caption:
        await ask_agy(update, ctx, f"사용자가 휴대폰에서 파일을 보냈다: {wsl_path}\n\n요청: {msg.caption}")
    else:
        await msg.reply_text(f"📥 {windows_to_display(dest)}")


def with_reply_context(msg, prompt: str) -> str:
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
            if MAC:
                argv = macos.agy_command(prompt, session, model)
                stdin_data, cwd = None, macos.AGY_WORKSPACE
            else:
                argv = wsl_script("agy-run.sh", uuid.uuid4().hex, session or "-", model or "-")
                stdin_data, cwd = prompt.encode("utf-8"), None
            try:
                rc, out, err = await run(*argv, stdin=stdin_data, timeout=AGY_TIMEOUT, cwd=cwd)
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
    if MAC:
        return
    for f in result.get("files", []):
        await send_path(update, wsl_to_windows(f))
    for action in result.get("actions", []):
        await run_chat_action(update, ctx, action.get("cmd", ""), [str(a) for a in action.get("args", [])])


@owner_only
async def on_text(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    await ask_agy(update, ctx, update.effective_message.text)


@owner_only
async def cmd_new(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    state = load_json(STATE_FILE)
    state.pop("agy_session", None)
    save_state(state)
    await update.effective_message.reply_text("🆕 agy 대화를 새로 시작해요")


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
    ("btw", "실행 중인 Claude·Codex 세션 현황"),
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
            "\n\n일반 메시지는 agy와 대화해요. 받은 파일은 ~/Documents/telegram-inbox에 저장해요. "
            "/get 파일명은 이 폴더를 기준으로 찾아요. 다른 홈 폴더의 파일과 클립보드 공유는 Mac에서 승인하세요."
        )
        return
    await update.effective_message.reply_text(
        "그냥 보낸 텍스트는 agy가 처리해요 (예: 다운로드 폴더에 있는 pdf 보내줘, 볼륨 30으로 해줘).\n"
        "아래 명령도 말로 시켜도 돼요 (예: 화면 잠가줘, 스크린샷 찍어줘).\n"
        "사진·파일은 Documents/telegram-inbox에 저장되고, 설명을 붙이면 agy가 그 파일로 작업해요.\n\n"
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
        await edit(query, await render_sessions(), parse_mode=ParseMode.HTML, reply_markup=SESSIONS_KEYS)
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


async def post_init(app: Application) -> None:
    if MAC:
        await app.bot.set_my_commands([BotCommand(c, d) for c, d in COMMANDS],
                                      scope=BotCommandScopeChat(CFG["user_id"]))
        log.info("Mac command menu registered")
        return
    try:
        await wsl_env()
    except RuntimeError as e:
        log.warning("%s", e)
    await app.bot.set_my_commands([BotCommand(c, d) for c, d in COMMANDS])
    await app.bot.send_message(
        CFG["user_id"], f"🤖 {os.environ.get('COMPUTERNAME', 'PC')} 봇 연결됨", disable_notification=True
    )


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
    app.add_handler(CommandHandler("btw", cmd_btw))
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
    APP_DIR.mkdir(parents=True, exist_ok=True)
    handler = RotatingFileHandler(APP_DIR / "bot.log", maxBytes=1_000_000, backupCount=3, encoding="utf-8")
    logging.basicConfig(level=logging.INFO, handlers=[handler], format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    logging.getLogger("httpx").setLevel(logging.WARNING)
    required = {"token", "user_id"} if MAC else {"token", "user_id", "wsl_distro", "wsl_dotfiles"}
    if not required <= CFG.keys():
        log.error("config missing or incomplete: %s (run telegram-bot/setup.sh)", CONFIG_FILE)
        return EXIT_NO_CONFIG

    app = Application.builder().token(CFG["token"]).concurrent_updates(not MAC).post_init(post_init).build()
    register_handlers(app)
    log.info("starting")
    app.run_polling(allowed_updates=["message", "callback_query"])
    return 0


if __name__ == "__main__":
    sys.exit(main())
