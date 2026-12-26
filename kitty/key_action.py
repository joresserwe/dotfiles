import importlib.util
from pathlib import Path

from kittens.tui.handler import result_handler
from kitty.constants import config_dir
from kitty.fast_data_types import add_timer

PROMPTS = ("new", "rename", "close", "restore", "claude-menu", "claude-project")


def main(args):
    pass


def load_workspace():
    spec = importlib.util.spec_from_file_location("workspace", Path(config_dir) / "workspace.py")
    workspace = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(workspace)
    return workspace


def image_paste_pid(processes):
    for process in processes:
        argv = process.get("cmdline") or []
        if not argv:
            continue
        command = Path(argv[0]).name
        if command.lower().startswith("python") and len(argv) > 2 and Path(argv[1]).name == "hangul-pty":
            command = Path(argv[2]).name
        if command in ("codex", "claude", "agy"):
            return process["pid"]
    return None


@result_handler(no_ui=True)
def handle_result(args, data, target_window_id, boss):
    window = boss.window_id_map.get(target_window_id)
    if args[1] in PROMPTS:
        if window:
            load_workspace().prompt_for(args[1], boss, window)
    elif args[1] in ("list", "previous", "next", "save"):
        add_timer(lambda _: load_workspace().apply_choice(args[1], args[1], target_window_id, boss), 0, False)
    elif window and args[1] == "paste":
        pid = image_paste_pid(window.child.foreground_processes)
        if pid is None:
            window.send_key("ctrl+v")
            return

        def paste(status, error):
            if status != 0 and error is None:
                return
            target = boss.window_id_map.get(target_window_id)
            if target and image_paste_pid(target.child.foreground_processes) == pid:
                target.send_key("ctrl+v")

        helper = Path.home() / ".local/bin/rustdesk-clipboard"
        boss.run_background_process([str(helper), "--once"], notify_on_death=paste)
    elif window and (tab := window.tabref()):
        if tab.windows.num_groups == 1:
            window.send_key("ctrl+" + args[1])
        else:
            tab.neighboring_window({"h": "left", "j": "bottom", "k": "top", "l": "right"}[args[1]])
