#!/usr/bin/env bash
set -uo pipefail

mode="${1:-}"
input="$(cat)"
session="$(jq -r '.session_id // empty' <<<"$input" 2>/dev/null)"
[ -n "$session" ] || exit 0

dir="${XDG_STATE_HOME:-$HOME/.local/state}/claude-long-task"
mkdir -p "$dir"
mark="$dir/$session"

case "$mode" in
  start)
    date +%s >"$mark"
    ;;
  stop)
    [ -f "$mark" ] || exit 0
    started="$(cat "$mark")"
    rm -f "$mark"
    elapsed=$(( $(date +%s) - started ))
    [ "$elapsed" -ge "${CLAUDE_NOTIFY_AFTER_SECONDS:-180}" ] || exit 0

    dotfiles="${DOTFILES_PATH:-${XDG_CONFIG_HOME:-$HOME/.config}/.dotfiles}"
    cwd="$(jq -r '.cwd // empty' <<<"$input")"
    transcript="$(jq -r '.transcript_path // empty' <<<"$input")"
    summary=
    if [ -r "$transcript" ]; then
      summary="$(tail -n 400 "$transcript" | jq -rs '
        [.[] | select(.type == "assistant") | .message.content[]? | select(.type == "text") | .text]
        | last // ""' 2>/dev/null | head -c 700)"
    fi
    msg="$(printf '✅ Claude 작업 끝 (%d분 %d초)\n📁 %s' $((elapsed / 60)) $((elapsed % 60)) "${cwd/#$HOME/\~}")"
    [ -z "$summary" ] || msg="$msg"$'\n\n'"$summary"
    ( "$dotfiles/bin/tg-notify" "$msg" >/dev/null 2>&1 & )
    ;;
esac
exit 0
