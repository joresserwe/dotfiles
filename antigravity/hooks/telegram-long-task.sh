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
app_data="${ANTIGRAVITY_APP_DATA_DIR:-$HOME/.gemini/antigravity-cli}"
dir="${XDG_STATE_HOME:-$HOME/.local/state}/agy-long-task"

is_background_or_child() {
  local cid="${1:-}"
  local db="$app_data/conversation_summaries.db"
  python3 - "$db" "$cid" "$PPID" <<'PY' 2>/dev/null
import os
import re
import sqlite3
import subprocess
import sys

db, cid, start_pid = sys.argv[1], sys.argv[2], int(sys.argv[3] or 0)

cur = start_pid
seen = set()
for _ in range(8):
    if cur <= 1 or cur in seen:
        break
    seen.add(cur)
    try:
        line = subprocess.check_output(
            ["ps", "-o", "ppid=,tty=,comm=,args=", "-p", str(cur)],
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=1.0,
        ).strip()
    except Exception:
        break
    if not line:
        break
    parts = line.split(None, 3)
    if len(parts) < 3:
        break
    ppid = int(parts[0]) if parts[0].isdigit() else 0
    tty = parts[1]
    comm = os.path.basename(parts[2]).lower()
    args = parts[3] if len(parts) > 3 else ""
    tokens = args.split()
    first = os.path.basename(tokens[0]).lower() if tokens else comm
    if comm == "agy" or comm.startswith("agy-") or first == "agy":
        if tty in ("", "?", "??"):
            sys.exit(0)
        for tok in tokens[1:]:
            if tok in ("-p", "--print", "--headless") or tok.startswith(("-p=", "--print=", "--output-format")):
                sys.exit(0)
        break
    cur = ppid

if cid and os.path.isfile(db):
    conn = sqlite3.connect(f"file:{db}?mode=ro", uri=True, timeout=1.0)
    try:
        row = conn.execute(
            "SELECT agent_name, parent_conversation_id, nesting_depth, raw_summary FROM conversation_summaries WHERE conversation_id = ?",
            (cid,),
        ).fetchone()
        if row:
            ag, pid, nd, blob = row[0] or "", row[1] or "", int(row[2] or 0), row[3] or b""
            m = re.search(rb"2\$([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})", blob)
            root_id = m.group(1).decode("ascii") if m else cid
            if pid or nd > 0 or root_id != cid or ag in ("self", "research", "image-generator"):
                sys.exit(0)
        prow = conn.execute(
            "SELECT 1 FROM conversation_parents WHERE conversation_id = ?",
            (cid,),
        ).fetchone()
        if prow:
            sys.exit(0)
    finally:
        conn.close()

sys.exit(1)
PY
}

case "$mode" in
  start)
    IFS=$'\t' read -r inv_num conv_id < <(
      jq -r '[(if (.invocationNum // "") == "" then "0" else (.invocationNum | tostring) end), (.conversationId // "")] | @tsv' <<<"$input" 2>/dev/null
    ) || true
    if [ "${inv_num:-0}" = "0" ] && [ -n "${conv_id:-}" ]; then
      is_background_or_child "$conv_id" && finish
      mkdir -p "$dir"
      mark="$dir/$conv_id"
      date +%s >"$mark"
    fi
    ;;
  stop)
    IFS=$'\t' read -r conv_id term_reason < <(
      jq -r '[(.conversationId // ""), (.terminationReason // "")] | @tsv' <<<"$input" 2>/dev/null
    ) || true
    [ -n "${conv_id:-}" ] || finish
    mark="$dir/$conv_id"
    if is_background_or_child "$conv_id"; then
      rm -f "$mark"
      finish
    fi
    [ -f "$mark" ] || finish
    IFS= read -r started <"$mark" 2>/dev/null || started=0
    [[ "$started" =~ ^[0-9]+$ ]] || started=0
    rm -f "$mark"
    [ "${term_reason:-}" != "USER_CANCELED" ] || finish
    elapsed=$(( $(date +%s) - started ))
    [ "$elapsed" -ge "${AGY_NOTIFY_AFTER_SECONDS:-180}" ] || finish

    dotfiles="${DOTFILES_PATH:-${XDG_CONFIG_HOME:-$HOME/.config}/.dotfiles}"
    cwd="$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null)"
    mail_sid="$(python3 "$dotfiles/bin/agent-mail" whoami --agent agy --cwd "${cwd:-$PWD}" --native-id "$conv_id" 2>/dev/null | jq -r '.session.session_id // .session_id // empty' 2>/dev/null || true)"
    [ -n "$mail_sid" ] || mail_sid="$conv_id"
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
