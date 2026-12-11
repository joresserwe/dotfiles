#!/usr/bin/env python3
"""Install and reload the macOS Telegram command-bot LaunchAgent."""

from __future__ import annotations

import os
import plistlib
import shutil
import subprocess
import sys
import time
from pathlib import Path


LABEL = "com.dotfiles.telegram-bot"


def env_path(name: str, fallback: Path) -> Path:
    return Path(os.environ.get(name) or fallback).expanduser()


def write_plist(path: Path, contents: dict) -> None:
    temporary = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    try:
        with temporary.open("wb") as stream:
            plistlib.dump(contents, stream, fmt=plistlib.FMT_XML, sort_keys=False)
        os.chmod(temporary, 0o600)
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)


def reload_agent(plist: Path) -> None:
    domain = f"gui/{os.getuid()}"
    service = f"{domain}/{LABEL}"
    subprocess.run(
        ["launchctl", "bootout", service],
        check=False,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    deadline = time.monotonic() + 15.0
    while time.monotonic() < deadline:
        probe = subprocess.run(
            ["launchctl", "print", service],
            check=False,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        if probe.returncode != 0:
            break
        time.sleep(0.4)
    subprocess.run(["launchctl", "bootstrap", domain, str(plist)], check=True)


def main() -> int:
    if sys.platform != "darwin":
        print("install-macos-agent: macOS is required", file=sys.stderr)
        return 1

    dotfiles = Path(__file__).resolve().parents[1]
    config_home = env_path("XDG_CONFIG_HOME", Path.home() / ".config")
    data_home = env_path("XDG_DATA_HOME", Path.home() / ".local/share")
    state_home = env_path("XDG_STATE_HOME", Path.home() / ".local/state")
    cache_home = env_path("XDG_CACHE_HOME", Path.home() / ".cache")
    runtime_home = env_path(
        "XDG_RUNTIME_DIR", Path.home() / "Library/Caches/Runtime"
    )
    config = config_home / "telegram-bot/config.json"
    if not config.is_file():
        print(
            f"install-macos-agent: missing Telegram config: {config} "
            "(run telegram-bot/setup.sh)",
            file=sys.stderr,
        )
        return 1

    uv_name = shutil.which("uv")
    if not uv_name:
        print("install-macos-agent: uv is not installed or not on PATH", file=sys.stderr)
        return 1
    uv = Path(uv_name).absolute()
    bot = dotfiles / "telegram-bot/bot.py"
    state_dir = state_home / "telegram-bot"
    state_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.chmod(state_dir, 0o700)
    log_path = state_dir / "launch.log"
    log_path.touch(mode=0o600, exist_ok=True)
    os.chmod(log_path, 0o600)

    environment = {
        "HOME": str(Path.home()),
        "PATH": os.pathsep.join(dict.fromkeys([
            str(data_home / "mise/shims"), str(data_home / "pnpm/bin"),
            str(uv.parent), str(Path.home() / ".local/bin"), "/opt/homebrew/bin",
            "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ])),
        "XDG_CONFIG_HOME": str(config_home),
        "XDG_DATA_HOME": str(data_home),
        "XDG_STATE_HOME": str(state_home),
        "XDG_CACHE_HOME": str(cache_home),
        "XDG_RUNTIME_DIR": str(runtime_home),
        "CLAUDE_CONFIG_DIR": os.environ.get(
            "CLAUDE_CONFIG_DIR", str(data_home / "claude")
        ),
        "CODEX_HOME": os.environ.get("CODEX_HOME", str(data_home / "codex")),
        "NPM_CONFIG_USERCONFIG": os.environ.get(
            "NPM_CONFIG_USERCONFIG", str(config_home / "npm/npmrc")
        ),
        "NPM_CONFIG_CACHE": os.environ.get(
            "NPM_CONFIG_CACHE", str(cache_home / "npm")
        ),
        "DOTFILES_PATH": str(dotfiles),
        "PYTHONDONTWRITEBYTECODE": "1",
    }
    plist = {
        "Label": LABEL,
        "ProgramArguments": [str(uv), "run", "--script", str(bot)],
        "WorkingDirectory": str(state_dir),
        "EnvironmentVariables": environment,
        "RunAtLoad": True,
        "KeepAlive": {"SuccessfulExit": False},
        "ThrottleInterval": 30,
        "StandardOutPath": str(log_path),
        "StandardErrorPath": str(log_path),
    }
    plist_path = Path.home() / "Library/LaunchAgents" / f"{LABEL}.plist"
    plist_path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    write_plist(plist_path, plist)
    reload_agent(plist_path)
    print(f"Loaded {LABEL} (uv: {uv})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
