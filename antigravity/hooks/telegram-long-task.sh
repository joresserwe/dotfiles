#!/usr/bin/env bash
set -uo pipefail

mode="${1:-}"
input="$(cat 2>/dev/null || true)"
finish() {
  if [ "$mode" = "stop" ]; then
    printf '{"decision":"stop"}\n'
  else
    printf '{}\n'
  fi
  exit 0
}

[ -z "${TG_BOT_INTERNAL:-}" ] || finish
dir="${XDG_STATE_HOME:-$HOME/.local/state}/agy-long-task"

case "$mode" in
  start)
    IFS=$'\t' read -r inv_num conv_id < <(
      jq -r '[(if (.invocationNum // "") == "" then "0" else (.invocationNum | tostring) end), (.conversationId // "")] | @tsv' <<<"$input" 2>/dev/null
    ) || true
    if [ "${inv_num:-0}" = "0" ] && [ -n "${conv_id:-}" ]; then
      mkdir -p "$dir"
      mark="$dir/$conv_id"
      date +%s >"$mark"
    fi
    ;;
  stop)
    conv_id="$(jq -r '.conversationId // empty' <<<"$input" 2>/dev/null)"
    [ -n "$conv_id" ] || finish
    mark="$dir/$conv_id"
    [ -f "$mark" ] || finish
    IFS= read -r started <"$mark" 2>/dev/null || started=0
    [[ "$started" =~ ^[0-9]+$ ]] || started=0
    rm -f "$mark"
    elapsed=$(( $(date +%s) - started ))
    [ "$elapsed" -ge "${AGY_NOTIFY_AFTER_SECONDS:-180}" ] || finish

    dotfiles="${DOTFILES_PATH:-${XDG_CONFIG_HOME:-$HOME/.config}/.dotfiles}"
    cwd="$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null)"
    mail_sid="$(python3 "$dotfiles/bin/agent-mail" whoami --agent agy --cwd "${cwd:-$PWD}" --native-id "$conv_id" 2>/dev/null | jq -r '.session.session_id // .session_id // empty' 2>/dev/null || true)"
    [ -n "$mail_sid" ] || mail_sid="$conv_id"
    app_data="${ANTIGRAVITY_APP_DATA_DIR:-$HOME/.gemini/antigravity-cli}"
    transcript="$app_data/brain/$conv_id/.system_generated/logs/transcript.jsonl"
    summary=
    if [ -r "$transcript" ]; then
      summary="$(tail -n 200 "$transcript" | jq -rs '
        [.[] | select(.type == "PLANNER_RESPONSE" and ((.content // "") != "")) | .content]
        | last // ""' 2>/dev/null | head -c 700)"
    fi
    msg="$(printf '✅ AGY 작업 끝 (%d분 %d초)\n📁 %s\n🔗 세션: %s' $((elapsed / 60)) $((elapsed % 60)) "${cwd/#$HOME/\~}" "$mail_sid")"
    [ -z "$summary" ] || msg="$msg"$'\n\n'"$summary"
    ( "$dotfiles/bin/tg-notify" "$msg" >/dev/null 2>&1 & )
    ;;
esac
finish
