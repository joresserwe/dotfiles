from pathlib import Path
import runpy
import unittest

PROXY = runpy.run_path(str(Path(__file__).resolve().parents[1] / "bin" / "hangul-pty"))
FG = b"\x1b]10;?\x1b\\"
BG = b"\x1b]11;?\x1b\\"


class ComposerTest(unittest.TestCase):
    def test_standalone_codex_filter_byte_by_byte(self):
        if __package__:
            from .pty_output import filter_output
        else:
            from pty_output import filter_output

        data = FG + BG + "\x1b[1m\x1b[39;49m›\x1b[22m 한글".encode()
        output = bytearray()
        pending = b""
        for byte in data:
            chunk, pending = filter_output(bytes([byte]), pending)
            output.extend(chunk)
        self.assertEqual(output, FG + "\x1b[1;96;49m❯\x1b[22;39m 한글".encode())
        self.assertEqual(pending, b"")

    def test_mint_chevrons_across_pty_reads(self):
        plain = "한글 › a > b".encode()
        for style in (b"", b"\x1b[38;2;238;238;238;48;2;68;68;68m", b"\x1b[38;5;255;48;5;238m"):
            history = b"\x1b[1m\x1b[2m" + style + "› ".encode() + b"\x1b[22m" + plain
            composer = "\x1b[1m\x1b[39;49m›\x1b[22m ".encode() + plain
            original = history + b"\r\n" + composer
            expected = ("\x1b[1;96;49m❯ \x1b[22;38;5;255m".encode() + plain
                        + "\r\n\x1b[1;96;49m❯\x1b[22;39m ".encode() + plain)
            for split in range(len(original) + 1):
                first, tail = PROXY["filter_output"]("codex", original[:split], b"")
                second, tail = PROXY["filter_output"]("codex", original[split:], tail)
                self.assertEqual(first + second, expected)
                self.assertEqual(tail, b"")
            for command in ("claude", "agy"):
                self.assertEqual(PROXY["filter_output"](command, original, b""), (original, b""))

    def test_history_background_across_pty_reads(self):
        for body, image, gray in (
            (b"38;2;238;238;238", b"38;2;121;180;249", b"48;2;68;68;68"),
            (b"38;5;255", b"38;5;147", b"48;5;238"),
        ):
            def message(bg):
                return (
                    b"\x1b[" + body + b";" + bg + b"m\x1b[K"
                    + "› 한글 ".encode()
                    + b"\x1b[" + image + b";" + bg + b"m[Image #1]\x1b[0m"
                )

            original = message(gray)
            expected = message(b"49")
            for split in range(len(original) + 1):
                first, tail = PROXY["filter_output"]("codex", original[:split], b"")
                second, tail = PROXY["filter_output"]("codex", original[split:], tail)
                self.assertEqual(first + second, expected)
                self.assertEqual(tail, b"")
            self.assertEqual(PROXY["filter_output"]("claude", original, b""), (original, b""))

    def test_other_backgrounds_and_plain_text_are_preserved(self):
        output = (b"\x1b[38;2;203;166;247;48;2;49;50;68mAstra"
                  b"\x1b[38;5;183;48;5;236mAstra"
                  b"\x1b[38;5;220;48;5;238mcode"
                  b"\x1b[48;2;68;68;68mcode\x1b[0m 38;5;255;48;5;238m")
        self.assertEqual(PROXY["filter_output"]("codex", output, b""), (output, b""))

    def test_codex_palette_queries_across_pty_reads(self):
        output = b"\x1b[6n" + FG + BG + b"\x1b[?2026h" + "한글".encode() + FG + BG
        for split in range(len(output) + 1):
            with self.subTest(split=split):
                first, tail = PROXY["filter_output"]("codex", output[:split], b"")
                second, tail = PROXY["filter_output"]("codex", output[split:], tail)
                self.assertEqual(first + second, output.replace(BG, b""))
                self.assertEqual(tail, b"")

    def test_keep_other_terminal_output(self):
        for cmd in ("claude", "agy"):
            self.assertEqual(PROXY["filter_output"](cmd, FG + BG, b""), (FG + BG, b""))
        color = b"\x1b]11;rgb:0000/0000/0000\x1b\\"
        first, tail = PROXY["filter_output"]("codex", color[:5], b"")
        second, tail = PROXY["filter_output"]("codex", color[5:], tail)
        self.assertEqual(first + second, color)
        self.assertEqual(tail, b"")
