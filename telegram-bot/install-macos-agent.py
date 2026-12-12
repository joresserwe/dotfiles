#!/usr/bin/env python3
"""Install and reload the macOS Telegram command-bot LaunchAgent."""

from __future__ import annotations

import argparse
import os
import plistlib
import shutil
import subprocess
import sys
import time
from pathlib import Path


LABEL = "com.dotfiles.telegram-bot"


def darwin_temp_dir() -> str:
    env_tmp = (os.environ.get("TMPDIR") or "").strip()
    if env_tmp and os.path.isdir(env_tmp):
        return env_tmp
    try:
        out = subprocess.check_output(
            ["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"],
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=2,
        ).strip()
        if out and os.path.isdir(out):
            return out
    except (OSError, subprocess.SubprocessError):
        pass
    return ""


def env_path(name: str, fallback: Path) -> Path:
    return Path(os.environ.get(name) or fallback).expanduser()


def serialize_plist(contents: dict) -> bytes:
    return plistlib.dumps(contents, fmt=plistlib.FMT_XML, sort_keys=False)


def write_plist(path: Path, contents: dict | bytes) -> None:
    payload = contents if isinstance(contents, bytes) else serialize_plist(contents)
    temporary = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    try:
        temporary.write_bytes(payload)
        os.chmod(temporary, 0o600)
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)


def agent_loaded() -> bool:
    service = f"gui/{os.getuid()}/{LABEL}"
    probe = subprocess.run(
        ["launchctl", "print", service],
        check=False,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    return probe.returncode == 0


def resolve_program_args(
    uv: Path, bot: Path, environment: dict[str, str]
) -> list[str]:
    subprocess.run(
        [str(uv), "sync", "--script", "--quiet", str(bot)],
        check=False,
        env=environment,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    found = subprocess.run(
        [str(uv), "python", "find", "--script", str(bot)],
        check=False,
        capture_output=True,
        text=True,
        env=environment,
    )
    candidate = found.stdout.strip()
    if found.returncode == 0 and candidate:
        python_bin = Path(candidate).expanduser().absolute()
        if os.access(python_bin, os.X_OK):
            check = subprocess.run(
                [str(python_bin), "-c", "import telegram, psutil, mss, PIL"],
                check=False,
                env=environment,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            if check.returncode == 0:
                return [str(python_bin), str(bot)]
    return [str(uv), "run", "--script", str(bot)]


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


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--force", action="store_true")
    args = parser.parse_args(argv)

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
    tmpdir = darwin_temp_dir()
    if tmpdir:
        environment["TMPDIR"] = tmpdir
    program_args = resolve_program_args(uv, bot, environment)
    plist = {
        "Label": LABEL,
        "ProgramArguments": program_args,
        "WorkingDirectory": str(state_dir),
        "EnvironmentVariables": environment,
        "ProcessType": "Background",
        "RunAtLoad": True,
        "KeepAlive": {"SuccessfulExit": False},
        "ThrottleInterval": 30,
        "StandardOutPath": str(log_path),
        "StandardErrorPath": str(log_path),
    }
    plist_path = Path.home() / "Library/LaunchAgents" / f"{LABEL}.plist"
    plist_path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    serialized = serialize_plist(plist)
    existing = plist_path.read_bytes() if plist_path.is_file() else None
    config_newer = (
        plist_path.is_file() and config.stat().st_mtime > plist_path.stat().st_mtime
    )
    if not args.force and existing == serialized and not config_newer and agent_loaded():
        print(f"{LABEL} already up to date ({program_args[0]})")
        return 0
    write_plist(plist_path, serialized)
    reload_agent(plist_path)
    print(f"Loaded {LABEL} ({program_args[0]})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
