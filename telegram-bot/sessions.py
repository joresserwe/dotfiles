#!/usr/bin/env python3
from __future__ import annotations
import argparse
import json
import os
import re
import shutil
import sqlite3
import stat
import subprocess
import sys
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


def find_bin(name: str, extra: tuple[str, ...] = ()) -> str | None:
    path_dirs = [
        str(HOME / ".local/bin"),
        "/opt/homebrew/bin",
        "/home/linuxbrew/.linuxbrew/bin",
        "/usr/local/bin",
        *(os.environ.get("PATH") or "").split(os.pathsep),
    ]
    found = shutil.which(name, path=os.pathsep.join(d for d in path_dirs if d))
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


def tail_lines(path: Path, size: int = TAIL_BYTES) -> list[dict]:
    try:
        with path.open("rb") as f:
            f.seek(0, os.SEEK_END)
            end = f.tell()
            f.seek(max(0, end - size))
            data = f.read()
    except OSError:
        return []
    lines = data.split(b"\n")
    if end > size:
        lines = lines[1:]
    out = []
    for line in lines:
        try:
            obj = json.loads(line)
        except ValueError:
            continue
        if isinstance(obj, dict):
            out.append(obj)
    return out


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


def discover_kitty_sockets() -> list[str]:
    uris = []
    seen = set()
    env_uri = (os.environ.get("KITTY_LISTEN_ON") or "").strip()
    if env_uri:
        seen.add(env_uri)
        uris.append(env_uri)
    uid = os.getuid()
    for sock in sorted(Path("/tmp").glob("kitty*"), key=lambda p: p.stat().st_mtime if p.exists() else 0, reverse=True):
        try:
            st = sock.stat()
        except OSError:
            continue
        if st.st_uid == uid and stat.S_ISSOCK(st.st_mode):
            uri = f"unix:{sock}"
            if uri not in seen:
                seen.add(uri)
                uris.append(uri)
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


def claude_session(info: dict, base_dir: Path, terms: dict[int, dict], mail_pid: dict[int, dict], mail_native: dict[str, dict]) -> dict:
    pid = int(info["pid"])
    sid = str(info["sessionId"])
    raw_cwd = str(info["cwd"])
    project = re.sub(r"[^A-Za-z0-9]", "-", raw_cwd)
    entries = tail_lines(base_dir / "projects" / project / f"{sid}.jsonl")
    prompt = reply = activity = model = ""
    user_seq = reply_seq = 0
    for idx, e in enumerate(entries, 1):
        if e.get("isSidechain") or e.get("isMeta"):
            continue
        msg = e.get("message") or {}
        if e.get("type") == "user":
            text = claude_text(msg.get("content")).strip()
            if text and not text.startswith("<"):
                prompt, reply, activity = text, "", ""
                user_seq = idx
        elif e.get("type") == "assistant":
            model = msg.get("model") or model
            for c in msg.get("content") or []:
                if c.get("type") == "text" and c.get("text", "").strip():
                    reply, activity = c["text"], ""
                    reply_seq = idx
                elif c.get("type") == "tool_use":
                    activity = tool_summary(c.get("name", ""), c.get("input") or {})
    mail = mail_pid.get(pid) or mail_native.get(sid) or {}
    term = terms.get(pid)
    status = info.get("status") or (state_from_badge(term["cc_state"]) if term else "") or "idle"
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
    for idx, e in enumerate(tail_lines(rollout), 1):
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
                s["user_seq"] = idx
            elif t == "AgentMessage" and kind == "item_completed":
                raw_reply = codex_item_text(item.get("content"))
                s["reply"] = clip(raw_reply)
                s["reply_seq"] = idx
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
            entries = tail_lines(tpath)
            for idx, e in enumerate(entries, 1):
                etype = e.get("type") or ""
                last_type = etype
                ts = iso_epoch(e.get("created_at") or "")
                if ts:
                    since = max(since, ts)
                if etype == "USER_INPUT":
                    req = extract_agy_user_request(str(e.get("content") or ""))
                    if req:
                        prompt, reply, full_reply, activity = clip(req), "", "", ""
                        user_seq = idx
                        last_has_tools = False
                elif etype == "PLANNER_RESPONSE":
                    model = str(e.get("model") or model)
                    tcalls = e.get("tool_calls") or []
                    last_has_tools = bool(tcalls)
                    content = str(e.get("content") or "").strip()
                    if content:
                        reply = clip(content)
                        full_reply = clip_multiline(content)
                        reply_seq = idx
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
    sessions.sort(key=lambda s: s["since"], reverse=True)
    return sessions


def resolve_session(sessions: list[dict], target: str) -> dict | None:
    raw = (target or "").strip()
    if not raw:
        return None
    low = raw.lower()
    ordered = sorted(sessions, key=lambda s: (0 if s["status"] == "idle" else 1, -s["since"]))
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
    sessions = all_sessions()
    s = resolve_session(sessions, target)
    if s is None:
        print(json.dumps({"ok": False, "error": f"실행 중인 세션을 못 찾았어요: {target}"}, ensure_ascii=False))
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
            return resolve_session(exact, raw)
    if terms is None:
        terms = terminal_map(children)
    sessions = (
        claude_sessions(procs, terms, mail_pid, mail_native)
        + codex_sessions(procs, terms, mail_pid, mail_native)
        + agy_sessions(procs, terms, mail_pid)
    )
    sessions.sort(key=lambda s: s["since"], reverse=True)
    return resolve_session(sessions, raw)


def cmd_get(target: str) -> int:
    s = get_session(target)
    if s is None:
        print(json.dumps({"ok": False, "error": f"세션을 못 찾았어요: {target}"}, ensure_ascii=False))
        return 1
    print(json.dumps({"ok": True, "session": s}, ensure_ascii=False))
    return 0


def main() -> int:
    if len(sys.argv) <= 1 or sys.argv[1] == "list":
        print(json.dumps(all_sessions(), ensure_ascii=False))
        return 0
    parser = argparse.ArgumentParser(prog="sessions.py")
    sub = parser.add_subparsers(dest="cmd", required=True)
    sub.add_parser("list")
    p_get = sub.add_parser("get")
    p_get.add_argument("target")
    p_wake = sub.add_parser("wake")
    p_wake.add_argument("target")
    p_send = sub.add_parser("send")
    p_send.add_argument("target")
    p_send.add_argument("-m", "--message", default="")
    args = parser.parse_args()
    if args.cmd == "get":
        return cmd_get(args.target)
    if args.cmd == "wake":
        return cmd_wake(args.target)
    if args.cmd == "send":
        msg = args.message if args.message else sys.stdin.read()
        return cmd_send(args.target, msg)
    print(json.dumps(all_sessions(), ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
