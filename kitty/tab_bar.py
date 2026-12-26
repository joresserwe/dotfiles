import json
from datetime import datetime
from pathlib import Path
from time import monotonic

from kitty.fast_data_types import get_boss, wcswidth
from kitty.tab_bar import as_rgb, truncate_line
from kitty.utils import path_from_osc7_url

BASE, BODY, TEXT = 0x000000, 0x313244, 0xcdd6f4
GREEN, RED, CYAN, YELLOW = 0xa6e3a1, 0xf38ba8, 0x94e2d5, 0xf9e2af
BLUE, PINK, FLAMINGO, MAUVE = 0x89b4fa, 0xf5c2e7, 0xf2cdcd, 0xcba6f7
CLAUDE_MARKS = {"working": (0x1e66f5, ""), "done": (0x40a02b, ""), "attention": (0xd20f39, "!")}
EXE_CACHE_TTL = 0.5
_git_cache = (None, None)
_exe_cache = {}


def fit(text, limit):
    return truncate_line(text, limit) if wcswidth(text) > limit else text


def width(parts):
    return sum(wcswidth(text) for _, _, text in parts)


def paint(screen, parts):
    for fg, bg, text in parts:
        screen.cursor.fg, screen.cursor.bg = as_rgb(fg), as_rgb(bg)
        screen.draw(text)


def badge(accent, icon, content):
    return [(accent, BASE, ""), (BODY, accent, icon + " "), *content, (BODY, BASE, " ")]


def parse_git_state(raw):
    global _git_cache
    if not raw:
        return None
    if raw == _git_cache[0]:
        return _git_cache[1]
    try:
        state = json.loads(raw)
    except (ValueError, TypeError):
        state = None
    else:
        if not isinstance(state, dict):
            state = None
    _git_cache = (raw, state)
    return state


def child_exe(window):
    now = monotonic()
    cached = _exe_cache.get(window.id)
    if cached is not None and now - cached[0] < EXE_CACHE_TTL:
        return cached[1]
    if len(_exe_cache) > 64:
        for wid in [wid for wid, (ts, _) in _exe_cache.items() if now - ts >= EXE_CACHE_TTL]:
            _exe_cache.pop(wid, None)
    argv = window.child.foreground_cmdline
    wrapped = len(argv) > 2 and Path(argv[1]).name == "hangul-pty"
    exe = argv[2] if wrapped else window.get_exe_of_child() or ""
    _exe_cache[window.id] = (now, exe)
    return exe


def git_badge(state, short=False, branch_only=False):
    if isinstance(state, str):
        state = parse_git_state(state)
    if not isinstance(state, dict):
        return []
    branch = state.get("HEAD") if state.get("IsDetached") else state.get("LocalBranch")
    if not branch:
        return []
    content = [(TEXT, BODY, " ⎇  " + (":" if state.get("IsDetached") else "") + branch)]
    if branch_only:
        return badge(FLAMINGO, "", content)
    if not short and (remote := state.get("RemoteBranch")):
        content.append((CYAN, BODY, " " + remote))
    for key, mark, color in (("AheadCount", " ↑·", YELLOW), ("BehindCount", " ↓·", YELLOW)):
        if count := state.get(key):
            content.append((color, BODY, mark + str(count)))
    content.append((TEXT, BODY, " -"))
    for key, mark, color in (("NumStaged", " ● ", GREEN), ("NumConflicts", " ✖ ", RED), ("NumModified", " ✚ ", RED),
                             ("NumUntracked", " … ", YELLOW), ("NumStashed", " ⚑ ", CYAN)):
        if count := state.get(key):
            content.append((color, BODY, mark + str(count)))
    if state.get("IsClean"):
        content.append((GREEN, BODY, " ✔"))
    return badge(FLAMINGO, "", content)


def right_status(window, available):
    if available <= 0:
        return []
    cwd = path_from_osc7_url(window.screen.last_reported_cwd) if window.screen.last_reported_cwd else ""
    directory = badge(PINK, "", [(TEXT, BODY, " " + (Path(cwd).name or cwd))]) if cwd else []
    state = parse_git_state(window.user_vars.get("git_status", ""))
    stamp = datetime.now().strftime("%y-%m-%d %H:%M")
    clock = badge(BLUE, "󰃰", [(TEXT, BODY, " " + stamp)])
    git = git_badge(state)
    full = directory + git + clock
    if width(full) <= available:
        return full
    if git:
        short = directory + git_badge(state, short=True) + clock
        if width(short) <= available:
            return short
    compact_git = git_badge(state, branch_only=True) if git else []
    compact_clock = badge(BLUE, "󰃰", [(TEXT, BODY, " " + stamp[-5:])])
    for segments in (directory + compact_git + compact_clock, compact_git + compact_clock,
                     directory + compact_clock, compact_git, compact_clock):
        if segments and width(segments) <= available:
            return segments
    return []


def draw_tab(draw_data, screen, tab, before, max_tab_length, index, is_last, extra_data):
    boss = get_boss()
    manager = boss.os_window_map.get(tab.os_window_id)
    current = boss.tab_for_id(tab.tab_id)
    window = current.active_window if current else None
    screen.cursor.bold = screen.cursor.italic = False
    if index == 1:
        name = tab.active_session_name
        mode = boss.mappings.current_keyboard_mode_name
        color = RED if mode == "leader" else CYAN if mode == "move" else GREEN
        label = fit(name or "default", max(1, min(24, max_tab_length - 12)))
        session = [(TEXT, BASE, "  ")] + badge(color, "", [(TEXT, BODY, " " + label)])
        if width(session) + 7 <= max_tab_length:
            paint(screen, session)
    remaining = max_tab_length - (screen.cursor.x - before)
    accent = MAUVE if tab.is_active else TEXT
    title = current.name if current else ""
    if not title and window:
        title = Path(child_exe(window)).name.lstrip("-") or window.title
    title = title or tab.title
    if tab.layout_name == "stack" and tab.num_window_groups > 1:
        title += "()"
    mark = CLAUDE_MARKS.get(window.user_vars.get("cc_state")) if window else None
    number = str(index)
    room = remaining - len(number) - 5
    if room > 0:
        show_mark = mark and room > wcswidth(mark[1])
        title = fit(title, min(24, room - (wcswidth(mark[1]) if show_mark else 0)))
        parts = [(accent, BASE, ""), (BODY, accent, title)]
        if show_mark:
            parts.append((mark[0], accent, mark[1]))
        parts.extend([(BODY, accent, " "), (TEXT, BODY, " " + number), (BODY, BASE, " ")])
        paint(screen, parts)
    elif remaining >= len(number):
        paint(screen, [(BODY, accent, number)])
    end = screen.cursor.x
    if is_last and not extra_data.for_layout and manager and manager.active_window:
        status = right_status(manager.active_window, screen.columns - end - 2)
        if status:
            screen.cursor.x = screen.columns - width(status) - 1
            paint(screen, status)
    return end
