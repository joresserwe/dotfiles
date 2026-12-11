import ctypes
import json
import os
import re
from pathlib import Path

from AppKit import (
    NSBitmapImageRep, NSImage, NSPasteboard, NSPasteboardTypeString, NSPNGFileType, NSURL,
)

HOME = Path.home()
INBOX = HOME / "Documents/telegram-inbox"
CONFIG = Path(os.environ.get("XDG_CONFIG_HOME", HOME / ".config")) / "telegram-bot/config.json"
STATE = Path(os.environ.get("XDG_STATE_HOME", HOME / ".local/state")) / "telegram-bot"
REPO = Path(__file__).resolve().parent.parent
GUARD = HOME / ".local/bin/guard"
GUARD_VIEWS = {
    "": ["brief"],
    "status": ["status"],
    "report": ["report", "--days", "7"],
    "check": ["check"],
    "help": ["guide"],
}

POWER = {
    "sleep": ("잠자기로 전환할까요", "🌙 Mac을 재워요", ["/usr/bin/pmset", "sleepnow"]),
    "restart": ("재시작할까요", "🔁 Mac에 재시작을 요청해요", [
        "/usr/bin/osascript", "-e", 'tell application "Finder" to restart',
    ]),
    "off": ("종료할까요", "⏻ Mac에 종료를 요청해요", [
        "/usr/bin/osascript", "-e", 'tell application "Finder" to shut down',
    ]),
}


async def checked(run, *argv, **kwargs):
    rc, out, err = await run(*argv, **kwargs)
    if rc:
        raise RuntimeError((err or out).decode(errors="replace").strip() or f"{argv[0]}: exit {rc}")
    return out


async def guard(run, arg):
    view = GUARD_VIEWS.get(arg.strip().lower())
    if view is None:
        raise RuntimeError("사용법: /guard [status|report|check|help]")
    out = await checked(run, str(GUARD), *view, timeout=300)
    return out.decode(errors="replace")


async def volume(run, arg):
    arg = arg.lower()
    commands = ["set v to get volume settings"]
    if arg in ("mute", "unmute"):
        commands.append("set volume " + ("with" if arg == "mute" else "without") + " output muted")
    elif arg == "toggle":
        commands.append("set volume output muted (not (output muted of v))")
    elif re.fullmatch(r"[+-]?[0-9]{1,3}", arg):
        n = int(arg)
        if arg.startswith(("+", "-")):
            commands.extend([f"set n to (output volume of v) + ({n})",
                             "if n < 0 then set n to 0", "if n > 100 then set n to 100",
                             "set volume output volume n"])
        else:
            commands.append(f"set volume output volume {min(100, n)}")
        if n > 0:
            commands.append("set volume without output muted")
    elif arg != "get":
        raise ValueError("/volume 0–100, +N, -N, mute, unmute, toggle")
    commands.extend(["set v to get volume settings",
                     'return (output volume of v as text) & " " & (output muted of v as text)'])
    out = await checked(run, "/usr/bin/osascript", "-", stdin="\n".join(commands).encode())
    level, muted = out.decode().strip().rsplit(" ", 1)
    if not level.isdigit():
        raise RuntimeError("현재 출력 장치가 시스템 음량 조절을 지원하지 않아요")
    return int(level), muted == "true", "Mac 기본 출력 장치"


async def confirm_sharing(run, detail):
    script = """on run argv
        set choice to display dialog (item 1 of argv) with title "Telegram 공유 요청" buttons {"취소", "보내기"} default button "취소" cancel button "취소" giving up after 45
        return (not (gave up of choice)) and (button returned of choice is "보내기")
    end run"""
    rc, out, _ = await run("/usr/bin/osascript", "-e", script, detail, timeout=55)
    return rc == 0 and out.strip() == b"true"


async def share_path(run, path):
    resolved = path.resolve(strict=True)
    if not resolved.is_relative_to(HOME) or resolved.is_relative_to(HOME / "Library"):
        raise ValueError("홈 폴더의 일반 파일과 폴더만 공유할 수 있어요")
    for part in (*path.parts, *resolved.parts):
        if part.startswith(".") or part.lower().endswith((".pem", ".key", ".kdbx")):
            raise ValueError("보호된 경로는 공유할 수 없어요")
    if not resolved.is_file() and not resolved.is_dir():
        raise ValueError("일반 파일과 폴더만 공유할 수 있어요")
    if not resolved.is_relative_to(INBOX) and not await confirm_sharing(
        run, f"Telegram의 내 개인 대화로 다음 파일 또는 폴더 목록을 보낼까요?\n{resolved}"
    ):
        raise ValueError("Mac에서 파일 공유가 승인되지 않았어요")
    return resolved


def clipboard():
    board = NSPasteboard.generalPasteboard()
    if "org.nspasteboard.ConcealedType" in (board.types() or []):
        raise ValueError("보호된 클립보드 항목이에요")
    files = board.readObjectsForClasses_options_([NSURL], {"NSPasteboardURLReadingFileURLsOnlyKey": True})
    if files:
        return "FILES", [Path(str(url.path())) for url in files if url.isFileURL()]
    images = board.readObjectsForClasses_options_([NSImage], {})
    if images:
        bitmap = NSBitmapImageRep.imageRepWithData_(images[0].TIFFRepresentation())
        return "IMAGE", bytes(bitmap.representationUsingType_properties_(NSPNGFileType, {}))
    return "TEXT", str(board.stringForType_(NSPasteboardTypeString) or "")


def check_screen_access():
    cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
    cg.CGPreflightScreenCaptureAccess.restype = ctypes.c_bool
    if not cg.CGPreflightScreenCaptureAccess():
        cg.CGRequestScreenCaptureAccess()
        if not cg.CGPreflightScreenCaptureAccess():
            raise PermissionError("시스템 설정 > 개인정보 보호 및 보안 > 화면 및 시스템 오디오 녹음에서 봇의 화면 기록을 허용하세요")


async def stage_text(run, text, seconds):
    script = 'source "$1/lib/secret.sh" && IFS= read -r -d "" value && secret_type_darwin "$value" "$2"'
    rc, _, _ = await run("/bin/bash", "-c", script, "telegram-bot", str(REPO), str(seconds),
                         stdin=text.encode() + b"\0", timeout=8)
    return rc == 0


AGY_WORKSPACE = Path(__file__).resolve().parent / "agy-mac"
AGY_DENY_SETTINGS = json.dumps({
    "permissions": {
        "deny": [
            "command(*)",
            "unsandboxed(*)",
            "read_file(*)",
            "write_file(*)",
            "mcp(*)",
            "read_url(*)",
            "execute_url(*)",
            "download_url(*)",
        ]
    }
})


def agy_command(prompt, session, model):
    argv = [
        "agy", "--output-format", "json", "--agent", "telegram-mac",
        "--disable-slash-commands", "--settings", AGY_DENY_SETTINGS,
    ]
    if session:
        argv += ["--resume", session]
    if model:
        argv += ["--model", model]
    argv.append(f"-p={prompt}")
    return argv
