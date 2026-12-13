"""Filter Codex terminal output across PTY read boundaries."""

from __future__ import annotations

HISTORY_RGB = b"\x1b[38;2;238;238;238;48;2;68;68;68m"
HISTORY_256 = b"\x1b[38;5;255;48;5;238m"
HISTORY_CHEVRON = "\x1b[1;96;49m❯ \x1b[22;38;5;255m".encode()

# Without OSC 11 Codex draws composer rules, but 0.177 still gives history
# and image labels a #444444 background in truecolor and ANSI-256 modes.
CODEX_OUTPUT = {
    b"\x1b]11;?\x1b\\": b"",
    "\x1b[1m\x1b[39;49m›\x1b[22m".encode(): "\x1b[1;96;49m❯\x1b[22;39m".encode(),
    # Inline history repeats the foreground and background inside the dim marker.
    **{
        b"\x1b[1m\x1b[2m" + style + "› \x1b[22m".encode(): HISTORY_CHEVRON
        for style in (b"", HISTORY_RGB, HISTORY_256)
    },
    HISTORY_RGB: b"\x1b[38;2;238;238;238;49m",
    b"\x1b[38;2;121;180;249;48;2;68;68;68m": b"\x1b[38;2;121;180;249;49m",
    HISTORY_256: b"\x1b[38;5;255;49m",
    b"\x1b[38;5;147;48;5;238m": b"\x1b[38;5;147;49m",
}

PARTIAL_MARKERS = sorted(
    {marker[:size] for marker in CODEX_OUTPUT for size in range(1, len(marker))},
    key=len,
    reverse=True,
)


def filter_output(data: bytes, pending: bytes) -> tuple[bytes, bytes]:
    data = pending + data
    if b"\x1b" not in data:
        return data, b""
    pending = next((part for part in PARTIAL_MARKERS if data.endswith(part)), b"")
    data = data.removesuffix(pending)
    for marker, replacement in CODEX_OUTPUT.items():
        data = data.replace(marker, replacement)
    return data, pending
