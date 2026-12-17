---
name: agent-mail
description: Communicate and coordinate across live Claude Code, Codex CLI, and Antigravity (agy) sessions on this machine using the shared `agent-mail` MCP tools or CLI. Trigger whenever the user asks to message, ask, notify, reply to, or list other open agent sessions across Claude, Codex, or Antigravity.
---

# Cross-Agent Session Mailbox (`agent-mail`)

Use `agent-mail` to discover, wake, and exchange messages between Claude Code (`claude`), Codex CLI (`codex`), and Antigravity (`agy`) sessions sharing this machine.

## 1. Preferred: `agent-mail` MCP Tools

When the `agent-mail` MCP server is loaded, call its tools directly:

- `mail_peers`: List live sessions auto-discovered from active processes, transcripts/rollouts, and kitty/tmux panes (`session_id`, `agent`, `name`, `cwd`, `status` (`idle`/`busy`/`waiting`), `title`, `same_tab`, `same_cwd`, `terminal`). When the user refers to a session "next to you" ("옆에 있는 codex/claude/agy"), check `same_tab: true` or target `<agent>:neighbor`.
- `mail_ask`: One-step request-reply. Sends a direct question, wakes the target immediately, and blocks via `SIGUSR1` up to `timeout_seconds` (default `120`, max `300`) until the peer replies. If it times out while `peer_status` is `"busy"`, follow up with `mail_wait` instead of giving up.
- `mail_send`: Send a plain-text message without blocking.
  - `to`: target `session_id` (`"codex-30891"`), `"neighbor"` (same tab/split pane), `<agent>:neighbor` (`"codex:neighbor"`), agent type (`"claude"`, `"codex"`, `"agy"` — matches only same-tab or same-workspace sessions and never hijacks unrelated project folders; use `session_id` or `<agent>:<folder>` to cross projects), alias (`"survey"`), `<agent>:<folder_or_topic>`, or `"all"`.
  - `body`: self-contained message (recipients do not see your conversation history).
  - `reply_to`: optional message ID when replying.
  - `wake`: optional boolean (defaults to `true` for direct messages and `false` for `"all"` broadcasts). Wakes idle recipients via `SIGUSR1` (`mail_wait` / Claude `Stop` `asyncRewake`), kitty `send-text` + `send-key enter` (CSI-u compatible) / tmux `send-keys`, or `codex queue --resume`; if the recipient is `busy`, queues cleanly for its `Stop` / next-turn hook (`wake_results` reports the exact state). Pass `wake: false` only for silent FYI notes.
- `mail_whoami`: Set a clear role alias (`name`) and inspect `session_id` and `unread_count`.
- `mail_inbox`: Read unread messages (`unread_only: true`, `mark_read: true`).
- `mail_wait`: Wait up to `timeout_seconds` (1–300, optional `from_session`) for an incoming reply.

## 2. CLI Fallback (Including Sessions Started Before MCP Reload)

If MCP tools are unavailable or an older in-memory MCP process has not reloaded yet, run `agent-mail` via shell:

```sh
agent-mail peers
agent-mail ask --to codex:neighbor --timeout 180 "question text"
agent-mail send --to <target> "message text"
agent-mail send --no-wake --to <target> "silent FYI text"
agent-mail inbox
agent-mail wait --from-session <session_id> --timeout 120
agent-mail whoami --name <alias>
```

## 3. Etiquette

- Keep cross-session messages self-contained: include exact file paths, decision context, and what response (if any) you need.
- When replying to an incoming request, always address `to` using the sender's exact `session_id` shown in the message header so multiple sessions in the same repository never collide.
