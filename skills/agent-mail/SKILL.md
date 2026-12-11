---
name: agent-mail
description: Communicate and coordinate across live Claude Code, Codex CLI, and Antigravity (agy) sessions on this machine using the shared `agent-mail` MCP tools or CLI. Trigger whenever the user asks to message, ask, notify, reply to, or list other open agent sessions across Claude, Codex, or Antigravity.
---

# Cross-Agent Session Mailbox (`agent-mail`)

Use `agent-mail` to discover and exchange messages between Claude Code (`claude`), Codex CLI (`codex`), and Antigravity (`agy`) sessions sharing this machine.

## 1. Preferred: `agent-mail` MCP Tools

When the `agent-mail` MCP server is loaded, call its tools directly:

- `mail_peers`: List active sessions (`session_id`, `agent`, `name`, `cwd`, `alive`, `last_seen`).
- `mail_whoami`: Set a clear role alias for your session (e.g. `name: "map"` or `name: "survey"`) and check your `session_id` and unread count.
- `mail_send`: Send a plain-text message.
  - `to`: target alias (`"survey"`), `session_id` (`"claude-12345"`), agent type (`"claude"`, `"codex"`, `"agy"`), agent + folder hint (`"claude:restaurant-explorer"`), or `"all"`.
  - `body`: self-contained message (recipients do not see your conversation history).
  - `reply_to`: optional message ID when replying.
  - `wake_codex`: set `true` only when pushing into a live Codex session whose `native_id` (thread UUID) is registered.
- `mail_inbox`: Read unread messages (`unread_only: true`, `mark_read: true`).
- `mail_wait`: Poll up to `timeout_seconds` (1–120) when waiting for an immediate reply from another active session.

## 2. CLI Fallback (Including Sessions Started Before MCP Was Loaded)

If MCP tools are unavailable in an already-open session, run `agent-mail` via shell:

```sh
agent-mail whoami --name <alias>
agent-mail peers
agent-mail send --to <target> "message text"
agent-mail inbox
agent-mail wait --timeout 30
```

## 3. Etiquette

- Keep cross-session messages self-contained: include exact file paths, decision context, and what response (if any) you need.
- Unread messages are automatically injected at the start of the recipient's next turn in Claude Code and Antigravity; if no alive session matches `to` yet, the message stays queued and is claimed by the first matching session that checks in.
