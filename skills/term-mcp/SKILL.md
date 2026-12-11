---
name: term-mcp
description: Control and inspect kitty and tmux tabs, split panes, and yazi previews via the `term-mcp` MCP tools or CLI. Trigger whenever the user asks to open files/images/SVGs/comparisons in yazi, launch an editor/server/log viewer in a new tab or split pane, inspect open tabs or pane contents, or clean up preview tabs.
---

# Terminal & Yazi Controller (`term-mcp`)

Use `term-mcp` instead of ad-hoc `kitten @` or `tmux` shell one-liners so kitty session filtering (`--add-to-session`), user-visible tab numbering, flicker-free yazi tab reuse, and user-tab close protection are handled automatically across kitty and tmux.

## 1. Preferred: `term-mcp` MCP Tools

- `term_tabs`: List visible tabs (`1..N` matching the user's tab bar), split panes, running commands, `cwd`, orphaned sessionless kitty tabs, and a 3–5 line screen preview per pane.
- `term_read`: Read the visible screen (`mode: "screen"`, best for TUI apps like `yazi`/`nvim`) or recent scrollback (`mode: "tail"`, `lines: 80`, best for logs/errors) by `tab` number, `slot`, `neighbor` (`left`/`right`/`up`/`down`), or `window_id`.
- `yazi_open`: Open a file or directory in `yazi`.
  - Reuses the existing `slot` (default `"preview"`) in place via `ya emit-to` so tabs never pile up.
  - Set `target: "split"` when the tab bar is crowded or side-by-side viewing is requested; default is `"tab"`.
  - `focus` defaults to `false` so the user's typing prompt is not interrupted; set `focus: true` only when asked to switch immediately.
- `yazi_stage`: Collect multiple scattered images, SVGs, or comparison files as numbered symlinks (`01_...`, `02_...`) into a temporary folder and open/update them in `yazi` (default `slot: "compare"`).
- `term_run`: Launch a command (e.g. `["nvim", "+42", "path/to/file"]`, `["lazygit"]`, `"npm run dev"`) in a `split` (aspect-ratio auto split) or `tab`, optionally reusing a `slot` or setting `keep_open: true`.
- `term_close`: Close only `term-mcp`-managed windows (`slot` or `all_managed: true`), or clean up hidden sessionless kitty tabs (`include_orphans: true`). User-owned tabs cannot be closed.

## 2. CLI Fallback & Standalone Setup

If MCP tools are not loaded in an already-open session, call `term-mcp` directly:

```sh
term-mcp tabs
term-mcp read --tab 3 --mode screen
term-mcp yazi ./path/to/file.png --slot preview --title "Preview"
term-mcp stage a.svg b.svg --label "Before" --label "After" --title "Compare"
term-mcp run --target split --slot dev -- npm run dev
term-mcp close --slot preview
```

To attach `term-mcp` to newly installed agents (`claude`, `codex`, `agy`) or print a standalone MCP config snippet:

```sh
term-mcp install
term-mcp install --agent agy
term-mcp install --standalone --print-json
```
