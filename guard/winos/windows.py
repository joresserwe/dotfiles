import collections
import ctypes
import ctypes.wintypes as wt
import datetime
import hashlib
import html
import ipaddress
import json
import os
import re
import socket
import subprocess
import sys
import threading
import urllib.parse
import urllib.request
import winreg
from pathlib import Path

LOCAL = Path(os.environ["LOCALAPPDATA"])
os.environ["XDG_STATE_HOME"] = str(LOCAL)
os.environ["XDG_CONFIG_HOME"] = str(LOCAL)

sys.path.insert(0, str(Path(__file__).resolve().parent))
import base  # noqa: E402
from base import core  # noqa: E402

HOME = Path.home()
WINDIR = Path(os.environ.get("SystemRoot", r"C:\Windows"))
PROGRAM_DATA = Path(os.environ.get("ProgramData", r"C:\ProgramData"))
ROAMING = Path(os.environ.get("APPDATA", HOME / "AppData/Roaming"))
INBOX = core.STATE / "inbox"
FIREWALL_STATE = core.STATE / "firewall.json"
base.TELEGRAM_CONFIG = Path(os.environ.get("TELEGRAM_BOT_CONFIG") or LOCAL / "telegram-bot" / "config.json")
SYSMON_CHANNEL = "Microsoft-Windows-Sysmon/Operational"
SYSMON_SERVICES = ("Sysmon", "Sysmon64")
RULE_PREFIX = "dotfiles-guard-block-"
RULE_CHUNK = 1000
FIREWALL_SCHEMA = 2
FIREWALL_RULES = r"SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules"
FIREWALL_RULE_NAME_RE = re.compile(r"(?:^|\|)Name=(" + re.escape(RULE_PREFIX) + r"[^|]+)")
BELOW_NORMAL_PRIORITY_CLASS = 0x00004000
GAME_PROCESSES = frozenset({"league of legends.exe", "valorant-win64-shipping.exe"})
QUNS_RUNNING_D3D_FULL_SCREEN = 3
CODE_FILES = (Path(__file__).resolve(), Path(base.__file__).resolve(), Path(core.__file__).resolve())
_firewall_lock = threading.Lock()
_watch_mutex = None
DEFENDER = r"SOFTWARE\Microsoft\Windows Defender"
POWERSHELL = str(WINDIR / "System32/WindowsPowerShell/v1.0/powershell.exe")
TOAST_APP = r"{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe"
EVENT_ID_RE = re.compile(r"<EventID[^>]*>(\d+)</EventID>")
DATA_RE = re.compile(r"<Data Name='([^']+)'>(.*?)</Data>", re.S)
VERSION_RE = re.compile(r"\\\d+(?:\.\d+){2,}[^\\]*\\")
MIRROR = Path(__file__).resolve().parent.parent.parent
MIRROR_TREE = core.STATE / "mirror-tree.json"
SCRIPT_SUFFIXES = ("ps1", "vbs", "vbe", "js", "jse", "wsf", "hta", "bat", "cmd", "py", "pyw", "ahk")
SCRIPT_PATH_RE = re.compile(r"[A-Za-z]:\\[^\"'<>|*?;]+?\.(?:%s)\b" % "|".join(SCRIPT_SUFFIXES), re.I)
INTERPRETERS = {
    "wscript.exe", "cscript.exe", "mshta.exe", "powershell.exe", "pwsh.exe", "cmd.exe", "conhost.exe",
    "python.exe", "pythonw.exe", "py.exe", "uv.exe", "node.exe",
    "autohotkey.exe", "autohotkey32.exe", "autohotkey64.exe",
}
LAUNCHERS = INTERPRETERS | {"rundll32.exe", "regsvr32.exe"}
SESSION_SUFFIX_RE = re.compile(r"_[0-9a-f]{4,8}$")
COM_CLASS_RE = re.compile(r"^com (?=\{[^}]+\}$)|^com \{[^}]+\} ")
ROTATING_NAME_RE = re.compile(r"\{[0-9A-Fa-f-]{36}\}|(?<=-)\d{12,}(?=-)")
MICROSOFT_PUBLISHERS = ("8wekyb3d8bbwe", "cw5n1h2txyewy")
OWNER_LABELS = {
    "system": (0, "part of Windows"), "microsoft": (1, "Microsoft"), "unknown": (4, "signature not readable"),
    "gone": (5, "file missing"), "unsigned": (6, "NOT SIGNED"), "invalid": (7, "BAD SIGNATURE"),
}


def real(path):
    try:
        return os.path.realpath(path)
    except OSError:
        return str(path)


WINDIR_PREFIX = real(WINDIR).lower() + "\\"

base.LABEL = "Windows"
core.CANARY_DIR = HOME / "aaa-records"
core.TRUSTED_SIGS = ("system", "microsoft", "signed")
core.SUSPICIOUS_PREFIXES = tuple(real(p) + "\\" for p in (
    os.environ.get("TEMP", LOCAL / "Temp"), HOME / "Downloads", HOME.parent / "Public", WINDIR / "Temp",
))
core.DEV_PREFIXES = tuple(real(p) + "\\" for p in (
    LOCAL / "Programs", LOCAL / "Microsoft/WinGet", LOCAL / "uv", ROAMING / "uv", ROAMING / "npm",
    HOME / "scoop", HOME / ".cargo", HOME / ".dotfiles",
))
core.BROWSER_MARKERS = ("chrome.exe", "msedge.exe", "msedgewebview2.exe", "firefox.exe", "brave.exe", "comet.exe")
core.ALERT_KO = {
    "blocklist": ("차단 목록에 있는 주소로 연결했어요",
                  "feodo·tif-ip 목록의 주소는 Windows 방화벽이 막아요. 모르는 프로그램이면 종료하고 파일을 확인하세요. "
                  "브라우저라면 방금 연 사이트를 닫으세요."),
    "suspicious-path": ("임시·다운로드 폴더의 프로그램이 네트워크를 썼어요",
                        "직접 실행한 게 아니면 종료하고 파일을 지우세요."),
    "unusual-binary": ("서명 없는 새 프로그램이 네트워크를 썼어요",
                       "설치한 기억이 있는 프로그램이면 넘어가도 돼요."),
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


def run(cmd, timeout=30, env=None, below_normal=False):
    flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
    if below_normal:
        flags |= BELOW_NORMAL_PRIORITY_CLASS
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, env=env,
                              encoding="utf-8", errors="replace", stdin=subprocess.DEVNULL,
                              creationflags=flags)
    except (OSError, subprocess.TimeoutExpired):
        return subprocess.CompletedProcess(cmd, 1, "", "")


core.run = run


def powershell(script, timeout=60, below_normal=False, **variables):
    env = dict(os.environ, **{name: str(value) for name, value in variables.items()})
    return run([POWERSHELL, "-NoProfile", "-NonInteractive", "-Command",
                "[Console]::OutputEncoding=[Text.Encoding]::UTF8;" + script],
               timeout=timeout, env=env, below_normal=below_normal)


def is_admin():
    return bool(ctypes.windll.shell32.IsUserAnAdmin())


kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
shell32 = ctypes.WinDLL("shell32", use_last_error=True)
wevtapi = ctypes.WinDLL("wevtapi", use_last_error=True)
advapi32 = ctypes.WinDLL("advapi32", use_last_error=True)

shell32.SHQueryUserNotificationState.restype = ctypes.c_long
shell32.SHQueryUserNotificationState.argtypes = [ctypes.POINTER(ctypes.c_int)]

kernel32.CreateEventW.restype = wt.HANDLE
kernel32.CreateEventW.argtypes = [ctypes.c_void_p, wt.BOOL, wt.BOOL, wt.LPCWSTR]
kernel32.CreateMutexW.restype = wt.HANDLE
kernel32.CreateMutexW.argtypes = [ctypes.c_void_p, wt.BOOL, wt.LPCWSTR]
kernel32.WaitForSingleObject.restype = wt.DWORD
kernel32.WaitForSingleObject.argtypes = [wt.HANDLE, wt.DWORD]
kernel32.ResetEvent.argtypes = [wt.HANDLE]
kernel32.CreateToolhelp32Snapshot.restype = wt.HANDLE
kernel32.CreateToolhelp32Snapshot.argtypes = [wt.DWORD, wt.DWORD]
kernel32.CloseHandle.argtypes = [wt.HANDLE]
wevtapi.EvtSubscribe.restype = wt.HANDLE
wevtapi.EvtSubscribe.argtypes = [wt.HANDLE, wt.HANDLE, wt.LPCWSTR, wt.LPCWSTR, wt.HANDLE,
                                 ctypes.c_void_p, ctypes.c_void_p, wt.DWORD]
wevtapi.EvtNext.restype = wt.BOOL
wevtapi.EvtNext.argtypes = [wt.HANDLE, wt.DWORD, ctypes.POINTER(wt.HANDLE), wt.DWORD, wt.DWORD,
                            ctypes.POINTER(wt.DWORD)]
wevtapi.EvtRender.restype = wt.BOOL
wevtapi.EvtRender.argtypes = [wt.HANDLE, wt.HANDLE, wt.DWORD, wt.DWORD, ctypes.c_void_p,
                              ctypes.POINTER(wt.DWORD), ctypes.POINTER(wt.DWORD)]
wevtapi.EvtCreateBookmark.restype = wt.HANDLE
wevtapi.EvtCreateBookmark.argtypes = [wt.LPCWSTR]
wevtapi.EvtUpdateBookmark.restype = wt.BOOL
wevtapi.EvtUpdateBookmark.argtypes = [wt.HANDLE, wt.HANDLE]
wevtapi.EvtClose.argtypes = [wt.HANDLE]
advapi32.OpenSCManagerW.restype = wt.HANDLE
advapi32.OpenSCManagerW.argtypes = [wt.LPCWSTR, wt.LPCWSTR, wt.DWORD]
advapi32.OpenServiceW.restype = wt.HANDLE
advapi32.OpenServiceW.argtypes = [wt.HANDLE, wt.LPCWSTR, wt.DWORD]
advapi32.QueryServiceStatus.argtypes = [wt.HANDLE, ctypes.c_void_p]
advapi32.CloseServiceHandle.argtypes = [wt.HANDLE]

EVT_SUBSCRIBE_FUTURE = 1
EVT_SUBSCRIBE_AFTER_BOOKMARK = 3
EVT_RENDER_XML = 1
EVT_RENDER_BOOKMARK = 2
ERROR_INSUFFICIENT_BUFFER = 122
ERROR_NO_MORE_ITEMS = 259
SERVICE_RUNNING = 4


def render(handle, flags):
    size = wt.DWORD(16384)
    used = wt.DWORD()
    count = wt.DWORD()
    buffer = ctypes.create_unicode_buffer(size.value // 2)
    if not wevtapi.EvtRender(None, handle, flags, size, buffer, ctypes.byref(used), ctypes.byref(count)):
        if ctypes.get_last_error() != ERROR_INSUFFICIENT_BUFFER:
            return ""
        size = wt.DWORD(used.value)
        buffer = ctypes.create_unicode_buffer(size.value // 2 + 1)
        if not wevtapi.EvtRender(None, handle, flags, size, buffer, ctypes.byref(used), ctypes.byref(count)):
            return ""
    return buffer.value


class Channel:
    def __init__(self, name, state_path):
        self.name = name
        self.state_path = state_path
        self.moved = False
        self.signal = kernel32.CreateEventW(None, True, True, None)
        self.handle = None
        self.bookmark = None
        self.tried = 0

    def connect(self):
        if core.now() - self.tried < 60:
            return False
        self.tried = core.now()
        try:
            saved = self.state_path.read_text(encoding="utf-8")
        except OSError:
            saved = ""
        self.bookmark = wevtapi.EvtCreateBookmark(saved or None)
        if saved and self.bookmark:
            self.handle = wevtapi.EvtSubscribe(None, self.signal, self.name, "*", self.bookmark,
                                               None, None, EVT_SUBSCRIBE_AFTER_BOOKMARK)
        if not self.handle:
            self.handle = wevtapi.EvtSubscribe(None, self.signal, self.name, "*", None,
                                               None, None, EVT_SUBSCRIBE_FUTURE)
        return bool(self.handle)

    def save(self):
        if self.handle and self.bookmark and self.moved:
            text = render(self.bookmark, EVT_RENDER_BOOKMARK)
            if text:
                self.state_path.write_text(text, encoding="utf-8")

    def read(self, limit=2000):
        if not self.handle and not self.connect():
            return []
        if kernel32.WaitForSingleObject(self.signal, 0) != 0:
            return []
        records = []
        batch = (wt.HANDLE * 64)()
        got = wt.DWORD()
        while len(records) < limit:
            if not wevtapi.EvtNext(self.handle, 64, batch, 0, 0, ctypes.byref(got)):
                if ctypes.get_last_error() == ERROR_NO_MORE_ITEMS:
                    kernel32.ResetEvent(self.signal)
                break
            for index in range(got.value):
                records.append(render(batch[index], EVT_RENDER_XML))
            if got.value and self.bookmark:
                self.moved = bool(wevtapi.EvtUpdateBookmark(self.bookmark, batch[got.value - 1])) or self.moved
            for index in range(got.value):
                wevtapi.EvtClose(batch[index])
        return records


_real_paths = {}


def image_path(image):
    if image[1:3] != ":\\":
        return ""
    if image not in _real_paths:
        if len(_real_paths) > 4096:
            _real_paths.clear()
        _real_paths[image] = real(image)
    return _real_paths[image]


def device_drives():
    drives = {}
    target = ctypes.create_unicode_buffer(512)
    for letter in "ABCDEFGHIJKLMNOPQRSTUVWXYZ":
        if kernel32.QueryDosDeviceW(f"{letter}:", target, 512):
            drives[target.value.lower() + "\\"] = f"{letter}:\\"
    return drives


DRIVES = device_drives()


def drive_path(device_path):
    lowered = device_path.lower()
    for device, drive in DRIVES.items():
        if lowered.startswith(device):
            return drive + device_path[len(device):]
    return device_path


def event_time(data):
    try:
        moment = datetime.datetime.strptime(data.get("UtcTime", ""), "%Y-%m-%d %H:%M:%S.%f")
    except ValueError:
        return core.now()
    return moment.replace(tzinfo=datetime.timezone.utc).timestamp()


def address(text):
    try:
        parsed = ipaddress.ip_address(text.strip())
    except ValueError:
        return ""
    mapped = getattr(parsed, "ipv4_mapped", None)
    return str(mapped or parsed)


def convert(record):
    found = EVENT_ID_RE.search(record)
    if not found:
        return None
    event_id = int(found.group(1))
    data = {name: html.unescape(value) for name, value in DATA_RE.findall(record)}
    image = data.get("Image", "")
    path = image_path(image)
    who = {
        "ts": event_time(data), "iface": "", "path": path, "out": True,
        "proc": os.path.basename(path) or image, "pid": int(data.get("ProcessId") or 0),
    }
    if event_id == 3:
        if data.get("Initiated") != "true":
            return None
        try:
            dport, sport = int(data.get("DestinationPort", 0)), int(data.get("SourcePort", 0))
        except ValueError:
            return None
        protocol = data.get("Protocol", "")
        if protocol == "udp" and dport == 53:
            return None
        kind = "tcp" if protocol == "tcp" else "quic" if dport == 443 else "udp"
        return dict(who, kind=kind, src=address(data.get("SourceIp", "")), sport=sport,
                    dst=address(data.get("DestinationIp", "")), dport=dport)
    if event_id == 22:
        answers = [a for a in (address(part) for part in data.get("QueryResults", "").split(";")) if a]
        return dict(who, kind="dns", name=data.get("QueryName", "").lower().rstrip("."), answers=answers)
    if event_id in (11, 12, 13, 14):
        return {"kind": "persist"}
    if event_id in (19, 20, 21):
        detail = " ".join(data.get(key, "") for key in ("Operation", "Name", "Consumer", "Filter", "Query")
                          if data.get(key))
        return {"kind": "wmi", "detail": detail}
    if event_id == 16:
        return {"kind": "sysmon-config"}
    return None


class NetAddress(ctypes.Union):
    _fields_ = [("v4", ctypes.c_uint32), ("v6", ctypes.c_uint8 * 16)]


class Blob(ctypes.Structure):
    _fields_ = [("size", ctypes.c_uint32), ("data", ctypes.c_void_p)]


class NetEventHeader(ctypes.Structure):
    _fields_ = [
        ("timestamp", wt.FILETIME), ("flags", ctypes.c_uint32), ("ip_version", ctypes.c_uint32),
        ("protocol", ctypes.c_uint8), ("local", NetAddress), ("remote", NetAddress),
        ("local_port", ctypes.c_uint16), ("remote_port", ctypes.c_uint16), ("scope", ctypes.c_uint32),
        ("app", Blob), ("user", ctypes.c_void_p), ("reserved", ctypes.c_uint64 * 7),
    ]


class ClassifyDrop(ctypes.Structure):
    _fields_ = [("filter_id", ctypes.c_uint64), ("layer_id", ctypes.c_uint16)]


class NetEvent(ctypes.Structure):
    _fields_ = [("header", NetEventHeader), ("type", ctypes.c_uint32), ("drop", ctypes.POINTER(ClassifyDrop))]


class NetSubscription(ctypes.Structure):
    _fields_ = [("template", ctypes.c_void_p), ("flags", ctypes.c_uint32), ("session", ctypes.c_uint8 * 16)]


NET_CALLBACK = ctypes.WINFUNCTYPE(None, ctypes.c_void_p, ctypes.POINTER(NetEvent))
fwpuclnt = ctypes.WinDLL("fwpuclnt", use_last_error=True)
fwpuclnt.FwpmEngineOpen0.argtypes = [wt.LPCWSTR, ctypes.c_uint32, ctypes.c_void_p, ctypes.c_void_p,
                                     ctypes.POINTER(wt.HANDLE)]
fwpuclnt.FwpmNetEventSubscribe0.argtypes = [wt.HANDLE, ctypes.POINTER(NetSubscription), NET_CALLBACK,
                                            ctypes.c_void_p, ctypes.POINTER(wt.HANDLE)]
RPC_C_AUTHN_WINNT = 10
NET_EVENT_CLASSIFY_DROP = 3
NET_EVENT_APP_ID_SET = 0x20
ALE_AUTH_CONNECT_LAYERS = (48, 50)


class Drops:
    def __init__(self):
        self.queue = collections.deque(maxlen=2000)
        self.callback = NET_CALLBACK(self.receive)
        self.engine = wt.HANDLE()
        self.handle = wt.HANDLE()
        self.tried = 0

    def connect(self):
        if self.handle.value or core.now() - self.tried < 60:
            return
        self.tried = core.now()
        if not self.engine.value and fwpuclnt.FwpmEngineOpen0(None, RPC_C_AUTHN_WINNT, None, None,
                                                              ctypes.byref(self.engine)):
            return
        fwpuclnt.FwpmNetEventSubscribe0(self.engine, ctypes.byref(NetSubscription()), self.callback, None,
                                        ctypes.byref(self.handle))

    def receive(self, context, pointer):
        event = pointer.contents
        if event.type != NET_EVENT_CLASSIFY_DROP or not event.drop:
            return
        if event.drop.contents.layer_id not in ALE_AUTH_CONNECT_LAYERS:
            return
        header = event.header
        if header.ip_version == 0:
            local, remote = header.local.v4, header.remote.v4
        else:
            local, remote = bytes(header.local.v6), bytes(header.remote.v6)
        app = ""
        if header.flags & NET_EVENT_APP_ID_SET and header.app.data:
            app = ctypes.wstring_at(header.app.data, header.app.size // 2).rstrip("\0")
        self.queue.append((core.now(), header.protocol, local, header.local_port, remote, header.remote_port, app))

    def read(self):
        self.connect()
        events = []
        while self.queue:
            moment, protocol, local, sport, remote, dport, app = self.queue.popleft()
            path = image_path(drive_path(app))
            events.append({
                "ts": moment, "iface": "", "path": path, "out": True, "proc": os.path.basename(path) or app,
                "pid": 0, "kind": "tcp" if protocol == 6 else "quic" if dport == 443 else "udp",
                "src": address(str(ipaddress.ip_address(local))), "sport": sport,
                "dst": address(str(ipaddress.ip_address(remote))), "dport": dport,
            })
        return events


class EventSource:
    def __init__(self):
        self.sysmon = Channel(SYSMON_CHANNEL, core.STATE / "bookmark-sysmon.xml")
        self.drops = Drops()
        self.last_data = core.now()

    def save(self):
        self.sysmon.save()

    def read(self):
        records = self.sysmon.read()
        if records:
            self.last_data = core.now()
        return [event for event in map(convert, records) if event] + self.drops.read()


class PROCESSENTRY32W(ctypes.Structure):
    _fields_ = [
        ("dwSize", wt.DWORD), ("cntUsage", wt.DWORD), ("th32ProcessID", wt.DWORD),
        ("th32DefaultHeapID", ctypes.c_size_t), ("th32ModuleID", wt.DWORD), ("cntThreads", wt.DWORD),
        ("th32ParentProcessID", wt.DWORD), ("pcPriClassBase", wt.LONG), ("dwFlags", wt.DWORD),
        ("szExeFile", wt.WCHAR * 260),
    ]


def processes():
    table = {}
    snapshot = kernel32.CreateToolhelp32Snapshot(2, 0)
    if not snapshot or snapshot == wt.HANDLE(-1).value:
        return table
    entry = PROCESSENTRY32W()
    entry.dwSize = ctypes.sizeof(entry)
    more = kernel32.Process32FirstW(snapshot, ctypes.byref(entry))
    while more:
        table[entry.th32ProcessID] = (entry.th32ParentProcessID, entry.szExeFile)
        more = kernel32.Process32NextW(snapshot, ctypes.byref(entry))
    kernel32.CloseHandle(snapshot)
    return table


def ancestry(pid):
    table = processes()
    chain = []
    for _ in range(5):
        if pid not in table:
            break
        parent, name = table[pid]
        chain.append(name)
        if parent in (0, pid):
            break
        pid = parent
    return " < ".join(chain)


core.ancestry = ancestry

_signatures = {}
_signature_db = None


def signature_db(db=None):
    global _signature_db
    if _signature_db is None:
        _signature_db = db or core.open_db()
        _signature_db.execute(
            "CREATE TABLE IF NOT EXISTS sig (path TEXT PRIMARY KEY, mtime INTEGER, size INTEGER, "
            "kind TEXT, detail TEXT)")
    return _signature_db


def signature(path):
    try:
        status = os.stat(path)
    except OSError:
        return "gone", ""
    lowered = path.lower()
    if lowered.startswith(WINDIR_PREFIX) and "\\temp\\" not in lowered \
            and not lowered.startswith(WINDIR_PREFIX + "tasks\\"):
        return "system", ""
    key = (lowered, status.st_mtime_ns, status.st_size)
    if key in _signatures:
        return _signatures[key]
    db = signature_db()
    row = db.execute("SELECT kind, detail FROM sig WHERE path=? AND mtime=? AND size=?", key).fetchone()
    if row:
        _signatures[key] = tuple(row)
        return _signatures[key]
    result = powershell(
        "$s = Get-AuthenticodeSignature -LiteralPath $env:GUARD_PATH; $s.Status.ToString(); "
        "if ($s.SignerCertificate) { $s.SignerCertificate.GetNameInfo('SimpleName', $false) }",
        GUARD_PATH=path)
    lines = [line.strip() for line in result.stdout.splitlines() if line.strip()]
    if len(_signatures) > 4096:
        _signatures.clear()
    if result.returncode != 0 or not lines:
        _signatures[key] = ("unknown", "")
        return _signatures[key]
    signer = lines[1] if len(lines) > 1 else ""
    if lines[0] == "Valid":
        value = ("microsoft", "") if signer.startswith("Microsoft") else ("signed", signer)
    elif lines[0] == "NotSigned":
        value = ("unsigned", "")
    else:
        value = ("invalid", lines[0])
    _signatures[key] = value
    db.execute("INSERT OR REPLACE INTO sig VALUES (?,?,?,?,?)", (*key, *value))
    db.commit()
    return value


core.signature = signature


def service_running(name):
    manager = advapi32.OpenSCManagerW(None, None, 1)
    if not manager:
        return False
    service = advapi32.OpenServiceW(manager, name, 4)
    state = (wt.DWORD * 7)()
    running = bool(service) and bool(advapi32.QueryServiceStatus(service, state)) and state[1] == SERVICE_RUNNING
    if service:
        advapi32.CloseServiceHandle(service)
    advapi32.CloseServiceHandle(manager)
    return running


def registry_value(root, key, name, default=None):
    try:
        with winreg.OpenKey(root, key) as handle:
            return winreg.QueryValueEx(handle, name)[0]
    except OSError:
        return default


def registry_values(root, key):
    values = {}
    try:
        with winreg.OpenKey(root, key) as handle:
            for index in range(winreg.QueryInfoKey(handle)[1]):
                name, data, _ = winreg.EnumValue(handle, index)
                values[name] = data
    except OSError:
        pass
    return values


def registry_keys(root, key):
    try:
        with winreg.OpenKey(root, key) as handle:
            return [winreg.EnumKey(handle, index) for index in range(winreg.QueryInfoKey(handle)[0])]
    except OSError:
        return []


def existing_firewall_rules():
    counts = collections.Counter()
    try:
        with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, FIREWALL_RULES) as handle:
            for index in range(winreg.QueryInfoKey(handle)[1]):
                _, data, _ = winreg.EnumValue(handle, index)
                if isinstance(data, str):
                    match = FIREWALL_RULE_NAME_RE.search(data)
                    if match:
                        counts[match.group(1)] += 1
    except OSError:
        pass
    return counts


def firewall_rules():
    return bool(existing_firewall_rules())


def format_network(network):
    if network.prefixlen == network.max_prefixlen:
        return str(network.network_address)
    return str(network)


def build_firewall_buckets(entries, chunk=RULE_CHUNK):
    v4_raw, v6_raw = [], []
    for entry in entries:
        try:
            network = ipaddress.ip_network(entry, strict=False)
        except ValueError:
            continue
        if network.version == 4:
            v4_raw.append(network)
        else:
            v6_raw.append(network)
    grouped = collections.defaultdict(list)
    collapsed = 0
    for network in ipaddress.collapse_addresses(v4_raw):
        bucket = int(network.network_address) >> 27
        grouped[f"v4-{bucket:02d}"].append(format_network(network))
        collapsed += 1
    for network in ipaddress.collapse_addresses(v6_raw):
        grouped["v6"].append(format_network(network))
        collapsed += 1
    buckets = {}
    for key in sorted(grouped):
        items = grouped[key]
        if len(items) <= chunk:
            buckets[f"{RULE_PREFIX}{key}"] = items
        else:
            for part, start in enumerate(range(0, len(items), chunk)):
                buckets[f"{RULE_PREFIX}{key}-{part}"] = items[start:start + chunk]
    return buckets, collapsed


def plan_firewall_sync(buckets, state, existing):
    bucket_digests = {
        name: hashlib.sha256(",".join(items).encode()).hexdigest()
        for name, items in buckets.items()
    }
    prev_buckets = state.get("buckets") if state.get("version") == FIREWALL_SCHEMA and isinstance(state.get("buckets"), dict) else {}
    upsert = {}
    for name, items in buckets.items():
        if prev_buckets.get(name) != bucket_digests[name] or existing.get(name, 0) != 1:
            upsert[name] = ",".join(items)
    remove = sorted(name for name in existing if name not in buckets)
    return upsert, remove, bucket_digests


FIREWALL_SYNC_SCRIPT = r"""
$ErrorActionPreference = 'Stop'
$plan = Get-Content -LiteralPath $env:GUARD_FW_PLAN -Raw -Encoding UTF8 | ConvertFrom-Json
$prefix = $env:GUARD_FW_PREFIX
$fw = New-Object -ComObject HNetCfg.FwPolicy2
$existing = @{}
foreach ($rule in $fw.Rules) {
    $rname = $rule.Name
    if ($null -ne $rname -and $rname.StartsWith($prefix, [StringComparison]::Ordinal)) {
        if (-not $existing.ContainsKey($rname)) {
            $existing[$rname] = New-Object System.Collections.ArrayList
        }
        [void]$existing[$rname].Add($rule)
    }
}
foreach ($prop in $plan.upsert.PSObject.Properties) {
    $name = $prop.Name
    $addrs = [string]$prop.Value
    $list = $existing[$name]
    if ($null -ne $list -and $list.Count -eq 1) {
        $rule = $list[0]
        if ($rule.Direction -ne 2) { $rule.Direction = 2 }
        if ($rule.Action -ne 0) { $rule.Action = 0 }
        if ($rule.Profiles -ne 0x7fffffff) { $rule.Profiles = 0x7fffffff }
        if (-not $rule.Enabled) { $rule.Enabled = $true }
        if ($rule.RemoteAddresses -ne $addrs) { $rule.RemoteAddresses = $addrs }
    } else {
        if ($null -ne $list) {
            for ($i = 0; $i -lt $list.Count; $i++) {
                $fw.Rules.Remove($name)
            }
        }
        $rule = New-Object -ComObject HNetCfg.FWRule
        $rule.Name = $name
        $rule.Direction = 2
        $rule.Action = 0
        $rule.Profiles = 0x7fffffff
        $rule.Enabled = $true
        $rule.RemoteAddresses = $addrs
        $fw.Rules.Add($rule)
    }
    Start-Sleep -Milliseconds 35
}
foreach ($name in @($plan.remove)) {
    $list = $existing[$name]
    $count = if ($null -ne $list) { $list.Count } else { 0 }
    for ($i = 0; $i -lt $count; $i++) {
        $fw.Rules.Remove($name)
        Start-Sleep -Milliseconds 10
    }
}
"""


def game_running():
    state = ctypes.c_int(0)
    if shell32.SHQueryUserNotificationState(ctypes.byref(state)) == 0 and state.value == QUNS_RUNNING_D3D_FULL_SCREEN:
        return True
    return any(name.lower() in GAME_PROCESSES for _, name in processes().values())


def firewall_sync_needed():
    try:
        entries = base.BLOCK_FILE.read_text().split()
    except OSError:
        return False
    if not entries:
        return False
    try:
        state = json.loads(FIREWALL_STATE.read_text())
    except (OSError, ValueError):
        return True
    if state.get("version") != FIREWALL_SCHEMA or not isinstance(state.get("buckets"), dict) or not state["buckets"]:
        return True
    digest = hashlib.sha256("\n".join(entries).encode()).hexdigest()
    return state.get("digest") != digest


def code_stamp(files=None):
    stamp = []
    for path in (CODE_FILES if files is None else files):
        try:
            status = path.stat()
        except OSError:
            return None
        stamp.append((str(path), status.st_mtime_ns, status.st_size))
    return tuple(stamp)


def code_valid(files=None):
    for path in (CODE_FILES if files is None else files):
        try:
            compile(path.read_text(encoding="utf-8"), str(path), "exec")
        except (OSError, SyntaxError, ValueError):
            return False
    return True


def apply_block(changed):
    try:
        entries = base.BLOCK_FILE.read_text().split()
    except OSError:
        return None
    if not entries:
        return None
    try:
        state = json.loads(FIREWALL_STATE.read_text())
    except (OSError, ValueError):
        state = {}
    digest = hashlib.sha256("\n".join(entries).encode()).hexdigest()
    existing = existing_firewall_rules()
    if state.get("version") == FIREWALL_SCHEMA and state.get("digest") == digest:
        prev_buckets = state.get("buckets")
        if (isinstance(prev_buckets, dict) and prev_buckets
                and set(existing) == set(prev_buckets)
                and all(count == 1 for count in existing.values())):
            return None
    if not is_admin():
        return "!! Windows firewall block list not updated (needs an elevated run)"
    if game_running():
        return "deferred Windows firewall update (game running)"
    if not _firewall_lock.acquire(blocking=False):
        return None
    try:
        buckets, collapsed = build_firewall_buckets(entries)
        if not buckets:
            return None
        upsert, remove, bucket_digests = plan_firewall_sync(buckets, state, existing)
        if upsert or remove:
            plan_path = core.STATE / "firewall-plan.json"
            plan_path.write_text(json.dumps({"upsert": upsert, "remove": remove}), encoding="utf-8")
            try:
                result = powershell(FIREWALL_SYNC_SCRIPT, timeout=300, below_normal=True,
                                    GUARD_FW_PLAN=plan_path, GUARD_FW_PREFIX=RULE_PREFIX)
            finally:
                try:
                    plan_path.unlink()
                except OSError:
                    pass
            if result.returncode != 0:
                detail = (result.stderr or result.stdout).strip()[:200]
                return f"!! Windows firewall rejected the block list: {detail}"
        temporary = FIREWALL_STATE.with_suffix(".tmp")
        temporary.write_text(json.dumps({
            "version": FIREWALL_SCHEMA,
            "digest": digest,
            "count": len(entries),
            "collapsed": collapsed,
            "buckets": bucket_digests,
        }), encoding="utf-8")
        temporary.replace(FIREWALL_STATE)
        return f"ok Windows firewall blocks {len(entries)} listed addresses ({len(buckets)} rules, {len(upsert)} updated)"
    finally:
        _firewall_lock.release()


base.apply_block = apply_block


def sysmon_running():
    return any(service_running(name) for name in SYSMON_SERVICES)


def health():
    machine = winreg.HKEY_LOCAL_MACHINE
    policy = r"SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy"
    firewall = all(registry_value(machine, rf"{policy}\{profile}", "EnableFirewall", 0) == 1
                   for profile in ("DomainProfile", "StandardProfile", "PublicProfile"))
    realtime = service_running("WinDefend") and not registry_value(
        machine, rf"{DEFENDER}\Real-Time Protection", "DisableRealtimeMonitoring", 0)
    folders = registry_value(
        machine, rf"{DEFENDER}\Windows Defender Exploit Guard\Controlled Folder Access",
        "EnableControlledFolderAccess", 0) == 1
    try:
        beating = core.now() - base.HEARTBEAT.stat().st_mtime < 300
    except OSError:
        beating = False
    ages = [core.now() - (core.LISTS / f"{name}.txt").stat().st_mtime
            for name in core.SOURCES if (core.LISTS / f"{name}.txt").exists()]
    try:
        decoys = all(os.path.exists(path) for path in json.loads(core.CANARY_MANIFEST.read_text()))
    except (OSError, ValueError):
        decoys = False
    return [
        ("capture", "HIGH", sysmon_running(), "Sysmon service", "Sysmon 서비스"),
        ("analyzer", "HIGH", beating, "analyzer", "분석기"),
        ("defender", "HIGH", realtime, "Defender real-time protection", "Defender 실시간 보호"),
        ("firewall", "MEDIUM", firewall, "Windows firewall", "Windows 방화벽"),
        ("block", "MEDIUM", bool(firewall_rules()), "firewall block list", "방화벽 차단 목록"),
        ("folders", "LOW", folders, "controlled folder access", "제어된 폴더 액세스"),
        ("lists", "MEDIUM", len(ages) == len(core.SOURCES) and max(ages) < 48 * 3600,
         "threat lists are current", "차단 목록 갱신"),
        ("decoys", "MEDIUM", decoys, "decoy files", "미끼 파일"),
    ]


core.health = health


_mirror_tree = (None, {})
_mirror_clean = {}


def mirror_clean(path):
    global _mirror_tree
    try:
        target = Path(path)
        relative = target.relative_to(MIRROR).as_posix()
        stamp = MIRROR_TREE.stat().st_mtime_ns
        if _mirror_tree[0] != stamp:
            _mirror_tree = (stamp, json.loads(MIRROR_TREE.read_text(encoding="utf-8")))
            _mirror_clean.clear()
        status = target.stat()
        key = (relative, status.st_mtime_ns, status.st_size)
        if key in _mirror_clean:
            return _mirror_clean[key]
        data = target.read_bytes()
    except (OSError, ValueError):
        return False
    if len(_mirror_clean) > 4096:
        _mirror_clean.clear()
    blob = hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()
    _mirror_clean[key] = _mirror_tree[1].get(relative) == blob
    return _mirror_clean[key]


core.git_clean = mirror_clean


def expand(text):
    text = os.path.expandvars(text.strip())
    lowered = text.lower()
    if lowered.startswith("\\??\\"):
        return text[4:]
    if lowered.startswith("\\systemroot\\"):
        return str(WINDIR) + text[11:]
    if lowered.startswith(("system32\\", "syswow64\\")):
        return str(WINDIR / text)
    return text


def split_command(command):
    command = expand(command)
    if command.startswith('"'):
        end = command.find('"', 1)
        if end > 0:
            return command[1:end], command[end + 1:]
    parts = command.split(" ")
    for count in range(1, len(parts) + 1):
        candidate = " ".join(parts[:count])
        for suffix in ("", ".exe"):
            if os.path.isfile(candidate + suffix):
                return candidate + suffix, " ".join(parts[count:])
    return parts[0], " ".join(parts[1:])


def located(path):
    if "\\" in path:
        return path
    inbox = WINDIR / "System32" / path
    return str(inbox) if inbox.is_file() else ""


def file_mark(path):
    path = located(path)
    if not path:
        return ""
    if not os.path.isfile(path):
        return "missing"
    kind, detail = signature(path)
    if kind == "system":
        return ""
    if kind in core.TRUSTED_SIGS:
        return hashlib.sha256(f"{kind}:{detail}".encode()).hexdigest()[:16]
    return core.content_mark(path) or "missing"


def class_server(clsid):
    root = winreg.HKEY_CLASSES_ROOT
    packages = registry_keys(root, rf"PackagedCom\ClassIndex\{clsid}")
    if packages:
        parts = sorted(packages)[-1].split("_")
        return f"package {parts[0]}_{parts[-1]}"
    for kind in ("InprocServer32", "LocalServer32"):
        server = registry_value(root, rf"CLSID\{clsid}\{kind}", "")
        if server:
            return str(server)
    return ""


def launched(command):
    programs, scripts, packages = [], [], []
    for action in command.split(" ; "):
        if action.startswith("com {"):
            action = action.partition("} ")[2]
            if action.startswith("package "):
                packages.append(action[8:])
                continue
        if not action:
            continue
        program, rest = split_command(action)
        programs.append(program)
        if os.path.basename(program).lower() in INTERPRETERS:
            for script in dict.fromkeys(SCRIPT_PATH_RE.findall(os.path.expandvars(rest))):
                script = script[script.rfind(":\\") - 1:]
                if os.path.isfile(script):
                    scripts.append(script)
    return programs, scripts, packages


def tracked(command, *libraries):
    programs, scripts, _ = launched(command)
    marks = [file_mark(program) for program in programs]
    marks += [core.content_mark(script) or "missing" for script in scripts]
    marks += [file_mark(expand(library)) for library in libraries]
    target = ",".join(mark for mark in marks if mark)
    return VERSION_RE.sub(r"\\*\\", " | ".join([command, *libraries])) + (f" target={target}" if target else "")


def owner(command, *libraries):
    programs, scripts, packages = launched(command)
    found = []
    for family in packages:
        if (WINDIR / "SystemApps" / family).is_dir():
            found.append(OWNER_LABELS["system"])
        elif family.endswith(MICROSOFT_PUBLISHERS):
            found.append(OWNER_LABELS["microsoft"])
        else:
            found.append((3, "app package"))
    for program in programs + [expand(library) for library in libraries]:
        program = located(program)
        if program.lower().endswith(".lnk"):
            found.append((3, "shortcut"))
        elif program:
            kind, detail = signature(program)
            found.append(OWNER_LABELS.get(kind) or (2, f"signed: {detail}"))
    for script in scripts:
        if signature(script)[0] == "system":
            found.append(OWNER_LABELS["system"])
        elif MIRROR not in Path(script).parents:
            found.append((3, "script"))
        elif mirror_clean(script):
            found.append((2, "dotfiles"))
        else:
            found.append((6, "dotfiles, NOT AS COMMITTED"))
    if command.startswith("com {") and not found:
        found.append((4, "handler not registered"))
    return max(found) if found else (0, "")


_task_commands = {}


def task_command(path):
    try:
        status = path.stat()
    except OSError:
        return None
    key = (str(path), status.st_mtime_ns, status.st_size)
    if key in _task_commands:
        return _task_commands[key]
    try:
        raw = path.read_bytes()
    except OSError:
        return None
    text = raw.decode("utf-16" if raw[:2] in (b"\xff\xfe", b"\xfe\xff") else "utf-8", errors="replace")
    actions = re.findall(r"<Command>(.*?)</Command>(?:\s*<Arguments>(.*?)</Arguments>)?", text, re.S)
    if actions:
        value = " ; ".join(html.unescape(" ".join(part for part in action if part)) for action in actions)
    else:
        handler = re.search(r"<ClassId>(.*?)</ClassId>", text)
        value = f"com {handler.group(1)} {class_server(handler.group(1))}".rstrip() if handler else ""
    if len(_task_commands) > 4096:
        _task_commands.clear()
    _task_commands[key] = value
    return value


_owners = {}


def persistence_snapshot():
    snapshot, merged = {}, {}

    def launch(key, command, *libraries):
        merged.setdefault(key, set()).add((tracked(command, *libraries), owner(command, *libraries)))
        snapshot[key] = " ;; ".join(sorted(value for value, _ in merged[key]))
        _owners[key] = max(rated for _, rated in merged[key])[1]

    current, machine = winreg.HKEY_CURRENT_USER, winreg.HKEY_LOCAL_MACHINE
    run_keys = [
        ("HKCU", current, r"Software\Microsoft\Windows\CurrentVersion\Run"),
        ("HKCU", current, r"Software\Microsoft\Windows\CurrentVersion\RunOnce"),
        ("HKCU", current, r"Software\Microsoft\Windows\CurrentVersion\Policies\Explorer\Run"),
        ("HKLM", machine, r"SOFTWARE\Microsoft\Windows\CurrentVersion\Run"),
        ("HKLM", machine, r"SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce"),
        ("HKLM", machine, r"SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer\Run"),
        ("HKLM", machine, r"SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run"),
        ("HKLM", machine, r"SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\RunOnce"),
    ]
    for hive, root, key in run_keys:
        for name, data in registry_values(root, key).items():
            launch(f"run:{hive}\\{key}\\{name}", str(data))

    startup = r"Microsoft\Windows\Start Menu\Programs\Startup"
    for folder in (ROAMING / startup, PROGRAM_DATA / startup):
        if folder.is_dir():
            for entry in sorted(folder.iterdir()):
                digest = core.file_digest(entry) if entry.is_file() else "folder"
                if digest and entry.name.lower() != "desktop.ini":
                    snapshot[f"startup:{entry}"] = digest

    tasks = WINDIR / "System32/Tasks"
    for folder, _, files in os.walk(tasks):
        for name in sorted(files):
            path = Path(folder) / name
            command = task_command(path)
            if command is not None:
                launch("task:\\" + ROTATING_NAME_RE.sub("*", str(path.relative_to(tasks))), command)

    services = r"SYSTEM\CurrentControlSet\Services"
    names = registry_keys(machine, services)
    known = set(names)
    for name in names:
        if SESSION_SUFFIX_RE.search(name) and SESSION_SUFFIX_RE.sub("", name) in known:
            continue
        start = registry_value(machine, rf"{services}\{name}", "Start")
        image = registry_value(machine, rf"{services}\{name}", "ImagePath")
        if image is None or start is None or start > 2:
            continue
        library = registry_value(machine, rf"{services}\{name}\Parameters", "ServiceDll")
        launch(f"service:{name}", str(image), *([str(library)] if library else []))

    logon = r"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon"
    for name in ("Shell", "Userinit"):
        value = registry_value(machine, logon, name)
        if value:
            snapshot[f"setting:Winlogon\\{name}"] = str(value)
    injected = registry_value(machine, r"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Windows", "AppInit_DLLs")
    if injected:
        snapshot["setting:AppInit_DLLs"] = str(injected)
    hijacks = r"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options"
    for name in registry_keys(machine, hijacks):
        debugger = registry_value(machine, rf"{hijacks}\{name}", "Debugger")
        if debugger:
            snapshot[f"setting:Debugger\\{name}"] = str(debugger)
    for kind in ("Paths", "Processes", "Extensions"):
        for name in registry_values(machine, rf"{DEFENDER}\Exclusions\{kind}"):
            snapshot[f"setting:Defender exclusion\\{kind}\\{name}"] = "present"
    internet = r"Software\Microsoft\Windows\CurrentVersion\Internet Settings"
    if registry_value(current, internet, "ProxyEnable", 0):
        snapshot["setting:Proxy"] = str(registry_value(current, internet, "ProxyServer", ""))
    script = registry_value(current, internet, "AutoConfigURL")
    if script:
        snapshot["setting:Proxy script"] = str(script)

    documents = HOME / "Documents"
    watched = [
        WINDIR / "System32/drivers/etc/hosts", HOME / ".ssh/authorized_keys",
        PROGRAM_DATA / "ssh/administrators_authorized_keys", HOME / ".wslconfig",
        documents / "WindowsPowerShell/Microsoft.PowerShell_profile.ps1",
        documents / "WindowsPowerShell/profile.ps1",
        documents / "PowerShell/Microsoft.PowerShell_profile.ps1",
        WINDIR / "System32/WindowsPowerShell/v1.0/profile.ps1",
    ]
    for path in watched:
        digest = core.file_digest(path)
        if digest:
            snapshot[f"file:{path}"] = digest
    hooks = run(["git", "config", "--global", "core.hooksPath"]).stdout.strip()
    if hooks:
        snapshot["setting:git core.hooksPath"] = hooks
    return snapshot


def persistence_row(key, value):
    kind, _, target = key.partition(":")
    if kind == "file":
        return core.short_path(target, 60), "", ""
    if kind == "startup":
        return Path(target).name, "", ""
    name = target.rsplit("\\", 1)[-1] if kind in ("run", "task") else target
    command = COM_CLASS_RE.sub("COM: ", value.partition(" target=")[0]).replace(str(HOME), "~")
    if len(command) > 80:
        command = command[:79] + "…"
    return name[:44], command, _owners.get(key, "")


core.persistence_snapshot = persistence_snapshot
core.persistence_row = persistence_row
core.PERSISTENCE_GROUPS = (
    ("run:", "At logon (Run keys)"),
    ("startup:", "At logon (Startup folder)"),
    ("task:", "Scheduled tasks"),
    ("service:", "Services and drivers started at boot"),
    ("", "Watched settings and files"),
)


def setup_steps():
    steps = []
    if not sysmon_running():
        steps.append("Sysmon: the service is not running; re-run install.linux.sh from an elevated terminal")
    if not core.BASELINE.exists():
        steps.append("guard (Windows): run guard check from the elevated terminal, review the startup "
                     "items, then guard check --accept")
    return steps


core.setup_steps = setup_steps


def listeners():
    table = processes()
    rows = []
    for line in run([str(WINDIR / "System32/netstat.exe"), "-ano", "-p", "TCP"]).stdout.splitlines():
        parts = line.split()
        if len(parts) == 5 and parts[0] == "TCP" and parts[2].endswith(":0") and parts[4].isdigit():
            pid = int(parts[4])
            rows.append(f"{parts[1]:<28} {table.get(pid, (0, '?'))[1]} ({pid})")
    return rows


base.listeners = listeners


class Watcher(base.Watcher):
    label = "Windows"

    def __init__(self, db, source):
        super().__init__(db, source)
        self._code_stamp = code_stamp()

    def reload_self(self):
        global _watch_mutex
        self.follower.save()
        self.db.commit()
        self.db.close()
        if _watch_mutex:
            kernel32.CloseHandle(_watch_mutex)
            _watch_mutex = None
        flags = getattr(subprocess, "CREATE_NO_WINDOW", 0) | getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0)
        subprocess.Popen(
            [sys.executable, "-I", "-B", str(Path(__file__).resolve()), "watch"],
            close_fds=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            creationflags=flags,
        )
        sys.exit(0)

    def _wait(self, timeout):
        if getattr(self.follower, "drops", None) and self.follower.drops.queue:
            return
        sysmon = getattr(self.follower, "sysmon", None)
        if sysmon and sysmon.handle and sysmon.signal:
            kernel32.WaitForSingleObject(sysmon.signal, int(max(0.05, min(timeout, 5.0)) * 1000))
            return
        super()._wait(timeout)

    def handle(self, event):
        kind = event["kind"]
        if kind == "dns":
            for answer in event["answers"]:
                self.names[answer] = event["name"]
                self.resolvers[answer] = (event["proc"], event["pid"], event["ts"])
            if event["name"]:
                self.inspect_lookup(event, event["name"])
        elif kind == "persist":
            self.timers["startup"] = core.now() - 1790
        elif kind == "wmi":
            self.alert("MEDIUM", "startup", f"wmi|{event['detail'][:80]}",
                       f"WMI event subscription changed: {event['detail'][:200]}")
        elif kind == "sysmon-config":
            self.alert("MEDIUM", "health:sysmon-config", "sysmon-config", "the Sysmon configuration was changed")
        else:
            super().handle(event)

    def check_startup(self):
        for key, value, change, detail in core.startup_changes() or []:
            state, _, reason = change.partition(": ")
            programs, _, _ = launched(value.partition(" target=")[0])
            routine = (key.startswith("service:") and _owners.get(key) == OWNER_LABELS["system"][1]
                       and not any(os.path.basename(p).lower() in LAUNCHERS for p in programs))
            self.alert("LOW" if routine else "MEDIUM", "startup", f"{key}|{value}",
                       f"{state} startup item: {detail}" + (f" ({reason})" if reason else ""))

    def toast(self, heading, body):
        powershell(
            "[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, "
            "ContentType=WindowsRuntime] > $null; "
            "$m = [Windows.UI.Notifications.ToastNotificationManager]; "
            "$x = $m::GetTemplateContent([Windows.UI.Notifications.ToastTemplateType]::ToastText02); "
            "$t = $x.GetElementsByTagName('text'); "
            "$t.Item(0).AppendChild($x.CreateTextNode($env:GUARD_HEADING)) > $null; "
            "$t.Item(1).AppendChild($x.CreateTextNode($env:GUARD_BODY)) > $null; "
            "$m::CreateToastNotifier($env:GUARD_APP).Show([Windows.UI.Notifications.ToastNotification]::new($x))",
            GUARD_HEADING=heading, GUARD_BODY=body, GUARD_APP=TOAST_APP)

    @staticmethod
    def is_quiet_hour(state_path, hour=None):
        start, end = 0, 8
        try:
            state = json.loads(state_path.read_text(encoding="utf-8"))
            if "quiet_hours" in state:
                qh = state["quiet_hours"]
                if qh is None:
                    return False
                if isinstance(qh, list) and len(qh) == 2 and all(
                    isinstance(v, int) and not isinstance(v, bool) for v in qh
                ):
                    start, end = qh
        except (OSError, ValueError, TypeError):
            pass
        hour = datetime.datetime.now().hour if hour is None else hour
        if start < end:
            return start <= hour < end
        if start > end:
            return hour >= start or hour < end
        return False

    def deliver(self, text):
        try:
            config = json.loads(base.TELEGRAM_CONFIG.read_text(encoding="utf-8"))
            payload = {"chat_id": config["user_id"], "text": text}
            if self.is_quiet_hour(base.TELEGRAM_CONFIG.with_name("state.json")):
                payload["disable_notification"] = "true"
            body = urllib.parse.urlencode(payload).encode()
            url = f"https://api.telegram.org/bot{config['token']}/sendMessage"
            urllib.request.urlopen(urllib.request.Request(url, data=body), timeout=15).close()
        except (OSError, ValueError, KeyError) as error:
            print(f"{core.stamp(core.now())} telegram notification failed: {type(error).__name__}", flush=True)

    def probe(self):
        try:
            socket.getaddrinfo("dns.msftncsi.com", 80)
        except OSError:
            pass

    def tick(self):
        if self.due("code", 60):
            stamp = code_stamp()
            if (stamp is not None and self._code_stamp is not None and stamp != self._code_stamp
                    and not _firewall_lock.locked() and code_valid()):
                self.reload_self()
        if self.due("firewall", 300):
            if not _firewall_lock.locked() and firewall_sync_needed() and not game_running():
                threading.Thread(target=apply_block, args=(False,), daemon=True).start()
        if not self.due("inbox", 5):
            return
        try:
            names = sorted(name for name in os.listdir(INBOX) if name.endswith(".json"))
        except OSError:
            return
        for name in names[:5]:
            path = INBOX / name
            try:
                message = json.loads(path.read_text(encoding="utf-8"))
                self.toast(str(message["heading"])[:120], str(message["body"])[:240])
            except (OSError, ValueError, KeyError, TypeError):
                pass
            try:
                path.unlink()
            except OSError:
                pass


_create_decoys = core.cmd_init


def cmd_init(_):
    _create_decoys(None)
    INBOX.mkdir(parents=True, exist_ok=True)
    run([str(WINDIR / "System32/attrib.exe"), "+h", str(core.CANARY_DIR)])
    return 0


def cmd_check(args):
    if args.accept and not is_admin():
        print("!! guard check --accept needs the elevated terminal on Windows: the analyzer runs elevated "
              "and sees startup items a normal terminal cannot read")
        return 1
    core.check_network()
    core.check_persistence(args.accept, args.all)
    return 0


def cmd_watch(_):
    global _watch_mutex
    core.STATE.mkdir(parents=True, exist_ok=True)
    if sys.stdout is None or Path(sys.executable).stem.lower() == "pythonw":
        sys.stdout = sys.stderr = open(core.STATE / "watch.log", "a", buffering=1, encoding="utf-8")
    _watch_mutex = kernel32.CreateMutexW(None, False, "Local\\dotfiles-guard")
    if ctypes.get_last_error() == 183:
        if _watch_mutex:
            kernel32.CloseHandle(_watch_mutex)
            _watch_mutex = None
        return 0
    INBOX.mkdir(parents=True, exist_ok=True)
    Watcher(signature_db(), EventSource()).run()


core.cmd_init = cmd_init
core.cmd_check = cmd_check
core.cmd_watch = cmd_watch

if __name__ == "__main__":
    if sys.stdout is not None:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    raise SystemExit(core.main())
