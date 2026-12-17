#!/usr/bin/env bash
set -uo pipefail

mode="${1:-}"
input="$(cat)"
session="$(jq -r '.session_id // empty' <<<"$input" 2>/dev/null)"
subagent="$(jq -r '.agent_id // .parent_session_id // empty' <<<"$input" 2>/dev/null)"
[ -n "$session" ] && [ -z "$subagent" ] || exit 0

dir="${XDG_STATE_HOME:-$HOME/.local/state}/claude-long-task"
mark="$dir/$session"

case "$mode" in
  start)
    mkdir -p "$dir"
    date +%s >"$mark"
    ;;
  stop)
    [ -f "$mark" ] || exit 0
    IFS= read -r started <"$mark" 2>/dev/null || started=0
    [[ "$started" =~ ^[0-9]+$ ]] || started=0
    rm -f "$mark"
    elapsed=$(( $(date +%s) - started ))
    [ "$elapsed" -ge "${CLAUDE_NOTIFY_AFTER_SECONDS:-180}" ] || exit 0

    dotfiles="${DOTFILES_PATH:-${XDG_CONFIG_HOME:-$HOME/.config}/.dotfiles}"
    {
      IFS= read -r cwd
      IFS= read -r transcript
    } < <(jq -r '(.cwd // ""), (.transcript_path // "")' <<<"$input" 2>/dev/null) || true
    mail_sid="$(python3 "$dotfiles/bin/agent-mail" whoami --agent claude --cwd "${cwd:-$PWD}" --native-id "$session" 2>/dev/null | jq -r '.session.session_id // .session_id // empty' 2>/dev/null || true)"
    [ -n "$mail_sid" ] || mail_sid="$session"
    summary=
    if [ -r "$transcript" ]; then
      summary="$(tail -n 400 "$transcript" | jq -rs '
        [.[] | select(.type == "assistant") | .message.content[]? | select(.type == "text") | .text]
        | last // ""' 2>/dev/null | head -c 700)"
    fi
    msg="$(printf '✅ Claude 작업 끝 (%d분 %d초)\n📁 %s\n🔗 세션: %s' $((elapsed / 60)) $((elapsed % 60)) "${cwd/#$HOME/\~}" "$mail_sid")"
    [ -z "$summary" ] || msg="$msg"$'\n\n'"$summary"
    ( "$dotfiles/bin/tg-notify" "$msg" >/dev/null 2>&1 & )
    ;;
esac
exit 0
