from kitty.fast_data_types import GLFW_FKEY_BACKSPACE, GLFW_FKEY_ENTER, get_options
from kitty.keys import mod_mask


def on_load(boss, data):
    dispatch = boss.dispatch_possible_special_key

    def handle_key(event):
        if dispatch(event):
            return True
        if event.key not in (GLFW_FKEY_BACKSPACE, GLFW_FKEY_ENTER) or event.mods & mod_mask:
            return False
        text = event.text
        if not text or len(text) != 1:
            return False

        # Apple's Korean IME can commit the last jamo on Backspace or the final syllable on Return.
        jamo = "ㄱ" <= text <= "ㅣ"
        if not (jamo or (event.key == GLFW_FKEY_ENTER and "가" <= text <= "힣")):
            return False
        window = boss.active_window
        if window is None or "hangul.py" not in get_options().watcher:
            return False

        if event.key == GLFW_FKEY_ENTER:
            window.write_to_child(text)
            window.send_key("enter")
        return True

    boss.dispatch_possible_special_key = handle_key
