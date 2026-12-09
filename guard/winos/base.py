import array
import ipaddress
import json
import os
import re
import socket
import struct
import sys
from bisect import bisect_left, bisect_right
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import guard as core  # noqa: E402

BLOCK_SOURCES = ("feodo", "tif-ip")
BLOCK_FILE = core.STATE / "block.txt"
HEARTBEAT = core.STATE / "heartbeat"
UDP_REPEAT_SECONDS = 3600
UDP_STORED_PER_HOUR = 120
FOLD_PATHS = os.name == "nt"

core.LULU_SOURCES = ()
core.parse_line = lambda event: event


def is_path(value):
    return value.startswith(("/", "[")) or value[1:3] == ":\\"


def allow_entries():
    try:
        lines = core.ALLOW_FILE.read_text(encoding="utf-8").splitlines()
    except OSError:
        return set()
    return {line.strip() for line in lines if line.strip() and not line.startswith("#")}


def fold(value):
    return value.lower() if FOLD_PATHS else value


_find_beacons = core.find_beacons


def find_beacons(db, window):
    accepted = {fold(entry) for entry in allow_entries() if "|" in entry}
    return [finding for finding in _find_beacons(db, window)
            if fold(f"{finding['path'] or finding['proc']}|{finding['target']}") not in accepted]


core.find_beacons = find_beacons


class Blocklist(core.Blocklist):
    def __init__(self):
        super().__init__()
        self.hosts4 = {}
        self.hosts6 = {}
        self.names = {}

    def load(self):
        self.loaded = core.now()
        hosts4, hosts6, ranges, names = {}, {}, [], {}
        for name, (kind, _) in core.SOURCES.items():
            path = core.LISTS / f"{name}.txt"
            if not path.exists():
                continue
            entries = path.read_text().split()
            if kind == "ip":
                packed = []
                for entry in entries:
                    if ":" in entry:
                        hosts6.setdefault(entry, name)
                    else:
                        packed.append(struct.unpack("!I", socket.inet_aton(entry))[0])
                hosts4[name] = array.array("I", sorted(packed))
            elif kind == "cidr":
                for entry in entries:
                    network = ipaddress.ip_network(entry)
                    ranges.append((int(network.network_address), int(network.broadcast_address), name))
            else:
                names[name] = array.array("q", sorted(hash(entry) for entry in entries))
        ranges.sort()
        self.hosts4, self.hosts6, self.ranges, self.names = hosts4, hosts6, ranges, names
        self.starts = [r[0] for r in ranges]
        allow = {entry for entry in allow_entries() if "|" not in entry}
        self.allow = {a.lower() for a in allow if not is_path(a)}
        self.allow_prefixes = tuple(a.lower() if FOLD_PATHS else a for a in allow if is_path(a))

    def allowed(self, *values):
        for value in values:
            if not value:
                continue
            if is_path(value):
                if (value.lower() if FOLD_PATHS else value).startswith(self.allow_prefixes):
                    return True
            elif value.lower() in self.allow:
                return True
        return False

    def ip_hit(self, address):
        if ":" in address:
            return self.hosts6.get(address)
        try:
            value = struct.unpack("!I", socket.inet_aton(address))[0]
        except OSError:
            return None
        for name, values in self.hosts4.items():
            index = bisect_left(values, value)
            if index < len(values) and values[index] == value:
                return name
        index = bisect_right(self.starts, value) - 1
        if index >= 0 and self.ranges[index][1] >= value:
            return self.ranges[index][2]
        return None

    def domain_hit(self, name):
        labels = name.lower().rstrip(".").split(".")
        for start in range(len(labels) - 1):
            candidate = ".".join(labels[start:])
            key = hash(candidate)
            for source, values in self.names.items():
                index = bisect_left(values, key)
                if index < len(values) and values[index] == key:
                    return source, candidate
        return None


core.Blocklist = Blocklist


def write_block_file():
    entries = set()
    for name in BLOCK_SOURCES:
        path = core.LISTS / f"{name}.txt"
        if path.exists():
            entries.update(path.read_text().split())
    entries -= allow_entries()
    if not entries:
        return False
    text = "\n".join(sorted(entries)) + "\n"
    try:
        if BLOCK_FILE.read_text() == text:
            return False
    except OSError:
        pass
    temporary = BLOCK_FILE.with_suffix(".tmp")
    temporary.write_text(text)
    temporary.replace(BLOCK_FILE)
    return True


def apply_block(changed):
    return None


_download_lists = core.update_lists


def update_lists(quiet=False):
    ok = _download_lists(quiet)
    changed = write_block_file()
    message = apply_block(changed)
    if message and not quiet:
        print(f"    {message}")
    return ok


core.update_lists = update_lists


TELEGRAM_CONFIG = None


def telegram_connected():
    return TELEGRAM_CONFIG is not None and TELEGRAM_CONFIG.exists()


class Watcher(core.Watcher):
    label = ""

    def __init__(self, db, source):
        super().__init__(db)
        self.follower = source
        self.host = f"{socket.gethostname()} {self.label}".strip()
        self.probed = 0
        self.udp_peers = {}
        self.udp_stored = {}

    def resolve_path(self, event):
        path = event.get("path") or ""
        if path:
            self.paths[event["proc"]] = path
            return path
        return self.paths.get(event["proc"], "")

    def record(self, event):
        if event["kind"] != "udp" or not event["out"]:
            super().record(event)
            return
        moment, program, peer = event["ts"], event["path"] or event["proc"], event["dst"]
        if moment - self.udp_peers.get((program, peer), 0) < UDP_REPEAT_SECONDS:
            return
        if len(self.udp_peers) > 16384:
            self.udp_peers.clear()
        self.udp_peers[(program, peer)] = moment
        started, stored = self.udp_stored.get(program, (moment, 0))
        if moment - started >= 3600:
            started, stored = moment, 0
        self.udp_stored[program] = (started, stored + 1)
        if stored < UDP_STORED_PER_HOUR:
            super().record(event)
            return
        try:
            reachable = ipaddress.ip_address(peer.split("%")[0]).is_global
        except ValueError:
            return
        if reachable:
            self.inspect(event, self.resolve_path(event), peer, self.names.get(peer, ""))

    def handle(self, event):
        if event["kind"] == "malformed":
            self.alert("MEDIUM", "capture", "malformed",
                       f"the capture produced a line that does not parse: {event['text'][:120]}")
            return
        super().handle(event)

    def notify(self, heading, title, detail="", advice=""):
        self.notified = [t for t in self.notified if core.now() - t < core.NOTIFY_WINDOW]
        if len(self.notified) >= core.NOTIFY_LIMIT:
            self.suppressed += 1
            return
        self.notified.append(core.now())
        self.toast(f"{heading} · {self.label}", f"{title} {detail}"[:240])
        lines = [f"🛡 {heading} · {self.host}", title]
        if detail:
            lines.append(detail)
        if advice:
            lines.append(f"→ {advice}")
        if self.suppressed:
            lines.append(f"(그사이 알림 {self.suppressed}건은 보내지 않았어요. guard report)")
            self.suppressed = 0
        self.send("\n".join(lines))

    def send(self, text):
        if telegram_connected():
            self.deliver(text)

    def deliver(self, text):
        super().send(text)

    def drain_inbox(self):
        digest = ("digest", None) in self.inbox
        super().drain_inbox()
        if digest and not telegram_connected():
            summary = brief(self.db, 7).splitlines()
            self.toast(f"guard 주간 점검 · {self.label}", " · ".join(summary[1:3] + ["자세히: guard brief"])[:240])

    def flush_pending(self):
        super().flush_pending()
        if self.due("heartbeat", 60):
            try:
                HEARTBEAT.write_text(f"{core.now():.0f}\n")
            except OSError:
                pass
        self.tick()

    def toast(self, heading, body):
        pass

    def probe(self):
        pass

    def tick(self):
        pass

    def check_capture(self, slept):
        idle = core.now() - self.follower.last_data
        if slept or idle < 1800:
            if slept:
                self.follower.last_data = core.now()
            self.probed = 0
        elif not self.probed:
            self.probed = core.now()
            self.probe()
        elif core.now() - self.probed > 120:
            self.alert("MEDIUM", "capture", "stalled",
                       "connection capture has produced nothing for 30 minutes; run: guard status")


def brief(db, days):
    since = core.now() - days * 86400
    lines = [f"🛡 guard 점검 · {socket.gethostname()} {LABEL} · 최근 {days}일"]
    broken = [ko for _, _, ok, _, ko in core.health() if not ok]
    lines.append("상태: 전부 정상 ✅" if not broken else "상태: ⚠️ " + ", ".join(broken) + " 확인 필요")
    conns = db.execute("SELECT COUNT(*) FROM conn WHERE ts>?", (since,)).fetchone()[0]
    counts = dict(db.execute("SELECT sev, COUNT(*) FROM alert WHERE ts>? GROUP BY sev", (since,)).fetchall())
    lines.append(f"연결 {conns:,}건 · 높음 {counts.get('HIGH', 0)} · 중간 {counts.get('MEDIUM', 0)} "
                 f"· 낮음 {counts.get('LOW', 0)}")
    for sev, kind, text in db.execute(
        "SELECT sev, kind, text FROM alert WHERE ts>? AND sev!='LOW' ORDER BY ts DESC LIMIT 5", (since,)
    ):
        title = core.ALERT_KO.get(kind.split(":")[0], (kind,))[0]
        lines.append(f" · [{core.SEVERITY_KO[sev]}] {title}: {text[:110]}")
    fresh = [os.path.basename(path.replace("\\", "/")) for (path,) in db.execute(
        "SELECT path FROM binary WHERE first_ts>? ORDER BY first_ts DESC", (since,))]
    if fresh:
        lines.append(f"처음 본 프로그램 {len(fresh)}개: " + ", ".join(fresh[:6]) + (" …" if len(fresh) > 6 else ""))
    changes = core.startup_changes()
    if changes is None:
        lines.append("자동 실행 항목: 기준선이 없어요. 터미널에서 guard check 후 guard check --accept")
    elif changes:
        lines.append(f"자동 실행 항목: 새로 생기거나 바뀐 것 {len(changes)}개")
        lines.extend(f" · {detail[:110]}" for _, _, _, detail in changes[:5])
        lines.append("   확인했으면 터미널에서 guard check --accept")
    else:
        lines.append("자동 실행 항목: 변화 없음")
    scanned = db.execute("SELECT value FROM meta WHERE key='packages'").fetchone()
    if scanned:
        result = json.loads(scanned[0])
        found = result["malicious"]
        lines.append(f"악성 패키지: {'없음' if not found else ', '.join(found)[:200]} "
                     f"({core.stamp(result['ts'])} 검사)")
    steps = core.setup_steps()
    if steps:
        lines.append(f"남은 설정 {len(steps)}개: 터미널에서 guard status")
    return "\n".join(lines)


core.brief = brief
LABEL = ""


def cmd_status(_):
    print("==> Protection")
    for _, _, ok, label, _ in core.health():
        print(f"    {core.mark(ok)} {label}")

    print("==> Threat lists")
    for name in core.SOURCES:
        path = core.LISTS / f"{name}.txt"
        if path.exists():
            count = sum(1 for _ in path.open())
            hours = (core.now() - path.stat().st_mtime) / 3600
            print(f"    {core.mark(hours < 48)} {name}: {count} entries, {hours:.0f}h old")
        else:
            print(f"    !! {name}: missing")

    print("==> Decoy files")
    try:
        manifest = json.loads(core.CANARY_MANIFEST.read_text())
        intact = all(os.path.exists(path) for path in manifest)
        print(f"    {core.mark(intact)} {len(manifest)} files in {core.CANARY_DIR}")
    except (OSError, ValueError):
        print("    !! not set up (run: guard init)")

    if core.DB_PATH.exists():
        db = core.open_db()
        since = core.now() - 86400
        conns = db.execute("SELECT COUNT(*) FROM conn WHERE ts>?", (since,)).fetchone()[0]
        print("==> Last 24h")
        print(f"    {conns} connections recorded")
        for sev, count in db.execute(
            "SELECT sev, COUNT(*) FROM alert WHERE ts>? GROUP BY sev ORDER BY sev", (since,)
        ):
            print(f"    {count} {sev} alerts")
        remaining = core.db_created(db) + core.LEARNING_SECONDS - core.now()
        if remaining > 0:
            print(f"    learning period: {remaining / 3600:.0f}h left (only HIGH alerts notify)")
    print("==> Notifications")
    print("    ok Windows toast")
    print("    ok Telegram" if telegram_connected() else "    -- Telegram: no bot on this PC (optional)")
    steps = core.setup_steps()
    if steps:
        print(f"==> Left for you to do ({len(steps)})")
        for step in steps:
            print(f"    !! {step}")
    return 0


core.cmd_status = cmd_status


def listeners():
    return []


def check_network():
    print("==> Programs that used the network in the last 24h, outside the trusted set")
    if not core.DB_PATH.exists():
        print("    no capture history yet")
        return
    db = core.open_db()
    rows = db.execute(
        "SELECT path, COUNT(*), COUNT(DISTINCT dst) FROM conn WHERE ts>? AND path!='' "
        "AND proto IN ('tcp','quic','udp') GROUP BY path ORDER BY 2 DESC", (core.now() - 86400,)
    ).fetchall()
    counts = {}
    flagged = 0
    for path, conns, peers in rows:
        sig, detail = core.signature(path)
        counts[sig] = counts.get(sig, 0) + 1
        if sig in core.TRUSTED_SIGS:
            continue
        flagged += 1
        if path.startswith(core.SUSPICIOUS_PREFIXES):
            note = "TEMP/DOWNLOAD LOCATION"
        elif path.startswith(core.DEV_PREFIXES):
            note = "dev tool location"
        else:
            note = "unusual location"
        print(f"    {core.describe_sig(sig, detail):<10} {conns:>5} conns {peers:>4} hosts  {path}  ({note})")
    if not flagged:
        print("    none")
    print("    summary: " + ", ".join(f"{k}={v}" for k, v in sorted(counts.items())))

    print("==> Listening ports")
    rows = listeners()
    for row in rows:
        print(f"    {row}")
    if not rows:
        print("    none")


core.check_network = check_network
_same_state = core.same_state
DIGEST_RE = re.compile(r"[0-9a-f]{16}")


def same_state(previous, value):
    if _same_state(previous, value):
        return True
    if previous is None:
        return False
    head, _, marks = value.partition(" target=")
    old_head, _, old_marks = previous.partition(" target=")
    marks, old_marks = marks.split(","), old_marks.split(",")
    return head == old_head and len(marks) == len(old_marks) and all(
        new == old or (new == "git-clean" and DIGEST_RE.fullmatch(old)) for old, new in zip(old_marks, marks))


core.same_state = same_state
core.GUIDE_KO = """guard 사용 안내 (WinOS)

■ 평소
따로 할 일은 없어요. 수집·분석·목록 갱신은 자동이고, 문제가 생기면 Windows 알림으로 알려요.
텔레그램 봇이 연결된 PC에서는 채팅으로도 알리고, 아래 명령을 /guard, /guard report 처럼 보낼 수 있어요.

■ 알림이 올 때
· 높음: 바로 확인하세요. 알림 끝의 화살표(→) 줄이 할 일이에요.
· 중간: 급하지 않아요. 아는 프로그램인지만 확인하세요.
· 미끼 파일 알림이 진짜 같으면 네트워크부터 끊으세요.

■ 점검 순서 (의심될 때)
1. guard — 도구가 전부 켜져 있는지
2. guard report — 최근 알림과 연결이 많은 프로그램
3. guard check — 자동 실행 항목에 + 표시(새 항목)가 있는지
4. 이상 없으면 guard check --accept

■ 감염이 확실할 때
1. 네트워크를 끊고 PC를 초기화해요.
2. 다른 기기에서 Google, GitHub, Cloudflare, Oracle Cloud, Telegram, Bitwarden을 "모든 기기에서 로그아웃"해요.
3. 클라우드 토큰과 SSH 키를 새로 발급하고, 서버에 등록된 옛 키를 지워요.
4. 그다음 install.linux.sh로 복구해요.
초기화는 PC만 깨끗하게 해요. 2번과 3번을 빼면 훔친 토큰으로 계속 들어올 수 있어요.

■ 프로그램을 설치한 뒤
guard check 로 새 항목을 확인하고, guard check --accept 로 기록하세요.
"""
