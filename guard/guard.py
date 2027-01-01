import argparse
import array
import ctypes
import hashlib
import http.client
import ipaddress
import json
import os
import plistlib
import re
import select
import shutil
import socket
import sqlite3
import statistics
import subprocess
import sys
import threading
import time
import urllib.request
from bisect import bisect_left, bisect_right
from pathlib import Path

HOME = Path.home()
DOTFILES = Path(__file__).resolve().parent.parent


def xdg(name, fallback):
    return Path(os.environ.get(name) or HOME / fallback)


STATE = xdg("XDG_STATE_HOME", ".local/state") / "guard"
CONFIG = xdg("XDG_CONFIG_HOME", ".config") / "guard"
LISTS = STATE / "lists"
DB_PATH = STATE / "guard.db"
WATCH_LOG = STATE / "watch.log"
WATCH_LOG_MAX = 5 * 1024 * 1024
ALLOW_FILE = CONFIG / "allow.txt"
CAPTURE_LOG = Path("/var/log/dotfiles-guard/conn.log")
CAPTURE_LABEL = "com.dotfiles.guard-capture"
AGENT_LABEL = "com.dotfiles.guard"
CANARY_DIR = HOME / "Documents" / "aaa-records"
CANARY_MANIFEST = STATE / "canary.json"
BASELINE = STATE / "baseline.json"
TG_NOTIFY = HOME / ".local/bin/tg-notify"

SOURCES = {
    "feodo": ("ip", "https://feodotracker.abuse.ch/downloads/ipblocklist.txt"),
    "tif-ip": ("ip", "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/ips/tif.txt"),
    "et-compromised": ("ip", "https://rules.emergingthreats.net/blockrules/compromised-ips.txt"),
    "ipsum": ("ip", "https://raw.githubusercontent.com/stamparm/ipsum/master/levels/3.txt"),
    "spamhaus-drop": ("cidr", "https://www.spamhaus.org/drop/drop_v4.json"),
    "tif-domain": (
        "domain",
        "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/tif.medium-onlydomains.txt",
    ),
}
LULU_SOURCES = ("feodo", "tif-ip")
LULU_BLOCK_FILE = LISTS / "lulu-block.txt"
LULU_PREFS = Path("/Library/Objective-See/LuLu/preferences.plist")

LISTS_MAX_AGE = 12 * 3600
LISTS_GROUP_SECONDS = 1800
LISTS_RETRY_MIN = 300
LISTS_RETRY_MAX = 2 * 3600
LEARNING_SECONDS = 24 * 3600
CONN_RETENTION = 30 * 86400
ALERT_RETENTION = 180 * 86400
NOTIFY_WINDOW = 600
PENDING_SECONDS = 3
RESOLVER_SECONDS = 10
FLOW_SECONDS = 60
PID_PATH_TTL = 10
NOTIFY_LIMIT = 5

COOLDOWN = {
    "blocklist": 6 * 3600,
    "suspicious-path": 86400,
    "unusual-binary": 30 * 86400,
    "new-binary": 365 * 86400,
    "beacon": 7 * 86400,
    "canary": 3600,
    "capture": 6 * 3600,
    "health": 6 * 3600,
    "startup": 30 * 86400,
    "packages": 7 * 86400,
}
NOTIFY_ALWAYS = {"canary", "health", "startup", "packages"}
DIGEST_INTERVAL = 7 * 86400
DIGEST_HOURS = range(9, 22)
SEVERITY_KO = {"HIGH": "높음", "MEDIUM": "중간", "LOW": "낮음"}
ALERT_KO = {
    "blocklist": ("차단 목록에 있는 주소로 연결했어요",
                  "모르는 프로그램이면 LuLu에서 차단하고 종료하세요. 브라우저라면 방금 연 사이트를 닫으세요."),
    "suspicious-path": ("임시·다운로드 폴더의 프로그램이 네트워크를 썼어요",
                        "직접 실행한 게 아니면 종료하고 파일을 지우세요."),
    "unusual-binary": ("서명 없는 새 프로그램이 네트워크를 썼어요",
                       "설치한 기억이 있는 프로그램이면 넘어가도 돼요."),
    "beacon": ("일정한 간격으로 반복되는 연결이 있어요",
               "아는 프로그램의 동기화인지 확인하세요. 모르는 프로그램이면 LuLu에서 차단하세요."),
    "canary": ("미끼 파일이 바뀌거나 지워졌어요",
               "직접 건드린 게 아니면 랜섬웨어일 수 있어요. Wi-Fi를 끄고 실행 중인 프로그램을 확인하세요."),
    "capture": ("연결 수집이 멈췄어요", "Mac에서 guard status를 실행해 확인하세요."),
    "health": ("보안 도구가 꺼져 있어요",
               "직접 끈 게 아니면 다시 켜고 guard status를 확인하세요."),
    "startup": ("자동 실행 항목이 새로 생기거나 바뀌었어요",
                "방금 설치한 프로그램이면 guard check --accept로 기록하세요. 아니면 그 파일을 확인하세요."),
    "packages": ("악성으로 등록된 패키지가 설치돼 있어요",
                 "그 패키지를 지우고, 이 Mac에 저장된 토큰과 비밀번호를 바꾸세요."),
}
GUIDE_KO = """guard 사용 안내

■ 평소
따로 할 일은 없어요. 수집·분석·목록 갱신은 자동이고, 문제가 생기면 이 채팅으로 알려요.

■ 창이 뜰 때
· LuLu: 새 프로그램이 밖으로 나가려 해요. 방금 한 일과 맞으면 허용, 아니면 차단.
· BlockBlock: 자동 실행 항목이 새로 등록돼요. 방금 설치한 게 있으면 허용, 아니면 차단.
· RansomWhere?: 어떤 프로그램이 파일을 빠르게 암호화해요. 모르는 프로그램이면 종료.

■ 알림이 올 때
· 높음: 바로 확인하세요. 알림 끝의 화살표(→) 줄이 할 일이에요.
· 중간: 급하지 않아요. 아는 프로그램인지만 확인하세요.
· 미끼 파일 알림이 진짜 같으면 Wi-Fi부터 끄세요.

■ 점검 순서 (의심될 때)
1. /guard — 도구가 전부 켜져 있는지
2. /guard report — 최근 알림과 연결이 많은 프로그램
3. /guard check — 자동 실행 항목에 + 표시(새 항목)가 있는지
4. Mac에서 KnockKnock 스캔 — 로그인 항목, 확장
5. 이상 없으면 Mac에서 guard check --accept

■ 감염이 확실할 때
1. Wi-Fi를 끄고 Mac을 초기화해요.
2. 다른 기기에서 Google, GitHub, Cloudflare, Oracle Cloud, Telegram, Bitwarden을 "모든 기기에서 로그아웃"해요.
3. 클라우드 토큰과 SSH 키를 새로 발급하고, 서버에 등록된 옛 키를 지워요.
4. 그다음 install.sh로 복구해요.
초기화는 Mac만 깨끗하게 해요. 2번과 3번을 빼면 훔친 토큰으로 계속 들어올 수 있어요.

■ 프로그램을 설치한 뒤
/guard check 로 새 항목을 확인하고, Mac에서 guard check --accept 로 기록하세요.

■ 정리
Mac에서 mac-care clean — 쓸모없는 자동 실행 항목, 지운 앱의 권한, 캐시를 정리해요.
"""

SUSPICIOUS_PREFIXES = (
    "/tmp/",
    "/private/tmp/",
    "/var/folders/",
    "/private/var/folders/",
    "/Users/Shared/",
    "/Volumes/",
    f"{HOME}/Downloads/",
)
DEV_PREFIXES = (
    "/opt/homebrew/",
    "/usr/local/",
    f"{HOME}/.local/",
    f"{HOME}/.cargo/",
    f"{HOME}/.cache/",
    f"{HOME}/go/",
    f"{HOME}/Library/Caches/",
    f"{HOME}/Library/pnpm/",
)
BROWSER_MARKERS = (
    "Safari",
    "com.apple.WebKit",
    "Google Chrome",
    "Chromium",
    "Comet",
    "Firefox",
    "Arc.app",
    "Brave Browser",
    "Microsoft Edge",
)
TRUSTED_SIGS = ("apple", "appstore", "devid")


def now():
    return time.time()


def stamp(ts):
    return time.strftime("%m-%d %H:%M", time.localtime(ts))


def run(cmd, timeout=30):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired):
        return subprocess.CompletedProcess(cmd, 1, "", "")


def open_db():
    STATE.mkdir(parents=True, exist_ok=True, mode=0o700)
    db = sqlite3.connect(DB_PATH)
    db.execute("PRAGMA journal_mode=WAL")
    db.executescript(
        """
        CREATE TABLE IF NOT EXISTS conn (
            ts REAL, proc TEXT, pid INTEGER, path TEXT, proto TEXT,
            dst TEXT, dport INTEGER, name TEXT);
        CREATE INDEX IF NOT EXISTS conn_ts ON conn(ts);
        CREATE TABLE IF NOT EXISTS alert (ts REAL, sev TEXT, kind TEXT, key TEXT, text TEXT);
        CREATE INDEX IF NOT EXISTS alert_key ON alert(kind, key, ts);
        CREATE TABLE IF NOT EXISTS binary (path TEXT PRIMARY KEY, first_ts REAL, sig TEXT, detail TEXT);
        CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT);
        """
    )
    if not db.execute("SELECT 1 FROM meta WHERE key='created'").fetchone():
        db.execute("INSERT INTO meta VALUES ('created', ?)", (str(now()),))
        db.commit()
    return db


def db_created(db):
    return float(db.execute("SELECT value FROM meta WHERE key='created'").fetchone()[0])


def fetch(url):
    request = urllib.request.Request(url, headers={"User-Agent": "curl/8"})
    with urllib.request.urlopen(request, timeout=60) as response:
        return response.read().decode("utf-8", errors="replace")


def parse_entries(kind, text):
    entries = []
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        try:
            if kind == "ip":
                address = ipaddress.ip_address(line.split()[0])
                if address.is_global:
                    entries.append(str(address))
            elif kind == "cidr":
                network = ipaddress.ip_network(json.loads(line)["cidr"])
                if network.version == 4 and network.is_global:
                    entries.append(str(network))
            else:
                domain = line.lstrip("*.").lower()
                if "." in domain and " " not in domain:
                    entries.append(domain)
        except (ValueError, KeyError, json.JSONDecodeError):
            continue
    return entries


_list_retries = {}


def due_lists():
    current = now()
    ages = {}
    for name in SOURCES:
        if current < _list_retries.get(name, (0, 0))[1]:
            continue
        try:
            ages[name] = current - (LISTS / f"{name}.txt").stat().st_mtime
        except OSError:
            ages[name] = float("inf")
    if not any(age > LISTS_MAX_AGE for age in ages.values()):
        return []
    return [name for name, age in ages.items() if age > LISTS_MAX_AGE - LISTS_GROUP_SECONDS]


def update_lists(quiet=False, names=None):
    LISTS.mkdir(parents=True, exist_ok=True)
    ok = True
    for name in SOURCES if names is None else names:
        kind, url = SOURCES[name]
        target = LISTS / f"{name}.txt"
        try:
            entries = parse_entries(kind, fetch(url))
        except (OSError, http.client.HTTPException) as error:
            entries = []
            reason = str(error) or type(error).__name__
        else:
            reason = "no usable entries"
        if not entries:
            ok = False
            failures = _list_retries.get(name, (0, 0))[0] + 1
            delay = min(LISTS_RETRY_MIN * 2 ** min(failures - 1, 16), LISTS_RETRY_MAX)
            _list_retries[name] = (failures, now() + delay)
            if quiet:
                print(f"{stamp(now())} list {name}: kept the previous copy ({reason}), "
                      f"retry in {delay // 60} min", flush=True)
            else:
                print(f"    !! {name}: kept the previous copy ({reason})")
            continue
        temporary = target.with_suffix(".tmp")
        temporary.write_text("\n".join(entries) + "\n")
        temporary.replace(target)
        recovered = _list_retries.pop(name, None)
        if not quiet:
            print(f"    ok {name}: {len(entries)} entries")
        elif recovered:
            print(f"{stamp(now())} list {name}: updated after {recovered[0]} failed tries", flush=True)
    block = []
    for name in LULU_SOURCES:
        path = LISTS / f"{name}.txt"
        if path.exists():
            block.extend(path.read_text().split())
    if block:
        temporary = LULU_BLOCK_FILE.with_suffix(".tmp")
        temporary.write_text("\n".join(sorted(set(block))) + "\n")
        temporary.replace(LULU_BLOCK_FILE)
    return ok


def lists_age():
    ages = [now() - p.stat().st_mtime for p in LISTS.glob("*.txt") if p != LULU_BLOCK_FILE]
    return max(ages) if len(ages) >= len(SOURCES) else None


def _blob_contains(blob, needle):
    lo, hi = 0, len(blob) - 1
    while hi - lo > 1:
        mid = (lo + hi) // 2
        start = blob.rfind(b"\n", lo, mid + 1) + 1
        end = blob.find(b"\n", start, hi + 1)
        entry = blob[start:end]
        if entry == needle:
            return True
        if entry < needle:
            lo = end
        else:
            hi = start - 1
    return False


class Blocklist:
    def __init__(self):
        self.ips = {}
        self.ips6 = {}
        self.starts = array.array("I")
        self.ends = array.array("I")
        self.range_sources = ()
        self.ranges = []
        self.domains = {}
        self.allow = set()
        self.allow_prefixes = ()
        self.loaded = 0.0

    def stale(self):
        paths = [*LISTS.glob("*.txt"), ALLOW_FILE]
        return any(p.exists() and p.stat().st_mtime > self.loaded for p in paths)

    def load(self):
        self.loaded = now()
        ips, ips6, ranges, domains = {}, {}, [], {}
        for name, (kind, _) in SOURCES.items():
            path = LISTS / f"{name}.txt"
            if not path.exists():
                continue
            if kind == "ip":
                packed4 = []
                for entry in path.read_text(encoding="utf-8", errors="replace").split():
                    if ":" in entry:
                        ips6.setdefault(entry, name)
                    else:
                        try:
                            packed4.append(int.from_bytes(socket.inet_pton(socket.AF_INET, entry), "big"))
                        except OSError:
                            continue
                if packed4:
                    ips[name] = array.array("I", sorted(set(packed4)))
            elif kind == "cidr":
                for entry in path.read_text(encoding="utf-8", errors="replace").split():
                    network = ipaddress.ip_network(entry)
                    if network.version == 4:
                        ranges.append((int(network.network_address), int(network.broadcast_address), name))
            else:
                entries = sorted(set(path.read_bytes().lower().split()))
                if entries:
                    domains[name] = b"\n" + b"\n".join(entries) + b"\n"
        ranges.sort()
        self.ips, self.ips6, self.ranges, self.domains = ips, ips6, ranges, domains
        self.starts = array.array("I", (r[0] for r in ranges))
        self.ends = array.array("I", (r[1] for r in ranges))
        self.range_sources = tuple(r[2] for r in ranges)
        allow = set()
        if ALLOW_FILE.exists():
            allow = {
                line.strip() for line in ALLOW_FILE.read_text(encoding="utf-8", errors="replace").splitlines()
                if line.strip() and not line.startswith("#")
            }
        self.allow = {a.lower() for a in allow if not a.startswith("/")}
        self.allow_prefixes = tuple(a for a in allow if a.startswith("/"))

    def allowed(self, *values):
        for value in values:
            if not value:
                continue
            if value.startswith("/"):
                if value.startswith(self.allow_prefixes):
                    return True
            elif value.lower() in self.allow:
                return True
        return False

    def ip_hit(self, address):
        if ":" in address:
            return self.ips6.get(address)
        try:
            value = int.from_bytes(socket.inet_pton(socket.AF_INET, address), "big")
        except OSError:
            return None
        for name, values in self.ips.items():
            index = bisect_left(values, value)
            if index < len(values) and values[index] == value:
                return name
        if not self.starts:
            return None
        index = bisect_right(self.starts, value) - 1
        if index >= 0 and self.ends[index] >= value:
            return self.range_sources[index]
        return None

    def domain_hit(self, name):
        labels = name.lower().rstrip(".").split(".")
        for index in range(len(labels) - 1):
            candidate = ".".join(labels[index:])
            encoded = candidate.encode("utf-8")
            for source, blob in self.domains.items():
                if _blob_contains(blob, encoded):
                    return source, candidate
        return None


_libproc = ctypes.CDLL("/usr/lib/libproc.dylib") if sys.platform == "darwin" else None


def pid_path(pid):
    if not _libproc or pid <= 0:
        return ""
    buffer = ctypes.create_string_buffer(4096)
    if _libproc.proc_pidpath(pid, buffer, 4096) <= 0:
        return ""
    return buffer.value.decode(errors="replace")


_signatures = {}


def signature(path):
    try:
        status = os.stat(path)
    except OSError:
        return "gone", ""
    key = (path, status.st_mtime_ns, status.st_size)
    if key in _signatures:
        return _signatures[key]
    result = run(["/usr/bin/codesign", "-dv", "--verbose=2", path])
    text = result.stderr
    authorities = re.findall(r"^Authority=(.*)$", text, re.M)
    first = authorities[0] if authorities else ""
    if result.returncode != 0:
        value = ("unsigned" if "not signed" in text else "unknown", "")
    elif "Signature=adhoc" in text:
        value = ("adhoc", "")
    elif first in ("Software Signing", "macOS Software Signing"):
        value = ("apple", "")
    elif first.startswith("Apple Mac OS Application Signing"):
        value = ("appstore", "")
    elif first.startswith("Developer ID Application"):
        value = ("devid", first.split(": ", 1)[-1])
    else:
        value = ("other", first)
    _signatures[key] = value
    return value


def describe_sig(kind, detail):
    return f"{kind} ({detail})" if detail else kind


def ancestry(pid):
    chain = []
    for _ in range(5):
        parts = run(["/bin/ps", "-o", "ppid=,comm=", "-p", str(pid)]).stdout.strip().split(None, 1)
        if len(parts) < 2:
            break
        chain.append(os.path.basename(parts[1]))
        pid = int(parts[0])
        if pid <= 1:
            break
    return " < ".join(chain)


LINE_RE = re.compile(r"^(\d+\.\d+) \((.*?)\) (IP6?) (\S+) > (\S+): (.*)$")
PROC_RE = re.compile(r"(?:^|, )proc (.+?):(\d+)(?=,|$)")
EPROC_RE = re.compile(r"(?:^|, )eproc (.+?):(\d+)(?=,|$)")
DNS_QUERY_RE = re.compile(r"^(\d+)\S* (?:\[[^\]]*\] )?(\w+)\? (\S+?)\.? \(\d+\)")
DNS_REPLY_RE = re.compile(r"^(\d+)\S*(?: [A-Za-z]+\S*)?(?: \[[^\]]*\])? \d+/\d+/\d+ ?(.*) \(\d+\)")


def split_endpoint(endpoint):
    address, _, port = endpoint.rpartition(".")
    try:
        return address, int(port)
    except ValueError:
        return endpoint, 0


def parse_line(line):
    match = LINE_RE.match(line.rstrip("\n"))
    if not match:
        return None
    ts, meta, _, source, target, rest = match.groups()
    fields = [f.strip() for f in meta.split(",")]
    proc = EPROC_RE.search(meta) or PROC_RE.search(meta)
    src, sport = split_endpoint(source)
    dst, dport = split_endpoint(target)
    event = {
        "ts": float(ts),
        "iface": fields[0] if fields else "",
        "proc": proc.group(1) if proc else "",
        "pid": int(proc.group(2)) if proc else 0,
        "out": "in" not in fields,
        "src": src, "sport": sport, "dst": dst, "dport": dport,
    }
    if dport == 53:
        query = DNS_QUERY_RE.match(rest)
        if not query:
            return None
        event.update(kind="dns-query", id=query.group(1), qtype=query.group(2), name=query.group(3).lower())
    elif sport == 53:
        reply = DNS_REPLY_RE.match(rest)
        if not reply:
            return None
        answers = re.findall(r"\b(?:A|AAAA) ([0-9a-fA-F:.]+)(?=,|$)", reply.group(2))
        event.update(kind="dns-reply", id=reply.group(1), answers=answers)
    elif rest.startswith("Flags [S"):
        event["kind"] = "tcp-reply" if "." in rest[7:rest.find("]")] else "tcp"
    else:
        event["kind"] = "quic"
    return event


class Follower:
    def __init__(self, path, state_path):
        self.path = path
        self.state_path = state_path
        self.handle = None
        self.inode = 0
        self.partial = b""
        self.last_data = now()
        self.saved_state = None

    def _open(self):
        try:
            handle = open(self.path, "rb")
        except OSError:
            return False
        status = os.fstat(handle.fileno())
        try:
            saved = json.loads(self.state_path.read_text())
        except (OSError, ValueError):
            saved = None
        if saved is None:
            handle.seek(0, os.SEEK_END)
            self.saved_state = None
        elif saved.get("inode") == status.st_ino and saved.get("pos", 0) <= status.st_size:
            handle.seek(saved["pos"])
            self.saved_state = (saved["inode"], saved["pos"])
        else:
            self.saved_state = (saved.get("inode"), saved.get("pos"))
        self.handle, self.inode, self.partial = handle, status.st_ino, b""
        return True

    @property
    def dirty(self):
        if not self.handle:
            return False
        return (self.inode, self.handle.tell() - len(self.partial)) != self.saved_state

    def save(self):
        if self.handle:
            position = self.handle.tell() - len(self.partial)
            state = (self.inode, position)
            if state != self.saved_state:
                self.state_path.write_text(json.dumps({"inode": self.inode, "pos": position}))
                self.saved_state = state

    def read(self, limit=5000):
        if not self.handle and not self._open():
            return []
        lines = []
        while len(lines) < limit:
            chunk = self.handle.readline()
            if not chunk:
                break
            if not chunk.endswith(b"\n"):
                self.partial += chunk
                break
            lines.append((self.partial + chunk).decode("utf-8", errors="replace"))
            self.partial = b""
        if lines:
            self.last_data = now()
            return lines
        try:
            if os.stat(self.path).st_ino != self.inode:
                self.handle.close()
                self.handle = None
                if self.saved_state != (0, 0):
                    self.state_path.write_text(json.dumps({"inode": 0, "pos": 0}))
                    self.saved_state = (0, 0)
                return self.read(limit)
        except OSError:
            pass
        return lines


WATCH_SCHEDULES = (
    ("canary", 300),
    ("capture", 60),
    ("lists", 300),
    ("health", 300),
    ("digest", 600),
    ("beacon", 900),
    ("startup", 1800),
    ("prune", 3600),
)


class Watcher:
    def __init__(self, db):
        self.db = db
        self.block = Blocklist()
        self.block.load()
        self.follower = Follower(CAPTURE_LOG, STATE / "offset.json")
        self.queries = {}
        self.names = {}
        self.resolvers = {}
        self.pending = {}
        self.flows = {}
        self.paths = {}
        self.pid_paths = {}
        self.binaries = {path for (path,) in db.execute("SELECT path FROM binary")}
        self.canary_mtime = None
        self.canary_manifest = None
        self._kq = None
        self._kq_target = None
        self._kq_rotated = False
        self._canary_watches = {}
        self._canary_fds = {}
        self._canary_watches_dirty = True
        self._canary_event = False
        self.notified = []
        self.suppressed = 0
        self.learning_until = db_created(db) + LEARNING_SECONDS
        self.timers = {}
        self._lists_thread = None
        self.failing = {}
        self.inbox = []

    def due(self, name, interval):
        if now() - self.timers.get(name, 0) < interval:
            return False
        self.timers[name] = now()
        return True

    def alert(self, sev, kind, key, text):
        cooldown = COOLDOWN[kind.split(":")[0]]
        recent = self.db.execute(
            "SELECT 1 FROM alert WHERE kind=? AND key=? AND ts>?", (kind, key, now() - cooldown)
        ).fetchone()
        if recent:
            return
        self.db.execute("INSERT INTO alert VALUES (?,?,?,?,?)", (now(), sev, kind, key, text))
        self.db.commit()
        print(f"{stamp(now())} {sev} {kind} {text}", flush=True)
        if sev == "LOW":
            return
        base = kind.split(":")[0]
        if sev == "MEDIUM" and now() < self.learning_until and base not in NOTIFY_ALWAYS:
            return
        title, advice = ALERT_KO.get(base, (base, ""))
        self.notify(f"guard · {SEVERITY_KO[sev]}", title, text, advice)

    def notify(self, heading, title, detail="", advice=""):
        self.notified = [t for t in self.notified if now() - t < NOTIFY_WINDOW]
        if len(self.notified) >= NOTIFY_LIMIT:
            self.suppressed += 1
            return
        self.notified.append(now())
        script = 'on run argv\ndisplay notification (item 2 of argv) with title (item 1 of argv)\nend run'
        run(["/usr/bin/osascript", "-e", script, heading, f"{title} {detail}"[:240]], timeout=10)
        host = run(["/bin/hostname", "-s"]).stdout.strip()
        lines = [f"🛡 {heading} · {host}", title]
        if detail:
            lines.append(detail)
        if advice:
            lines.append(f"→ {advice}")
        if self.suppressed:
            lines.append(f"(그사이 알림 {self.suppressed}건은 보내지 않았어요. /guard report)")
            self.suppressed = 0
        self.send("\n".join(lines))

    def send(self, text):
        if not TG_NOTIFY.exists():
            return
        sent = run([str(TG_NOTIFY), text], timeout=25)
        if sent.returncode != 0:
            print(f"{stamp(now())} telegram notification failed: {sent.stderr.strip()}", flush=True)

    def resolve_path(self, event):
        pid, proc = event["pid"], event["proc"]
        if pid > 0:
            current = now()
            cached = self.pid_paths.get((pid, proc))
            if cached and current < cached[1]:
                return cached[0]
            path = pid_path(pid)
            if path:
                if len(self.pid_paths) > 4096:
                    self.pid_paths = {k: v for k, v in self.pid_paths.items() if current < v[1]}
                self.pid_paths[(pid, proc)] = (path, current + PID_PATH_TTL)
                self.paths[proc] = path
                return path
        return self.paths.get(proc, "")

    def handle(self, event):
        kind = event["kind"]
        if kind == "dns-query":
            self.queries[(event["src"], event["sport"], event["id"])] = (event["name"], event["ts"])
            return
        if kind == "dns-reply":
            pending = self.queries.pop((event["dst"], event["dport"], event["id"]), None)
            if pending:
                for answer in event["answers"]:
                    self.names[answer] = pending[0]
                    if event["proc"]:
                        self.resolvers[answer] = (event["proc"], event["pid"], event["ts"])
                self.inspect_lookup(event, pending[0])
            return
        if kind == "tcp-reply":
            if event["out"]:
                return
            waiting = self.pending.pop((event["dst"], event["dport"], event["src"], event["sport"]), None)
            if waiting:
                waiting["proc"], waiting["pid"] = event["proc"], event["pid"]
                self.record(waiting)
            return
        if kind == "tcp" and event["out"] and not event["proc"]:
            self.pending[(event["src"], event["sport"], event["dst"], event["dport"])] = event
            return
        self.record(event)

    def flush_pending(self):
        cutoff = now() - PENDING_SECONDS
        for key in [k for k, e in self.pending.items() if e["ts"] < cutoff]:
            self.record(self.pending.pop(key))

    def record(self, event):
        kind = event["kind"]
        peer = event["dst"] if event["out"] else event["src"]
        try:
            address = ipaddress.ip_address(peer.split("%")[0])
        except ValueError:
            return
        if address.is_loopback or address.is_link_local or address.is_multicast:
            return
        if not event["out"]:
            flow = ("in", kind, event["src"], event["sport"], event["dst"], event["dport"])
            repeat = event["ts"] - self.flows.get(flow, 0) < FLOW_SECONDS
            self.flows[flow] = event["ts"]
            if repeat:
                return
            path = self.resolve_path(event)
            name = self.names.get(peer, "")
            self.db.execute(
                "INSERT INTO conn VALUES (?,?,?,?,?,?,?,?)",
                (event["ts"], event["proc"], event["pid"], path, f"{kind}-in", peer, event["dport"], name),
            )
            return
        if not event["proc"]:
            proc, pid, seen = self.resolvers.get(peer, ("", 0, 0))
            if event["ts"] - seen < RESOLVER_SECONDS:
                event["proc"], event["pid"] = proc, pid
        path = self.resolve_path(event)
        name = self.names.get(peer, "")
        db_flow = (
            ("out", kind, path, peer, event["dport"])
            if path
            else ("out-nopath", kind, event["pid"], event["proc"], peer, event["dport"])
        )
        if event["ts"] - self.flows.get(db_flow, 0) >= FLOW_SECONDS:
            self.flows[db_flow] = event["ts"]
            self.db.execute(
                "INSERT INTO conn VALUES (?,?,?,?,?,?,?,?)",
                (event["ts"], event["proc"], event["pid"], path, kind, peer, event["dport"], name),
            )
        if not address.is_global:
            return
        inspect_flow = ("inspect", event["pid"], path, peer, event["dport"]) if path else (
            "inspect", event["pid"], event["proc"], peer, event["dport"]
        )
        if event["ts"] - self.flows.get(inspect_flow, 0) >= FLOW_SECONDS:
            self.flows[inspect_flow] = event["ts"]
            self.inspect(event, path, peer, name)

    def inspect_lookup(self, event, name):
        hit = self.block.domain_hit(name)
        if not hit:
            return
        path = self.resolve_path(event) if event["proc"] else ""
        if self.block.allowed(path, "", name):
            return
        who = path or event["proc"] or "unknown process"
        sev = "LOW" if any(marker in who for marker in BROWSER_MARKERS) else "HIGH"
        chain = ancestry(event["pid"]) if event["pid"] else ""
        self.alert(sev, "blocklist", f"{who}|{hit[1]}",
                   f"lookup of a listed domain ({hit[0]}): {who} -> {name}" + (f" | parents: {chain}" if chain else ""))

    def inspect(self, event, path, peer, name):
        who = path or event["proc"] or "unknown process"
        sig, detail = signature(path) if path else ("gone", "")
        where = f"{name} ({peer})" if name else peer
        base = f"{who} [{describe_sig(sig, detail)}] -> {where}:{event['dport']}"
        if self.block.allowed(path, peer, name):
            return

        listed = self.block.ip_hit(peer)
        matched = peer
        if not listed and name:
            hit = self.block.domain_hit(name)
            if hit:
                listed, matched = hit
        if listed:
            browser = any(marker in who for marker in BROWSER_MARKERS)
            sev = "LOW" if browser else "HIGH"
            chain = ancestry(event["pid"])
            self.alert(sev, "blocklist", f"{who}|{matched}",
                       f"listed destination ({listed}): {base}" + (f" | parents: {chain}" if chain else ""))

        if not path or sig in TRUSTED_SIGS or path in self.binaries:
            return
        known = self.db.execute("SELECT 1 FROM binary WHERE path=?", (path,)).fetchone()
        self.binaries.add(path)
        if known:
            return
        self.db.execute("INSERT OR IGNORE INTO binary VALUES (?,?,?,?)", (path, now(), sig, detail))
        chain = ancestry(event["pid"])
        suffix = f" | parents: {chain}" if chain else ""
        if path.startswith(SUSPICIOUS_PREFIXES):
            self.alert("MEDIUM", "suspicious-path", path,
                       f"network use by a program in a temp/download location: {base}{suffix}")
        elif path.startswith(DEV_PREFIXES):
            self.alert("LOW", "new-binary", path, f"first network use: {base}{suffix}")
        else:
            self.alert("MEDIUM", "unusual-binary", path,
                       f"first network use by a program without a developer signature: {base}{suffix}")

    def check_beacons(self):
        for finding in find_beacons(self.db, 86400):
            if self.block.allowed(finding["path"], finding["target"]):
                continue
            sig, detail = signature(finding["path"]) if finding["path"] else ("gone", "")
            sev = "LOW" if sig in TRUSTED_SIGS else "MEDIUM"
            who = finding["path"] or finding["proc"]
            self.alert(sev, "beacon", f"{who}|{finding['target']}",
                       f"regular connections every ~{finding['interval']:.0f}s ({finding['count']} in "
                       f"{finding['span'] / 3600:.1f}h): {who} [{describe_sig(sig, detail)}] -> "
                       f"{finding['target']}:{finding['dport']}")

    def check_canary(self):
        try:
            mtime = CANARY_MANIFEST.stat().st_mtime_ns
            if mtime != self.canary_mtime or self.canary_manifest is None:
                self.canary_manifest = json.loads(CANARY_MANIFEST.read_text())
                self.canary_mtime = mtime
                self._canary_watches_dirty = True
        except (OSError, ValueError):
            if self.canary_manifest is not None:
                self._canary_watches_dirty = True
            self.canary_manifest = None
            return
        for path, expected in self.canary_manifest.items():
            try:
                status = os.stat(path)
                current = [status.st_size, status.st_mtime_ns, status.st_ino]
            except FileNotFoundError:
                current = None
            except PermissionError:
                self.alert("MEDIUM", "canary", "unreadable",
                           f"decoy files are unreadable by the analyzer: {CANARY_DIR}")
                return
            if current != expected:
                self.alert("HIGH", "canary", path,
                           f"decoy file changed or removed: {path} - possible ransomware, "
                           "disconnect the network and check running programs")
                return

    def check_health(self):
        for key, sev, ok, label, label_ko in health():
            if key in ("capture-log", "analyzer"):
                continue
            if ok:
                if self.failing.pop(key, 0) >= 2:
                    print(f"{stamp(now())} recovered: {label}", flush=True)
                    self.notify("guard · 복구", f"{label_ko} 다시 정상이에요")
                continue
            self.failing[key] = self.failing.get(key, 0) + 1
            if self.failing[key] == 2:
                self.alert(sev, f"health:{key}", key, f"{label} is not running or not set ({label_ko})")

    def check_startup(self):
        for key, value, change, detail in startup_changes() or []:
            state, _, reason = change.partition(": ")
            self.alert("MEDIUM", "startup", f"{key}|{value}",
                       f"{state} startup item: {detail}" + (f" ({reason})" if reason else ""))

    def digest_due(self):
        last = self.db.execute("SELECT value FROM meta WHERE key='digest'").fetchone()
        due = float(last[0]) + DIGEST_INTERVAL if last else self.learning_until
        return now() >= due and time.localtime().tm_hour in DIGEST_HOURS

    def start_digest(self):
        self.db.execute("INSERT OR REPLACE INTO meta VALUES ('digest', ?)", (str(now()),))
        self.db.commit()
        threading.Thread(target=self.digest_job, daemon=True).start()

    def digest_job(self):
        results = scan_packages([])
        if results is not None:
            malicious = [entry for result in results for entry in result["malicious"]]
            self.inbox.append(("packages", malicious))
        self.inbox.append(("digest", None))

    def drain_inbox(self):
        while self.inbox:
            kind, payload = self.inbox.pop(0)
            if kind == "packages":
                self.db.execute("INSERT OR REPLACE INTO meta VALUES ('packages', ?)",
                                (json.dumps({"ts": now(), "malicious": payload}),))
                self.db.commit()
                for entry in payload:
                    self.alert("HIGH", "packages", entry, f"known-malicious package installed: {entry}")
            else:
                self.send(brief(self.db, 7))

    def check_capture(self, slept):
        if slept:
            self.follower.last_data = now()
            return
        if now() - self.follower.last_data > 1800:
            self.alert("MEDIUM", "capture", "stalled",
                       "connection capture has produced nothing for 30 minutes; run: guard status")

    def refresh_lists(self):
        if self._lists_thread and self._lists_thread.is_alive():
            return
        names = due_lists()
        if names:
            self._lists_thread = threading.Thread(
                target=update_lists, kwargs={"quiet": True, "names": names}, daemon=True)
            self._lists_thread.start()

    def prune(self):
        current = now()
        self.db.execute("DELETE FROM conn WHERE ts<?", (current - CONN_RETENTION,))
        self.db.execute("DELETE FROM alert WHERE ts<?", (current - ALERT_RETENTION,))
        self.db.commit()
        cutoff = current - 60
        self.queries = {k: v for k, v in self.queries.items() if v[1] > cutoff}
        self.resolvers = {k: v for k, v in self.resolvers.items() if v[2] > cutoff}
        self.flows = {k: v for k, v in self.flows.items() if v > cutoff}
        self.pid_paths = {k: v for k, v in self.pid_paths.items() if current < v[1]}
        if len(self.names) > 50000:
            self.names = dict(list(self.names.items())[-25000:])
        if len(self.paths) > 4096:
            self.paths = dict(list(self.paths.items())[-2048:])
        if len(_signatures) > 4096:
            for key in list(_signatures)[:-2048]:
                _signatures.pop(key, None)
        try:
            if WATCH_LOG.exists() and WATCH_LOG.stat().st_size > WATCH_LOG_MAX:
                shutil.copyfile(WATCH_LOG, WATCH_LOG.with_name("watch.log.1"))
                os.truncate(WATCH_LOG, 0)
        except OSError:
            pass

    def _use_kqueue(self):
        return hasattr(select, "kqueue") and isinstance(self.follower, Follower)

    def _canary_paths(self):
        files = [Path(p) for p in self.canary_manifest] if self.canary_manifest else canary_files()
        return [CANARY_DIR, CANARY_MANIFEST, *files]

    def _close_canary_watches(self):
        for fd, _ in self._canary_watches.values():
            try:
                os.close(fd)
            except OSError:
                pass
        self._canary_watches.clear()
        self._canary_fds.clear()
        self._canary_watches_dirty = True

    def _sync_canary_watches(self):
        if self._kq is None:
            return
        open_flags = getattr(os, "O_EVTONLY", os.O_RDONLY)
        vnode_fflags = (
            select.KQ_NOTE_WRITE | select.KQ_NOTE_EXTEND
            | select.KQ_NOTE_DELETE | select.KQ_NOTE_RENAME | select.KQ_NOTE_ATTRIB
        )
        desired = {str(path) for path in self._canary_paths()}
        for path in list(self._canary_watches):
            if path not in desired:
                fd, _ = self._canary_watches.pop(path)
                self._canary_fds.pop(fd, None)
                try:
                    os.close(fd)
                except OSError:
                    pass
        changes = []
        opened = []
        for path in desired:
            try:
                status = os.stat(path)
            except OSError:
                old = self._canary_watches.pop(path, None)
                if old is not None:
                    self._canary_fds.pop(old[0], None)
                    try:
                        os.close(old[0])
                    except OSError:
                        pass
                continue
            ident = (status.st_dev, status.st_ino)
            current = self._canary_watches.get(path)
            if current is not None and current[1] == ident:
                continue
            if current is not None:
                self._canary_watches.pop(path, None)
                self._canary_fds.pop(current[0], None)
                try:
                    os.close(current[0])
                except OSError:
                    pass
            try:
                fd = os.open(path, open_flags)
            except OSError:
                continue
            opened.append((path, fd, ident))
            changes.append(select.kevent(
                fd,
                filter=select.KQ_FILTER_VNODE,
                flags=select.KQ_EV_ADD | select.KQ_EV_CLEAR,
                fflags=vnode_fflags,
            ))
        if changes:
            try:
                self._kq.control(changes, 0, 0)
            except OSError:
                for _, fd, _ in opened:
                    try:
                        os.close(fd)
                    except OSError:
                        pass
                return
            for path, fd, ident in opened:
                self._canary_watches[path] = (fd, ident)
                self._canary_fds[fd] = path
        self._canary_watches_dirty = False

    def _idle_timeout(self):
        current = now()
        canary_interval = 300 if self._use_kqueue() else 10
        schedules = [("canary", canary_interval), *WATCH_SCHEDULES[1:]]
        if getattr(self.follower, "dirty", True):
            schedules.append(("offset", 15))
        timeout = min(
            max(0.0, self.timers.get(name, 0) + interval - current)
            for name, interval in schedules
        )
        if self.pending:
            earliest = min(e["ts"] for e in self.pending.values()) + PENDING_SECONDS - current
            timeout = min(timeout, max(0.1, earliest))
        return min(max(timeout, 0.05), 60.0)

    def _wait(self, timeout):
        if not self._use_kqueue():
            time.sleep(min(timeout, 1.0))
            return
        if self._kq is None:
            self._kq = select.kqueue()
            self._canary_watches_dirty = True
        if self._canary_watches_dirty:
            self._sync_canary_watches()
        handle = self.follower.handle
        changes = []
        if handle is not None:
            fd = handle.fileno()
            target = (fd, self.follower.inode)
            if target != self._kq_target:
                changes.append(select.kevent(
                    fd,
                    filter=select.KQ_FILTER_VNODE,
                    flags=select.KQ_EV_ADD | select.KQ_EV_CLEAR,
                    fflags=(select.KQ_NOTE_WRITE | select.KQ_NOTE_EXTEND
                            | select.KQ_NOTE_RENAME | select.KQ_NOTE_DELETE | select.KQ_NOTE_ATTRIB),
                ))
                self._kq_target = target
                self._kq_rotated = False
            wait_for = min(timeout, 1.0) if self._kq_rotated else timeout
        else:
            self._kq_target = None
            wait_for = min(timeout, 1.0)
        try:
            events = self._kq.control(changes, 16, wait_for)
        except OSError:
            self._kq_target = None
            self._close_canary_watches()
            try:
                self._kq.close()
            except OSError:
                pass
            self._kq = None
            time.sleep(min(timeout, 1.0))
            return
        log_fd = handle.fileno() if handle is not None else -1
        for ev in events:
            if ev.ident == log_fd:
                if ev.fflags & (select.KQ_NOTE_RENAME | select.KQ_NOTE_DELETE):
                    self._kq_rotated = True
            elif ev.ident in self._canary_fds:
                self._canary_event = True
                path = self._canary_fds[ev.ident]
                if path in (str(CANARY_DIR), str(CANARY_MANIFEST)):
                    self._canary_watches_dirty = True
                if ev.fflags & (select.KQ_NOTE_DELETE | select.KQ_NOTE_RENAME):
                    self._canary_fds.pop(ev.ident, None)
                    self._canary_watches.pop(path, None)
                    try:
                        os.close(ev.ident)
                    except OSError:
                        pass
                    self._canary_watches_dirty = True

    def run(self):
        last_tick = now()
        while True:
            lines = self.follower.read()
            for line in lines:
                event = parse_line(line)
                if event:
                    self.handle(event)
            self.flush_pending()
            if lines or self.db.in_transaction:
                self.db.commit()
            slept = now() - last_tick > 120
            last_tick = now()
            if getattr(self.follower, "dirty", True) and self.due("offset", 15):
                self.follower.save()
            canary_interval = 300 if self._use_kqueue() else 10
            if self._canary_event or self.due("canary", canary_interval):
                if self._canary_event:
                    self.timers["canary"] = now()
                else:
                    self._canary_watches_dirty = True
                self._canary_event = False
                self.check_canary()
            if self.due("lists", 300):
                self.refresh_lists()
                if self.block.stale():
                    self.block.load()
            if self.due("capture", 60):
                self.check_capture(slept)
            if self.due("health", 300):
                self.check_health()
            if self.due("startup", 1800):
                self.check_startup()
            if self.due("digest", 600) and self.digest_due():
                self.start_digest()
            self.drain_inbox()
            if self.due("beacon", 900):
                self.check_beacons()
            if self.due("prune", 3600):
                self.prune()
            if not lines and not self.inbox:
                self._wait(self._idle_timeout())


def find_beacons(db, window):
    rows = db.execute(
        "SELECT proc, path, dst, dport, name, ts FROM conn "
        "WHERE ts>? AND proto IN ('tcp','quic') ORDER BY ts",
        (now() - window,),
    )
    groups = {}
    for proc, path, dst, dport, name, ts in rows:
        key = (path or proc, name or dst, dport)
        groups.setdefault(key, {"proc": proc, "path": path, "times": []})["times"].append(ts)
    findings = []
    for (_, target, dport), group in groups.items():
        times = [group["times"][0]]
        for ts in group["times"][1:]:
            if ts - times[-1] >= 5:
                times.append(ts)
        if len(times) < 12 or times[-1] - times[0] < 3600:
            continue
        gaps = [b - a for a, b in zip(times, times[1:])]
        median = statistics.median(gaps)
        if not 30 <= median <= 4 * 3600:
            continue
        near = sum(1 for gap in gaps if abs(gap - median) <= 0.2 * median)
        deviation = statistics.median(abs(gap - median) for gap in gaps)
        if near / len(gaps) >= 0.8 and deviation / median <= 0.1:
            findings.append({
                "proc": group["proc"], "path": group["path"], "target": target, "dport": dport,
                "interval": median, "count": len(times), "span": times[-1] - times[0],
            })
    return findings


def cmd_watch(_):
    Watcher(open_db()).run()


def cmd_update_lists(_):
    print("==> Threat lists (download only)")
    ok = update_lists()
    if LULU_BLOCK_FILE.exists():
        print(f"    LuLu block list: {LULU_BLOCK_FILE}")
    return 0 if ok else 1


def canary_files():
    return [
        CANARY_DIR / "accounts-2025.xlsx",
        CANARY_DIR / "contract-signed.pdf",
        CANARY_DIR / "family-photo.jpg",
        CANARY_DIR / "passwords-backup.docx",
    ]


def cmd_init(_):
    STATE.mkdir(parents=True, exist_ok=True, mode=0o700)
    open_db().close()
    CANARY_DIR.mkdir(parents=True, exist_ok=True)
    manifest = {}
    for index, path in enumerate(canary_files()):
        if not path.exists():
            path.write_bytes(os.urandom(40_000 + index * 23_000))
        status = path.stat()
        manifest[str(path)] = [status.st_size, status.st_mtime_ns, status.st_ino]
    run(["/usr/bin/chflags", "hidden", str(CANARY_DIR)])
    CANARY_MANIFEST.write_text(json.dumps(manifest))
    print(f"    ok decoy files: {CANARY_DIR}")
    age = lists_age()
    if age is None or age > LISTS_MAX_AGE:
        cmd_update_lists(None)
    return 0


def launchd_loaded(target):
    return run(["/bin/launchctl", "print", target]).returncode == 0


def mark(ok):
    return "ok" if ok else "!!"


def lulu_prefs():
    try:
        return plistlib.loads(LULU_PREFS.read_bytes())
    except (OSError, ValueError):
        return None


def firewall_on():
    state = run(["/usr/libexec/ApplicationFirewall/socketfilterfw", "--getglobalstate"]).stdout
    return bool(re.search(r"State = [12]", state))


def health():
    processes = run(["/bin/ps", "-axo", "command="]).stdout
    prefs = lulu_prefs() or {}
    try:
        fresh = now() - CAPTURE_LOG.stat().st_mtime < 1800
    except OSError:
        fresh = False
    ages = [now() - (LISTS / f"{name}.txt").stat().st_mtime
            for name in SOURCES if (LISTS / f"{name}.txt").exists()]
    try:
        decoys = all(os.path.exists(path) for path in json.loads(CANARY_MANIFEST.read_text()))
    except (OSError, ValueError):
        decoys = False
    return [
        ("capture", "HIGH", launchd_loaded(f"system/{CAPTURE_LABEL}"), "capture daemon", "연결 수집기"),
        ("capture-log", "MEDIUM", fresh, "capture log is fresh", "수집 로그 갱신"),
        ("analyzer", "HIGH", launchd_loaded(f"gui/{os.getuid()}/{AGENT_LABEL}"), "analyzer", "분석기"),
        ("lulu", "HIGH", "com.objective-see.lulu.extension" in processes and not prefs.get("disabled"),
         "LuLu filtering", "LuLu 필터"),
        ("lulu-list", "MEDIUM",
         bool(prefs.get("useBlockList")) and prefs.get("blockList") == str(LULU_BLOCK_FILE),
         "LuLu block list", "LuLu 차단 리스트"),
        ("blockblock", "HIGH", "/BlockBlock.app/Contents/MacOS/BlockBlock" in processes,
         "BlockBlock", "BlockBlock"),
        ("ransomwhere", "HIGH", "/RansomWhere.app/Contents/MacOS/RansomWhere" in processes,
         "RansomWhere", "RansomWhere?"),
        ("firewall", "MEDIUM", firewall_on(), "macOS firewall", "macOS 방화벽"),
        ("lists", "MEDIUM", len(ages) == len(SOURCES) and max(ages) < 48 * 3600,
         "threat lists are current", "차단 목록 갱신"),
        ("decoys", "MEDIUM", decoys, "decoy files", "미끼 파일"),
    ]


def startup_changes():
    try:
        previous = json.loads(BASELINE.read_text())
    except (OSError, ValueError):
        return None
    changes = []
    for key, value in persistence_snapshot().items():
        if not same_state(previous.get(key), value):
            name, command, signer = persistence_row(key, value)
            changes.append((key, value, change_reason(previous.get(key), value),
                            " ".join(part for part in (name, command, f"[{signer}]" if signer else "") if part)))
    return changes


def brief(db, days):
    since = now() - days * 86400
    host = run(["/bin/hostname", "-s"]).stdout.strip()
    lines = [f"🛡 guard 점검 · {host} · 최근 {days}일"]
    broken = [ko for _, _, ok, _, ko in health() if not ok]
    lines.append("상태: 전부 정상 ✅" if not broken else "상태: ⚠️ " + ", ".join(broken) + " 확인 필요")
    conns = db.execute("SELECT COUNT(*) FROM conn WHERE ts>?", (since,)).fetchone()[0]
    counts = dict(db.execute("SELECT sev, COUNT(*) FROM alert WHERE ts>? GROUP BY sev", (since,)).fetchall())
    lines.append(f"연결 {conns:,}건 · 높음 {counts.get('HIGH', 0)} · 중간 {counts.get('MEDIUM', 0)} "
                 f"· 낮음 {counts.get('LOW', 0)}")
    for sev, kind, text in db.execute(
        "SELECT sev, kind, text FROM alert WHERE ts>? AND sev!='LOW' ORDER BY ts DESC LIMIT 5", (since,)
    ):
        lines.append(f" · [{SEVERITY_KO[sev]}] {ALERT_KO.get(kind.split(':')[0], (kind,))[0]}: {text[:110]}")
    fresh = [Path(path).name for (path,) in db.execute(
        "SELECT path FROM binary WHERE first_ts>? ORDER BY first_ts DESC", (since,))]
    if fresh:
        lines.append(f"처음 본 프로그램 {len(fresh)}개: " + ", ".join(fresh[:6]) + (" …" if len(fresh) > 6 else ""))
    changes = startup_changes()
    if changes is None:
        lines.append("자동 실행 항목: 기준선이 없어요. Mac에서 guard check 후 guard check --accept")
    elif changes:
        lines.append(f"자동 실행 항목: 새로 생기거나 바뀐 것 {len(changes)}개")
        lines.extend(f" · {detail[:110]}" for _, _, _, detail in changes[:5])
        lines.append("   확인했으면 Mac에서 guard check --accept")
    else:
        lines.append("자동 실행 항목: 변화 없음")
    scanned = db.execute("SELECT value FROM meta WHERE key='packages'").fetchone()
    if scanned:
        result = json.loads(scanned[0])
        found = result["malicious"]
        lines.append(f"악성 패키지: {'없음' if not found else ', '.join(found)[:200]} "
                     f"({stamp(result['ts'])} 검사)")
    steps = setup_steps()
    if steps:
        lines.append(f"남은 설정 {len(steps)}개: Mac에서 guard status")
    lines.append("자세히 /guard report · 설명 /guard help")
    return "\n".join(lines)


def cmd_brief(args):
    print(brief(open_db(), args.days))
    return 0


def cmd_guide(_):
    print(GUIDE_KO)
    return 0


def setup_steps():
    steps = []
    prefs = lulu_prefs()
    extensions = run(["/usr/bin/systemextensionsctl", "list"]).stdout
    approved = any("com.objective-see.lulu.extension" in line and "activated enabled" in line
                   for line in extensions.splitlines())
    if prefs is None or not approved:
        steps.append("LuLu: open it, keep the three first-run switches on, then allow the system "
                     "extension and the network filter when macOS asks")
    if prefs is None or not prefs.get("useBlockList") or prefs.get("blockList") != str(LULU_BLOCK_FILE):
        steps.append(f"LuLu: menu bar icon > Settings > Lists > tick Block list and enter {LULU_BLOCK_FILE} "
                     "(not the Add Rule window)")
    if prefs is None or not prefs.get("noVTMode"):
        steps.append("LuLu: Settings > Mode > turn on No VirusTotal mode; alerts send program hashes out otherwise")
    if prefs is not None and prefs.get("disabled"):
        steps.append("LuLu: filtering is switched off; turn it back on from the menu bar icon")
    if not firewall_on():
        steps.append("Firewall: System Settings > Network > Firewall > turn it on, or run install.sh again")
    if not BASELINE.exists():
        steps.append("Full Disk Access: System Settings > Privacy & Security > Full Disk Access > turn on "
                     "BlockBlock, RansomWhere and KnockKnock; RansomWhere cannot watch files without it")
        steps.append("KnockKnock: open it, press Scan and review "
                     "login items, browser extensions and system extensions")
        steps.append("LuLu alerts: allow what matches something you just did; for ssh or curl pick the "
                     "endpoint scope; block when unsure (undo it under Rules)")
        steps.append("guard: run guard check, review the startup items, then guard check --accept; "
                     "that also ends this checklist")
    return steps


def cmd_steps(_):
    for step in setup_steps():
        print(step)
    return 0


def cmd_status(_):
    print("==> Capture")
    loaded = launchd_loaded(f"system/{CAPTURE_LABEL}")
    print(f"    {mark(loaded)} capture daemon {'running' if loaded else 'not loaded'}")
    try:
        age = now() - CAPTURE_LOG.stat().st_mtime
        print(f"    {mark(age < 1800)} last captured connection {age:.0f}s ago")
    except OSError:
        print("    !! capture log missing or unreadable")
    agent = launchd_loaded(f"gui/{os.getuid()}/{AGENT_LABEL}")
    print(f"    {mark(agent)} analyzer {'running' if agent else 'not loaded'}")

    print("==> Threat lists")
    for name in SOURCES:
        path = LISTS / f"{name}.txt"
        if path.exists():
            count = sum(1 for _ in path.open())
            hours = (now() - path.stat().st_mtime) / 3600
            print(f"    {mark(hours < 48)} {name}: {count} entries, {hours:.0f}h old")
        else:
            print(f"    !! {name}: missing")

    print("==> Tools")
    for app in ("LuLu", "BlockBlock Helper", "RansomWhere Helper", "KnockKnock"):
        print(f"    {mark(Path(f'/Applications/{app}.app').exists())} {app}")
    protected = firewall_on()
    print(f"    {mark(protected)} macOS firewall {'on' if protected else 'off'}")

    print("==> LuLu settings")
    prefs = lulu_prefs()
    if prefs is None:
        print("    !! not set up yet")
    else:
        active = not prefs.get("disabled")
        print(f"    {mark(active)} filtering {'on' if active else 'switched off'}")
        listed = bool(prefs.get("useBlockList")) and prefs.get("blockList") == str(LULU_BLOCK_FILE)
        print(f"    {mark(listed)} block list {'uses the guard list' if listed else 'not set'}")
        private = bool(prefs.get("noVTMode"))
        print(f"    {mark(private)} VirusTotal lookups {'off' if private else 'on'}")

    print("==> Decoy files")
    try:
        manifest = json.loads(CANARY_MANIFEST.read_text())
        intact = all(os.path.exists(path) for path in manifest)
        print(f"    {mark(intact)} {len(manifest)} files in {CANARY_DIR}")
    except (OSError, ValueError):
        print("    !! not set up (run: guard init)")

    if DB_PATH.exists():
        db = open_db()
        since = now() - 86400
        conns = db.execute("SELECT COUNT(*) FROM conn WHERE ts>?", (since,)).fetchone()[0]
        print("==> Last 24h")
        print(f"    {conns} connections recorded")
        for sev, count in db.execute(
            "SELECT sev, COUNT(*) FROM alert WHERE ts>? GROUP BY sev ORDER BY sev", (since,)
        ):
            print(f"    {count} {sev} alerts")
        remaining = db_created(db) + LEARNING_SECONDS - now()
        if remaining > 0:
            print(f"    learning period: {remaining / 3600:.0f}h left (only HIGH alerts notify)")
    steps = setup_steps()
    if steps:
        print(f"==> Left for you to do ({len(steps)})")
        for step in steps:
            print(f"    !! {step}")
    return 0


def cmd_report(args):
    db = open_db()
    since = now() - args.days * 86400
    print(f"==> Alerts, last {args.days} day(s)")
    rows = db.execute(
        "SELECT ts, sev, kind, text FROM alert WHERE ts>? ORDER BY "
        "CASE sev WHEN 'HIGH' THEN 0 WHEN 'MEDIUM' THEN 1 ELSE 2 END, ts DESC", (since,)
    ).fetchall()
    shown = [r for r in rows if args.all or r[1] != "LOW"]
    for ts, sev, kind, text in shown:
        print(f"    {stamp(ts)} {sev:<6} {kind:<15} {text}")
    hidden = len(rows) - len(shown)
    if not shown:
        print("    none")
    if hidden:
        print(f"    ({hidden} LOW entries hidden; add --all)")

    print("==> Programs by connections, last 24h")
    for who, count, peers in db.execute(
        "SELECT COALESCE(NULLIF(path,''), proc), COUNT(*), COUNT(DISTINCT dst) FROM conn "
        "WHERE ts>? AND proto IN ('tcp','quic') GROUP BY 1 ORDER BY 2 DESC LIMIT ?",
        (now() - 86400, args.top),
    ):
        print(f"    {count:>6} conns {peers:>5} hosts  {who}")

    print("==> Regular-interval connections, last 24h")
    findings = find_beacons(db, 86400)
    for finding in sorted(findings, key=lambda f: f["interval"]):
        who = finding["path"] or finding["proc"]
        sig, detail = signature(finding["path"]) if finding["path"] else ("gone", "")
        print(f"    every ~{finding['interval']:>5.0f}s x{finding['count']:<4} {who} "
              f"[{describe_sig(sig, detail)}] -> {finding['target']}:{finding['dport']}")
    if not findings:
        print("    none")
    return 0


_digests = {}
_git_clean_repos = {}
GIT_CACHE_TTL = 5.0


def file_digest(path):
    p = Path(path)
    try:
        status = p.stat()
        key = (str(p), status.st_mtime_ns, status.st_size)
        if key in _digests:
            return _digests[key]
        digest = hashlib.sha256(p.read_bytes()).hexdigest()[:16]
    except OSError:
        return None
    if len(_digests) > 4096:
        _digests.clear()
    _digests[key] = digest
    return digest


SCRIPT_SUFFIXES = {".sh", ".py", ".js", ".mjs", ".ts", ".rb", ".pl", ".lua", ".applescript", ".scpt"}


def _find_git_root(path):
    for folder in (path.parent, *path.parents):
        if (folder / ".git").exists():
            return folder
    return None


def _repo_clean_files(top):
    current = now()
    cached = _git_clean_repos.get(top)
    if cached and current < cached[0]:
        return cached[1]
    ls = run(["git", "-C", str(top), "ls-files", "-z"])
    st = (
        run(["git", "-C", str(top), "status", "--porcelain=v1", "-z", "-uno", "--no-renames"])
        if ls.returncode == 0 else None
    )
    if ls.returncode != 0 or st is None or st.returncode != 0:
        clean = frozenset()
    else:
        tracked = {entry for entry in ls.stdout.split("\0") if entry}
        dirty = set()
        tokens = iter(st.stdout.split("\0"))
        for token in tokens:
            if len(token) > 3:
                dirty.add(token[3:])
                if token[0] in "RC" or token[1] in "RC":
                    dirty.add(next(tokens, ""))
        clean = frozenset(tracked - dirty)
    _git_clean_repos[top] = (current + GIT_CACHE_TTL, clean)
    return clean


def git_clean(path):
    try:
        real = Path(path).resolve(strict=True)
    except OSError:
        return False
    if ".git" in real.parts:
        return False
    root = _find_git_root(real)
    if root is None:
        return False
    try:
        top = root.resolve(strict=True)
        rel = real.relative_to(top).as_posix()
    except (OSError, ValueError):
        return False
    return rel in _repo_clean_files(top)


def content_mark(path):
    try:
        real = Path(path).resolve(strict=True)
    except OSError:
        return None
    if git_clean(real):
        return "git-clean"
    return file_digest(real)


def launch_files(data, program, sig):
    candidates = []
    if program and sig not in TRUSTED_SIGS:
        candidates.append(Path(program))
    if Path(program).name in INTERPRETERS:
        folder = data.get("WorkingDirectory")
        for argument in (data.get("ProgramArguments") or [])[1:]:
            for token in re.findall(r"""[^\s"';&|<>()=]+""", str(argument)):
                token = token.replace("$HOME", str(HOME)).replace("${HOME}", str(HOME))
                path = Path(token).expanduser()
                if not path.is_absolute():
                    if not folder or path.suffix not in SCRIPT_SUFFIXES:
                        continue
                    path = Path(folder) / path
                if not path.is_file():
                    continue
                if path.suffix in SCRIPT_SUFFIXES or (
                        os.access(path, os.X_OK) and signature(str(path))[0] not in TRUSTED_SIGS):
                    candidates.append(path)
    return list(dict.fromkeys(candidates))


def launch_target(data, program, sig):
    marks = [mark for mark in (content_mark(path) for path in launch_files(data, program, sig)) if mark]
    if not marks:
        return ""
    if all(mark == "git-clean" for mark in marks):
        return "git-clean"
    return hashlib.sha256(" ".join(marks).encode()).hexdigest()[:16]


def same_state(previous, value):
    if previous == value:
        return True
    if previous is None:
        return False
    if " target=" not in previous and value.partition(" target=")[0] == previous:
        return True
    return value == "git-clean" and re.fullmatch(r"[0-9a-f]{16}", previous) is not None


def change_reason(previous, value):
    if previous is None:
        return "new"
    if previous.partition(" target=")[0] == value.partition(" target=")[0]:
        return "changed: the program or script it runs was modified"
    return "changed"


def launch_items():
    items = {}
    folders = [HOME / "Library/LaunchAgents", Path("/Library/LaunchAgents"), Path("/Library/LaunchDaemons")]
    for folder in folders:
        for plist in sorted(folder.glob("*.plist")):
            try:
                data = plistlib.loads(plist.read_bytes())
            except Exception:
                data = {}
            program = data.get("Program") or (data.get("ProgramArguments") or [""])[0]
            sig, detail = signature(program) if program else ("gone", "")
            target = launch_target(data, program, sig)
            items[str(plist)] = (f"{file_digest(plist)} {program} [{describe_sig(sig, detail)}]"
                                 + (f" target={target}" if target else ""))
    return items


def persistence_snapshot():
    _git_clean_repos.clear()
    snapshot = {f"launch:{k}": v for k, v in launch_items().items()}
    helpers = Path("/Library/PrivilegedHelperTools")
    if helpers.is_dir():
        for helper in sorted(helpers.iterdir()):
            sig, detail = signature(str(helper))
            snapshot[f"helper:{helper}"] = f"{file_digest(helper)} [{describe_sig(sig, detail)}]"
    zdotdir = Path(os.environ.get("ZDOTDIR") or HOME)
    watched = [
        HOME / ".ssh/authorized_keys", Path("/etc/hosts"), HOME / ".zshenv",
        zdotdir / ".zshrc", zdotdir / ".zprofile", HOME / ".bash_profile", HOME / ".bashrc",
    ]
    for path in watched:
        digest = content_mark(path)
        if digest:
            snapshot[f"file:{path}"] = digest
    sudoers = Path("/etc/sudoers.d")
    if sudoers.is_dir():
        for entry in sorted(sudoers.iterdir()):
            snapshot[f"sudoers:{entry}"] = "present"
    cron = run(["/usr/bin/crontab", "-l"]).stdout.strip()
    if cron:
        snapshot["cron:user"] = hashlib.sha256(cron.encode()).hexdigest()[:16]
    hooks = run(["git", "config", "--global", "core.hooksPath"]).stdout.strip()
    if hooks:
        snapshot["git:core.hooksPath"] = hooks
    proxy = run(["/usr/sbin/scutil", "--proxy"]).stdout
    enabled = sorted(re.findall(r"(\w+(?:Enable|Proxy|Port|URLString)) : (\S+)", proxy))
    active = [f"{k}={v}" for k, v in enabled if v not in ("0",)]
    if active:
        snapshot["proxy:system"] = " ".join(active)
    return snapshot


PERSISTENCE_GROUPS = (
    ("launch:" + str(HOME / "Library/LaunchAgents") + "/", "At login, your account"),
    ("launch:/Library/LaunchAgents/", "At login, every account"),
    ("launch:/Library/LaunchDaemons/", "At boot, as root"),
    ("helper:", "Root helper programs"),
    ("", "Watched files and settings"),
)
SIG_LABELS = {
    "apple": "Apple", "appstore": "App Store", "adhoc": "local build", "unsigned": "unsigned",
    "gone": "program missing", "unknown": "unreadable",
}


INTERPRETERS = {"sh", "bash", "zsh", "env", "python", "python3", "uv", "node", "ruby", "perl", "osascript"}


def launch_command(plist, program, width):
    try:
        arguments = plistlib.loads(Path(plist).read_bytes()).get("ProgramArguments") or []
    except Exception:
        arguments = []
    if Path(program).name not in INTERPRETERS or len(arguments) < 2:
        return short_path(program, width)
    rest = " ".join(a for a in arguments[1:] if a != "-c").replace(str(HOME), "~").replace("$HOME", "~")
    text = f"{Path(program).name}: {' '.join(rest.split())}"
    return text if len(text) <= width else text[:width - 1] + "…"


def short_path(path, width):
    path = path.replace(str(HOME), "~", 1)
    return path if len(path) <= width else "…" + path[1 - width:]


def signer_label(sig, detail):
    if sig == "other":
        return f"self-signed: {detail}"
    return SIG_LABELS.get(sig) or re.sub(r" \(\w+\)$", "", detail) or sig


def committed(path):
    blob = run(["git", "hash-object", "--no-filters", "--", str(path)]).stdout.strip()
    listing = run(["git", "-C", str(DOTFILES), "ls-tree", "-r", "HEAD"]).stdout
    return bool(blob) and any(line.split()[2:3] == [blob] for line in listing.splitlines())


def file_owner(path):
    try:
        real = Path(path).resolve(strict=True)
    except OSError:
        return 3, SIG_LABELS["gone"]
    if DOTFILES in real.parents:
        return (0, "dotfiles") if git_clean(real) else (4, "dotfiles, NOT AS COMMITTED")
    if committed(real):
        return 0, "dotfiles"
    if real.suffix in SCRIPT_SUFFIXES:
        return 1, "script"
    return 2, signer_label(*signature(str(real)))


def launch_owner(plist, program, sig):
    try:
        data = plistlib.loads(Path(plist).read_bytes())
    except Exception:
        return ""
    files = launch_files(data, program, sig)
    if Path(program).name in INTERPRETERS:
        files = [path for path in files if path != Path(program)]
    return max(file_owner(path) for path in files)[1] if files else ""


def persistence_row(key, value):
    match = re.match(r"^(\w+) (.*?) ?\[(\w+)(?: \((.*)\))?\](?: target=\S+)?$", value)
    kind, _, target = key.partition(":")
    if not match:
        return short_path(target, 44) if "/" in target else key, "", ""
    program, sig, detail = match.group(2), match.group(3), match.group(4) or ""
    name = Path(target).name.removesuffix(".plist")
    signer = signer_label(sig, detail)
    if sig == "gone" and not program:
        signer = "empty, runs nothing"
    if kind == "helper" and sig not in TRUSTED_SIGS:
        return name, "", file_owner(target)[1]
    if kind != "launch" or not program:
        return name, "", signer
    command = launch_command(target, program, 60)
    fallback = "script" if command.startswith(f"{Path(program).name}: ") else signer
    return name, command, launch_owner(target, program, sig) or fallback


def check_persistence(accept, show_all):
    current = persistence_snapshot()
    try:
        previous = json.loads(BASELINE.read_text())
    except (OSError, ValueError):
        previous = None
    print(f"==> Startup items and system hooks ({len(current)})")
    flags, notes = {}, {}
    for key, value in current.items():
        if previous is None or same_state(previous.get(key), value):
            flags[key] = " "
        else:
            flags[key] = "+" if key not in previous else "~"
            notes[key] = change_reason(previous.get(key), value).partition(": ")[2]
    listed = [key for key in current if previous is None or show_all or flags[key] != " "]
    rows = {key: persistence_row(key, current[key]) for key in listed}
    name_width = max((len(row[0]) for row in rows.values()), default=0)
    program_width = max((len(row[1]) for row in rows.values()), default=0)
    remaining = dict(rows)
    for prefix, title in PERSISTENCE_GROUPS:
        members = {key: row for key, row in remaining.items() if key.startswith(prefix)}
        if not members:
            continue
        print(f"    {title} ({len(members)})")
        for key, (name, program, signer) in members.items():
            del remaining[key]
            note = f"  ({notes[key]})" if notes.get(key) else ""
            print(f"      {flags[key]} {name:<{name_width}}  {program:<{program_width}}  {signer}{note}".rstrip())
    removed = [key for key in previous or {} if key not in current]
    for key in removed:
        print(f"      - {key.partition(':')[2]}")
    changes = len(removed) + sum(flag != " " for flag in flags.values())
    if previous is None:
        print("    first run: review the list above, then record it with: guard check --accept")
    elif changes:
        print(f"    {changes} change(s) since the recorded state (+ new, ~ changed, - removed); "
              "record with: guard check --accept")
    else:
        print("    ok no changes since the recorded state")
    if accept:
        BASELINE.write_text(json.dumps(current, indent=1))
        print("    ok recorded the current state")
    return current


def check_network():
    print("==> Programs that used the network in the last 24h, without a developer signature")
    if not DB_PATH.exists():
        print("    no capture history yet")
        return
    db = open_db()
    rows = db.execute(
        "SELECT path, COUNT(*), COUNT(DISTINCT dst) FROM conn WHERE ts>? AND path!='' "
        "AND proto IN ('tcp','quic') GROUP BY path ORDER BY 2 DESC", (now() - 86400,)
    ).fetchall()
    counts = {}
    flagged = 0
    for path, conns, peers in rows:
        sig, detail = signature(path)
        counts[sig] = counts.get(sig, 0) + 1
        if sig in TRUSTED_SIGS:
            continue
        flagged += 1
        if path.startswith(SUSPICIOUS_PREFIXES):
            note = "TEMP/DOWNLOAD LOCATION"
        elif path.startswith(DEV_PREFIXES):
            note = "dev tool location"
        else:
            note = "unusual location"
        print(f"    {sig:<8} {conns:>5} conns {peers:>4} hosts  {path}  ({note})")
    if not flagged:
        print("    none")
    print("    signature summary: " + ", ".join(f"{k}={v}" for k, v in sorted(counts.items())))

    print("==> Listening ports (your own processes)")
    seen = set()
    pid = name = ""
    for line in run(["/usr/sbin/lsof", "-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pcn"]).stdout.splitlines():
        if line.startswith("p"):
            pid = line[1:]
        elif line.startswith("c"):
            name = line[1:]
        elif line.startswith("n") and (pid, line) not in seen:
            seen.add((pid, line))
            path = pid_path(int(pid))
            sig, detail = signature(path) if path else ("gone", "")
            print(f"    {line[1:]:<24} {name} ({pid}) [{describe_sig(sig, detail)}] {path}")
    if not seen:
        print("    none")


def scan_packages(paths):
    scanner = shutil.which("osv-scanner")
    if not scanner:
        return None
    targets = [str(Path(p).expanduser()) for p in paths]
    pnpm_root = run(["pnpm", "root", "-g"]).stdout.strip()
    if pnpm_root and Path(pnpm_root).parent.is_dir():
        targets.append(str(Path(pnpm_root).parent))
    cache = xdg("XDG_CACHE_HOME", ".cache") / "guard-osv"
    cache.mkdir(parents=True, exist_ok=True)
    environment = dict(os.environ, OSV_SCANNER_LOCAL_DB_CACHE_DIRECTORY=str(cache))
    results = []
    for target in targets:
        try:
            result = subprocess.run(
                [scanner, "scan", "source", "--offline-vulnerabilities", "--download-offline-databases",
                 "--no-resolve", "--allow-no-lockfiles", "--format", "json", "-r", target],
                capture_output=True, text=True, timeout=900, env=environment,
            )
            report = json.loads(result.stdout or "{}")
        except (OSError, subprocess.TimeoutExpired, ValueError) as error:
            results.append({"target": target, "error": str(error), "malicious": [], "other": 0})
            continue
        malicious, other = [], 0
        for source in report.get("results", []):
            for package in source.get("packages", []):
                info = package.get("package", {})
                for vulnerability in package.get("vulnerabilities", []):
                    if vulnerability.get("id", "").startswith("MAL-"):
                        malicious.append(f"{info.get('name')}@{info.get('version')} "
                                         f"{vulnerability['id']} ({source.get('source', {}).get('path')})")
                    else:
                        other += 1
        results.append({"target": target, "error": "", "malicious": malicious, "other": other})
    return results


def check_packages(paths):
    print("==> Known-malicious packages (osv-scanner, offline database)")
    results = scan_packages(paths)
    if results is None:
        print("    !! osv-scanner not installed")
        return
    if not results:
        print("    nothing to scan (pass project folders: guard check --deps DIR)")
    for result in results:
        if result["error"]:
            print(f"    !! {result['target']}: scan failed ({result['error']})")
            continue
        for entry in result["malicious"]:
            print(f"    !! MALICIOUS {entry}")
        print(f"    {mark(not result['malicious'])} {result['target']}: {len(result['malicious'])} malicious, "
              f"{result['other']} ordinary advisories")


def cmd_check(args):
    check_network()
    check_packages(args.deps)
    check_persistence(args.accept, args.all)
    print("==> Not covered here")
    print("    login items, browser extensions, kernel and system extensions: open KnockKnock")
    return 0


def main():
    parser = argparse.ArgumentParser(prog="guard", description="Local network and persistence monitor.")
    commands = parser.add_subparsers(dest="command")
    commands.add_parser("status", help="state of the capture, analyzer, lists and tools (default)")
    report = commands.add_parser("report", help="alerts, busiest programs, regular-interval connections")
    report.add_argument("--days", type=int, default=7)
    report.add_argument("--top", type=int, default=15)
    report.add_argument("--all", action="store_true", help="include LOW entries")
    check = commands.add_parser("check", help="one-off infection triage")
    check.add_argument("--accept", action="store_true", help="record the current startup items as known")
    check.add_argument("--all", action="store_true", help="list every startup item, not only the changed ones")
    check.add_argument("--deps", action="append", default=[], metavar="DIR",
                       help="project folder whose lockfiles to scan (repeatable)")
    commands.add_parser("update-lists", help="download the threat lists now")
    commands.add_parser("init", help="create the decoy files and download the lists")
    commands.add_parser("steps", help="setup steps that are still open, one per line")
    summary = commands.add_parser("brief", help="short summary in Korean, as sent to Telegram")
    summary.add_argument("--days", type=int, default=1)
    commands.add_parser("guide", help="how to respond to alerts, in Korean")
    commands.add_parser("watch", help="run the analyzer (started by launchd)")
    args = parser.parse_args()
    handlers = {
        None: cmd_status, "status": cmd_status, "report": cmd_report, "check": cmd_check,
        "update-lists": cmd_update_lists, "init": cmd_init, "steps": cmd_steps, "brief": cmd_brief,
        "guide": cmd_guide, "watch": cmd_watch,
    }
    return handlers[args.command](args) or 0


if __name__ == "__main__":
    raise SystemExit(main())
