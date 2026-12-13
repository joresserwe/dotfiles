#!/usr/bin/env python3
from __future__ import annotations
import argparse
import fnmatch
import importlib.util
import json
import os
import re
import shutil
import signal
import sqlite3
import stat
import subprocess
import sys
import tempfile
import time
from datetime import datetime
from pathlib import Path

HOME = Path.home()
DATA_HOME = Path(os.environ.get("XDG_DATA_HOME") or HOME / ".local/share")
STATE_HOME = Path(os.environ.get("XDG_STATE_HOME") or HOME / ".local/state")
DOTFILES = Path(os.environ.get("DOTFILES_PATH") or Path(__file__).resolve().parent.parent)
AGY_APP_DIR = Path(os.environ.get("ANTIGRAVITY_APP_DATA_DIR") or HOME / ".gemini/antigravity-cli")
MAIL_DB = Path(os.environ.get("AGENT_MAIL_DB") or STATE_HOME / "agent-mail/mail.sqlite3")
TAIL_BYTES = 4 * 1024 * 1024
TEXT_LIMIT = 300
FULL_REPLY_LIMIT = 3500
WAKE_LINE = (
    "세션 우편함(agent-mail)에 방금 도착한 Telegram 요청이 있어. "
    "시스템 메시지에 이미 주입됐으면 바로 처리하고, 안 보이면 mail_inbox(또는 agent-mail inbox)로 확인해 처리해줘."
)
SPINNER_CHARS = set("⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏")
AGY_SUBCOMMANDS = {
    "acp", "agent", "agents", "changelog", "conversations", "help", "install",
    "login", "logout", "mcp", "mic-serve", "models", "plugin", "plugins",
    "remote-control", "update", "usage",
}


def claude_dirs() -> list[Path]:
    candidates = []
    if os.environ.get("CLAUDE_CONFIG_DIR"):
        candidates.append(Path(os.environ["CLAUDE_CONFIG_DIR"]).expanduser())
    candidates.extend([DATA_HOME / "claude", HOME / ".claude"])
    out = []
    seen = set()
    for d in candidates:
        key = str(d)
        if key not in seen and d.is_dir():
            seen.add(key)
            out.append(d)
    return out or [HOME / ".claude"]


def codex_dir() -> Path:
    if os.environ.get("CODEX_HOME"):
        return Path(os.environ["CODEX_HOME"]).expanduser()
    if (DATA_HOME / "codex").is_dir():
        return DATA_HOME / "codex"
    return HOME / ".codex"


def _search_path() -> str:
    candidates = [
        str(HOME / ".local/bin"),
        str(DATA_HOME / "pnpm/bin"),
        str(DATA_HOME / "pnpm"),
        str(DATA_HOME / "mise/shims"),
        "/opt/homebrew/bin",
        "/home/linuxbrew/.linuxbrew/bin",
        "/home/linuxbrew/.linuxbrew/sbin",
        "/usr/local/bin",
        *(os.environ.get("PATH") or "").split(os.pathsep),
    ]
    seen: set[str] = set()
    ordered: list[str] = []
    for d in candidates:
        if d and d not in seen:
            seen.add(d)
            ordered.append(d)
    return os.pathsep.join(ordered)


def _tool_env() -> dict[str, str]:
    env = dict(os.environ)
    env["PATH"] = _search_path()
    env.setdefault("XDG_CONFIG_HOME", str(HOME / ".config"))
    env.setdefault("XDG_DATA_HOME", str(DATA_HOME))
    env.setdefault("XDG_STATE_HOME", str(STATE_HOME))
    return env


def find_bin(name: str, extra: tuple[str, ...] = ()) -> str | None:
    found = shutil.which(name, path=_search_path())
    if found:
        return found
    for raw in extra:
        p = Path(raw).expanduser()
        if p.is_file() and os.access(p, os.X_OK):
            return str(p)
    return None


def kitten_bin() -> str | None:
    return find_bin("kitten", (
        "/Applications/kitty.app/Contents/MacOS/kitten",
        "~/Applications/kitty.app/Contents/MacOS/kitten",
    ))


def tmux_bin() -> str | None:
    return find_bin("tmux")


def tail_lines_with_seq(path: Path, size: int = TAIL_BYTES) -> list[tuple[int, dict]]:
    try:
        with path.open("rb") as f:
            f.seek(0, os.SEEK_END)
            end = f.tell()
            start = max(0, end - size)
            f.seek(start)
            data = f.read()
    except OSError:
        return []
    pos = start
    lines = data.splitlines(keepends=True)
    if start > 0 and lines:
        pos += len(lines[0])
        lines = lines[1:]
    out: list[tuple[int, dict]] = []
    for raw in lines:
        pos += len(raw)
        try:
            obj = json.loads(raw)
        except ValueError:
            continue
        if isinstance(obj, dict):
            out.append((pos, obj))
    return out


def tail_lines(path: Path, size: int = TAIL_BYTES) -> list[dict]:
    return [obj for _, obj in tail_lines_with_seq(path, size=size)]


def clip(text: str, limit: int = TEXT_LIMIT) -> str:
    text = re.sub(r"\s+", " ", text or "").strip()
    return text if len(text) <= limit else text[: limit - 1] + "…"


def clip_multiline(text: str, limit: int = FULL_REPLY_LIMIT) -> str:
    text = (text or "").strip()
    return text if len(text) <= limit else text[: limit - 1] + "…"


def display_path(path: str) -> str:
    home = str(HOME)
    return "~" + path[len(home):] if path == home or path.startswith(home + "/") else path


def iso_epoch(ts: str) -> float:
    try:
        return datetime.fromisoformat(ts.replace("Z", "+00:00")).timestamp()
    except (ValueError, AttributeError):
        return 0.0


def process_table() -> tuple[dict[int, dict], dict[int, list[int]]]:
    uid = os.getuid()
    procs: dict[int, dict] = {}
    children: dict[int, list[int]] = {}
    try:
        out = subprocess.check_output(
            ["ps", "-axo", "pid=,ppid=,uid=,tty=,comm=,args="],
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=3,
        )
    except (OSError, subprocess.SubprocessError):
        return procs, children
    for line in out.splitlines():
        parts = line.strip().split(None, 5)
        if len(parts) < 5:
            continue
        try:
            pid, ppid, puid = int(parts[0]), int(parts[1]), int(parts[2])
        except ValueError:
            continue
        if puid != uid:
            continue
        tty, comm = parts[3], parts[4]
        args = parts[5] if len(parts) > 5 else comm
        procs[pid] = {"pid": pid, "ppid": ppid, "tty": tty, "comm": comm, "args": args}
        children.setdefault(ppid, []).append(pid)
    return procs, children


def descendants(root_pid: int, children: dict[int, list[int]]) -> set[int]:
    seen = set()
    stack = [root_pid]
    while stack:
        cur = stack.pop()
        if cur in seen or cur <= 0:
            continue
        seen.add(cur)
        stack.extend(children.get(cur, ()))
    return seen


def darwin_user_temp_dir() -> str:
    if sys.platform != "darwin":
        return ""
    try:
        out = subprocess.check_output(
            ["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"],
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=1.5,
        ).strip()
        return out if out and os.path.isdir(out) else ""
    except (OSError, subprocess.SubprocessError):
        return ""


def discover_kitty_sockets() -> list[str]:
    uris = []
    seen = set()
    env_uri = (os.environ.get("KITTY_LISTEN_ON") or "").strip()
    if env_uri:
        key = env_uri[5:] if env_uri.startswith("unix:") else env_uri
        if not env_uri.startswith("unix:") or os.path.exists(key):
            seen.add(key)
            uris.append(env_uri)
    uid = os.getuid()
    dirs: list[Path] = []
    for raw_dir in (
        os.environ.get("TMPDIR"),
        darwin_user_temp_dir() if not os.environ.get("TMPDIR") else "",
        os.environ.get("XDG_RUNTIME_DIR"),
        "/tmp",
        tempfile.gettempdir(),
    ):
        if raw_dir:
            p = Path(raw_dir)
            if p.is_dir() and p not in dirs:
                dirs.append(p)
    for d in dirs:
        for sock in sorted(d.glob("kitty*"), key=lambda p: p.stat().st_mtime if p.exists() else 0, reverse=True):
            try:
                st = sock.stat()
            except OSError:
                continue
            if st.st_uid == uid and stat.S_ISSOCK(st.st_mode):
                key = str(sock)
                if key not in seen:
                    seen.add(key)
                    uris.append(f"unix:{sock}")
    return uris


def terminal_map(children: dict[int, list[int]]) -> dict[int, dict]:
    mapping: dict[int, dict] = {}
    sockets = discover_kitty_sockets()
    kitten = kitten_bin() if sockets else None
    if kitten:
        for uri in sockets:
            try:
                out = subprocess.check_output(
                    [kitten, "@", "--to", uri, "ls"],
                    stderr=subprocess.DEVNULL,
                    text=True,
                    timeout=2,
                )
                os_windows = json.loads(out)
            except (OSError, subprocess.SubprocessError, ValueError):
                continue
            for osw in os_windows if isinstance(os_windows, list) else []:
                for tab in osw.get("tabs") or []:
                    tab_title = str(tab.get("title") or "")
                    for win in tab.get("windows") or []:
                        wid = str(win.get("id") or "")
                        if not wid:
                            continue
                        uv = win.get("user_vars") or {}
                        info = {
                            "backend": "kitty",
                            "socket": uri,
                            "target": wid,
                            "title": str(win.get("title") or tab_title or ""),
                            "tab_title": tab_title,
                            "cc_state": str(uv.get("cc_state") or ""),
                            "cwd": str(win.get("cwd") or ""),
                        }
                        roots = [int(win.get("pid") or 0)]
                        for fp in win.get("foreground_processes") or []:
                            if fp.get("pid"):
                                roots.append(int(fp["pid"]))
                        for rpid in roots:
                            for dpid in descendants(rpid, children):
                                mapping.setdefault(dpid, info)

    tmux = tmux_bin()
    if tmux:
        try:
            out = subprocess.check_output(
                [tmux, "list-panes", "-a", "-F", "#{pane_id}\t#{pane_pid}\t#{pane_current_path}\t#{@cc_state}\t#{pane_title}"],
                stderr=subprocess.DEVNULL,
                text=True,
                timeout=2,
            )
            for line in out.splitlines():
                parts = line.split("\t")
                if len(parts) < 4 or not parts[0]:
                    continue
                pane_id, pane_pid_s, pane_cwd, cc_state = parts[0], parts[1], parts[2], parts[3]
                pane_title = parts[4] if len(parts) > 4 else ""
                try:
                    pane_pid = int(pane_pid_s)
                except ValueError:
                    continue
                info = {
                    "backend": "tmux",
                    "socket": "",
                    "target": pane_id,
                    "title": pane_title,
                    "tab_title": "",
                    "cc_state": cc_state,
                    "cwd": pane_cwd,
                }
                for dpid in descendants(pane_pid, children):
                    mapping[dpid] = info
        except (OSError, subprocess.SubprocessError):
            pass
    return mapping


def state_from_badge(cc_state: str) -> str:
    low = (cc_state or "").lower()
    if "working" in low or "#1e66f5" in low:
        return "busy"
    if "attention" in low or "#d20f39" in low or low.endswith("!"):
        return "waiting"
    if "done" in low or "#40a02b" in low:
        return "idle"
    return ""


def mail_registry() -> tuple[dict[int, dict], dict[str, dict]]:
    by_pid: dict[int, dict] = {}
    by_native: dict[str, dict] = {}
    if not MAIL_DB.is_file():
        return by_pid, by_native
    try:
        conn = sqlite3.connect(f"file:{MAIL_DB}?mode=ro", uri=True, timeout=2)
        conn.row_factory = sqlite3.Row
        try:
            rows = conn.execute("SELECT * FROM sessions ORDER BY updated_at DESC").fetchall()
        finally:
            conn.close()
    except sqlite3.Error:
        return by_pid, by_native
    for r in rows:
        item = dict(r)
        pid = int(item.get("pid") or 0)
        if pid > 0 and pid not in by_pid:
            by_pid[pid] = item
        nid = (item.get("native_id") or "").strip()
        if nid and nid not in by_native:
            by_native[nid] = item
    return by_pid, by_native


def proc_cwd(pid: int, fallback: str = "") -> str:
    proc_link = Path(f"/proc/{pid}/cwd")
    if proc_link.exists():
        try:
            return os.readlink(proc_link)
        except OSError:
            pass
    try:
        import psutil
        return psutil.Process(pid).cwd()
    except Exception:
        pass
    try:
        out = subprocess.check_output(
            ["lsof", "-a", "-p", str(pid), "-d", "cwd", "-Fn"],
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=1.5,
        )
        for line in out.splitlines():
            if line.startswith("n/"):
                return line[1:]
    except (OSError, subprocess.SubprocessError):
        pass
    return fallback


def proc_start(pid: int) -> str | None:
    try:
        stat_txt = Path(f"/proc/{pid}/stat").read_text()
    except OSError:
        return None
    return stat_txt.rsplit(")", 1)[1].split()[19]


def proc_start_epoch(pid: int) -> float:
    start = proc_start(pid)
    if start is not None:
        try:
            boot = next(
                float(l.split()[1])
                for l in Path("/proc/stat").read_text().splitlines()
                if l.startswith("btime")
            )
            return boot + int(start) / os.sysconf("SC_CLK_TCK")
        except (OSError, StopIteration, ValueError):
            pass
    try:
        import psutil
        return float(psutil.Process(pid).create_time())
    except Exception:
        return 0.0


def live_claude(info: dict, procs: dict[int, dict]) -> bool:
    pid = int(info.get("pid") or 0)
    if pid <= 0:
        return False
    if sys.platform != "darwin" and Path(f"/proc/{pid}/stat").exists():
        return proc_start(pid) == str(info.get("procStart"))
    p = procs.get(pid)
    if not p:
        return False
    hay = f"{p['comm']} {p['args']}".lower()
    if "claude" in hay:
        return True
    try:
        import psutil
        return "claude" in psutil.Process(pid).exe().lower()
    except Exception:
        return False


def tool_summary(name: str, args: dict) -> str:
    for key in ("toolSummary", "description", "CommandLine", "command", "Path", "file_path", "pattern", "url", "prompt"):
        val = args.get(key)
        if isinstance(val, str) and val:
            cleaned = val.strip()
            if len(cleaned) >= 2 and cleaned[0] == '"' and cleaned[-1] == '"':
                cleaned = cleaned[1:-1]
            return f"{name}: {clip(cleaned, 120)}"
    return name


def claude_text(content) -> str:
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "\n".join(c.get("text", "") for c in content if isinstance(c, dict) and c.get("type") == "text")
    return ""


def find_claude_transcript(base_dir: Path, raw_cwd: str, sid: str) -> Path | None:
    if not sid:
        return None
    projects_dir = base_dir / "projects"
    if raw_cwd:
        project = re.sub(r"[^A-Za-z0-9]", "-", raw_cwd)
        direct = projects_dir / project / f"{sid}.jsonl"
        if direct.is_file():
            return direct
    if not projects_dir.is_dir():
        return None
    best: Path | None = None
    best_mtime = -1.0
    try:
        for child in projects_dir.iterdir():
            cand = child / f"{sid}.jsonl"
            if cand.is_file():
                try:
                    mtime = cand.stat().st_mtime
                except OSError:
                    mtime = 0.0
                if mtime > best_mtime:
                    best_mtime = mtime
                    best = cand
    except OSError:
        return None
    return best


def extract_claude_user_text(raw: str) -> str:
    text = (raw or "").strip()
    if not text:
        return ""
    if not text.startswith("<"):
        return text
    if "[세션 우편함 |" not in text:
        return ""
    body = re.sub(r"</system-reminder>\s*$", "", text).strip()
    m = re.search(r"\[Telegram 원격 지시[^\]]*\]\s*\n(.*)", body, re.DOTALL)
    if m:
        extracted = m.group(1)
    else:
        m2 = re.search(r"^- #\d+\s+[^\n]*:\n(.*)", body, re.MULTILINE | re.DOTALL)
        extracted = m2.group(1) if m2 else body
    extracted = re.split(r"\n(?:답장이 필요하면|위 메시지를 확인해)", extracted, maxsplit=1)[0].strip()
    return extracted or "[agent-mail]"


def normalize_claude_status(raw_status: str, term: dict | None) -> str:
    raw_st = (raw_status or "").strip().lower()
    if raw_st in ("busy", "working", "running"):
        return "busy"
    if raw_st in ("waiting", "attention"):
        return "waiting"
    if raw_st in ("idle", "done"):
        return "idle"
    badge = state_from_badge(term.get("cc_state", "")) if term else ""
    return badge or "idle"


def claude_session(info: dict, base_dir: Path, terms: dict[int, dict], mail_pid: dict[int, dict], mail_native: dict[str, dict]) -> dict:
    pid = int(info["pid"])
    sid = str(info["sessionId"])
    raw_cwd = str(info["cwd"])
    tpath = find_claude_transcript(base_dir, raw_cwd, sid)
    entries = tail_lines_with_seq(tpath) if tpath else []
    prompt = reply = activity = model = ""
    user_seq = reply_seq = 0
    for seq, e in entries:
        if e.get("isSidechain") or e.get("isMeta"):
            continue
        msg = e.get("message") or {}
        if e.get("type") == "user":
            text = extract_claude_user_text(claude_text(msg.get("content")))
            if text:
                prompt, reply, activity = text, "", ""
                user_seq = seq
        elif e.get("type") == "assistant":
            model = msg.get("model") or model
            for c in msg.get("content") or []:
                if c.get("type") == "text" and c.get("text", "").strip():
                    reply, activity = c["text"], ""
                    reply_seq = seq
                elif c.get("type") == "tool_use":
                    activity = tool_summary(c.get("name", ""), c.get("input") or {})
    mail = mail_pid.get(pid) or mail_native.get(sid) or {}
    term = terms.get(pid)
    status = normalize_claude_status(str(info.get("status") or ""), term)
    return {
        "id": mail.get("session_id") or f"claude-{pid}",
        "pid": pid,
        "native_id": sid,
        "tool": "claude",
        "name": mail.get("name") or info.get("name") or sid[:8],
        "cwd": display_path(raw_cwd),
        "raw_cwd": raw_cwd,
        "status": status,
        "since": (info.get("statusUpdatedAt") or info.get("updatedAt") or 0) / 1000,
        "started": info.get("startedAt", 0) / 1000,
        "model": model,
        "prompt": clip(prompt),
        "reply": clip(reply),
        "full_reply": clip_multiline(reply),
        "activity": activity,
        "user_seq": user_seq,
        "reply_seq": reply_seq,
        "controllable": bool(term),
        "terminal": term,
    }


def is_probe_path(text: str) -> bool:
    low = (text or "").lower()
    return "claudeprobe" in low or ("codexbar-" in low and "-usage-" in low)


def paths_same(a: str, b: str) -> bool:
    if not a or not b:
        return False
    try:
        return os.path.realpath(os.path.expanduser(a)) == os.path.realpath(os.path.expanduser(b))
    except OSError:
        return os.path.abspath(a) == os.path.abspath(b)


def claude_sessions(
    procs: dict[int, dict],
    terms: dict[int, dict],
    mail_pid: dict[int, dict],
    mail_native: dict[str, dict],
    *,
    only_pid: int | None = None,
) -> list[dict]:
    out = []
    seen_pids = set()
    for base in claude_dirs():
        sess_dir = base / "sessions"
        if not sess_dir.is_dir():
            continue
        files = (
            [sess_dir / f"{only_pid}.json"]
            if only_pid is not None and (sess_dir / f"{only_pid}.json").is_file()
            else sess_dir.glob("*.json")
        )
        for f in files:
            try:
                info = json.loads(f.read_text())
            except (OSError, ValueError):
                continue
            if info.get("kind") != "interactive" or info.get("entrypoint", "cli") != "cli":
                continue
            pid = int(info.get("pid") or 0)
            if (only_pid is not None and pid != only_pid) or pid in seen_pids or not live_claude(info, procs):
                continue
            p = procs.get(pid) or {}
            if pid not in terms and p.get("tty") in ("", "?", "??"):
                continue
            if is_probe_path(str(info.get("cwd") or "")) or is_probe_path(str(info.get("name") or "")):
                continue
            seen_pids.add(pid)
            out.append(claude_session(info, base, terms, mail_pid, mail_native))
    return out


def codex_item_text(content) -> str:
    if isinstance(content, list):
        return "\n".join(c.get("text", "") for c in content if isinstance(c, dict))
    return content if isinstance(content, str) else ""


def thread_names(cdir: Path) -> dict[str, str]:
    names = {}
    for e in tail_lines(cdir / "session_index.jsonl"):
        if e.get("id") and e.get("thread_name"):
            names[e["id"]] = e["thread_name"]
    return names


def open_codex_rollouts(pids: list[int], cdir: Path) -> dict[int, list[Path]]:
    by_pid: dict[int, list[Path]] = {}
    targets = [int(p) for p in pids if int(p or 0) > 0]
    if not targets:
        return by_pid
    sess_root = cdir / "sessions"
    need_lsof: list[int] = []
    for pid in targets:
        fd_dir = Path(f"/proc/{pid}/fd")
        if fd_dir.is_dir():
            try:
                for fd in fd_dir.iterdir():
                    target = os.readlink(fd)
                    tp = Path(target)
                    if target.endswith(".jsonl") and "/sessions/" in target and tp.name.startswith("rollout-"):
                        by_pid.setdefault(pid, []).append(tp)
                continue
            except OSError:
                pass
        try:
            import psutil
            files = psutil.Process(pid).open_files()
            found = [
                Path(f.path)
                for f in files
                if Path(f.path).is_relative_to(sess_root) and Path(f.path).match("rollout-*.jsonl")
            ]
            if found:
                by_pid[pid] = found
                continue
        except Exception:
            pass
        need_lsof.append(pid)

    lsof = find_bin("lsof")
    if need_lsof and lsof:
        try:
            out = subprocess.check_output(
                [lsof, "-p", ",".join(str(p) for p in need_lsof), "-Fn"],
                stderr=subprocess.DEVNULL,
                text=True,
                timeout=2,
            )
            cur_pid = 0
            for line in out.splitlines():
                if line.startswith("p") and line[1:].isdigit():
                    cur_pid = int(line[1:])
                elif cur_pid and line.startswith("n/") and line.endswith(".jsonl"):
                    tp = Path(line[1:])
                    if "/sessions/" in line and tp.name.startswith("rollout-"):
                        by_pid.setdefault(cur_pid, []).append(tp)
        except (OSError, subprocess.SubprocessError):
            pass
    return by_pid


def load_codex_threads(cdir: Path) -> list[dict]:
    dbfile = cdir / "state_5.sqlite"
    if not dbfile.is_file():
        return []
    try:
        db = sqlite3.connect(f"file:{dbfile}?mode=ro", uri=True, timeout=2)
        db.row_factory = sqlite3.Row
        try:
            rows = db.execute(
                "SELECT id, cwd, source, created_at, updated_at, title, rollout_path "
                "FROM threads WHERE source IN ('cli', 'vscode') "
                "ORDER BY updated_at DESC LIMIT 50"
            ).fetchall()
            return [dict(r) for r in rows]
        finally:
            db.close()
    except sqlite3.Error:
        return []


def build_codex_session(
    pid: int,
    rollout: Path | None,
    cdir: Path,
    terms: dict[int, dict],
    mail_pid: dict[int, dict],
    mail_native: dict[str, dict],
    *,
    cwd: str = "",
    started: float = 0.0,
    names: dict[str, str] | None = None,
    thread_title: str = "",
) -> dict:
    raw_cwd = cwd or proc_cwd(pid, (terms.get(pid) or {}).get("cwd", ""))
    started = started or proc_start_epoch(pid)
    term = terms.get(pid)
    thread = "-".join(rollout.stem.split("-")[-5:]) if rollout is not None else ""
    mail = mail_pid.get(pid) or (mail_native.get(thread) if thread else None) or {}
    if mail.get("name"):
        sess_name = mail["name"]
    elif rollout is None:
        sess_name = f"PID {pid}"
    else:
        t_names = thread_names(cdir) if names is None else names
        sess_name = t_names.get(thread) or clip(thread_title, 48) or thread[:8]
    s = {
        "id": mail.get("session_id") or f"codex-{pid}",
        "pid": pid,
        "native_id": thread,
        "tool": "codex",
        "name": sess_name,
        "cwd": display_path(raw_cwd),
        "raw_cwd": raw_cwd,
        "status": "running" if rollout is None else "idle",
        "since": started,
        "started": started,
        "model": "",
        "prompt": clip(thread_title) if thread_title else "",
        "reply": "",
        "full_reply": "",
        "activity": "",
        "user_seq": 0,
        "reply_seq": 0,
        "controllable": bool(term),
        "terminal": term,
    }
    if rollout is None or not rollout.is_file():
        return s
    raw_reply = ""
    for seq, e in tail_lines_with_seq(rollout):
        p = e.get("payload") or {}
        kind = p.get("type", "")
        ts = iso_epoch(e.get("timestamp", ""))
        if e.get("type") == "session_meta" and p.get("cwd"):
            raw_cwd = p["cwd"]
            s["raw_cwd"], s["cwd"] = raw_cwd, display_path(raw_cwd)
        elif e.get("type") == "turn_context":
            s["model"] = p.get("model") or s["model"]
            if p.get("cwd"):
                raw_cwd = p["cwd"]
                s["raw_cwd"], s["cwd"] = raw_cwd, display_path(raw_cwd)
        elif kind == "task_started":
            s["status"], s["since"] = "busy", ts
        elif kind == "task_complete":
            s["status"], s["since"], s["activity"] = "idle", ts, ""
        elif "approval_request" in kind:
            s["status"], s["since"] = "waiting", ts
        elif kind in ("item_started", "item_completed"):
            item = p.get("item") or {}
            t = item.get("type")
            if t == "UserMessage" and kind == "item_completed":
                s["prompt"] = clip(codex_item_text(item.get("content")))
                s["reply"] = raw_reply = ""
                s["user_seq"] = seq
            elif t == "AgentMessage" and kind == "item_completed":
                raw_reply = codex_item_text(item.get("content"))
                s["reply"] = clip(raw_reply)
                s["reply_seq"] = seq
            elif t == "CommandExecution":
                cmd = item.get("command")
                cmd = cmd[-1] if isinstance(cmd, list) and cmd else cmd
                s["activity"] = f"exec: {clip(str(cmd or ''), 120)}"
                if s["status"] == "waiting" and kind == "item_started":
                    s["status"] = "busy"
            elif t == "FileChange":
                s["activity"] = "edit: " + ", ".join(Path(k).name for k in (item.get("changes") or {}))[:120]
    if term and s["status"] == "idle":
        titles = f"{term.get('title') or ''} {term.get('tab_title') or ''}"
        if any(ch in SPINNER_CHARS for ch in titles) and (time.time() - float(s["since"] or 0)) < 180:
            s["status"] = "busy"
    s["full_reply"] = clip_multiline(raw_reply)
    return s


def codex_sessions(
    procs: dict[int, dict],
    terms: dict[int, dict],
    mail_pid: dict[int, dict],
    mail_native: dict[str, dict],
    *,
    all_procs: dict[int, dict] | None = None,
) -> list[dict]:
    cdir = codex_dir()
    skip_sub = {
        "exec", "e", "app-server", "mcp", "mcp-server", "proto", "queue",
        "doctor", "features", "debug", "login", "logout", "completion",
        "sandbox", "review", "cloud", "apply", "archive", "unarchive",
        "delete", "migrate-rollouts", "migrate-nfs-db", "exec-server",
    }
    candidates = []
    for pid, p in procs.items():
        exe = Path(p["comm"]).name
        tokens = p["args"].split()
        first = Path(tokens[0]).name if tokens else exe
        if exe != "codex" and first != "codex":
            continue
        if any(tok in skip_sub or tok in ("-h", "--help", "-V", "--version") for tok in tokens[1:]):
            continue
        if pid not in terms and p["tty"] in ("", "?", "??"):
            continue
        candidates.append((pid, tokens[1:]))
    if not candidates:
        return []

    daemon_pids = []
    for pid, p in (all_procs or procs).items():
        exe = Path(p["comm"]).name
        tokens = p["args"].split()
        first = Path(tokens[0]).name if tokens else exe
        if (exe == "codex" or first == "codex") and "app-server" in tokens[1:]:
            daemon_pids.append(pid)

    open_map = open_codex_rollouts([pid for pid, _ in candidates] + daemon_pids, cdir)
    all_open = {str(rp) for paths in open_map.values() for rp in paths}
    threads = load_codex_threads(cdir)
    used_threads: set[str] = set()
    seen_rollouts: set[Path] = set()
    names: dict[str, str] | None = None
    out = []

    for pid, _argv in candidates:
        cwd = proc_cwd(pid, (terms.get(pid) or {}).get("cwd", ""))
        if is_probe_path(cwd):
            continue
        started = proc_start_epoch(pid)
        chosen: dict | None = None
        rollout: Path | None = None

        direct = open_map.get(pid) or []
        if direct:
            rollout = direct[0]
            for th in threads:
                if th.get("rollout_path") == str(rollout) and th["id"] not in used_threads:
                    chosen = th
                    break

        if rollout is None and all_open:
            open_hits = [
                th for th in threads
                if th["id"] not in used_threads
                and th.get("rollout_path") in all_open
                and (not cwd or paths_same(str(th.get("cwd") or ""), cwd))
            ]
            if open_hits:
                chosen = open_hits[0]
                rollout = Path(chosen["rollout_path"])

        if rollout is None and cwd:
            cwd_hits = [
                th for th in threads
                if th["id"] not in used_threads
                and paths_same(str(th.get("cwd") or ""), cwd)
                and (not started or float(th.get("updated_at") or 0) >= started - 5)
            ]
            if not cwd_hits:
                cwd_hits = [
                    th for th in threads
                    if th["id"] not in used_threads and paths_same(str(th.get("cwd") or ""), cwd)
                ]
            if cwd_hits:
                chosen = cwd_hits[0]
                if chosen.get("rollout_path"):
                    rollout = Path(chosen["rollout_path"])

        if chosen and chosen.get("id"):
            used_threads.add(str(chosen["id"]))
        if rollout is not None:
            if rollout in seen_rollouts:
                continue
            seen_rollouts.add(rollout)
            if names is None:
                names = thread_names(cdir)
        out.append(
            build_codex_session(
                pid,
                rollout,
                cdir,
                terms,
                mail_pid,
                mail_native,
                cwd=cwd,
                started=started,
                names=names,
                thread_title=str((chosen or {}).get("title") or ""),
            )
        )
    return out


def extract_agy_user_request(raw: str) -> str:
    m = re.search(r"<USER_REQUEST>\s*(.*?)\s*</USER_REQUEST>", raw or "", re.DOTALL)
    text = m.group(1) if m else (raw or "")
    return text.strip()


def agy_sessions(procs: dict[int, dict], terms: dict[int, dict], mail_pid: dict[int, dict]) -> list[dict]:
    out = []
    for pid, p in procs.items():
        exe = Path(p["comm"]).name
        tokens = p["args"].split()
        first = Path(tokens[0]).name if tokens else exe
        if exe != "agy" and first != "agy":
            continue
        rest = tokens[1:]
        if any(t in AGY_SUBCOMMANDS for t in rest[:1]):
            continue
        if any(t in ("-p", "--print", "--prompt") or t.startswith(("-p=", "--print=", "--prompt=")) for t in rest):
            continue
        term = terms.get(pid)
        if not term and p["tty"] in ("", "?", "??"):
            continue

        mail = mail_pid.get(pid) or {}
        raw_cwd = mail.get("cwd") or proc_cwd(pid, (term or {}).get("cwd", ""))
        if raw_cwd.startswith(("/private/var/folders/", "/tmp/codexbar")):
            continue
        native_id = (mail.get("native_id") or "").strip()
        started = proc_start_epoch(pid) or float(mail.get("updated_at") or time.time())
        since = float(mail.get("updated_at") or started)
        prompt = reply = full_reply = activity = model = ""
        user_seq = reply_seq = 0
        last_type = ""
        last_has_tools = False

        if native_id:
            tpath = AGY_APP_DIR / "brain" / native_id / ".system_generated/logs/transcript.jsonl"
            entries = tail_lines_with_seq(tpath)
            for seq, e in entries:
                etype = e.get("type") or ""
                last_type = etype
                ts = iso_epoch(e.get("created_at") or "")
                if ts:
                    since = max(since, ts)
                if etype == "USER_INPUT":
                    req = extract_agy_user_request(str(e.get("content") or ""))
                    if req:
                        prompt, reply, full_reply, activity = clip(req), "", "", ""
                        user_seq = seq
                        last_has_tools = False
                elif etype == "PLANNER_RESPONSE":
                    model = str(e.get("model") or model)
                    tcalls = e.get("tool_calls") or []
                    last_has_tools = bool(tcalls)
                    content = str(e.get("content") or "").strip()
                    if content:
                        reply = clip(content)
                        full_reply = clip_multiline(content)
                        reply_seq = seq
                        if not tcalls:
                            activity = ""
                    if tcalls:
                        last_tc = tcalls[-1] if isinstance(tcalls[-1], dict) else {}
                        activity = tool_summary(str(last_tc.get("name") or "tool"), last_tc.get("args") or {})

        badge_state = state_from_badge(term["cc_state"]) if term else ""
        if badge_state:
            status = badge_state
        elif last_type in ("USER_INPUT", "SYSTEM_MESSAGE", "GENERIC") or last_has_tools:
            status = "busy" if (time.time() - since) < 900 else "idle"
        else:
            status = "idle"

        folder = Path(raw_cwd).name if raw_cwd else "agy"
        out.append({
            "id": mail.get("session_id") or f"agy-{pid}",
            "pid": pid,
            "native_id": native_id,
            "tool": "agy",
            "name": mail.get("name") or f"agy-{folder}",
            "cwd": display_path(raw_cwd),
            "raw_cwd": raw_cwd,
            "status": status,
            "since": since,
            "started": started,
            "model": model,
            "prompt": prompt,
            "reply": reply,
            "full_reply": full_reply,
            "activity": activity,
            "user_seq": user_seq,
            "reply_seq": reply_seq,
            "controllable": bool(term),
            "terminal": term,
        })
    return out


def all_sessions() -> list[dict]:
    procs, children = process_table()
    terms = terminal_map(children)
    mail_pid, mail_native = mail_registry()
    sessions = (
        claude_sessions(procs, terms, mail_pid, mail_native)
        + codex_sessions(procs, terms, mail_pid, mail_native)
        + agy_sessions(procs, terms, mail_pid)
    )
    annotate_remote_policy(sessions)
    sessions.sort(key=lambda s: s["since"], reverse=True)
    return sessions


def resolve_session(sessions: list[dict], target: str) -> dict | None:
    raw = (target or "").strip()
    if not raw:
        return None
    low = raw.lower()
    ordered = sorted(
        sessions,
        key=lambda s: (
            0 if s.get("remote_allowed", True) else 1,
            0 if s["status"] == "idle" else 1,
            -s["since"],
        ),
    )
    for s in ordered:
        if raw == s["id"] or (s["native_id"] and raw == s["native_id"]) or raw == str(s["pid"]):
            return s
    for s in ordered:
        if s["name"] and low == s["name"].lower():
            return s
    if ":" in raw:
        tool_part, hint_part = raw.split(":", 1)
        t_low, h_low = tool_part.strip().lower(), hint_part.strip().lower()
        for s in ordered:
            if s["tool"] == t_low and (
                h_low in s["raw_cwd"].lower()
                or h_low in s["name"].lower()
                or (s["native_id"] and h_low == s["native_id"].lower())
            ):
                return s
    for s in ordered:
        if low == s["tool"]:
            return s
    for s in ordered:
        folder = Path(s["raw_cwd"]).name.lower() if s["raw_cwd"] else ""
        if low == folder or low in s["name"].lower() or low in s["raw_cwd"].lower():
            return s
    return None


def ensure_mail_session(s: dict) -> None:
    MAIL_DB.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(MAIL_DB), timeout=5.0, isolation_level=None)
    try:
        conn.execute("PRAGMA journal_mode=WAL")
        conn.execute(
            """
            CREATE TABLE IF NOT EXISTS sessions (
                session_id TEXT PRIMARY KEY,
                agent TEXT NOT NULL,
                name TEXT NOT NULL DEFAULT '',
                cwd TEXT NOT NULL DEFAULT '',
                pid INTEGER NOT NULL DEFAULT 0,
                native_id TEXT NOT NULL DEFAULT '',
                updated_at REAL NOT NULL
            )
            """
        )
        conn.execute(
            """
            INSERT INTO sessions (session_id, agent, name, cwd, pid, native_id, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(session_id) DO UPDATE SET
                agent = excluded.agent,
                name = CASE WHEN sessions.name != '' THEN sessions.name ELSE excluded.name END,
                cwd = CASE WHEN excluded.cwd != '' THEN excluded.cwd ELSE sessions.cwd END,
                pid = excluded.pid,
                native_id = CASE WHEN excluded.native_id != '' THEN excluded.native_id ELSE sessions.native_id END,
                updated_at = excluded.updated_at
            """,
            (s["id"], s["tool"], s["name"], s["raw_cwd"], int(s["pid"]), s["native_id"], time.time()),
        )
    finally:
        conn.close()


def send_to_mailbox(s: dict, message: str) -> dict:
    ensure_mail_session(s)
    body = f"[Telegram 원격 지시 | 대상: {s['name']} ({s['id']})]\n{message.strip()}"
    out = subprocess.check_output(
        [
            sys.executable,
            str(DOTFILES / "bin/agent-mail"),
            "send",
            "--agent",
            "cli",
            "--session",
            "telegram-bot",
            "--name",
            "telegram",
            "--to",
            s["id"],
            body,
        ],
        text=True,
        timeout=5,
        env=_tool_env(),
    )
    return json.loads(out)


def inject_terminal_wake(term: dict) -> bool:
    backend = term.get("backend")
    target = term.get("target") or ""
    if backend == "kitty":
        kitten = kitten_bin()
        socket_uri = term.get("socket") or ""
        if not kitten or not socket_uri or not target:
            return False
        subprocess.run(
            [
                kitten, "@", "--to", socket_uri, "send-text",
                "--match", f"id:{target}", "--bracketed-paste=auto", "--stdin",
            ],
            input=WAKE_LINE,
            text=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=3,
            check=True,
        )
        time.sleep(0.12)
        subprocess.run(
            [kitten, "@", "--to", socket_uri, "send-key", "--match", f"id:{target}", "enter"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=3,
            check=True,
        )
        return True
    if backend == "tmux":
        tmux = tmux_bin()
        if not tmux or not target:
            return False
        subprocess.run(
            [tmux, "send-keys", "-t", target, "-l", WAKE_LINE],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=3,
            check=True,
        )
        time.sleep(0.12)
        subprocess.run(
            [tmux, "send-keys", "-t", target, "Enter"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=3,
            check=True,
        )
        return True
    return False


def cmd_send(target: str, message: str) -> int:
    text = (message or "").strip()
    if not text:
        print(json.dumps({"ok": False, "error": "보낼 메시지가 비어 있어요"}, ensure_ascii=False))
        return 1
    try:
        guard, blocked_paths, blocked_names, workspaces, home = load_workspace_policy()
    except (OSError, subprocess.SubprocessError, ValueError) as exc:
        print(json.dumps({"ok": False, "error": f"워크스페이스 정책을 읽지 못했어요: {exc}"}, ensure_ascii=False))
        return 1
    msg_err = check_remote_instruction(text, guard, blocked_paths, blocked_names, workspaces, home)
    if msg_err:
        print(json.dumps({"ok": False, "error": msg_err}, ensure_ascii=False))
        return 1
    sessions = all_sessions()
    s = resolve_session(sessions, target)
    if s is None:
        print(json.dumps({"ok": False, "reason": "not_found", "error": f"실행 중인 세션을 못 찾았어요: {target}"}, ensure_ascii=False))
        return 1
    raw_cwd = str(s.get("raw_cwd") or "")
    if not s.get("remote_allowed", True) or not is_remote_allowed_cwd(
        raw_cwd, guard, blocked_paths, blocked_names, workspaces, home
    ):
        print(
            json.dumps(
                {
                    "ok": False,
                    "reason": "locked",
                    "error": f"보안 정책상 허용된 워크스페이스 세션에만 원격 지시를 보낼 수 있어요: {s.get('cwd') or target}",
                },
                ensure_ascii=False,
            )
        )
        return 1
    mail_res = send_to_mailbox(s, text)
    term = s.get("terminal")
    if mail_res.get("woken"):
        state = "woken"
    elif not term:
        state = "queued_no_tty"
    elif s["status"] == "waiting":
        state = "queued_waiting"
    elif s["status"] == "busy":
        state = "queued_busy"
    else:
        try:
            state = "woken" if inject_terminal_wake(term) else "queued_no_tty"
        except (OSError, subprocess.SubprocessError):
            state = "queued_no_tty"
    print(json.dumps({"ok": True, "state": state, "mail_id": mail_res.get("id"), "session": s}, ensure_ascii=False))
    return 0


def cmd_wake(target: str) -> int:
    s = resolve_session(all_sessions(), target)
    if s is None:
        print(json.dumps({"ok": False, "error": f"세션을 못 찾았어요: {target}"}, ensure_ascii=False))
        return 1
    term = s.get("terminal")
    if not term:
        print(json.dumps({"ok": True, "state": "no_tty", "session": s}, ensure_ascii=False))
        return 0
    if s["status"] != "idle":
        print(json.dumps({"ok": True, "state": s["status"], "session": s}, ensure_ascii=False))
        return 0
    try:
        woken = inject_terminal_wake(term)
    except (OSError, subprocess.SubprocessError):
        woken = False
    print(json.dumps({"ok": True, "state": "woken" if woken else "failed", "session": s}, ensure_ascii=False))
    return 0


def _target_hint(raw: str, mail_pid: dict[int, dict], mail_native: dict[str, dict]) -> tuple[str | None, int | None]:
    for item in (*mail_pid.values(), *mail_native.values()):
        if raw in (item.get("session_id"), item.get("native_id")):
            pid = int(item.get("pid") or 0)
            tool = str(item.get("agent") or "")
            if pid > 0 and tool in ("claude", "codex", "agy"):
                return tool, pid
    m = re.fullmatch(r"(claude|codex|agy)-(\d+)", raw)
    if m:
        return m.group(1), int(m.group(2))
    if raw.isdigit():
        return None, int(raw)
    return None, None


def get_session(target: str) -> dict | None:
    raw = (target or "").strip()
    if not raw:
        return None
    procs, children = process_table()
    mail_pid, mail_native = mail_registry()
    tool, pid = _target_hint(raw, mail_pid, mail_native)
    terms: dict[int, dict] | None = None
    if pid is not None and pid in procs:
        terms = terminal_map(children)
        sub_procs = {pid: procs[pid]}
        found = []
        if tool in (None, "claude"):
            found.extend(claude_sessions(procs, terms, mail_pid, mail_native, only_pid=pid))
        if tool in (None, "codex"):
            found.extend(codex_sessions(sub_procs, terms, mail_pid, mail_native, all_procs=procs))
        if tool in (None, "agy"):
            found.extend(agy_sessions(sub_procs, terms, mail_pid))
        exact = [
            s for s in found
            if raw == s["id"] or (s["native_id"] and raw == s["native_id"]) or raw == str(s["pid"])
        ]
        if exact:
            annotate_remote_policy(exact)
            return resolve_session(exact, raw)
    if terms is None:
        terms = terminal_map(children)
    sessions = (
        claude_sessions(procs, terms, mail_pid, mail_native)
        + codex_sessions(procs, terms, mail_pid, mail_native)
        + agy_sessions(procs, terms, mail_pid)
    )
    annotate_remote_policy(sessions)
    sessions.sort(key=lambda s: s["since"], reverse=True)
    return resolve_session(sessions, raw)


def _load_guard_module():
    guard_path = Path(__file__).resolve().parent / "agy-guard.py"
    spec = importlib.util.spec_from_file_location("tg_agy_guard", guard_path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _read_env_json() -> dict:
    raw = os.environ.get("TG_ENV", "").strip()
    if not raw:
        env_script = Path(__file__).resolve().parent / "env.sh"
        raw = subprocess.check_output(["/bin/bash", str(env_script)], text=True, timeout=10, env=_tool_env()).strip()
    return json.loads(raw)


def load_workspace_policy() -> tuple[object, list[str], list[str], list[str], str]:
    guard = _load_guard_module()
    env = _read_env_json()
    blocked = env.get("blocked") or {}
    blocked_paths = guard.expand_roots(blocked.get("paths") or [])
    blocked_names = [n.lower() for n in (blocked.get("names") or [])]
    home = env.get("home") or str(HOME)
    raw_ws = env.get("workspaces") or [os.path.join(home, "Workspace")]
    workspaces = guard.expand_roots(raw_ws)
    return guard, blocked_paths, blocked_names, workspaces, home


def infer_win_home(blocked_paths: list[str]) -> str:
    raw = os.environ.get("TG_ENV", "").strip()
    if raw:
        try:
            wh = str(json.loads(raw).get("win_home") or "").strip()
            if wh:
                return os.path.normpath(wh).rstrip("/")
        except ValueError:
            pass
    for bp in blocked_paths:
        m = re.match(r"^(/mnt/[a-zA-Z]/Users/[^/]+)(?:/|$)", bp)
        if m:
            return m.group(1)
    if sys.platform.startswith("linux") and os.environ.get("WSL_DISTRO_NAME"):
        try:
            wh = str(_read_env_json().get("win_home") or "").strip()
            if wh:
                return os.path.normpath(wh).rstrip("/")
        except (OSError, subprocess.SubprocessError, ValueError):
            pass
    return ""


def is_remote_allowed_cwd(
    raw_cwd: str,
    guard,
    blocked_paths: list[str],
    blocked_names: list[str],
    workspaces: list[str],
    home: str,
) -> bool:
    if not raw_cwd:
        return False
    if guard.is_blocked_path(raw_cwd, blocked_paths, blocked_names, home):
        return False
    return bool(guard.is_in_workspaces(raw_cwd, workspaces, home))


def annotate_remote_policy(sessions: list[dict]) -> None:
    try:
        guard, blocked_paths, blocked_names, workspaces, home = load_workspace_policy()
    except (OSError, subprocess.SubprocessError, ValueError):
        for s in sessions:
            s["remote_allowed"] = False
        return
    for s in sessions:
        raw_cwd = str(s.get("raw_cwd") or "")
        if raw_cwd and guard.is_blocked_path(raw_cwd, blocked_paths, blocked_names, home):
            s["prompt"] = ""
            s["reply"] = ""
            s["full_reply"] = ""
            s["remote_allowed"] = False
        else:
            s["remote_allowed"] = is_remote_allowed_cwd(raw_cwd, guard, blocked_paths, blocked_names, workspaces, home)


def check_remote_instruction(
    message: str,
    guard,
    blocked_paths: list[str],
    blocked_names: list[str],
    workspaces: list[str],
    home: str,
) -> str:
    text = (message or "").strip()
    if not text:
        return ""
    if re.search(r"(?i)[\\/]\.dotfiles(?![A-Za-z0-9_-])", text):
        return "보안 정책상 dotfiles 또는 보호된 민감 경로를 대상으로 하는 원격 지시는 전달할 수 없어요"
    dotfiles_in_ws = any((Path(ws) / "dotfiles").exists() or (Path(ws) / ".dotfiles").exists() for ws in workspaces)
    if not dotfiles_in_ws and re.search(r"(?i)(?<![A-Za-z0-9_/-])\.?dotfiles(?![A-Za-z0-9_-])", text):
        return "보안 정책상 dotfiles 또는 보호된 민감 경로를 대상으로 하는 원격 지시는 전달할 수 없어요"

    for raw_tok in re.split(r"[\s'\"`(),;<>]+", text):
        if not raw_tok:
            continue
        norm_tok = raw_tok.replace("$HOME/", f"{home}/")
        m_win = re.match(r"^([A-Za-z]):[\\/]([A-Za-z0-9._/\\@:-]+)", norm_tok)
        if m_win:
            drive_path = f"/mnt/{m_win.group(1).lower()}/{m_win.group(2).replace(chr(92), '/')}"
            if guard.is_blocked_path(drive_path, blocked_paths, blocked_names, home):
                return "보안 정책상 dotfiles 또는 보호된 민감 경로를 대상으로 하는 원격 지시는 전달할 수 없어요"
        m_path = re.match(r"^([~/][A-Za-z0-9._/@:-]+)", norm_tok)
        if m_path:
            cand = m_path.group(1)
            if guard.is_blocked_path(cand, blocked_paths, blocked_names, home):
                return "보안 정책상 dotfiles 또는 보호된 민감 경로를 대상으로 하는 원격 지시는 전달할 수 없어요"
        m_name = re.match(
            r"^(\.env(?:\.[A-Za-z0-9._-]+)?|id_rsa[A-Za-z0-9._-]*|id_ed25519[A-Za-z0-9._-]*|[A-Za-z0-9._-]+\.(?:pem|key|kdbx))",
            norm_tok,
            re.IGNORECASE,
        )
        if m_name and guard.is_blocked_path(m_name.group(1), blocked_paths, blocked_names, home):
            return "보안 정책상 dotfiles 또는 보호된 민감 경로를 대상으로 하는 원격 지시는 전달할 수 없어요"
    return ""


def write_remote_session_settings(tool: str, blocked_paths: list[str], home: str, win_home: str = "") -> Path:
    state_dir = STATE_HOME / "telegram-bot"
    state_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    try:
        os.chmod(state_dir, 0o700)
    except OSError:
        pass

    home_clean = os.path.normpath(home).rstrip("/")
    config_dir = os.path.normpath(os.path.join(home_clean, ".config"))
    gemini_dir = os.path.normpath(os.path.join(home_clean, ".gemini"))
    eff_win = os.path.normpath(win_home).rstrip("/") if win_home else infer_win_home(blocked_paths)
    win_dotfiles = f"{eff_win}/.dotfiles" if eff_win else ""
    win_appdata = f"{eff_win}/AppData" if eff_win else ""

    if tool == "claude":
        out_path = state_dir / "remote-claude-settings.json"
        claude_deny = [
            "Edit(~/.config/**)",
            "Write(~/.config/**)",
            "Edit(~/Library/**)",
            "Write(~/Library/**)",
            "Edit(~/.gemini/**)",
            "Write(~/.gemini/**)",
            "Read(~/.config/telegram-bot/**)",
            "Read(~/.local/state/telegram-bot/**)",
            "Edit(~/.zshrc)",
            "Write(~/.zshrc)",
            "Edit(~/.zshenv)",
            "Write(~/.zshenv)",
            "Edit(~/.zprofile)",
            "Write(~/.zprofile)",
        ]
        if eff_win:
            claude_deny.extend([
                f"Edit({win_dotfiles}/**)",
                f"Write({win_dotfiles}/**)",
                f"Edit({win_appdata}/**)",
                f"Write({win_appdata}/**)",
            ])
        for bp in blocked_paths:
            bp_clean = os.path.normpath(bp).rstrip("/")
            if bp_clean == gemini_dir or bp_clean.startswith(gemini_dir + "/"):
                continue
            for verb in ("Read", "Edit", "Write"):
                rule = f"{verb}({bp_clean}/**)"
                if rule not in claude_deny:
                    claude_deny.append(rule)
        payload = {"permissions": {"deny": claude_deny}}
        out_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
        os.chmod(out_path, 0o600)
        return out_path

    base_perms: dict = {}
    base_file = AGY_APP_DIR / "settings.json"
    if base_file.is_file():
        try:
            base_perms = (json.loads(base_file.read_text(encoding="utf-8")).get("permissions") or {})
        except (OSError, ValueError):
            base_perms = {}

    protected_write_roots = [config_dir, gemini_dir]
    if eff_win:
        protected_write_roots.extend([win_dotfiles, win_appdata])

    filtered_allow: list[str] = []
    for entry in base_perms.get("allow") or []:
        s = str(entry)
        if s == "write_file(*)":
            continue
        if s.startswith("write_file(") and s.endswith(")"):
            inner = os.path.normpath(os.path.expanduser(s[len("write_file("):-1])).rstrip("/")
            if any(inner == r or inner.startswith(r + "/") for r in protected_write_roots):
                continue
        if s not in filtered_allow:
            filtered_allow.append(s)

    deny_set = set(str(x) for x in (base_perms.get("deny") or []))
    deny_set.update({
        f"write_file({config_dir})",
        f"write_file({home_clean}/Library)",
        f"write_file({gemini_dir}/config)",
        f"write_file({AGY_APP_DIR}/settings.json)",
        f"write_file({home_clean}/.zshrc)",
        f"write_file({home_clean}/.zshenv)",
        f"write_file({home_clean}/.zprofile)",
    })
    if eff_win:
        deny_set.add(f"write_file({win_dotfiles})")
        deny_set.add(f"write_file({win_appdata})")
    for bp in blocked_paths:
        bp_clean = os.path.normpath(bp).rstrip("/")
        if bp_clean == gemini_dir or bp_clean.startswith(gemini_dir + "/"):
            continue
        deny_set.add(f"read_file({bp_clean})")
        deny_set.add(f"write_file({bp_clean})")

    out_path = state_dir / "remote-agy-settings.json"
    payload = {
        "permissions": {
            "allow": filtered_allow,
            "ask": list(base_perms.get("ask") or []),
            "deny": sorted(deny_set),
        }
    }
    out_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
    os.chmod(out_path, 0o600)
    return out_path


def resolve_start_directory(
    raw_target: str,
    guard,
    blocked_paths: list[str],
    blocked_names: list[str],
    workspaces: list[str],
    home: str,
) -> tuple[str | None, str]:
    target = (raw_target or "").strip()
    if not target:
        return None, "세션을 열 폴더를 지정해 주세요"

    candidates: list[Path] = []
    if target.startswith(("~", "/", "./", "../")) or target in (".", ".."):
        candidates.append(Path(target).expanduser())
    else:
        seen_real: set[str] = set()
        for ws in workspaces:
            direct = Path(ws) / target
            if direct.is_dir():
                rp = os.path.realpath(str(direct))
                if rp not in seen_real:
                    seen_real.add(rp)
                    candidates.append(direct)
        if not candidates and "/" not in target and "\\" not in target:
            for ws in workspaces:
                ws_path = Path(ws)
                if not ws_path.is_dir():
                    continue
                for child in sorted(ws_path.iterdir()):
                    if not child.is_dir() or child.name.startswith("."):
                        continue
                    nested = child / target
                    if nested.is_dir():
                        rp = os.path.realpath(str(nested))
                        if rp not in seen_real:
                            seen_real.add(rp)
                            candidates.append(nested)
        if len(candidates) > 1:
            shown = ", ".join(display_path(os.path.realpath(str(c))) for c in candidates[:5])
            return None, f"일치하는 폴더가 여러 개예요 ({shown}). 경로를 더 구체적으로 적어 주세요"

    if not candidates:
        return None, f"워크스페이스에서 폴더를 찾지 못했어요: {target}"

    chosen = candidates[0]
    if not chosen.is_dir():
        return None, f"폴더가 존재하지 않아요: {target}"
    resolved = os.path.realpath(str(chosen))
    if guard.is_blocked_path(str(chosen), blocked_paths, blocked_names, home) or guard.is_blocked_path(
        resolved, blocked_paths, blocked_names, home
    ):
        return None, f"보호된 경로에서는 세션을 열 수 없어요: {display_path(resolved)}"
    if not guard.is_in_workspaces(str(chosen), workspaces, home) or not guard.is_in_workspaces(
        resolved, workspaces, home
    ):
        return None, f"허용된 워크스페이스 폴더 안에서만 세션을 열 수 있어요: {display_path(resolved)}"
    return resolved, ""


def launch_terminal_tab(cwd: str, title: str, run_cmd: list[str]) -> dict:
    term_mcp = DOTFILES / "bin/term-mcp"
    tenv = _tool_env()
    base_argv = [
        sys.executable,
        str(term_mcp),
        "run",
        "--target",
        "tab",
        "--cwd",
        cwd,
        "--title",
        title,
        "--",
        *run_cmd,
    ]
    proc = subprocess.run(base_argv, capture_output=True, text=True, timeout=10, env=tenv)
    if proc.returncode == 0:
        return json.loads(proc.stdout)

    err_msg = (proc.stderr or proc.stdout or "").strip()
    if "No active kitty or tmux session detected" in err_msg:
        bootstrapped = False
        if sys.platform == "darwin" and any(
            Path(p).expanduser().is_dir() for p in ("/Applications/kitty.app", "~/Applications/kitty.app")
        ):
            subprocess.run(["/usr/bin/open", "-g", "-a", "kitty"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5)
            kitten = kitten_bin()
            deadline = time.monotonic() + 5.0
            while time.monotonic() < deadline:
                time.sleep(0.25)
                for uri in discover_kitty_sockets():
                    if not kitten:
                        break
                    probe = subprocess.run(
                        [kitten, "@", "--to", uri, "ls"],
                        capture_output=True,
                        text=True,
                        timeout=2,
                        env=tenv,
                    )
                    if probe.returncode == 0 and probe.stdout.strip().startswith("["):
                        bootstrapped = True
                        break
                if bootstrapped:
                    break
        if not bootstrapped:
            tmux = tmux_bin()
            if tmux:
                zsh_exe = find_bin("zsh")
                if zsh_exe:
                    sp = subprocess.run(
                        [
                            zsh_exe,
                            "-lc",
                            'tmux set-environment -g WSL_INTEROP "$WSL_INTEROP" 2>/dev/null || true; '
                            'exec tmux new-session -d -s main -c "$1"',
                            "tg-tmux-boot",
                            cwd,
                        ],
                        capture_output=True,
                        text=True,
                        timeout=5,
                        env=tenv,
                    )
                else:
                    sp = subprocess.run(
                        [tmux, "new-session", "-d", "-s", "main", "-c", cwd],
                        capture_output=True,
                        text=True,
                        timeout=5,
                        env=tenv,
                    )
                bootstrapped = sp.returncode == 0
        if bootstrapped:
            proc2 = subprocess.run(base_argv, capture_output=True, text=True, timeout=10, env=tenv)
            if proc2.returncode == 0:
                return json.loads(proc2.stdout)
            err_msg = (proc2.stderr or proc2.stdout or err_msg).strip()

    raise RuntimeError(err_msg or "터미널 탭을 열지 못했어요")


def cmd_start(tool: str, target_dir: str, message: str) -> int:
    raw_dir = (target_dir or "").strip()
    eff_tool = (tool or "").strip().lower()
    if not eff_tool:
        if ":" in raw_dir and raw_dir.split(":", 1)[0].strip().lower() in ("agy", "claude", "codex"):
            eff_tool, raw_dir = raw_dir.split(":", 1)
            eff_tool, raw_dir = eff_tool.strip().lower(), raw_dir.strip()
        else:
            eff_tool = "agy"
    elif ":" in raw_dir and raw_dir.split(":", 1)[0].strip().lower() == eff_tool:
        raw_dir = raw_dir.split(":", 1)[1].strip()

    if eff_tool not in ("agy", "claude", "codex"):
        print(json.dumps({"ok": False, "error": f"지원하지 않는 에이전트예요: {eff_tool} (agy, claude, codex)"}, ensure_ascii=False))
        return 1
    if not find_bin(eff_tool):
        print(json.dumps({"ok": False, "error": f"{eff_tool} 실행 파일을 찾지 못했어요"}, ensure_ascii=False))
        return 1

    try:
        guard, blocked_paths, blocked_names, workspaces, home = load_workspace_policy()
    except (OSError, subprocess.SubprocessError, ValueError) as exc:
        print(json.dumps({"ok": False, "error": f"워크스페이스 정책을 읽지 못했어요: {exc}"}, ensure_ascii=False))
        return 1

    resolved_cwd, dir_err = resolve_start_directory(raw_dir, guard, blocked_paths, blocked_names, workspaces, home)
    if not resolved_cwd:
        print(json.dumps({"ok": False, "error": dir_err}, ensure_ascii=False))
        return 1

    prompt = (message or "").strip()
    if prompt:
        msg_err = check_remote_instruction(prompt, guard, blocked_paths, blocked_names, workspaces, home)
        if msg_err:
            print(json.dumps({"ok": False, "error": msg_err}, ensure_ascii=False))
            return 1

    zsh_exe = find_bin("zsh") or "/bin/zsh"
    if eff_tool == "agy":
        settings_path = write_remote_session_settings("agy", blocked_paths, home)
        agent_argv = ["agy", "--mode", "auto", "--sandbox", "--settings", str(settings_path), *(["-i", prompt] if prompt else [])]
    elif eff_tool == "claude":
        settings_path = write_remote_session_settings("claude", blocked_paths, home)
        agent_argv = ["claude", "--permission-mode", "auto", "--settings", str(settings_path), *([prompt] if prompt else [])]
    else:
        agent_argv = ["codex", "--sandbox", "workspace-write", "--approve-for-me", *([prompt] if prompt else [])]

    boot_script = (
        'if [[ "$1" == agy ]]; then '
        'shift; '
        'xauth="${XDG_RUNTIME_DIR:-/run/user/$UID}/kiro-clipboard.Xauthority"; '
        'if [[ -n "${WSL_DISTRO_NAME:-}" ]] && { [[ -S /tmp/.X11-unix/X99 && -r "$xauth" ]] || systemctl --user start kiro-clipboard-xvfb.service >/dev/null 2>&1; }; then '
        'DISPLAY=:99 XAUTHORITY="$xauth" command agy "$@"; '
        'else command agy "$@"; fi; '
        'if [[ -n "${TMUX_PANE:-}" && -t 1 ]]; then '
        'sh "${DOTFILES_PATH:-${XDG_CONFIG_HOME:-$HOME/.config}/.dotfiles}/claude/hooks/tmux-status.sh" clear </dev/null; '
        'fi; '
        'else '
        'source "${XDG_CONFIG_HOME:-$HOME/.config}/zsh/.aliases" 2>/dev/null || true; '
        '"$@"; '
        'fi; '
        f'exec "{zsh_exe}" -l'
    )
    run_cmd = [zsh_exe, "-lc", boot_script, "tg-session", *agent_argv]
    before_pids = {s["pid"] for s in all_sessions() if s["tool"] == eff_tool}
    folder = Path(resolved_cwd).name or eff_tool

    try:
        term_info = launch_terminal_tab(resolved_cwd, f"{eff_tool}:{folder}", run_cmd)
    except (OSError, subprocess.SubprocessError, ValueError, RuntimeError) as exc:
        print(json.dumps({"ok": False, "error": str(exc)}, ensure_ascii=False))
        return 1

    win_id = str(term_info.get("window_id") or "")
    matched: dict | None = None
    deadline = time.monotonic() + 8.0
    while time.monotonic() < deadline:
        time.sleep(0.25)
        for s in all_sessions():
            if s["tool"] != eff_tool:
                continue
            s_term = s.get("terminal") or {}
            if win_id and str(s_term.get("target") or "") == win_id:
                matched = s
                break
            if s["pid"] not in before_pids and paths_same(s.get("raw_cwd") or "", resolved_cwd):
                matched = s
                break
        if matched is not None:
            break

    if matched is None:
        print(json.dumps({"ok": False, "error": f"터미널 탭({win_id})은 열었지만 {eff_tool} 프로세스 시작을 확인하지 못했어요"}, ensure_ascii=False))
        return 1

    ensure_mail_session(matched)
    print(json.dumps({"ok": True, "prompted": bool(prompt), "terminal": term_info, "session": matched}, ensure_ascii=False))
    return 0


PROJECT_MARKERS = (
    "package.json",
    "pyproject.toml",
    "Cargo.toml",
    "go.mod",
    "pom.xml",
    "build.gradle",
    "build.gradle.kts",
    ".git",
    "AGENTS.md",
    "CLAUDE.md",
    "wrangler.toml",
    "wrangler.jsonc",
)
NON_PROJECT_SUBDIRS = {
    "node_modules", "dist", "build", "target", "venv", ".venv", "__pycache__",
    "docs", "www", "src", "tests", "test", "public", "assets", "scripts", "tools", "lib", "bin",
}


def list_workspace_projects() -> list[dict]:
    try:
        guard, blocked_paths, blocked_names, workspaces, home = load_workspace_policy()
    except (OSError, subprocess.SubprocessError, ValueError):
        return []
    seen_real: set[str] = set()
    items: list[dict] = []
    for ws in workspaces:
        ws_path = Path(ws)
        if not ws_path.is_dir():
            continue
        try:
            children = sorted(ws_path.iterdir(), key=lambda p: p.name.lower())
        except OSError:
            continue
        for child in children:
            if child.name.startswith(".") or not child.is_dir():
                continue
            rp = os.path.realpath(str(child))
            if rp in seen_real or not is_remote_allowed_cwd(rp, guard, blocked_paths, blocked_names, workspaces, home):
                continue
            seen_real.add(rp)
            items.append({"label": child.name, "target": child.name, "cwd": display_path(rp)})
            try:
                subs = sorted(child.iterdir(), key=lambda p: p.name.lower())
            except OSError:
                continue
            for sub in subs:
                if sub.name.startswith(".") or sub.name.lower() in NON_PROJECT_SUBDIRS or not sub.is_dir():
                    continue
                if not any((sub / marker).exists() for marker in PROJECT_MARKERS):
                    continue
                sub_rp = os.path.realpath(str(sub))
                if sub_rp in seen_real or not is_remote_allowed_cwd(
                    sub_rp, guard, blocked_paths, blocked_names, workspaces, home
                ):
                    continue
                seen_real.add(sub_rp)
                rel = f"{child.name}/{sub.name}"
                items.append({"label": rel, "target": rel, "cwd": display_path(sub_rp)})
    return items


def cmd_projects() -> int:
    print(json.dumps(list_workspace_projects(), ensure_ascii=False))
    return 0


def cmd_resolve(target: str) -> int:
    try:
        guard, blocked_paths, blocked_names, workspaces, home = load_workspace_policy()
    except (OSError, subprocess.SubprocessError, ValueError) as exc:
        print(json.dumps({"ok": False, "error": f"워크스페이스 정책을 읽지 못했어요: {exc}"}, ensure_ascii=False))
        return 1
    s = resolve_session(all_sessions(), target)
    if s is None:
        print(json.dumps({"ok": False, "reason": "not_found", "error": f"실행 중인 세션을 못 찾았어요: {target}"}, ensure_ascii=False))
        return 1
    raw_cwd = str(s.get("raw_cwd") or "")
    if not s.get("remote_allowed", True) or not is_remote_allowed_cwd(
        raw_cwd, guard, blocked_paths, blocked_names, workspaces, home
    ):
        print(
            json.dumps(
                {
                    "ok": False,
                    "reason": "locked",
                    "error": f"보안 정책상 허용된 워크스페이스 세션만 원격으로 연결·종료할 수 있어요: {s.get('cwd') or target}",
                },
                ensure_ascii=False,
            )
        )
        return 1
    print(json.dumps({"ok": True, "session": s}, ensure_ascii=False))
    return 0


def _pid_alive(pid: int) -> bool:
    if pid <= 0:
        return False
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def close_terminal_session(s: dict) -> bool:
    term = s.get("terminal") or {}
    backend = term.get("backend")
    target = str(term.get("target") or "")
    closed_term = False
    if backend == "kitty" and term.get("socket") and target:
        kitten = kitten_bin()
        if kitten:
            proc = subprocess.run(
                [kitten, "@", "--to", str(term["socket"]), "close-window", "--match", f"id:{target}"],
                capture_output=True,
                text=True,
                timeout=4,
            )
            closed_term = proc.returncode == 0
    elif backend == "tmux" and target:
        tmux = tmux_bin()
        if tmux:
            proc = subprocess.run(
                [tmux, "kill-pane", "-t", target],
                capture_output=True,
                text=True,
                timeout=4,
            )
            closed_term = proc.returncode == 0

    pid = int(s.get("pid") or 0)
    if pid > 1 and pid != os.getpid():
        deadline = time.monotonic() + (1.2 if closed_term else 0.1)
        while time.monotonic() < deadline and _pid_alive(pid):
            time.sleep(0.1)
        if _pid_alive(pid):
            try:
                os.kill(pid, signal.SIGTERM)
                closed_term = True
            except OSError:
                pass
    return closed_term or not _pid_alive(pid)


def remove_mail_session(session_id: str) -> None:
    if not session_id or not MAIL_DB.is_file():
        return
    try:
        conn = sqlite3.connect(str(MAIL_DB), timeout=3.0, isolation_level=None)
        try:
            conn.execute("DELETE FROM sessions WHERE session_id = ?", (session_id,))
        finally:
            conn.close()
    except sqlite3.Error:
        pass


def cmd_close(target: str) -> int:
    try:
        guard, blocked_paths, blocked_names, workspaces, home = load_workspace_policy()
    except (OSError, subprocess.SubprocessError, ValueError) as exc:
        print(json.dumps({"ok": False, "error": f"워크스페이스 정책을 읽지 못했어요: {exc}"}, ensure_ascii=False))
        return 1
    s = resolve_session(all_sessions(), target)
    if s is None:
        print(json.dumps({"ok": False, "reason": "not_found", "error": f"실행 중인 세션을 못 찾았어요: {target}"}, ensure_ascii=False))
        return 1
    raw_cwd = str(s.get("raw_cwd") or "")
    if not s.get("remote_allowed", True) or not is_remote_allowed_cwd(
        raw_cwd, guard, blocked_paths, blocked_names, workspaces, home
    ):
        print(
            json.dumps(
                {
                    "ok": False,
                    "reason": "locked",
                    "error": f"보안 정책상 허용된 워크스페이스 세션만 원격으로 닫을 수 있어요: {s.get('cwd') or target}",
                },
                ensure_ascii=False,
            )
        )
        return 1
    if not close_terminal_session(s):
        print(json.dumps({"ok": False, "error": f"세션을 닫지 못했어요: {s['id']}"}, ensure_ascii=False))
        return 1
    remove_mail_session(str(s.get("id") or ""))
    print(json.dumps({"ok": True, "session": s}, ensure_ascii=False))
    return 0


def find_mail_reply(target_sid: str, reply_to_id: int, *, mark_read: bool = True) -> dict | None:
    if reply_to_id <= 0 or not MAIL_DB.is_file():
        return None
    try:
        conn = sqlite3.connect(str(MAIL_DB), timeout=5.0, isolation_level=None)
        conn.row_factory = sqlite3.Row
    except sqlite3.Error:
        return None
    try:
        row = conn.execute(
            """
            SELECT m.id, m.from_session, m.from_name, m.from_agent, m.body, m.created_at
            FROM messages m
            LEFT JOIN receipts r
              ON r.message_id = m.id AND r.session_id = 'telegram-bot'
            WHERE r.message_id IS NULL
              AND m.id > ?
              AND (
                m.to_session = 'telegram-bot'
                OR (m.to_session IS NULL AND lower(COALESCE(m.to_name, '')) = 'telegram')
              )
              AND (m.reply_to = ? OR (? != '' AND m.from_session = ?))
            ORDER BY m.id DESC
            LIMIT 1
            """,
            (reply_to_id, reply_to_id, target_sid, target_sid),
        ).fetchone()
        if not row:
            return None
        item = dict(row)
        if mark_read:
            conn.execute(
                "INSERT OR IGNORE INTO receipts (message_id, session_id, read_at) VALUES (?, 'telegram-bot', ?)",
                (int(item["id"]), time.time()),
            )
        return item
    except sqlite3.Error:
        return None
    finally:
        conn.close()


def cmd_get(target: str, reply_to: int = 0) -> int:
    s = get_session(target)
    sid = str(s["id"]) if s else target
    mail_reply = find_mail_reply(sid, reply_to) if reply_to > 0 else None
    if s is None:
        payload: dict[str, object] = {"ok": False, "reason": "not_found", "error": f"세션을 못 찾았어요: {target}"}
        if mail_reply:
            payload["mail_reply"] = mail_reply
        print(json.dumps(payload, ensure_ascii=False))
        return 1
    payload = {"ok": True, "session": s}
    if mail_reply:
        payload["mail_reply"] = mail_reply
    print(json.dumps(payload, ensure_ascii=False))
    return 0


def main() -> int:
    if len(sys.argv) <= 1 or sys.argv[1] == "list":
        print(json.dumps(all_sessions(), ensure_ascii=False))
        return 0
    parser = argparse.ArgumentParser(prog="sessions.py")
    sub = parser.add_subparsers(dest="cmd", required=True)
    sub.add_parser("list")
    sub.add_parser("projects")
    p_get = sub.add_parser("get")
    p_get.add_argument("target")
    p_get.add_argument("--reply-to", type=int, default=0)
    p_res = sub.add_parser("resolve")
    p_res.add_argument("target")
    p_wake = sub.add_parser("wake")
    p_wake.add_argument("target")
    p_close = sub.add_parser("close")
    p_close.add_argument("target")
    p_send = sub.add_parser("send")
    p_send.add_argument("target")
    p_send.add_argument("-m", "--message", default="")
    p_start = sub.add_parser("start")
    p_start.add_argument("-t", "--tool", default="")
    p_start.add_argument("target_dir")
    p_start.add_argument("-m", "--message", default="")
    args = parser.parse_args()
    if args.cmd == "projects":
        return cmd_projects()
    if args.cmd == "get":
        return cmd_get(args.target, reply_to=args.reply_to)
    if args.cmd == "resolve":
        return cmd_resolve(args.target)
    if args.cmd == "wake":
        return cmd_wake(args.target)
    if args.cmd == "close":
        return cmd_close(args.target)
    if args.cmd == "send":
        msg = args.message if args.message else sys.stdin.read()
        return cmd_send(args.target, msg)
    if args.cmd == "start":
        msg = args.message if args.message else ("" if sys.stdin.isatty() else sys.stdin.read())
        return cmd_start(args.tool, args.target_dir, msg)
    print(json.dumps(all_sessions(), ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
