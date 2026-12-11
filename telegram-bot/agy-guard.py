#!/usr/bin/env python3
"""PreToolUse hook enforcing telegram-bot's read-only and tg-* allowlist policy."""

from __future__ import annotations

import fnmatch
import json
import os
import shlex
import sys
from pathlib import Path

ALLOWED_BOT_CMDS = {"tg-send", "tg-volume", "tg-cmd", "tg-screen"}
ALLOWED_SEARCH_CMDS = {"ls", "fd", "rg", "find"}
SHELL_OPERATORS = {";", "&", "&&", "|", "||", "<", ">", ">>", "<<", "(", ")"}
FORBIDDEN_CMD_FLAGS = {
    "find": {"-exec", "-execdir", "-ok", "-okdir", "-delete", "-fprint", "-fprint0", "-fprintf", "-fls"},
    "fd": {"-x", "--exec", "-X", "--exec-batch"},
    "rg": {"--pre", "--pre-glob"},
}


def load_policy() -> tuple[list[str], list[str], str]:
    raw = os.environ.get("TG_ENV", "")
    if not raw:
        return [], [], os.path.expanduser("~")
    env = json.loads(raw)
    blocked = env.get("blocked") or {}
    paths: list[str] = []
    for entry in blocked.get("paths") or []:
        expanded = os.path.expanduser(entry)
        for form in (os.path.normpath(expanded), os.path.realpath(expanded)):
            if form not in paths:
                paths.append(form)
    names = [n.lower() for n in blocked.get("names") or []]
    home = env.get("home") or os.path.expanduser("~")
    return paths, names, home


def is_blocked_path(raw: str, blocked_paths: list[str], blocked_names: list[str], cwd: str) -> bool:
    if not raw:
        return False
    expanded = os.path.expanduser(raw)
    candidate = expanded if os.path.isabs(expanded) else os.path.join(cwd, expanded)
    candidates = [os.path.normpath(candidate), os.path.realpath(candidate)]
    for path_str in candidates:
        for root in blocked_paths:
            if path_str == root or path_str.startswith(root.rstrip("/") + "/"):
                return True
        parts = [p.lower() for p in Path(path_str).parts]
        if any(fnmatch.fnmatch(part, pat) for part in parts for pat in blocked_names):
            return True
    return False


def split_safe_command(command: str) -> tuple[list[str] | None, str]:
    if not command or not command.strip():
        return None, "Empty command"
    if any(ch in command for ch in ("\n", "\r", "`")) or "$(" in command:
        return None, "Shell substitution or multiline command is not allowed"
    try:
        lexer = shlex.shlex(command, posix=True, punctuation_chars=";&|<>()")
        lexer.whitespace_split = True
        tokens = list(lexer)
    except ValueError as exc:
        return None, f"Could not parse command: {exc}"
    if not tokens:
        return None, "Empty command"
    if any(tok in SHELL_OPERATORS for tok in tokens):
        return None, "Shell chaining, pipes, and redirections are not allowed"
    return tokens, ""


def evaluate(payload: dict, blocked_paths: list[str], blocked_names: list[str], default_cwd: str) -> dict:
    tool_call = payload.get("toolCall") or {}
    name = tool_call.get("name") or ""
    args = tool_call.get("args") or {}
    cwd = payload.get("cwd") or default_cwd

    if name == "read_file":
        target = str(args.get("Path") or "")
        if not target:
            return {"decision": "deny", "reason": "Missing file path"}
        if is_blocked_path(target, blocked_paths, blocked_names, cwd):
            return {"decision": "deny", "reason": f"Blocked sensitive path: {target}"}
        return {"decision": "auto_approve"}

    if name == "run_command":
        command = str(args.get("CommandLine") or "")
        tokens, err = split_safe_command(command)
        if tokens is None:
            return {"decision": "deny", "reason": err}
        cmd = tokens[0]
        if "/" in cmd:
            return {"decision": "deny", "reason": f"Path-qualified command '{cmd}' is not permitted"}
        if cmd in ALLOWED_BOT_CMDS:
            if cmd == "tg-send":
                for arg in tokens[1:]:
                    val = arg.split("=", 1)[1] if arg.startswith("-") and "=" in arg else arg
                    if val.startswith("-"):
                        continue
                    if is_blocked_path(val, blocked_paths, blocked_names, cwd):
                        return {"decision": "deny", "reason": f"Blocked sensitive path: {val}"}
            return {"decision": "auto_approve"}
        if cmd in ALLOWED_SEARCH_CMDS:
            forbidden = FORBIDDEN_CMD_FLAGS.get(cmd, set())
            for arg in tokens[1:]:
                flag, sep, val = arg.partition("=")
                if flag in forbidden:
                    return {"decision": "deny", "reason": f"Flag {flag} is not allowed for {cmd}"}
                target_arg = val if (sep and arg.startswith("-")) else ("" if arg.startswith("-") else arg)
                if target_arg and is_blocked_path(target_arg, blocked_paths, blocked_names, cwd):
                    return {"decision": "deny", "reason": f"Blocked sensitive path: {target_arg}"}
            return {"decision": "auto_approve"}
        return {"decision": "deny", "reason": f"Command '{cmd}' is not permitted in Telegram bot"}

    return {"decision": "deny", "reason": f"Tool '{name}' is not permitted in Telegram bot"}


def main() -> int:
    try:
        payload = json.load(sys.stdin)
    except ValueError as exc:
        print(json.dumps({"decision": "deny", "reason": f"Invalid hook payload: {exc}"}))
        return 0
    blocked_paths, blocked_names, home = load_policy()
    if not blocked_paths:
        print(json.dumps({"decision": "deny", "reason": "TG_ENV policy is missing"}))
        return 0
    print(json.dumps(evaluate(payload, blocked_paths, blocked_names, home)))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
