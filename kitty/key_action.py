from kittens.tui.handler import result_handler
from kittens.runner import create_kitten_handler


def main(args):
    pass


@result_handler(no_ui=True)
def handle_result(args, data, target_window_id, boss):
    window = boss.window_id_map.get(target_window_id)
    if args[1] in ("list", "previous", "next", "save"):
        handler = create_kitten_handler("workspace.py", args[1:])
        handler.handle_result(args[1], target_window_id, boss)
    elif window and (tab := window.tabref()):
        if tab.windows.num_groups == 1:
            window.send_key("ctrl+" + args[1])
        else:
            tab.neighboring_window({"h": "left", "j": "bottom", "k": "top", "l": "right"}[args[1]])
