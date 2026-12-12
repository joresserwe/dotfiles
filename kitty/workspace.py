import base64
import json
import os
import subprocess
import zlib
from pathlib import Path
from time import monotonic, time

from kittens.tui.handler import result_handler
from kitty.config import atomic_save
from kitty.constants import config_dir
from kitty.fast_data_types import add_timer, cocoa_window_id, get_options
from kitty.logout_session import sanitize_restored_output, scrollback_for_restore
from kitty.session import (create_sessions, goto_session_history, seen_session_paths, session_launch_line,
                           switch_to_session)
from kitty.utils import resolved_shell

RESTARTABLE = {"nvim", "vim", "vi", "htop", "btop", "top", "yazi", "lazygit", "tig", "man"}
CLAUDE_STATES = ("attention", "working", "done")
MAX_PERIODIC_SCROLLBACK = 524288
_saved_signatures = {}
_saved_state = None


def sessions_dir():
    return Path(config_dir) / "sessions"


def state_path():
    return sessions_dir() / "open-workspaces.json"


def recent_first(names):
    rank = {name: index for index, name in enumerate(goto_session_history)}
    return sorted(names, key=lambda name: -rank.get(name, -1))


def claude_command(argv, session):
    keep = []
    for index, arg in enumerate(argv[1:], 1):
        if arg == "--dangerously-skip-permissions":
            keep.append(arg)
        elif arg in ("--model", "--permission-mode") and index + 1 < len(argv):
            keep += [arg, argv[index + 1]]
    return ["claude", *keep, "--resume", session]


def resume_command(window):
    if window.at_prompt:
        return None
    processes = window.child.foreground_processes
    for process in processes:
        argv = process.get("cmdline") or []
        names = [Path(arg).name for arg in argv[:2]]
        if "claude" in names:
            session = window.user_vars.get("cc_session")
            return claude_command(argv[names.index("claude"):], session) if session else None
    for process in processes:
        argv = process.get("cmdline") or []
        if argv and Path(argv[0]).name in RESTARTABLE:
            return argv
    return None


def assign_unnamed_windows(boss):
    for tab in boss.all_tabs:
        if not tab.created_in_session_name:
            tab.created_in_session_name = tab.active_session_name or "default"
        for group in tab.windows.groups:
            pane = boss.window_id_map.get(group.main_window_id)
            if pane and not pane.created_in_session_name:
                pane.created_in_session_name = tab.created_in_session_name


def project_path(path):
    if path.is_file():
        with path.open() as stream:
            line = stream.readline().rstrip("\n")
        if line.startswith("# project "):
            return line.removeprefix("# project ")
    return ""


def window_signature(window):
    tab = window.tabref()
    screen = window.screen
    cy = min(max(0, screen.cursor.y), screen.lines - 1) if screen.lines else 0
    return (
        window.id,
        tab.id if tab else 0,
        tab.name if tab else "",
        (tab.current_layout.name or "") if tab and tab.current_layout else "",
        tab.active_window.id if tab and tab.active_window else 0,
        window.geometry,
        window.cwd_of_child or "",
        window.title,
        window.at_prompt,
        window.last_cmd_output_start_time,
        window.user_vars.get("cc_session", ""),
        screen.historybuf.count,
        screen.cursor.x,
        screen.cursor.y,
        str(screen.historybuf.line(0)) if screen.historybuf.count else "",
        str(screen.line(cy)) if screen.lines else "",
        str(screen.line(max(0, cy - 1))) if screen.lines else "",
    )


def session_signature(boss, windows):
    window_ids = {w.id for w in windows}
    active_tab = boss.active_tab
    active_window = boss.active_window
    return (
        active_tab.id if active_tab and any(w.id in window_ids for w in active_tab) else 0,
        active_window.id if active_window and active_window.id in window_ids else 0,
        tuple(window_signature(w) for w in windows),
    )


def save_session(boss, name, periodic=False):
    path = sessions_dir() / (name + ".kitty-session")
    if not name or not (path.is_file() or name == "default"):
        return
    windows = [w for w in boss.all_windows if w.created_in_session_name == name]
    if not windows:
        return
    sig = session_signature(boss, windows)
    if periodic and path.is_file() and _saved_signatures.get(name) == sig:
        return
    from kitty.session import parse_save_as_options_spec_args

    match = " or ".join(f"id:{w.id}" for w in windows)
    opts, _ = parse_save_as_options_spec_args(["--match", match])
    lines = list(boss.serialize_state_as_session(str(path), opts))
    if lines:
        project = project_path(path)
        if project:
            lines.insert(0, "# project " + project)
        for window in windows:
            output = scrollback_for_restore(window.screen)
            if periodic and len(output) > MAX_PERIODIC_SCROLLBACK:
                tail = output[-MAX_PERIODIC_SCROLLBACK:]
                nl = tail.find(b"\n")
                output = tail[nl + 1:] if 0 <= nl < len(tail) - 1 else tail
            if output:
                encoded = base64.b64encode(zlib.compress(output, 1)).decode("ascii")
                lines.append(f"# scrollback {window.id} {encoded}")
            if command := resume_command(window):
                lines.append(f"# resume {window.id} {json.dumps(command)}")
        atomic_save(("\n".join(lines) + "\n").encode(), str(path))
        _saved_signatures[name] = sig


def open_session(boss, path):
    if switch_to_session(boss, path.stem, only_if_actual_windows_present=True):
        return
    history, commands = {}, {}
    with path.open() as source:
        for line in source:
            if line.startswith("# scrollback "):
                _, _, pane_id, data = line.split(maxsplit=3)
                history[int(pane_id)] = data
            elif line.startswith("# resume "):
                _, _, pane_id, data = line.split(maxsplit=3)
                commands[int(pane_id)] = json.loads(data)
    if not history and not commands:
        boss.goto_session(str(path))
        return
    for index, session in enumerate(create_sessions(get_options(), default_session=str(path))):
        for tab in session.tabs:
            for pane in tab.windows:
                if encoded := history.get(pane.serialized_id):
                    output = zlib.decompress(base64.b64decode(encoded)).decode("utf-8", "replace")
                    pane.restored_scrollback = (sanitize_restored_output(output) + "\r\n").encode()
                if command := commands.get(pane.serialized_id):
                    if pane.launch_spec.args:
                        pane.launch_spec = pane.launch_spec._replace(args=command)
                    else:
                        pane.run_command_at_shell_startup = command
        if not index and not session.num_of_windows_in_definition:
            continue
        if index or not boss.active_tab_manager:
            boss.add_os_window(session)
        else:
            boss.active_tab_manager.add_tabs_from_session(session, path.stem)
    switch_to_session(boss, path.stem)


def save_open_sessions(boss, periodic=False):
    global _saved_state
    assign_unnamed_windows(boss)
    names = recent_first(boss.all_loaded_session_names)
    live = set(names)
    for stale in set(_saved_signatures) - live:
        _saved_signatures.pop(stale, None)
    for name in names:
        save_session(boss, name, periodic=periodic)
    saved = [name for name in reversed(names) if (sessions_dir() / (name + ".kitty-session")).is_file()]
    window = boss.active_window
    active = window.created_in_session_name if window else ""
    state = {"open": saved, "active": active if active in saved else (saved[-1] if saved else "")}
    encoded = json.dumps(state).encode()
    if not periodic or encoded != _saved_state or not state_path().is_file():
        atomic_save(encoded, str(state_path()))
        _saved_state = encoded


def is_startup_window(window):
    cmd = window.creation_spec.cmd if window.creation_spec else None
    return (not window.created_in_session_name and monotonic() - window.started_at < 10
            and (not cmd or cmd == resolved_shell(get_options())))


def restore_open_sessions(boss):
    initial = list(boss.all_windows)
    if len(initial) != 1 or not is_startup_window(initial[0]):
        return
    try:
        state = json.loads(state_path().read_text())
    except FileNotFoundError:
        state = {"open": ["default"], "active": "default"}
    except (OSError, ValueError):
        return
    names = [name for name in state.get("open", [])
             if valid_name(name) and (sessions_dir() / (name + ".kitty-session")).is_file()]
    if not names:
        return
    for name in names:
        open_session(boss, sessions_dir() / (name + ".kitty-session"))
    for tab in {window.tabref() for window in initial} - {None}:
        boss.close_tab_no_confirm(tab)
    if state.get("active") in names:
        switch_to_session(boss, state["active"])


def on_load(boss, data):
    add_timer(lambda _: restore_open_sessions(boss), 0, False)
    add_timer(lambda _: save_open_sessions(boss, periodic=True), 300, True)

    def schedule_refresh():
        add_timer(refresh, 60 - (time() % 60) + 0.05, False)

    def refresh(_):
        for manager in boss.all_tab_managers:
            manager.mark_tab_bar_dirty()
        schedule_refresh()

    schedule_refresh()


def on_quit(boss, window, data):
    if data.get("confirmed"):
        save_open_sessions(boss)


def on_set_user_var(boss, window, data):
    if data["key"] in ("git_status", "cc_state") and (tab := window.tabref()):
        tab.mark_tab_bar_dirty()


def choose(items, prompt, *options):
    from kitty.utils import which

    selected = subprocess.run(
        [which("fzf") or "fzf", "--no-sort", "--layout=reverse", "--margin=30%,25%",
         "--border=rounded", "--border-label", f" {prompt.rstrip('> ')} ", "--info=hidden",
         "--pointer=▶", "--prompt", "  ", *options],
        input="\n".join(items), stdout=subprocess.PIPE, text=True,
    )
    return selected.stdout.rstrip("\n") if selected.returncode == 0 else ""


_zoxide_cache = (None, [])


def zoxide_folders():
    global _zoxide_cache
    now = monotonic()
    if _zoxide_cache[0] is not None and now - _zoxide_cache[0] < 15:
        return list(_zoxide_cache[1])
    from kitty.utils import which

    paths = []
    if zoxide := which("zoxide"):
        try:
            listed = subprocess.run([zoxide, "query", "--list"], capture_output=True, text=True, timeout=1)
            paths = listed.stdout.splitlines()[:60]
        except (OSError, subprocess.SubprocessError):
            pass
    _zoxide_cache = (now, paths)
    return list(paths)


def folder_candidates(cwd):
    paths = zoxide_folders()
    try:
        with os.scandir(cwd or str(Path.home())) as entries:
            paths += sorted(e.path for e in entries if e.is_dir() and not e.name.startswith("."))[:60]
    except OSError:
        pass
    home = str(Path.home())
    folders = []
    for path in dict.fromkeys(paths):
        if Path(path).name:
            display = "~" + path[len(home):] if path == home or path.startswith(home + "/") else path
            folders.append({"path": path, "display": display})
    return folders


def show_workspace_picker(boss, window, page="", index=0):
    tabs = []
    for tab in boss.all_tabs:
        pane = tab.active_window
        if pane is None:
            continue
        group = tab.windows.group_for_window(pane)
        if group:
            pane = boss.window_id_map.get(group.main_window_id) or pane
        directory = pane.cwd_of_child or ""
        if directory == str(Path.home()) or directory.startswith(str(Path.home()) + "/"):
            directory = "~" + directory[len(str(Path.home())):]
        states = {w.user_vars.get("cc_state") for w in tab}
        tabs.append({"id": tab.id, "workspace": pane.effective_session_name,
                     "title": tab.name, "program": Path(pane.get_exe_of_child()).name,
                     "directory": directory, "claude": next((s for s in CLAUDE_STATES if s in states), ""),
                     "preview": [line.rstrip() for line in pane.as_text().splitlines() if line.strip()][-40:]})
    names = recent_first(boss.all_loaded_session_names)
    files = sorted(sessions_dir().glob("*.kitty-session"), key=lambda p: p.stat().st_mtime, reverse=True)
    data = {"current": window.effective_session_name, "tabs": tabs, "names": names,
            "saved": [p.stem for p in files if p.stem not in names],
            "folders": folder_candidates(window.cwd_of_child),
            "windowID": cocoa_window_id(window.os_window_id), "page": page, "index": index}
    boss.run_kitten_with_metadata("workspace_picker.py", input_data=json.dumps(data), window=window,
                                  custom_callback=picker_result)


def picker_result(data, target_window_id, boss):
    if data and "error" in data:
        boss.show_error("Session picker", data["error"])
    elif data:
        add_timer(lambda _: apply_choice(data["action"], data["name"], target_window_id,
                                         boss, data.get("source"), data.get("path")), 0, False)
        if data["action"] in ("close-tab", "close-workspace", "delete"):
            add_timer(lambda _: reopen_picker(data, target_window_id, boss), 0.3, False)


def reopen_picker(data, target_window_id, boss):
    action, name = data["action"], data["name"]
    if action == "close-tab" and boss.tab_for_id(name):
        return
    if action == "close-workspace" and name in set(boss.all_loaded_session_names):
        return
    if window := boss.window_id_map.get(target_window_id) or boss.active_window:
        assign_unnamed_windows(boss)
        show_workspace_picker(boss, window, data.get("page", ""), data.get("index", 0))


def main(args):
    verb = args[1]
    if verb == "help":
        print("""Ctrl+A, then
  \\ / -      Split right / below       arrows     Resize (repeat within 1s)
  m / =      Zoom / swap pane          x          Close pane or tab
  t / h / l  New / previous / next tab ,          Rename tab
  p / n / $  Switch / create / rename session
  In the session picker: Ctrl+O creates, Ctrl+R renames, Tab switches lists,
  1-9 jumps, Ctrl+X twice closes (or deletes a saved session),
  Cmd+Y previews (Ctrl+U/D scrolls), typing also lists zoxide folders
  [ / ]      Previous / next session
  s s / s l  Save / restore session
  v          Copy mode (v, y, /, q)     Ctrl+A     Select all in copy mode
  q / /      Quick select / fuzzy search and copy
  a a / a r  Claude / resume            a p / a l  Project / Claude menu
  : / r / d  Command palette / reload / diagnostics

Ctrl+h/j/k/l  Move between editor and terminal panes
Ctrl+] h/j/k/l  Move between terminal panes""")
        input("\nEnter to close ")
        return
    if verb == "close":
        return choose(["Current pane", "Current tab"], "Close> ")
    if verb == "claude-menu":
        return choose(["Claude Code", "Claude Code (resume)"], "AI> ")
    if verb in ("new", "rename", "claude-project"):
        return input("Project path: " if verb == "claude-project" else "Session name: ").strip()
    if verb == "restore":
        return choose(sorted(p.stem for p in sessions_dir().glob("*.kitty-session")), "Restore> ")
    return verb


def valid_name(value):
    return value and value not in (".", "..") and "/" not in value and all(c.isprintable() for c in value)


@result_handler()
def handle_result(args, value, target_window_id, boss):
    # The overlay is still in the tab tree while its result handler runs.
    add_timer(lambda _: apply_choice(args[1], value, target_window_id, boss), 0, False)


def apply_choice(verb, value, target_window_id, boss, source=None, folder=None):
    if not value or not (window := boss.window_id_map.get(target_window_id)):
        return
    cwd = window.cwd_of_child or str(Path.home())
    if folder and os.path.isdir(folder):
        cwd = folder
    if verb == "close":
        if value == "Current pane":
            boss.mark_window_for_close(window)
        else:
            boss.close_tab_no_confirm(window.tabref())
        return
    if verb.startswith("claude-"):
        if verb == "claude-project":
            cwd = os.path.abspath(os.path.join(cwd, os.path.expanduser(value)))
            if not os.path.isdir(cwd):
                boss.show_error("Project directory", cwd + " does not exist")
                return
        cmd = ["claude", "-r"] if value == "Claude Code (resume)" else ["claude"]
        boss.launch("--cwd=" + cwd, "--location=vsplit", "--add-to-session=.", *cmd)
        return

    assign_unnamed_windows(boss)
    current = window.created_in_session_name
    if verb == "list":
        show_workspace_picker(boss, window)
        return
    if verb == "tab":
        tab = boss.tab_for_id(value)
        if tab and tab.active_window:
            boss.set_active_window(tab.active_window, switch_os_window_if_needed=True)
        return
    if verb == "close-tab":
        if tab := boss.tab_for_id(value):
            boss.close_tab(tab)
        return
    if verb == "close-workspace":
        save_session(boss, value)
        _saved_signatures.pop(value, None)
        boss.close_session(value)
        return
    if verb == "delete":
        if valid_name(value) and value not in set(boss.all_loaded_session_names):
            _saved_signatures.pop(value, None)
            (sessions_dir() / (value + ".kitty-session")).unlink(missing_ok=True)
        return
    if verb not in ("rename", "switch", "previous", "next"):
        save_session(boss, current)
    if verb == "save":
        return
    if verb in ("previous", "next"):
        names = list(boss.all_loaded_session_names)
        if current not in names or len(names) < 2:
            return
        value = names[(names.index(current) + (1 if verb == "next" else -1)) % len(names)]

    if verb in ("switch", "previous", "next"):
        switch_to_session(boss, value, only_if_actual_windows_present=True)
        return
    if verb == "new" and switch_to_session(boss, value, only_if_actual_windows_present=True):
        return
    if not valid_name(value):
        boss.show_error("Session name", "Enter a single printable filename.")
        return
    path = sessions_dir() / (value + ".kitty-session")
    if verb == "rename":
        source = source or current
        if source == value:
            return
        live = set(boss.all_loaded_session_names)
        if source not in live:
            boss.show_error("Rename session", "The selected session is no longer open.")
            return
        if value in live or path.exists():
            boss.show_error("Rename session", "Choose a new, unused session name.")
            return
        old = sessions_dir() / (source + ".kitty-session")
        try:
            if old.is_file():
                path.hardlink_to(old)
                old.unlink()
            else:
                path.touch(mode=0o600, exist_ok=False)
        except FileExistsError:
            boss.show_error("Rename session", "Choose a new, unused session name.")
            return
        for item in [*boss.all_tab_managers, *boss.all_tabs, *boss.all_windows]:
            if item.created_in_session_name == source:
                item.created_in_session_name = value
        seen_session_paths.pop(source, None)
        seen_session_paths[value] = str(path)
        _saved_signatures.pop(source, None)
        save_session(boss, value)
        for manager in boss.all_tab_managers:
            manager.mark_tab_bar_dirty()
        return
    elif not path.exists():
        with open(path, "x", opener=lambda name, flags: os.open(name, flags, 0o600)) as stream:
            stream.write(session_launch_line(["launch", "--cwd=" + cwd]) + "\n")
    open_session(boss, path)
    if tab := window.tabref():
        tab.mark_tab_bar_dirty()
