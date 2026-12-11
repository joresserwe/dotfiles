#!/usr/bin/env python3
import concurrent.futures
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import re
import select
import shutil
import subprocess
import sys
from zoneinfo import ZoneInfo

# On Linux, `--source cli` invokes an interactive PTY probe that hangs without a keychain;
# omitting it reads `$CLAUDE_CONFIG_DIR/.credentials.json` directly.
CLAUDE_SOURCE = "cli" if sys.platform == "darwin" else None

PROVIDER_ORDER = [
    ("antigravity", "Antigravity", "AGY", None, True),
    ("claude", "Claude", "CLD", CLAUDE_SOURCE, True),
    ("codex", "Codex", "CDX", None, True),
    ("kiro", "Kiro", "KRO", None, False),
]

MONTHS = {
    "jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
    "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12,
}
TIME_ONLY_RE = re.compile(r"^(\d{1,2})(?::(\d{2}))?\s*(am|pm)?$", re.I)
DATE_TIME_RE = re.compile(
    r"^([A-Za-z]{3})\s+(\d{1,2})(?:\s+(\d{4}))?\s+(\d{1,2})(?::(\d{2}))?\s*(am|pm)?$",
    re.I,
)
MONTH_DAY_RE = re.compile(r"^(\d{1,2})/(\d{1,2})(?:/(\d{4}))?$")


def iso_utc(dt):
    return dt.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_iso(value):
    if not isinstance(value, str) or not value:
        return None
    try:
        dt = datetime.fromisoformat(value.replace("Z", "+00:00"))
        return dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc)
    except ValueError:
        return None


def resolve_binary():
    home = Path.home()
    xdg_data = Path(os.environ.get("XDG_DATA_HOME") or (home / ".local/share"))
    candidates = [
        home / ".local/bin/codexbar",
        xdg_data / "codexbar/CodexBarCLI",
        Path("/home/linuxbrew/.linuxbrew/bin/codexbar"),
        Path("/opt/homebrew/bin/codexbar"),
        Path("/usr/local/bin/codexbar"),
        Path("/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI"),
    ]
    for path in candidates:
        if path.is_file() and os.access(path, os.X_OK):
            return str(path)
    return shutil.which("codexbar")


def make_environment():
    env = os.environ.copy()
    home = Path.home()
    xdg_data = Path(env.get("XDG_DATA_HOME") or (home / ".local/share"))
    env.setdefault("XDG_DATA_HOME", str(xdg_data))
    env.setdefault("XDG_CONFIG_HOME", str(home / ".config"))
    env.setdefault("XDG_CACHE_HOME", str(home / ".cache"))
    extra_path = f"{home}/.local/bin:/home/linuxbrew/.linuxbrew/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
    env["PATH"] = f"{extra_path}:{env['PATH']}" if env.get("PATH") else extra_path
    if not env.get("CLAUDE_CONFIG_DIR"):
        xdg_claude = xdg_data / "claude"
        env["CLAUDE_CONFIG_DIR"] = str(xdg_claude if xdg_claude.is_dir() else (home / ".claude"))
    if not env.get("CODEX_HOME"):
        xdg_codex = xdg_data / "codex"
        env["CODEX_HOME"] = str(xdg_codex if xdg_codex.is_dir() else (home / ".codex"))
    env.setdefault("NPM_CONFIG_USERCONFIG", str(Path(env["XDG_CONFIG_HOME"]) / "npm/npmrc"))
    env.setdefault("NPM_CONFIG_CACHE", str(Path(env["XDG_CACHE_HOME"]) / "npm"))
    if sys.platform.startswith("linux") and os.path.isfile("/etc/ssl/certs/ca-certificates.crt"):
        env.setdefault("SSL_CERT_FILE", "/etc/ssl/certs/ca-certificates.crt")
        env.setdefault("NODE_EXTRA_CA_CERTS", "/etc/ssl/certs/ca-certificates.crt")
    env["LANG"] = "en_US.UTF-8"
    env["TERM"] = "xterm-256color"
    env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
    return env


def fallback(spec, previous, message):
    pid, name, short = spec[0], spec[1], spec[2]
    prev = previous if isinstance(previous, dict) else {}
    return {
        "id": pid,
        "name": name,
        "short": short,
        "plan": prev.get("plan"),
        "h5": prev.get("h5"),
        "d7": prev.get("d7"),
        "updatedAt": prev.get("updatedAt"),
        "error": message,
        "loading": False,
    }


def _resolve_hour(hour, has_minute, ampm):
    if ampm:
        if hour < 1 or hour > 12:
            return None
        return (0 if hour == 12 else hour) + (12 if ampm.lower() == "pm" else 0)
    if not has_minute or hour > 23:
        return None
    return hour


def parse_reset_description(desc, now_dt):
    if not isinstance(desc, str) or not desc.strip():
        return None
    text = desc.split("·", 1)[0].strip()
    low = text.lower()
    if low.startswith("resets "):
        text = text[7:].strip()
    elif low.startswith("reset "):
        text = text[6:].strip()
    if text.lower().startswith("on "):
        text = text[3:].strip()

    tz = datetime.now().astimezone().tzinfo or timezone.utc
    open_idx = text.rfind("(")
    close_idx = text.rfind(")")
    if 0 <= open_idx < close_idx:
        tz_name = text[open_idx + 1:close_idx].strip()
        try:
            tz = ZoneInfo(tz_name)
        except Exception:
            pass
        text = text[:open_idx].strip()

    text = re.sub(r"(?i)\s+at\s+", " ", text).replace(",", "")
    text = re.sub(r"\s+", " ", text).strip()
    now_local = now_dt.astimezone(tz)

    m = TIME_ONLY_RE.match(text)
    if m:
        hour = _resolve_hour(int(m.group(1)), m.group(2) is not None, m.group(3))
        minute = int(m.group(2) or 0)
        if hour is not None and 0 <= minute < 60:
            candidate = now_local.replace(hour=hour, minute=minute, second=0, microsecond=0)
            if candidate <= now_local:
                candidate += timedelta(days=1)
            return iso_utc(candidate)

    m = DATE_TIME_RE.match(text)
    if m:
        mon = MONTHS.get(m.group(1).lower())
        day = int(m.group(2))
        has_year = m.group(3) is not None
        year = int(m.group(3)) if has_year else now_local.year
        hour = _resolve_hour(int(m.group(4)), m.group(5) is not None, m.group(6))
        minute = int(m.group(5) or 0)
        if mon and hour is not None and 0 <= minute < 60:
            try:
                candidate = datetime(year, mon, day, hour, minute, 0, tzinfo=tz)
            except ValueError:
                return None
            if not has_year and (candidate - now_local).total_seconds() < -86400 * 180:
                try:
                    candidate = candidate.replace(year=year + 1)
                except ValueError:
                    pass
            return iso_utc(candidate)

    m = MONTH_DAY_RE.match(text)
    if m:
        mon = int(m.group(1))
        day = int(m.group(2))
        has_year = m.group(3) is not None
        year = int(m.group(3)) if has_year else now_local.year
        try:
            candidate = datetime(year, mon, day, 0, 0, 0, tzinfo=tz)
        except ValueError:
            return None
        if not has_year and candidate <= now_local:
            try:
                candidate = candidate.replace(year=year + 1)
            except ValueError:
                pass
        return iso_utc(candidate)

    return None


def parse_codexbar_json(raw_text, spec, previous):
    pid, name, short = spec[0], spec[1], spec[2]
    try:
        root = json.loads(raw_text)
    except Exception:
        return None
    if not isinstance(root, list) or not root or not isinstance(root[0], dict):
        return None
    entry = root[0]

    err = entry.get("error")
    if isinstance(err, dict) and isinstance(err.get("message"), str):
        return fallback(spec, previous, err["message"][:90])

    usage = entry.get("usage")
    if not isinstance(usage, dict):
        return None

    now_dt = datetime.now(timezone.utc)
    plan = usage.get("loginMethod") if isinstance(usage.get("loginMethod"), str) else None
    if not plan and isinstance(usage.get("identity"), dict):
        ident_plan = usage["identity"].get("loginMethod")
        if isinstance(ident_plan, str):
            plan = ident_plan
    updated_at = usage.get("updatedAt") if isinstance(usage.get("updatedAt"), str) else iso_utc(now_dt)

    h5 = None
    d7 = None

    def extract_window(d):
        if not isinstance(d, dict):
            return None
        used = d.get("usedPercent")
        if not isinstance(used, (int, float)) or isinstance(used, bool):
            return None
        raw_reset = d.get("resetsAt")
        resets_at = raw_reset if isinstance(raw_reset, str) and raw_reset else parse_reset_description(d.get("resetDescription"), now_dt)
        raw_mins = d.get("windowMinutes")
        mins = int(raw_mins) if isinstance(raw_mins, (int, float)) and not isinstance(raw_mins, bool) else None
        return {
            "usedPercent": round(max(0.0, min(100.0, float(used))), 2),
            "resetsAt": resets_at,
            "windowMinutes": mins,
        }

    def classify(win, hint=""):
        nonlocal h5, d7
        if win is None:
            return
        mins = win.get("windowMinutes") or 0
        low = hint.lower()
        if (0 < mins <= 480) or ("5h" in low) or ("5-hour" in low) or ("session" in low):
            if h5 is None:
                h5 = win
        elif (mins >= 1440) or ("week" in low) or ("7d" in low):
            if d7 is None:
                d7 = win

    primary_win = extract_window(usage.get("primary"))
    secondary_win = extract_window(usage.get("secondary"))

    if pid == "kiro":
        monthly = primary_win or secondary_win
        if monthly is not None:
            if not monthly.get("windowMinutes"):
                monthly = dict(monthly, windowMinutes=43200)
            d7 = monthly
    else:
        extras = usage.get("extraRateWindows")
        if isinstance(extras, list):
            for item in extras:
                if not isinstance(item, dict):
                    continue
                eid = item.get("id") if isinstance(item.get("id"), str) else ""
                title = item.get("title") if isinstance(item.get("title"), str) else ""
                if "scoped" in eid.lower():
                    continue
                classify(extract_window(item.get("window")), f"{eid} {title}")

        classify(primary_win, "primary")
        classify(secondary_win, "secondary")

        if h5 is None and primary_win is not None and d7 is None:
            d7 = primary_win

    def preserve_reset(cur, prev_win):
        if cur is None:
            return None
        if not cur.get("resetsAt") and isinstance(prev_win, dict):
            prev_reset = prev_win.get("resetsAt")
            prev_dt = parse_iso(prev_reset)
            if prev_dt is not None and prev_dt > now_dt:
                cur = dict(cur, resetsAt=prev_reset)
        return cur

    prev_dict = previous if isinstance(previous, dict) else {}
    h5 = preserve_reset(h5, prev_dict.get("h5"))
    d7 = preserve_reset(d7, prev_dict.get("d7"))

    return {
        "id": pid,
        "name": name,
        "short": short,
        "plan": plan,
        "h5": h5,
        "d7": d7,
        "updatedAt": updated_at,
        "error": None,
        "loading": False,
    }


def fetch_provider(binary, env, spec, previous):
    if not binary:
        return fallback(spec, previous, "codexbar CLI not found")
    args = [binary, "usage", "--provider", spec[0], "--format", "json"]
    if spec[3]:
        args.extend(["--source", spec[3]])
    try:
        proc = subprocess.run(
            args,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            env=env,
            stdin=subprocess.DEVNULL,
            timeout=20,
        )
    except subprocess.TimeoutExpired:
        return fallback(spec, previous, "조회 시간 초과")
    except OSError:
        return fallback(spec, previous, "실행 실패")

    parsed = parse_codexbar_json(proc.stdout, spec, previous)
    if parsed is None:
        err_text = (proc.stderr or "").strip()
        short_err = err_text[:80] if err_text else "응답 파싱 실패"
        return fallback(spec, previous, short_err)
    return parsed


def load_stdin_cache():
    if sys.stdin.isatty():
        return {}
    # Read a single newline-delimited JSON line: `wsl.exe` does not half-close
    # stdin on `StandardInput.Close()`, so `stdin.read()` would block until timeout.
    try:
        ready, _, _ = select.select([sys.stdin], [], [], 0.2)
    except Exception:
        ready = [sys.stdin]
    if not ready:
        return {}
    raw = sys.stdin.readline().lstrip("\ufeff").strip()
    if not raw:
        return {}
    try:
        data = json.loads(raw)
    except Exception:
        return {}
    if not isinstance(data, dict) or not isinstance(data.get("providers"), list):
        return {}
    return {
        p["id"]: p
        for p in data["providers"]
        if isinstance(p, dict) and isinstance(p.get("id"), str)
    }


def parse_enabled_arg(argv):
    for i, arg in enumerate(argv):
        if arg == "--providers" and i + 1 < len(argv):
            raw = argv[i + 1]
            return {p.strip() for p in raw.split(",") if p.strip()}
        if arg.startswith("--providers="):
            raw = arg.split("=", 1)[1]
            return {p.strip() for p in raw.split(",") if p.strip()}
    return {spec[0] for spec in PROVIDER_ORDER if spec[4]}


def main():
    enabled_ids = parse_enabled_arg(sys.argv[1:])
    existing = load_stdin_cache()
    active_specs = [spec for spec in PROVIDER_ORDER if spec[0] in enabled_ids]

    results = {}
    for spec in PROVIDER_ORDER:
        if spec[0] not in enabled_ids:
            results[spec[0]] = fallback(spec, existing.get(spec[0]), None)

    if active_specs:
        binary = resolve_binary()
        env = make_environment()
        with concurrent.futures.ThreadPoolExecutor(max_workers=len(active_specs)) as pool:
            futures = {
                pool.submit(fetch_provider, binary, env, spec, existing.get(spec[0])): spec[0]
                for spec in active_specs
            }
            for fut in concurrent.futures.as_completed(futures):
                pid = futures[fut]
                results[pid] = fut.result()

    providers = [results[spec[0]] for spec in PROVIDER_ORDER]
    payload = {
        "providers": providers,
        "lastRefreshAt": iso_utc(datetime.now(timezone.utc)),
    }
    sys.stdout.write(json.dumps(payload, ensure_ascii=False, separators=(",", ":")) + "\n")


if __name__ == "__main__":
    main()
