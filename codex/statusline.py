"""A Codex statusline provider using newline-delimited MCP over stdio."""

import json
import os
from pathlib import Path
import subprocess
import sys
import unicodedata


URI = "ui://mocha/footer"
TOOL = {
    "name": "statusline",
    "title": "Catppuccin Mocha",
    "description": "Show the current model and agent state in the Codex footer.",
    "inputSchema": {"type": "object", "properties": {}},
    "_meta": {
        "openai/ui": {"entrypoints": [{"type": "statusline", "resourceUri": URI}]}
    },
}


CRUST = "#11111b"
SURFACE = "#313244"
MAUVE = "#cba6f7"
PINK = "#f5c2e7"
PEACH = "#fab387"
BLUE = "#89b4fa"
SKY = "#89dceb"
TEAL = "#94e2d5"
GREEN = "#a6e3a1"
YELLOW = "#f9e2af"
RED = "#f38ba8"
MAROON = "#eba0ac"
SUBTEXT = "#a6adc8"


def text(color, value, bold=False):
    props = {"color": color, "preserveWhitespace": True}
    if bold:
        props["weight"] = "bold"
    return {"type": "text", "props": props, "children": [value]}


def row(*children, **props):
    return {"type": "row", "props": {"gap": 0, **props}, "children": children}


def pill(icon, accent, *parts):
    return row(
        text(accent, "\ue0b6"),
        row(text(CRUST, icon + " "), background=accent),
        row(text(SURFACE, " "), *parts, text(SURFACE, " "), background=SURFACE),
        text(SURFACE, "\ue0b4"),
    )


def model_pill(thread):
    model = thread.get("model", {})
    name = model.get("display_name") or model.get("id") or "Codex"
    state = thread.get("agent", {}).get("state")
    accent = {"thinking": PEACH, "working": PINK, "waiting": RED}.get(state, MAUVE)
    parts = [text(accent, name, bold=True)]
    if effort := model.get("reasoning_level"):
        color = {"low": SUBTEXT, "medium": SKY, "high": YELLOW,
                 "xhigh": PEACH, "max": RED}.get(effort, YELLOW)
        parts.append(text(color, " \uf0e7 " + ("med" if effort == "medium" else effort)))
    return pill("\uf071" if state == "waiting" else "\U000f0ae2", accent, *parts)


def tokens(count):
    return f"{count / 1000:.0f}k" if count >= 1000 else str(count)


def context_pill(context, compact=False):
    used = context.get("used_tokens")
    size = context.get("context_window_size")
    percent = context.get("used_percentage")
    if percent is None and used is not None and size:
        percent = used * 100 / size
    parts = []
    accent = TEAL
    if percent is not None:
        pct = max(0, min(100, round(percent)))
        accent = RED if pct >= 80 else YELLOW if pct >= 55 else TEAL
        filled = max(int(pct > 0), round(pct * 8 / 100))
        if filled:
            parts.append(text(accent, "━" * filled))
        if filled < 8:
            parts.append(text("#585b70", "─" * (8 - filled)))
        parts.append(text(accent, f" {pct}%", bold=True))
    if used is not None and (not compact or not parts):
        label = tokens(used) + ("/" + tokens(size) if size else "")
        parts.append(text("#b4befe", (" " if parts else "") + label))
    if parts:
        return pill("\U000f035b", accent, *parts)


def quota_pill(limits):
    codex = next((limit for limit in limits if limit["limit_id"] == "codex"), None)
    if not codex:
        return None
    windows = {}
    for key in ("primary_limit", "secondary_limit"):
        window = codex.get(key)
        if window and window.get("window_minutes") in (300, 10080):
            windows[window["window_minutes"]] = round(window["used_percent"])
    parts = []
    for minutes, label in ((300, "5h"), (10080, "7d")):
        if minutes in windows:
            used = windows[minutes]
            color = RED if used >= 85 else YELLOW if used >= 60 else GREEN
            if parts:
                parts.append(text("#6c7086", " · "))
            parts.extend([text(SUBTEXT, label + " "), text(color, f"{used}%")])
    if parts:
        worst = max(windows.values())
        accent = RED if worst >= 85 else YELLOW if worst >= 60 else MAROON
        return pill("\U000f029a", accent, *parts)


def git_branch(cwd):
    try:
        result = subprocess.run(
            ["git", "symbolic-ref", "--short", "--quiet", "HEAD"], cwd=cwd,
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            timeout=0.25, encoding="utf-8", errors="replace",
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if result.returncode == 0:
        return result.stdout.strip()


def columns():
    # MCP uses pipes for stdio and Codex 0.177 does not include the viewport in its snapshot.
    try:
        with open("/dev/tty", "rb", buffering=0) as tty:
            return os.get_terminal_size(tty.fileno()).columns or None
    except OSError:
        return None


def width(node):
    if isinstance(node, str):
        return sum(2 if unicodedata.east_asian_width(c) in ("W", "F") else 1 for c in node)
    return sum(width(child) for child in node["children"])


def render(state, columns):
    thread = state.get("thread", {})
    usage = thread.get("usage", {})
    context = usage.get("context", {})
    items = {"model": model_pill(thread)}
    if cwd := thread.get("workspace", {}).get("cwd"):
        items["folder"] = pill("\uf07b", BLUE, text(SKY, Path(cwd).name or "/"))
        if branch := git_branch(cwd):
            items["branch"] = pill("\uf418", GREEN, text(GREEN, branch))
    if gauge := context_pill(context):
        items["context"] = gauge
    cost = usage.get("cost", {}).get("total_cost_usd")
    if cost is not None and cost >= 0:
        items["cost"] = pill("\U000f01c1", YELLOW, text(YELLOW, f"${cost:.2f}", bold=True))
    if quota := quota_pill(state.get("account", {}).get("rate_limits", [])):
        items["quota"] = quota

    # The shared app server has no controlling terminal to measure.
    if columns is None:
        order = ("model", "context", "quota", "folder", "branch", "cost")
        return row(*(items[k] for k in order if k in items), gap=1, wrap="wrap", rowGap=0)

    for optional in ("cost", "branch", "folder", "tokens"):
        if sum(map(width, items.values())) + len(items) - 1 <= columns - 4:
            break
        if optional == "tokens" and "context" in items:
            items["context"] = context_pill(context, compact=True)
        else:
            items.pop(optional, None)
    return row(*items.values(), gap=1)


def respond(method, params):
    if method == "initialize":
        return {
            "protocolVersion": "2025-06-18",
            "capabilities": {"tools": {}, "resources": {}},
            "serverInfo": {"name": "mocha", "version": "1.0"},
        }
    if method == "ping":
        return {}
    if method == "tools/list":
        return {"tools": [TOOL]}
    if method == "tools/call":
        if params.get("name") != TOOL["name"]:
            raise ValueError("Unknown tool name")
        return {
            "content": [{"type": "text", "text": f"The statusline resource is {URI}."}]
        }
    if method == "resources/list":
        return {
            "resources": [
                {"name": "footer", "uri": URI, "mimeType": "application/json"}
            ]
        }
    if method == "resources/templates/list":
        return {"resourceTemplates": []}
    if method == "resources/read":
        if params.get("uri") != URI:
            raise ValueError("Unknown resource URI")
        state = params.get("_meta", {}).get("com.openai/codex-statusline-state", {})
        return {
            "contents": [
                {
                    "uri": URI,
                    "mimeType": "application/json",
                    "text": json.dumps(render(state, columns()), ensure_ascii=False),
                }
            ]
        }
    raise KeyError(method)


def main():
    for line in sys.stdin.buffer:
        reply = {"jsonrpc": "2.0", "id": None}
        try:
            request = json.loads(line)
            if not isinstance(request, dict) or not isinstance(
                request.get("method"), str
            ):
                reply["error"] = {"code": -32600, "message": "Invalid request"}
            elif "id" not in request:
                continue
            else:
                reply["id"] = request["id"]
                reply["result"] = respond(request["method"], request.get("params", {}))
        except json.JSONDecodeError:
            reply["error"] = {"code": -32700, "message": "Parse error"}
        except KeyError:
            reply["error"] = {"code": -32601, "message": "Method not found"}
        except (TypeError, ValueError, AttributeError):
            reply["error"] = {"code": -32602, "message": "Invalid parameters"}
        print(json.dumps(reply), flush=True)


if __name__ == "__main__":
    main()
