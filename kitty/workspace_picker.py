import json
import os
import subprocess
import sys
from pathlib import Path

from kittens.tui.handler import result_handler
from kitty.constants import cache_dir, config_dir


def picker_binary():
    source = Path(config_dir) / "workspace_picker.swift"
    binary = Path(cache_dir()) / "workspace-picker"
    newest = max(source.stat().st_mtime, Path(__file__).stat().st_mtime)
    if binary.is_file() and binary.stat().st_mtime >= newest:
        return binary
    binary.parent.mkdir(parents=True, exist_ok=True)
    output = binary.with_name(f"{binary.name}.{os.getpid()}.tmp")
    try:
        subprocess.run(["/usr/bin/swiftc", "-O", str(source), "-o", str(output)], stderr=subprocess.PIPE, check=True)
        os.replace(output, binary)
    finally:
        output.unlink(missing_ok=True)
    return binary


def main(args):
    try:
        result = subprocess.run([picker_binary()], input=sys.stdin.buffer.read(), capture_output=True, check=True)
    except subprocess.CalledProcessError as error:
        return {"error": error.stderr.decode(errors="replace").strip() or str(error)}
    except OSError as error:
        return {"error": str(error)}
    return json.loads(result.stdout) if result.stdout else None


@result_handler(has_ready_notification=True)
def handle_result(args, data, target_window_id, boss):
    pass
