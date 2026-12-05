from kitty.clipboard import set_clipboard_string


def handle_result(args, data, target_window_id, boss, extra_cli_args):
    for text in filter(None, data["match"]):
        if text.startswith(("https://", "http://")):
            boss.open_url(text)
        else:
            set_clipboard_string(text)
