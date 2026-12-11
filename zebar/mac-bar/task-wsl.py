"""Read-only sampling and PID-scoped controls for an already running WSL distribution."""
import collections
import functools
import json
import os
import random
from pathlib import Path
import re
import runpy
import select
import shutil
import signal
import subprocess
import sys
import time

PAGE = os.sysconf("SC_PAGE_SIZE") / 1048576
HZ = os.sysconf("SC_CLK_TCK")
CORES = os.cpu_count() or 1
PSS_EVERY = 15
memhogs = Path.home() / ".local/bin/memhogs"
helpers = runpy.run_path(str(memhogs)) if memhogs.is_file() else {}
cache = {}
samples = collections.deque()
panes = {}
ports = {}
last_context = -100.0
BOUNDARY = ("init", "systemd", "tmux", "bash", "zsh", "sh", "fish", "login")
BOOT = Path("/proc/sys/kernel/random/boot_id").read_text().strip()
HOME = Path.home()
MARKERS = ("package.json", "pyproject.toml", "Cargo.toml", "go.mod", "pom.xml",
           "build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts")
VENDORED = {"node_modules", "site-packages", ".gradle", ".m2", ".cargo", ".cache"}


def read(path):
    try:
        return Path(path).read_bytes().decode(errors="replace")
    except OSError:
        return ""


def run(args):
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=0.8).stdout
    except (OSError, subprocess.SubprocessError):
        return ""


def stat(pid):
    raw = read(f"/proc/{pid}/stat")
    return raw[raw.rfind(")") + 2:].split()


def context():
    global panes, ports
    panes = {}
    fmt = "#{pane_pid}\t#{session_name}:#{window_index}.#{pane_index}\t#{window_name}\t#{pane_title}"
    tmux = shutil.which("tmux") or "/home/linuxbrew/.linuxbrew/bin/tmux"
    for line in run([tmux, "list-panes", "-a", "-F", fmt]).splitlines():
        f = line.split("\t")
        if len(f) == 4 and f[0].isdigit():
            title = f[3] if f[3] and f[3] != os.uname().nodename else f[2]
            panes[int(f[0])] = (f[1], title)
    ports = {}
    for line in run(["ss", "-ltnpH"]).splitlines():
        f = line.split()
        if len(f) > 3 and (port := f[3].rsplit(":", 1)[-1]).isdigit():
            for pid in re.findall(r"pid=(\d+)", line):
                ports.setdefault(int(pid), set()).add(int(port))


def project_name(folder):
    try:
        parts = folder.relative_to(HOME).parts
    except ValueError:
        parts = ()
    return " / ".join(parts[-2:]) if len(parts) >= 3 else folder.name


@functools.lru_cache(maxsize=4096)
def find_project(path):
    if not path.is_absolute():
        return None
    marked = None
    for folder in (path, *path.parents):
        if folder == HOME or folder == folder.parent:
            break
        if (folder / ".git").exists():
            return 0, project_name(folder)
        if marked is None and not VENDORED & set(folder.parts) and any((folder / m).is_file() for m in MARKERS):
            marked = folder
    return (1, project_name(marked)) if marked else None


def metadata(pid, birth):
    argv = read(f"/proc/{pid}/cmdline").rstrip("\0").split("\0")
    name = (Path(argv[0]).name if argv[0] else read(f"/proc/{pid}/comm").strip()).lstrip("-")
    try:
        cwd = Path(os.readlink(f"/proc/{pid}/cwd"))
    except OSError:
        cwd = Path()
    agent = name.lower() if name.lower() in ("codex", "claude") else ""
    if name == "node":
        for arg in argv[1:3]:
            if "/@openai/codex/" in arg:
                agent = "codex"
            if "/@anthropic-ai/claude-code/" in arg:
                agent = "claude"
    display = name
    if agent:
        display = agent.title() + (" app-server" if "app-server" in argv[1:4] else "")
    elif name == "java" and helpers:
        proc = helpers["Proc"](pid, 0, argv, 0, str(cwd), False, False, 0)
        display = helpers["describe"](proc)
    paths = [cwd]
    if name == "java":
        for arg in argv[1:]:
            paths.extend(Path(v) for v in arg.split(":") if v.startswith("/") and ("/build/" in v or "/target/" in v or v.endswith(".jar")))
    found = min(filter(None, map(find_project, paths)), key=lambda f: f[0], default=None)
    project = found[1] if found else "" if cwd in (HOME, Path("/"), Path()) else cwd.name
    return dict(pid=pid, birth=birth, name=display, project=project, exe=name, agent=bool(agent), pss=None, pss_rss=0, measured=0)


def snapshot():
    global last_context
    now = time.monotonic()
    if now - last_context >= 4:
        context()
        last_context = now
    stats = {}
    ticks = {}
    for entry in os.scandir("/proc"):
        if not entry.name.isdigit():
            continue
        pid = int(entry.name)
        f = stat(pid)
        if len(f) < 22 or pid == os.getpid() or f[0] == "Z":
            continue
        birth = BOOT + "/" + f[19]
        item = cache.get(pid)
        if not item or item["birth"] != birth:
            item = cache[pid] = metadata(pid, birth)
        stats[pid] = (int(f[1]), int(f[4]), int(f[21]) * PAGE, f[0])
        ticks[birth, pid] = int(f[11]) + int(f[12])
    for pid in cache.keys() - stats.keys():
        del cache[pid]
    while len(samples) > 1 and now - samples[1][0] >= 5:
        samples.popleft()
    then, old = samples[0] if samples else (now, {})
    samples.append((now, ticks))
    groups = {}
    for pid, (parent, tty, rss, state) in stats.items():
        item = cache[pid]
        root = pid
        anc = pid
        pane = ("", "")
        boundary = pid == 1 or item["exe"] in BOUNDARY
        for _ in range(64):
            if anc not in stats:
                break
            if anc in panes:
                if tty:
                    pane = panes[anc]
                break
            candidate = cache[anc]
            if not boundary:
                if candidate["agent"] or candidate["exe"] == "java" or anc in ports:
                    root = anc
                    boundary = True
                elif candidate["exe"] in BOUNDARY or anc == 1:
                    boundary = True
                else:
                    root = anc
            anc = stats[anc][0]
        if now - item["measured"] >= PSS_EVERY:
            if rss < 16:
                item["pss"] = None
                item["measured"] = now
            else:
                match = re.search(r"^Pss:\s+(\d+)", read(f"/proc/{pid}/smaps_rollup"), re.M)
                item["pss"] = int(match[1])/1024 if match else None
                item["pss_rss"] = rss
                item["measured"] = now - random.uniform(0, PSS_EVERY) if not item["measured"] else now
        key = item["birth"], pid
        cpu = round(100*(ticks[key]-old[key])/((now-then)*HZ*CORES), 2) if key in old and now > then else None
        row = {k:item[k] for k in ("pid", "birth", "name", "project")}
        row.update(cpu=cpu, mem=max(0, item["pss"] + rss - item["pss_rss"]) if item["pss"] is not None else rss, paused=state in ("T","t"), ports=sorted(ports.get(pid, ())))
        group = groups.setdefault(root, dict(members=[], pane="", title=""))
        group["members"].append(row)
        if pane[0] and root == pid:
            group["pane"],group["title"] = pane
    result = []
    for root, group in groups.items():
        row = next((r for r in group["members"] if r["pid"] == root), None)
        if not row:
            continue
        group.update(row)
        group["ports"] = sorted({p for r in group["members"] for p in r["ports"]})
        group["run"] = cache[root]["agent"] or (bool(group["ports"]) and cache[root]["exe"] in ("java","node","bun","deno","python","python3","next-server","uvicorn"))
        result.append(group)
    info = {k:int(v) for k,v in re.findall(r"^(MemTotal|MemAvailable|SwapTotal|SwapFree):\s+(\d+)",read("/proc/meminfo"),re.M)}
    return dict(groups=result,memory=info)


def protected(pid):
    return (pid <= 1 or pid in (os.getpid(), os.getppid()) or read(f"/proc/{pid}/cmdline").split("\0")[0] == "/init"
            or read(f"/proc/{pid}/comm").startswith("init"))


def signal_one(pid, birth, sig):
    fd = os.pidfd_open(pid)
    try:
        f = stat(pid)
        if len(f) < 20 or BOOT + "/" + f[19] != birth:
            raise ProcessLookupError(pid)
        signal.pidfd_send_signal(fd, sig)
    finally:
        os.close(fd)


def descendants(pid):
    children = {}
    for entry in os.scandir("/proc"):
        if entry.name.isdigit():
            f = stat(entry.name)
            if len(f) >= 20:
                children.setdefault(int(f[1]), []).append((int(entry.name), BOOT + "/" + f[19]))
    found = []
    queue = [pid]
    while queue:
        for child in children.get(queue.pop(0), ()):
            found.append(child)
            queue.append(child[0])
    return found


def control(req):
    pid = int(req["pid"])
    sig = {"pause":signal.SIGSTOP,"resume":signal.SIGCONT,"terminate":signal.SIGTERM,"kill":signal.SIGKILL}[req["action"]]
    if protected(pid):
        raise ValueError("protected process")
    tree = descendants(pid) if req.get("tree") else []
    try:
        signal_one(pid, req["birth"], sig)
    except ProcessLookupError:
        raise ValueError("process changed") from None
    except PermissionError:
        raise ValueError("permission denied") from None
    count = 1
    for child, birth in tree:
        if protected(child):
            continue
        try:
            signal_one(child, birth, sig)
            count += 1
        except OSError:
            pass
    return count


if __name__ == "__main__":
    while select.select([sys.stdin], [], [], 14)[0]:
        line=sys.stdin.readline()
        if not line:
            break
        req={}
        try:
            req=json.loads(line.lstrip("\ufeff"))
            if req.get("action"):
                out={"request":req["request"],"ok":True,"count":control(req)}
            else:
                out=snapshot()
        except Exception as exc:
            out={"error":str(exc),"request":req.get("request") if isinstance(req,dict) else None}
        print(json.dumps(out,separators=(",",":")),flush=True)
