import ctypes
import hashlib
import json
import os
import re
import select
import shlex
import socket
import sys
from pathlib import Path

HOME = Path.home()
for extra in ("/home/linuxbrew/.linuxbrew/bin", str(HOME / ".local/bin"),
              str(HOME / ".local/share/mise/shims")):
    if os.path.isdir(extra) and extra not in os.environ.get("PATH", "").split(":"):
        os.environ["PATH"] = os.environ.get("PATH", "/usr/bin:/bin") + ":" + extra

sys.path.insert(0, str(Path(__file__).resolve().parent))
import base  # noqa: E402
from base import core  # noqa: E402

DOTFILES = Path(__file__).resolve().parent.parent.parent
LOG_DIR = Path("/var/log/dotfiles-guard")
CONN_LOG = LOG_DIR / "conn.log"
DNS_LOG = LOG_DIR / "dns.log"
BLOCK_STAMP = Path("/run/dotfiles-guard/block")
ANALYZER_UNIT = "dotfiles-guard.service"
TRACER_UNIT = "dotfiles-guard-capture@conn.service"
DNS_UNIT = "dotfiles-guard-capture@dns.service"
SYSTEM_PREFIXES = ("/usr/", "/bin/", "/sbin/", "/lib/", "/lib64/", "/opt/", "/snap/")
CONN_FIELDS = 13
HOLD_SECONDS = 1.5
DNS_RE = re.compile(r"^(\d+\.\d+)\s+\S+\s+(?:In|Out)\s+IP6?\s+(\S+) > (\S+): (.*)$")
IN_MODIFY = 0x00000002
IN_MOVED_TO = 0x00000080
IN_CREATE = 0x00000100
try:
    _libc = ctypes.CDLL("libc.so.6", use_errno=True)
    _libc.inotify_init1.argtypes = [ctypes.c_int]
    _libc.inotify_init1.restype = ctypes.c_int
    _libc.inotify_add_watch.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_uint32]
    _libc.inotify_add_watch.restype = ctypes.c_int
except OSError:
    _libc = None



def windows_local():
    try:
        mirror = (core.xdg("XDG_STATE_HOME", ".local/state") / "dotfiles/mirror-path").read_text().strip()
    except OSError:
        return None
    return Path(mirror).parent / "AppData/Local"


WINDOWS_LOCAL = windows_local()
if os.environ.get("TELEGRAM_BOT_CONFIG"):
    base.TELEGRAM_CONFIG = Path(os.environ["TELEGRAM_BOT_CONFIG"])
elif WINDOWS_LOCAL:
    base.TELEGRAM_CONFIG = WINDOWS_LOCAL / "telegram-bot/config.json"

_root = os.stat("/")
ROOT_DEV = os.major(_root.st_dev) << 20 | os.minor(_root.st_dev)

base.LABEL = "WSL"
core.TG_NOTIFY = DOTFILES / "bin/tg-notify"
core.TRUSTED_SIGS = ("system",)
core.SUSPICIOUS_PREFIXES = (
    "/tmp/", "/var/tmp/", "/dev/shm/", "/run/", "/mnt/", "[", "?", f"{HOME}/Downloads/",
)
core.DEV_PREFIXES = (
    "/home/linuxbrew/.linuxbrew/", "/usr/local/", f"{HOME}/.local/", f"{HOME}/.cargo/",
    f"{HOME}/.cache/", f"{HOME}/go/",
)
core.BROWSER_MARKERS = ("chrome", "chromium", "firefox", "headless_shell")
core.ALERT_KO = {
    "blocklist": ("차단 목록에 있는 주소로 연결했어요",
                  "feodo·tif-ip 목록의 주소는 nftables가 막아요. 모르는 프로그램이면 종료하고 파일을 확인하세요."),
    "suspicious-path": ("임시·다운로드 폴더의 프로그램이 네트워크를 썼어요",
                        "직접 실행한 게 아니면 종료하고 파일을 지우세요."),
    "unusual-binary": ("시스템 밖에 있는 새 프로그램이 네트워크를 썼어요",
                       "방금 설치하거나 빌드한 프로그램이면 넘어가도 돼요."),
    "beacon": ("일정한 간격으로 반복되는 연결이 있어요",
               "아는 프로그램의 동기화인지 확인하세요. 모르는 프로그램이면 종료하세요."),
    "canary": ("미끼 파일이 바뀌거나 지워졌어요",
               "직접 건드린 게 아니면 랜섬웨어일 수 있어요. 네트워크를 끊고 실행 중인 프로그램을 확인하세요."),
    "capture": ("연결 수집이 멈췄어요", "터미널에서 guard status를 실행해 확인하세요."),
    "health": ("보안 도구가 꺼져 있어요", "직접 끈 게 아니면 다시 켜고 guard status를 확인하세요."),
    "startup": ("자동 실행 항목이 새로 생기거나 바뀌었어요",
                "방금 설치한 프로그램이면 guard check --accept로 기록하세요. 아니면 그 파일을 확인하세요."),
    "packages": ("악성으로 등록된 패키지가 설치돼 있어요",
                 "그 패키지를 지우고, 이 PC에 저장된 토큰과 비밀번호를 바꾸세요."),
}

PARENTS = {}
_signatures = {}


def signature(path):
    if path.startswith("["):
        return "offroot", path[1:path.find("]")]
    try:
        status = os.stat(path)
    except OSError:
        return "gone", ""
    key = (path, status.st_mtime_ns, status.st_size)
    if key not in _signatures:
        system = status.st_uid == 0 and not status.st_mode & 0o022 and path.startswith(SYSTEM_PREFIXES)
        _signatures[key] = ("system" if system else "user", "")
    return _signatures[key]


core.signature = signature
core.ancestry = lambda pid: PARENTS.get(pid, "")


def executable(pid, device, fs_type, path):
    if path == "-":
        return ""
    if device == ROOT_DEV and path.startswith("/"):
        return path
    try:
        return os.readlink(f"/proc/{pid}/exe").removesuffix(" (deleted)")
    except OSError:
        return f"[{fs_type}]{path}"


class LogSource:
    def __init__(self):
        self.conn = core.Follower(CONN_LOG, core.STATE / "offset.json")
        self.dns = core.Follower(DNS_LOG, core.STATE / "offset-dns.json")
        self.senders = {}
        self.held = []
        self.last_data = core.now()

    def save(self):
        self.conn.save()
        self.dns.save()

    def read(self):
        events = []
        seen = False
        for line in self.conn.read():
            seen = True
            event = self.parse_conn(line.rstrip("\n"))
            if event:
                self.held.append(event)
        for line in self.dns.read():
            seen = True
            event = self.parse_dns(line.rstrip("\n"))
            if event:
                events.append(event)
        if seen:
            self.last_data = core.now()
        ready = core.now() - HOLD_SECONDS
        events.extend(event for event in self.held if event["kind"] == "malformed" or event["ts"] <= ready)
        self.held = [event for event in self.held if event["kind"] != "malformed" and event["ts"] > ready]
        if len(self.senders) > 4096:
            self.senders = dict(list(self.senders.items())[-1024:])
        if len(PARENTS) > 8192:
            PARENTS.clear()
        return events

    def parse_conn(self, line):
        fields = line.split("\t")
        if len(fields) != CONN_FIELDS:
            return {"kind": "malformed", "text": line}
        try:
            ts, pid, uid = float(fields[0]), int(fields[2]), int(fields[3])
            dport, sport, device = int(fields[6]), int(fields[8]), int(fields[10])
        except ValueError:
            return {"kind": "malformed", "text": line}
        kind, comm, dst, src = fields[1], fields[4], fields[5], fields[7]
        path = executable(pid, device, fields[11], fields[12])
        proc = os.path.basename(path) or comm
        PARENTS[pid] = " < ".join([proc] + [name for name in fields[9].split("<") if name])
        if kind == "udp" and dport == 53:
            self.senders[sport] = (proc, pid, path)
            return None
        if kind == "udp":
            kind = "quic" if dport == 443 else "udp"
        return {
            "ts": ts, "iface": "", "proc": proc, "pid": pid, "uid": uid, "out": True, "path": path,
            "src": src, "sport": sport, "dst": dst, "dport": dport, "kind": kind,
        }

    def parse_dns(self, line):
        match = DNS_RE.match(line)
        if not match:
            return None
        ts, source, target, rest = match.groups()
        src, sport = core.split_endpoint(source)
        dst, dport = core.split_endpoint(target)
        event = {
            "ts": float(ts), "iface": "", "proc": "", "pid": 0, "out": dport == 53, "path": "",
            "src": src, "sport": sport, "dst": dst, "dport": dport,
        }
        if dport == 53:
            query = core.DNS_QUERY_RE.match(rest)
            if not query:
                return None
            event.update(kind="dns-query", id=query.group(1), qtype=query.group(2), name=query.group(3).lower())
        elif sport == 53:
            reply = core.DNS_REPLY_RE.match(rest)
            if not reply:
                return None
            answers = re.findall(r"\b(?:A|AAAA) ([0-9a-fA-F:.]+)(?=,|$)", reply.group(2))
            event.update(kind="dns-reply", id=reply.group(1), answers=answers)
            event["proc"], event["pid"], event["path"] = self.senders.get(dport, ("", 0, ""))
        else:
            return None
        return event


class Watcher(base.Watcher):
    label = "WSL"

    def __init__(self, db, source):
        super().__init__(db, source)
        self._inotify_fd = None
        self._inotify_wd = -1
        self._poller = None

    def _close_inotify(self):
        if self._inotify_fd is not None:
            try:
                os.close(self._inotify_fd)
            except OSError:
                pass
        self._inotify_fd = None
        self._inotify_wd = -1
        self._poller = None

    def _wait(self, timeout):
        wait_for = min(timeout, 10.0)
        if getattr(self.follower, "held", None):
            earliest = min(e["ts"] for e in self.follower.held) + HOLD_SECONDS - core.now()
            wait_for = min(wait_for, max(0.05, earliest))
        else:
            wait_for = max(0.05, wait_for)
        if _libc is None:
            super()._wait(wait_for)
            return
        if self._inotify_fd is None:
            fd = _libc.inotify_init1(os.O_NONBLOCK | os.O_CLOEXEC)
            if fd >= 0:
                self._inotify_fd = fd
                self._poller = select.poll()
                self._poller.register(fd, select.POLLIN)
        if self._inotify_fd is not None and self._inotify_wd < 0:
            self._inotify_wd = _libc.inotify_add_watch(
                self._inotify_fd, os.fsencode(LOG_DIR), IN_MODIFY | IN_MOVED_TO | IN_CREATE
            )
        if self._inotify_fd is None or self._inotify_wd < 0:
            super()._wait(wait_for)
            return
        try:
            if self._poller.poll(int(wait_for * 1000)):
                while True:
                    try:
                        if not os.read(self._inotify_fd, 4096):
                            break
                    except BlockingIOError:
                        break
        except OSError:
            self._close_inotify()
            super()._wait(wait_for)

    def toast(self, heading, body):
        if not WINDOWS_LOCAL:
            return
        try:
            inbox = WINDOWS_LOCAL / "guard/inbox"
            if inbox.is_dir() and len(os.listdir(inbox)) < 50:
                target = inbox / f"{core.now():.3f}-wsl.json"
                temporary = target.with_suffix(".tmp")
                temporary.write_text(json.dumps({"heading": heading, "body": body}), encoding="utf-8")
                temporary.replace(target)
        except OSError:
            pass

    def probe(self):
        try:
            socket.create_connection(("127.0.0.1", 9), 1).close()
        except OSError:
            pass

    def tick(self):
        if self.due("mirror-tree", 300):
            write_mirror_tree()


def unit_active(unit, user=False):
    scope = ["--user"] if user else []
    return core.run(["systemctl", *scope, "is-active", "--quiet", unit]).returncode == 0


def windows_analyzer_alive():
    try:
        return core.now() - float((WINDOWS_LOCAL / "guard/heartbeat").read_text()) < 300
    except (OSError, ValueError, TypeError):
        return False


def health():
    try:
        fresh = core.now() - max(CONN_LOG.stat().st_mtime, DNS_LOG.stat().st_mtime) < 2400
    except OSError:
        fresh = False
    ages = [core.now() - (core.LISTS / f"{name}.txt").stat().st_mtime
            for name in core.SOURCES if (core.LISTS / f"{name}.txt").exists()]
    try:
        decoys = all(os.path.exists(path) for path in json.loads(core.CANARY_MANIFEST.read_text()))
    except (OSError, ValueError):
        decoys = False
    return [
        ("capture", "HIGH", unit_active(TRACER_UNIT), "connection tracer", "연결 수집기"),
        ("capture-dns", "MEDIUM", unit_active(DNS_UNIT), "DNS capture", "DNS 수집기"),
        ("capture-log", "MEDIUM", fresh, "capture log is fresh", "수집 로그 갱신"),
        ("analyzer", "HIGH", unit_active(ANALYZER_UNIT, user=True), "analyzer", "분석기"),
        ("block", "MEDIUM", BLOCK_STAMP.exists(), "nftables block list", "nftables 차단 목록"),
        ("lists", "MEDIUM", len(ages) == len(core.SOURCES) and max(ages) < 48 * 3600,
         "threat lists are current", "차단 목록 갱신"),
        ("decoys", "MEDIUM", decoys, "decoy files", "미끼 파일"),
        ("windows", "MEDIUM", windows_analyzer_alive(), "Windows analyzer", "Windows 분석기"),
    ]


core.health = health


def exec_line(path):
    try:
        text = Path(path).read_text(errors="replace")
    except OSError:
        return ""
    match = re.search(r"^ExecStart=(.+)$", text, re.M)
    return " ".join(match.group(1).split()) if match else ""


UNIT_SPECIFIERS = {
    "unit-system": {"%E": "/etc", "%h": "/root", "%S": "/var/lib", "%C": "/var/cache", "%t": "/run"},
    "unit-user": {
        "%E": str(core.xdg("XDG_CONFIG_HOME", ".config")), "%h": str(HOME),
        "%S": str(core.xdg("XDG_STATE_HOME", ".local/state")), "%C": str(core.xdg("XDG_CACHE_HOME", ".cache")),
        "%t": os.environ.get("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}"),
    },
}


def unit_target(kind, command):
    command = command.lstrip("!@+-:")
    for specifier, value in UNIT_SPECIFIERS[kind].items():
        command = command.replace(specifier, value)
    try:
        arguments = shlex.split(command)
    except ValueError:
        return ""
    if not arguments:
        return ""
    return core.launch_target({"ProgramArguments": arguments}, arguments[0], signature(arguments[0])[0])


_mirror_tree_head = None


def write_mirror_tree():
    global _mirror_tree_head
    if not WINDOWS_LOCAL:
        return
    target = WINDOWS_LOCAL / "guard/mirror-tree.json"
    rev = core.run(["git", "-C", str(DOTFILES), "rev-parse", "HEAD"])
    head = rev.stdout.strip() if rev.returncode == 0 else ""
    if head and head == _mirror_tree_head and target.exists():
        return
    if not (WINDOWS_LOCAL / "guard").is_dir():
        return
    listing = core.run(["git", "-C", str(DOTFILES), "ls-tree", "-r", "-z", "HEAD"])
    if listing.returncode != 0:
        return
    tree = {}
    for entry in listing.stdout.split("\0"):
        meta, _, name = entry.partition("\t")
        fields = meta.split()
        if len(fields) == 3 and fields[1] == "blob":
            tree[name] = fields[2]
    text = json.dumps(tree, sort_keys=True)
    try:
        if target.read_text(encoding="utf-8") == text:
            _mirror_tree_head = head or None
            return
    except OSError:
        pass
    try:
        temporary = target.with_suffix(".tmp")
        temporary.write_text(text, encoding="utf-8")
        temporary.replace(target)
        _mirror_tree_head = head or None
    except OSError:
        pass


def persistence_snapshot():
    snapshot = {}
    unit_globs = ("*.service", "*.timer", "*.path", "*.socket")
    folders = (("unit-system", Path("/etc/systemd/system")),
               ("unit-user", core.xdg("XDG_CONFIG_HOME", ".config") / "systemd/user"))
    for kind, folder in folders:
        for pattern in unit_globs:
            for unit in sorted(folder.glob(pattern)):
                digest = core.file_digest(unit)
                if digest:
                    command = exec_line(unit)
                    target = unit_target(kind, command) if command else ""
                    snapshot[f"{kind}:{unit}"] = f"{digest} {command}".strip() + (f" target={target}" if target else "")
    for entry in sorted(Path("/etc/cron.d").glob("*")):
        digest = core.file_digest(entry)
        if digest:
            snapshot[f"cron:{entry}"] = digest
    cron = core.run(["crontab", "-l"]).stdout.strip()
    if cron:
        snapshot["cron:user"] = hashlib.sha256(cron.encode()).hexdigest()[:16]

    zdotdir = Path(os.environ.get("ZDOTDIR") or core.xdg("XDG_CONFIG_HOME", ".config") / "zsh")
    watched = [
        HOME / ".ssh/authorized_keys", HOME / ".zshenv", zdotdir / ".zshrc", zdotdir / ".zprofile",
        HOME / ".bashrc", HOME / ".bash_profile", HOME / ".profile",
        Path("/etc/crontab"), Path("/etc/hosts"), Path("/etc/environment"), Path("/etc/ld.so.preload"),
        Path("/etc/wsl.conf"), core.xdg("XDG_CONFIG_HOME", ".config") / "npm/npmrc", HOME / ".npmrc",
        core.xdg("XDG_CONFIG_HOME", ".config") / "pip/pip.conf",
    ]
    watched.extend(sorted(Path("/etc/profile.d").glob("*")))
    watched.extend(sorted(Path("/etc/apt/sources.list.d").glob("*")))
    for path in watched:
        digest = core.content_mark(path)
        if digest:
            snapshot[f"file:{path}"] = digest
    sudoers = Path("/etc/sudoers.d")
    if sudoers.is_dir():
        for entry in sorted(sudoers.iterdir()):
            snapshot[f"sudoers:{entry}"] = "present"
    hooks = core.run(["git", "config", "--global", "core.hooksPath"]).stdout.strip()
    if hooks:
        snapshot["git:core.hooksPath"] = hooks
    return snapshot


def persistence_row(key, value):
    kind, _, target = key.partition(":")
    if kind.startswith("unit-"):
        command = value.partition(" target=")[0].partition(" ")[2]
        if len(command) > 70:
            command = command[:69] + "…"
        return Path(target).name, command.replace(str(HOME), "~"), ""
    if kind == "git":
        return key, value, ""
    return (core.short_path(target, 60) if "/" in target else key), "", ""


core.persistence_snapshot = persistence_snapshot
core.persistence_row = persistence_row
core.PERSISTENCE_GROUPS = (
    ("unit-system:", "At boot, as root (systemd)"),
    ("unit-user:", "At login, your account (systemd)"),
    ("cron:", "Scheduled (cron)"),
    ("", "Watched files and settings"),
)


def setup_steps():
    steps = []
    if not core.BASELINE.exists():
        steps.append("guard (WSL): run guard check, review the startup items, then guard check --accept")
    return steps


core.setup_steps = setup_steps


def listeners():
    rows = []
    for line in core.run(["ss", "-Hltnp"]).stdout.splitlines():
        parts = line.split()
        if len(parts) >= 4:
            owner = re.search(r'\("([^"]+)",pid=(\d+)', line)
            who = f"{owner.group(1)} ({owner.group(2)})" if owner else "another user"
            rows.append(f"{parts[3]:<28} {who}")
    return rows


base.listeners = listeners


def cmd_check(args):
    write_mirror_tree()
    core.check_network()
    core.check_packages(args.deps)
    core.check_persistence(args.accept, args.all)
    return 0


def cmd_watch(_):
    Watcher(core.open_db(), LogSource()).run()


core.cmd_check = cmd_check
core.cmd_watch = cmd_watch

if __name__ == "__main__":
    raise SystemExit(core.main())
