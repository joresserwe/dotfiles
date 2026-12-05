import base64
import json
import os
import subprocess
import zlib
from pathlib import Path

from kittens.tui.handler import result_handler
from kitty.config import atomic_save
from kitty.constants import config_dir
from kitty.fast_data_types import add_timer, cocoa_window_id, get_options
from kitty.logout_session import sanitize_restored_output, scrollback_for_restore
from kitty.session import create_sessions, seen_session_paths, session_launch_line, switch_to_session


def sessions_dir():
    return Path(config_dir) / "sessions"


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


def save_session(boss, name):
    path = sessions_dir() / (name + ".kitty-session")
    if not path.is_file() or not name:
        return
    from kitty.session import parse_save_as_options_spec_args

    windows = [w for w in boss.all_windows if w.created_in_session_name == name]
    match = " or ".join(f"id:{w.id}" for w in windows)
    if not windows:
        return
    opts, _ = parse_save_as_options_spec_args(["--match", match])
    lines = list(boss.serialize_state_as_session(str(path), opts))
    if lines:
        project = project_path(path)
        if project:
            lines.insert(0, "# project " + project)
        for window in windows:
            output = scrollback_for_restore(window.screen)
            if output:
                encoded = base64.b64encode(zlib.compress(output, 1)).decode("ascii")
                lines.append(f"# scrollback {window.id} {encoded}")
        atomic_save(("\n".join(lines) + "\n").encode(), str(path))


def open_session(boss, path):
    if switch_to_session(boss, path.stem, only_if_actual_windows_present=True):
        return
    with path.open() as source:
        history = {}
        for line in source:
            if line.startswith("# scrollback "):
                _, _, pane_id, data = line.split(maxsplit=3)
                history[int(pane_id)] = data
    if not history:
        boss.goto_session(str(path))
        return
    for index, session in enumerate(create_sessions(get_options(), default_session=str(path))):
        for tab in session.tabs:
            for pane in tab.windows:
                if encoded := history.get(pane.serialized_id):
                    output = zlib.decompress(base64.b64decode(encoded)).decode("utf-8", "replace")
                    pane.restored_scrollback = (sanitize_restored_output(output) + "\r\n").encode()
        if not index and not session.num_of_windows_in_definition:
            continue
        if index or not boss.active_tab_manager:
            boss.add_os_window(session)
        else:
            boss.active_tab_manager.add_tabs_from_session(session, path.stem)
    switch_to_session(boss, path.stem)


def save_open_sessions(boss):
    assign_unnamed_windows(boss)
    for name in {w.created_in_session_name for w in boss.all_windows}:
        if name and (sessions_dir() / (name + ".kitty-session")).is_file():
            save_session(boss, name)


def on_load(boss, data):
    add_timer(lambda _: save_open_sessions(boss), 900, True)

    def refresh(_):
        for manager in boss.all_tab_managers:
            manager.mark_tab_bar_dirty()

    add_timer(refresh, 30, True)


def on_quit(boss, window, data):
    if data.get("confirmed"):
        save_open_sessions(boss)


def on_set_user_var(boss, window, data):
    if data["key"] in ("git_status", "cc_state") and (tab := window.tabref()):
        tab.mark_tab_bar_dirty()


def choose(items, prompt, *options):
    from kitty.utils import which

    selected = subprocess.run(
        [which("fzf") or "fzf", "--no-sort", "--prompt", prompt, *options],
        input="\n".join(items), stdout=subprocess.PIPE, text=True,
    )
    return selected.stdout.rstrip("\n") if selected.returncode == 0 else ""


def show_workspace_picker(boss, window):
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
        tabs.append({"id": tab.id, "workspace": pane.effective_session_name,
                     "title": tab.name, "program": Path(pane.get_exe_of_child()).name,
                     "directory": directory, "preview": [line.rstrip() for line in pane.as_text().splitlines() if line.strip()][-8:]})
    data = {"current": window.effective_session_name, "tabs": tabs,
            "names": list(boss.all_loaded_session_names), "windowID": cocoa_window_id(window.os_window_id)}
    boss.run_kitten_with_metadata("workspace_picker.py", input_data=json.dumps(data), window=window,
                                  custom_callback=picker_result)


def picker_result(data, target_window_id, boss):
    if data and "error" in data:
        boss.show_error("Workspace picker", data["error"])
    elif data:
        add_timer(lambda _: apply_choice(data["action"], data["name"], target_window_id,
                                         boss, data.get("source")), 0, False)


def main(args):
    verb = args[1]
    if verb == "help":
        print("""Ctrl+A, then
  \\ / -      Split right / below       arrows     Resize (repeat within 1s)
  m / =      Zoom / swap pane          x          Close pane or tab
  t / h / l  New / previous / next tab ,          Rename tab
  p / n / $  Switch / create / rename workspace
  In the workspace picker: Ctrl+O creates, Ctrl+R renames, Ctrl+W lists tabs
  [ / ]      Previous / next workspace
  s s / s l  Save / restore workspace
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
        return input("Project path: " if verb == "claude-project" else "Workspace name: ").strip()
    if verb == "restore":
        return choose(sorted(p.stem for p in sessions_dir().glob("*.kitty-session")), "Restore> ")
    return verb


def valid_name(value):
    return value and value not in (".", "..") and "/" not in value and all(c.isprintable() for c in value)


@result_handler()
def handle_result(args, value, target_window_id, boss):
    # The overlay is still in the tab tree while its result handler runs.
    add_timer(lambda _: apply_choice(args[1], value, target_window_id, boss), 0, False)


def apply_choice(verb, value, target_window_id, boss, source=None):
    if not value or not (window := boss.window_id_map.get(target_window_id)):
        return
    cwd = window.cwd_of_child or str(Path.home())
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
    if verb != "rename":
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
        boss.show_error("Workspace name", "Enter a single printable filename.")
        return
    path = sessions_dir() / (value + ".kitty-session")
    if verb == "rename":
        source = source or current
        if source == value:
            return
        live = set(boss.all_loaded_session_names)
        if source not in live:
            boss.show_error("Rename workspace", "The selected workspace is no longer open.")
            return
        if value in live or path.exists():
            boss.show_error("Rename workspace", "Choose a new, unused workspace name.")
            return
        old = sessions_dir() / (source + ".kitty-session")
        try:
            if old.is_file():
                path.hardlink_to(old)
                old.unlink()
            else:
                path.touch(mode=0o600, exist_ok=False)
        except FileExistsError:
            boss.show_error("Rename workspace", "Choose a new, unused workspace name.")
            return
        if source == "default":
            atomic_save(b"launch\n", str(old))
        for item in [*boss.all_tab_managers, *boss.all_tabs, *boss.all_windows]:
            if item.created_in_session_name == source:
                item.created_in_session_name = value
        seen_session_paths.pop(source, None)
        seen_session_paths[value] = str(path)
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
