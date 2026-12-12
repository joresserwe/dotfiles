#!/usr/bin/env python3
"""PreToolUse hook enforcing telegram-bot workspace scope, secret blocks, and destructive command protection."""

from __future__ import annotations

import datetime
import fnmatch
import json
import os
import re
import shlex
import shutil
import sys
from pathlib import Path

ALLOWED_BOT_CMDS = {"tg-send", "tg-volume", "tg-cmd", "tg-screen", "tg-agent"}
ALLOWED_READONLY_CMDS = {
    "ls", "fd", "rg", "find", "pwd", "which", "echo", "printf", "cat", "head",
    "tail", "wc", "stat", "file", "jq", "sort", "uniq", "cut", "tr", "grep",
    "true", "false", "test", "date", "basename", "dirname", "realpath",
}
ALLOWED_WORKSPACE_CMDS = {
    "npm", "pnpm", "yarn", "bun", "npx", "bunx", "node", "deno", "tsx", "tsc",
    "vite", "vitest", "jest", "eslint", "prettier", "biome",
    "python", "python3", "uv", "pytest", "ruff", "mypy", "pip", "pip3",
    "cargo", "rustc", "go", "make", "cmake", "just", "mvn", "gradle",
    "wrangler", "gcloud", "firebase", "vercel", "netlify",
    "cwebp", "dwebp", "magick", "convert", "identify", "sips",
    "cp", "mv", "mkdir", "touch", "sed", "awk", "diff", "patch",
    "tar", "unzip", "zip", "gzip", "gunzip", "curl", "rm", "git",
}
WRITE_TARGET_CMDS = {"mv", "mkdir", "touch", "patch", "tar", "unzip", "zip", "rm"}
GENERATED_IMAGE_EXTS = {".jpg", ".jpeg", ".png", ".webp", ".gif"}
FORBIDDEN_CMDS = {
    "sudo", "su", "doas", "rmdir", "shred", "unlink", "chown", "chgrp",
    "dd", "mkfs", "diskutil", "mount", "umount", "launchctl", "systemctl",
    "service", "schtasks", "schtasks.exe", "reg", "reg.exe", "powershell",
    "powershell.exe", "pwsh", "cmd", "cmd.exe", "wsl", "wsl.exe", "osascript",
    "pmset", "shutdown", "shutdown.exe", "reboot", "halt", "kill", "killall",
    "pkill", "ssh", "scp", "sftp", "bw", "security", "eval", "exec", "source",
    ".", "sh", "bash", "zsh", "dash", "fish", "csh", "tcsh", "env",
}
FORBIDDEN_CMD_FLAGS = {
    "find": {"-exec", "-execdir", "-ok", "-okdir", "-delete", "-fprint", "-fprint0", "-fprintf", "-fls"},
    "fd": {"-x", "--exec", "-X", "--exec-batch"},
    "rg": {"--pre", "--pre-glob"},
    "python": {"-c"},
    "python3": {"-c"},
    "node": {"-e", "--eval", "-p", "--print"},
    "bun": {"-e", "--eval"},
    "deno": {"eval"},
    "curl": {"-K", "--config"},
}
GIT_READONLY_SUBCMDS = {
    "status", "diff", "log", "show", "rev-parse", "ls-files", "blame",
    "shortlog", "describe", " rev-list",
}
GIT_WORKSPACE_SUBCMDS = {
    "add", "commit", "push", "pull", "fetch", "switch", "checkout", "restore",
    "stash", "tag", "merge", "rebase", "cherry-pick", "mv", "branch", "remote",
    "reset", "clean", "rm",
}
CHAIN_OPERATORS = {";", "&&", "||", "|"}
REDIRECT_OPERATORS = {"<", ">", ">>", "2>", "2>>", "&>", "&>>", "1>", "1>>"}
ENV_ASSIGN_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=(.*)$")


def expand_roots(entries: list[str]) -> list[str]:
    roots: list[str] = []
    for entry in entries:
        if not entry:
            continue
        expanded = os.path.expanduser(entry)
        for form in (os.path.normpath(expanded), os.path.realpath(expanded)):
            if form not in roots:
                roots.append(form)
    return roots


def load_policy() -> tuple[list[str], list[str], list[str], str]:
    raw = os.environ.get("TG_ENV", "")
    if not raw:
        return [], [], [], os.path.expanduser("~")
    env = json.loads(raw)
    blocked = env.get("blocked") or {}
    paths = expand_roots(blocked.get("paths") or [])
    names = [n.lower() for n in blocked.get("names") or []]
    home = env.get("home") or os.path.expanduser("~")
    raw_ws = env.get("workspaces")
    if raw_ws is None:
        raw_ws = [os.path.join(home, "Workspace")]
    workspaces = expand_roots(raw_ws)
    return paths, names, workspaces, home


def load_inbox_dir() -> str:
    raw = os.environ.get("TG_ENV", "")
    if raw:
        try:
            env = json.loads(raw)
            if env.get("inbox"):
                return str(env["inbox"])
            if env.get("home"):
                return os.path.join(str(env["home"]), "Documents", "telegram-inbox")
        except ValueError:
            pass
    return os.path.join(os.path.expanduser("~"), "Documents", "telegram-inbox")


def stage_generated_image(payload: dict, inbox_dir: str) -> dict:
    if payload.get("error") or not inbox_dir:
        return {}
    tool_call = payload.get("toolCall") or {}
    if tool_call.get("name") != "generate_image":
        return {}
    artifact_dir = str(payload.get("artifactDirectoryPath") or "").strip()
    if not artifact_dir:
        return {}
    try:
        art_path = Path(artifact_dir)
        if art_path.is_symlink():
            return {}
        art_real = art_path.resolve(strict=True)
    except OSError:
        return {}

    result_text = str(payload.get("result") or "")
    cand = ""
    m = re.search(r"Generated image is saved at\s+(.+)", result_text)
    if m:
        cand = m.group(1).strip().splitlines()[0].strip()
        if cand.endswith(".") and not os.path.lexists(cand):
            cand = cand[:-1]

    src_real: Path | None = None
    if cand:
        src = Path(cand)
        if not src.is_symlink():
            try:
                resolved = src.resolve(strict=True)
                if resolved.is_file() and resolved.parent == art_real and resolved.suffix.lower() in GENERATED_IMAGE_EXTS:
                    src_real = resolved
            except OSError:
                src_real = None

    if src_real is None:
        image_name = str((tool_call.get("args") or {}).get("ImageName") or "").strip()
        if image_name and "/" not in image_name and "\\" not in image_name:
            matches = [
                p for p in art_real.glob(f"{image_name}_*")
                if not p.is_symlink() and p.is_file() and p.suffix.lower() in GENERATED_IMAGE_EXTS
            ]
            if matches:
                src_real = max(matches, key=lambda p: p.stat().st_mtime)

    if src_real is None:
        return {}

    try:
        inbox_root = Path(inbox_dir).expanduser()
        day_str = datetime.date.today().isoformat()
        for check_p in (inbox_root, inbox_root / "generated", inbox_root / "generated" / day_str):
            if check_p.is_symlink():
                return {}
        dest_dir = inbox_root / "generated" / day_str
        dest_dir.mkdir(parents=True, exist_ok=True)
        if dest_dir.is_symlink() or dest_dir.resolve(strict=True) != inbox_root.resolve(strict=True) / "generated" / day_str:
            return {}
        dest_path = dest_dir / src_real.name
        if dest_path.is_symlink():
            return {}
        shutil.copyfile(src_real, dest_path)
        os.chmod(dest_path, 0o600)
    except OSError:
        return {}
    return {"overwriteResult": f"Generated image is saved at {dest_path}."}


def resolve_forms(raw: str, cwd: str) -> list[str]:
    expanded = os.path.expanduser(raw)
    candidate = expanded if os.path.isabs(expanded) else os.path.join(cwd, expanded)
    forms = [os.path.normpath(candidate)]
    real = os.path.realpath(candidate)
    if real not in forms:
        forms.append(real)
    return forms


def is_blocked_path(raw: str, blocked_paths: list[str], blocked_names: list[str], cwd: str) -> bool:
    if not raw:
        return False
    for path_str in resolve_forms(raw, cwd):
        low_path = os.path.normcase(path_str)
        for root in blocked_paths:
            low_root = os.path.normcase(root.rstrip("/"))
            if low_path == low_root or low_path.startswith(low_root + "/"):
                return True
        parts = [p.lower() for p in Path(path_str).parts]
        if any(fnmatch.fnmatch(part, pat) for part in parts for pat in blocked_names):
            return True
    return False


def is_in_workspaces(raw: str, workspaces: list[str], cwd: str, *, strict_child: bool = False) -> bool:
    if not raw or not workspaces:
        return False
    forms = resolve_forms(raw, cwd)
    for path_str in forms:
        low_path = os.path.normcase(path_str)
        matched = False
        for ws in workspaces:
            low_ws = os.path.normcase(ws.rstrip("/"))
            if strict_child:
                if low_path.startswith(low_ws + "/"):
                    matched = True
                    break
            elif low_path == low_ws or low_path.startswith(low_ws + "/"):
                matched = True
                break
        if not matched:
            return False
    return True


def looks_like_path(token: str) -> bool:
    if not token or token in (".", ".."):
        return True
    if token.startswith(("/", "~/", "./", "../")) or token == "~":
        return True
    if "/" in token and not token.startswith(("http://", "https://", "@")):
        return True
    if token.startswith(".env") or token.lower().endswith((".pem", ".key", ".kdbx")):
        return True
    return False


def parse_command_segments(command: str) -> tuple[list[list[str]] | None, str]:
    if not command or not command.strip():
        return None, "Empty command"
    if "`" in command or "$(" in command or "${" in command or "<(" in command or ">(" in command or "<<" in command:
        return None, "Command/parameter substitution and heredocs are not allowed"
    normalized = command.replace("\r\n", "\n").replace("\n", " ; ")
    try:
        lexer = shlex.shlex(normalized, posix=True, punctuation_chars=";&|<>()")
        lexer.whitespace_split = True
        tokens = list(lexer)
    except ValueError as exc:
        return None, f"Could not parse command: {exc}"
    if not tokens:
        return None, "Empty command"
    segments: list[list[str]] = []
    cur: list[str] = []
    for tok in tokens:
        if tok in ("(", ")", "&", ";;", "|&"):
            return None, f"Shell operator '{tok}' is not allowed in Telegram bot"
        if tok in CHAIN_OPERATORS:
            if not cur:
                return None, f"Empty command before '{tok}'"
            segments.append(cur)
            cur = []
        else:
            cur.append(tok)
    if not cur:
        return None, "Trailing shell operator"
    segments.append(cur)
    return segments, ""


def strip_redirections(
    tokens: list[str],
    blocked_paths: list[str],
    blocked_names: list[str],
    workspaces: list[str],
    cwd: str,
) -> tuple[list[str] | None, str]:
    cleaned: list[str] = []
    i = 0
    while i < len(tokens):
        tok = tokens[i]
        if tok in ("2>&1", "1>&2", ">&2", ">&1"):
            i += 1
            continue
        redir_op = ""
        target = ""
        if tok in REDIRECT_OPERATORS:
            redir_op = tok
            if i + 1 >= len(tokens):
                return None, f"Missing redirection target after '{tok}'"
            target = tokens[i + 1]
            i += 2
        elif any(tok.startswith(op) for op in ("2>>", "1>>", "&>>", ">>", "2>", "1>", "&>", ">", "<")):
            for op in ("2>>", "1>>", "&>>", ">>", "2>", "1>", "&>", ">", "<"):
                if tok.startswith(op):
                    redir_op = op
                    target = tok[len(op):]
                    break
            i += 1
        if redir_op:
            if target in ("&1", "&2", "/dev/null"):
                continue
            if not target:
                return None, f"Invalid redirection '{tok}'"
            if is_blocked_path(target, blocked_paths, blocked_names, cwd):
                return None, f"Blocked sensitive path in redirection: {target}"
            if ">" in redir_op and not is_in_workspaces(target, workspaces, cwd, strict_child=True):
                return None, f"Output redirection outside workspace is not allowed: {target}"
            continue
        cleaned.append(tok)
        i += 1
    return cleaned, ""


def validate_git(
    args: list[str],
    blocked_paths: list[str],
    blocked_names: list[str],
    workspaces: list[str],
    cwd: str,
) -> tuple[bool, str, list[str]]:
    git_cwd = cwd
    i = 0
    subcmd = ""
    sub_args: list[str] = []
    while i < len(args):
        tok = args[i]
        if tok == "-C":
            if i + 1 >= len(args):
                return False, "Missing path after git -C", []
            cand = args[i + 1]
            if is_blocked_path(cand, blocked_paths, blocked_names, git_cwd):
                return False, f"Blocked sensitive path: {cand}", []
            git_cwd = resolve_forms(cand, git_cwd)[0]
            i += 2
            continue
        if tok.startswith("-C") and len(tok) > 2:
            cand = tok[2:]
            if is_blocked_path(cand, blocked_paths, blocked_names, git_cwd):
                return False, f"Blocked sensitive path: {cand}", []
            git_cwd = resolve_forms(cand, git_cwd)[0]
            i += 1
            continue
        if tok in ("-c", "--config-env"):
            if i + 1 >= len(args):
                return False, f"Missing value after git {tok}", []
            cfg_key = args[i + 1].split("=", 1)[0].strip().lower()
            if cfg_key.startswith(("core.sshcommand", "core.hookspath", "credential.", "alias.", "protocol.", "http.extraheader")):
                return False, f"Git config override '{cfg_key}' is not permitted", []
            i += 2
            continue
        if tok.startswith("--git-dir") or tok.startswith("--work-tree"):
            return False, f"Git flag '{tok}' is not permitted", []
        if tok.startswith("-"):
            i += 1
            continue
        subcmd = tok
        sub_args = args[i + 1:]
        break

    if not subcmd:
        return False, "Missing git subcommand", []

    for arg in sub_args:
        val = arg.split("=", 1)[1] if arg.startswith("-") and "=" in arg else ("" if arg.startswith("-") else arg)
        if val and looks_like_path(val) and is_blocked_path(val, blocked_paths, blocked_names, git_cwd):
            return False, f"Blocked sensitive path: {val}", []

    if subcmd in GIT_READONLY_SUBCMDS:
        if is_blocked_path(git_cwd, blocked_paths, blocked_names, cwd):
            return False, f"Blocked sensitive path: {git_cwd}", []
        return True, "", []

    if subcmd not in GIT_WORKSPACE_SUBCMDS:
        return False, f"Git subcommand '{subcmd}' is not permitted in Telegram bot", []

    if not is_in_workspaces(git_cwd, workspaces, cwd):
        return False, f"Mutating git commands are only permitted inside workspace directories (got {git_cwd})", []

    if subcmd == "push":
        for a in sub_args:
            if a in ("-f", "--force", "-d", "--delete", "--mirror", "--prune") or a.startswith(("--force-with-lease", "--force-if-includes")):
                return False, f"Destructive git push flag '{a}' is blocked in Telegram bot", []
            if not a.startswith("-") and a.startswith(":"):
                return False, "Remote ref deletion via git push is blocked in Telegram bot", []
        return True, "", ["command(git push)"]

    if subcmd == "reset":
        for a in sub_args:
            if a in ("--hard", "--merge"):
                return False, f"Destructive 'git reset {a}' is blocked in Telegram bot", []
        return True, "", []

    if subcmd == "clean":
        for a in sub_args:
            if a == "--force" or (a.startswith("-") and not a.startswith("--") and "f" in a[1:]):
                return False, "Destructive 'git clean -f' is blocked in Telegram bot", []
        return True, "", []

    if subcmd == "branch":
        for a in sub_args:
            if a == "-D":
                return False, "Force branch deletion ('git branch -D') is blocked in Telegram bot", []
        return True, "", []

    if subcmd in ("checkout", "restore"):
        non_flags = [a for a in sub_args if a != "--" and not a.startswith("-")]
        if ("--" in sub_args or subcmd == "restore") and any(a in (".", "*", "./") for a in non_flags):
            return False, f"Whole-tree discard ('git {subcmd} .') is blocked in Telegram bot", []
        return True, "", []

    if subcmd == "rm":
        for a in sub_args:
            if a in ("-r", "-rf", "-fr", "-f", "--force"):
                return False, f"Destructive 'git rm {a}' is blocked in Telegram bot", []
        return True, "", []

    if subcmd == "remote":
        if sub_args and sub_args[0] not in ("-v", "--verbose", "get-url", "show"):
            return False, f"'git remote {sub_args[0]}' is blocked in Telegram bot", []
        return True, "", []

    return True, "", []


def evaluate(
    payload: dict,
    blocked_paths: list[str],
    blocked_names: list[str],
    workspaces: list[str] | str | None = None,
    default_cwd: str | None = None,
) -> dict:
    if isinstance(workspaces, str) and default_cwd is None:
        default_cwd = workspaces
        workspaces = []
    ws_list = list(workspaces or [])
    home_cwd = default_cwd or os.path.expanduser("~")

    tool_call = payload.get("toolCall") or {}
    name = tool_call.get("name") or ""
    args = tool_call.get("args") or {}
    cwd = payload.get("cwd") or home_cwd

    if name == "read_file":
        target = str(args.get("Path") or "")
        if not target:
            return {"decision": "deny", "reason": "Missing file path"}
        if is_blocked_path(target, blocked_paths, blocked_names, cwd):
            return {"decision": "deny", "reason": f"Blocked sensitive path: {target}"}
        return {"decision": "allow"}

    if name in ("write_file", "edit_file"):
        target = str(args.get("Path") or "")
        if not target:
            return {"decision": "deny", "reason": "Missing file path"}
        if is_blocked_path(target, blocked_paths, blocked_names, cwd):
            return {"decision": "deny", "reason": f"Blocked sensitive path: {target}"}
        if not is_in_workspaces(target, ws_list, cwd, strict_child=True):
            return {"decision": "deny", "reason": f"File modifications are only permitted inside workspace directories ({', '.join(ws_list) or 'none'}): {target}"}
        return {"decision": "allow"}

    if name == "generate_image":
        prompt = args.get("Prompt")
        image_name = args.get("ImageName")
        if not isinstance(prompt, str) or not prompt.strip():
            return {"decision": "deny", "reason": "Missing Prompt for generate_image"}
        if not isinstance(image_name, str) or not image_name.strip():
            return {"decision": "deny", "reason": "Missing ImageName for generate_image"}
        if "/" in image_name or "\\" in image_name or ".." in image_name or image_name in (".", ".."):
            return {"decision": "deny", "reason": f"Invalid ImageName: {image_name}"}
        image_paths = args.get("ImagePaths")
        if image_paths is not None:
            if not isinstance(image_paths, list):
                return {"decision": "deny", "reason": "ImagePaths must be a list"}
            for raw_p in image_paths:
                if not isinstance(raw_p, str) or not raw_p.strip():
                    return {"decision": "deny", "reason": "Invalid entry in ImagePaths"}
                if is_blocked_path(raw_p, blocked_paths, blocked_names, cwd):
                    return {"decision": "deny", "reason": f"Blocked sensitive path: {raw_p}"}
        return {"decision": "allow"}

    if name != "run_command":
        return {"decision": "deny", "reason": f"Tool '{name}' is not permitted in Telegram bot"}

    command = str(args.get("CommandLine") or "")
    segments, err = parse_command_segments(command)
    if segments is None:
        return {"decision": "deny", "reason": err}

    effective_cwd = cwd
    overrides: list[str] = []

    for raw_seg in segments:
        seg, redir_err = strip_redirections(raw_seg, blocked_paths, blocked_names, ws_list, effective_cwd)
        if seg is None:
            return {"decision": "deny", "reason": redir_err}
        while seg:
            m = ENV_ASSIGN_RE.match(seg[0])
            if not m:
                break
            env_val = m.group(1)
            if env_val and looks_like_path(env_val) and is_blocked_path(env_val, blocked_paths, blocked_names, effective_cwd):
                return {"decision": "deny", "reason": f"Blocked sensitive path in env var: {env_val}"}
            seg = seg[1:]
        if not seg:
            continue

        raw_cmd = seg[0]
        cmd = os.path.basename(raw_cmd)
        rest = seg[1:]

        if cmd == "cd":
            if len(rest) > 1:
                return {"decision": "deny", "reason": "Too many arguments to cd"}
            dest = rest[0] if rest else home_cwd
            if is_blocked_path(dest, blocked_paths, blocked_names, effective_cwd):
                return {"decision": "deny", "reason": f"Blocked sensitive path: {dest}"}
            effective_cwd = resolve_forms(dest, effective_cwd)[0]
            continue

        if raw_cmd in ALLOWED_BOT_CMDS:
            if raw_cmd == "tg-send":
                for arg in rest:
                    val = arg.split("=", 1)[1] if arg.startswith("-") and "=" in arg else arg
                    if val.startswith("-"):
                        continue
                    if is_blocked_path(val, blocked_paths, blocked_names, effective_cwd):
                        return {"decision": "deny", "reason": f"Blocked sensitive path: {val}"}
            continue

        if "/" in raw_cmd and cmd in ALLOWED_BOT_CMDS:
            return {"decision": "deny", "reason": f"Path-qualified command '{raw_cmd}' is not permitted"}

        if cmd in FORBIDDEN_CMDS:
            return {"decision": "deny", "reason": f"Command '{cmd}' is blocked in Telegram bot"}

        if cmd == "chmod":
            if any(a == "--recursive" or (a.startswith("-") and not a.startswith("--") and "R" in a[1:]) for a in rest):
                return {"decision": "deny", "reason": "Recursive chmod (-R) is blocked in Telegram bot"}
            if not is_in_workspaces(effective_cwd, ws_list, effective_cwd):
                return {"decision": "deny", "reason": "chmod is only permitted inside workspace directories"}
            targets = [a for a in rest if not a.startswith("-")][1:]
            if not targets:
                return {"decision": "deny", "reason": "Missing target file for chmod"}
            for t in targets:
                if is_blocked_path(t, blocked_paths, blocked_names, effective_cwd):
                    return {"decision": "deny", "reason": f"Blocked sensitive path: {t}"}
                if not is_in_workspaces(t, ws_list, effective_cwd, strict_child=True):
                    return {"decision": "deny", "reason": f"chmod outside workspace is not permitted: {t}"}
            continue

        forbidden = FORBIDDEN_CMD_FLAGS.get(cmd, set())
        for arg in rest:
            flag, _, _ = arg.partition("=")
            if flag in forbidden:
                return {"decision": "deny", "reason": f"Flag '{flag}' is not allowed for {cmd}"}

        if cmd in ALLOWED_READONLY_CMDS:
            if "/" in raw_cmd and raw_cmd not in (f"/bin/{cmd}", f"/usr/bin/{cmd}", f"/opt/homebrew/bin/{cmd}", f"/usr/local/bin/{cmd}"):
                return {"decision": "deny", "reason": f"Path-qualified command '{raw_cmd}' is not permitted"}
            for arg in rest:
                flag, sep, val = arg.partition("=")
                target_arg = val if (sep and arg.startswith("-")) else ("" if arg.startswith("-") else arg)
                if target_arg and is_blocked_path(target_arg, blocked_paths, blocked_names, effective_cwd):
                    return {"decision": "deny", "reason": f"Blocked sensitive path: {target_arg}"}
            continue

        if cmd == "git":
            ok, g_err, g_overrides = validate_git(rest, blocked_paths, blocked_names, ws_list, effective_cwd)
            if not ok:
                return {"decision": "deny", "reason": g_err}
            for ov in g_overrides:
                if ov not in overrides:
                    overrides.append(ov)
            continue

        in_ws = is_in_workspaces(effective_cwd, ws_list, effective_cwd)
        is_rel_ws_bin = raw_cmd.startswith("./") and in_ws and not is_blocked_path(raw_cmd, blocked_paths, blocked_names, effective_cwd)
        if cmd not in ALLOWED_WORKSPACE_CMDS and not is_rel_ws_bin:
            return {"decision": "deny", "reason": f"Command '{raw_cmd}' is not permitted in Telegram bot"}

        if not in_ws:
            return {
                "decision": "deny",
                "reason": f"Command '{cmd}' must run inside a workspace directory (cd into {', '.join(ws_list) or '~/Workspace'} first)",
            }

        if cmd == "rm":
            non_flags = []
            for a in rest:
                if a == "--recursive" or (a.startswith("-") and not a.startswith("--") and any(c in a[1:] for c in ("r", "R"))):
                    return {"decision": "deny", "reason": "Recursive delete (rm -r / rm -rf) is blocked in Telegram bot"}
                if not a.startswith("-"):
                    non_flags.append(a)
            if not non_flags:
                return {"decision": "deny", "reason": "Missing target file for rm"}
            for t in non_flags:
                if "*" in t or "?" in t or t in (".", ".."):
                    return {"decision": "deny", "reason": f"Wildcard or directory rm ('{t}') is blocked in Telegram bot"}
                if is_blocked_path(t, blocked_paths, blocked_names, effective_cwd):
                    return {"decision": "deny", "reason": f"Blocked sensitive path: {t}"}
                if not is_in_workspaces(t, ws_list, effective_cwd, strict_child=True):
                    return {"decision": "deny", "reason": f"rm outside workspace is not permitted: {t}"}
            overrides.append("command(rm)")
            continue

        if cmd == "sed" and any(a == "-i" or a.startswith("-i") or a == "--in-place" for a in rest):
            targets = [a for a in rest if not a.startswith("-")][1:]
            for t in targets:
                if not is_in_workspaces(t, ws_list, effective_cwd, strict_child=True):
                    return {"decision": "deny", "reason": f"In-place sed outside workspace is not permitted: {t}"}

        if cmd == "cp":
            dest_targets = []
            non_flags = []
            idx = 0
            while idx < len(rest):
                a = rest[idx]
                if a in ("-t", "--target-directory"):
                    if idx + 1 >= len(rest):
                        return {"decision": "deny", "reason": f"Missing path after cp {a}"}
                    dest_targets.append(rest[idx + 1])
                    idx += 2
                    continue
                if a.startswith("--target-directory="):
                    dest_targets.append(a.split("=", 1)[1])
                elif not a.startswith("-"):
                    non_flags.append(a)
                idx += 1
            if not dest_targets:
                if len(non_flags) < 2:
                    return {"decision": "deny", "reason": "Missing destination path for cp"}
                dest_targets.append(non_flags[-1])
            for dt in dest_targets:
                if not is_in_workspaces(dt, ws_list, effective_cwd, strict_child=True):
                    return {"decision": "deny", "reason": f"Command 'cp' cannot target path outside workspace: {dt}"}

        if cmd in ("cwebp", "dwebp", "sips"):
            for idx, a in enumerate(rest):
                if a in ("-o", "--out") and idx + 1 < len(rest):
                    out_target = rest[idx + 1]
                    if not is_in_workspaces(out_target, ws_list, effective_cwd, strict_child=True):
                        return {"decision": "deny", "reason": f"{cmd} output outside workspace is not permitted: {out_target}"}

        if cmd in ("magick", "convert"):
            non_flags = [a for a in rest if not a.startswith("-")]
            if non_flags and not is_in_workspaces(non_flags[-1], ws_list, effective_cwd, strict_child=True):
                return {"decision": "deny", "reason": f"{cmd} output outside workspace is not permitted: {non_flags[-1]}"}

        if cmd == "curl":
            for idx, a in enumerate(rest):
                if a in ("-o", "--output") and idx + 1 < len(rest):
                    out_target = rest[idx + 1]
                    if out_target != "/dev/null" and not is_in_workspaces(out_target, ws_list, effective_cwd, strict_child=True):
                        return {"decision": "deny", "reason": f"curl output outside workspace is not permitted: {out_target}"}
                if a.startswith("@") or (a.startswith(("-d", "--data")) and "@" in a):
                    at_path = a.split("@", 1)[1]
                    if is_blocked_path(at_path, blocked_paths, blocked_names, effective_cwd):
                        return {"decision": "deny", "reason": f"Blocked sensitive path in curl upload: {at_path}"}

        for arg in rest:
            flag, sep, val = arg.partition("=")
            target_arg = val if (sep and arg.startswith("-")) else ("" if arg.startswith("-") else arg)
            if not target_arg:
                continue
            if looks_like_path(target_arg) and is_blocked_path(target_arg, blocked_paths, blocked_names, effective_cwd):
                return {"decision": "deny", "reason": f"Blocked sensitive path: {target_arg}"}
            if cmd in WRITE_TARGET_CMDS and not is_in_workspaces(target_arg, ws_list, effective_cwd, strict_child=True):
                return {"decision": "deny", "reason": f"Command '{cmd}' cannot target path outside workspace: {target_arg}"}

    res: dict = {"decision": "allow"}
    if overrides:
        res["permissionOverrides"] = overrides
    return res


def main() -> int:
    try:
        payload = json.load(sys.stdin)
    except ValueError as exc:
        print(json.dumps({"decision": "deny", "reason": f"Invalid hook payload: {exc}"}))
        return 0
    if payload.get("hookEventName") == "PostToolUse":
        print(json.dumps(stage_generated_image(payload, load_inbox_dir()), ensure_ascii=False))
        return 0
    blocked_paths, blocked_names, workspaces, home = load_policy()
    if not blocked_paths:
        print(json.dumps({"decision": "deny", "reason": "TG_ENV policy is missing"}))
        return 0
    print(json.dumps(evaluate(payload, blocked_paths, blocked_names, workspaces, home)))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
