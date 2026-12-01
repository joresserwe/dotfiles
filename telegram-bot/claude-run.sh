#!/usr/bin/env bash
set -uo pipefail

run_id="$1"
session="${2:--}"
model="${3:--}"
here="$(cd "$(dirname "$0")" && pwd)"

TG_ENV="$("$here/env.sh")" || exit 1
win_home="$(jq -r .win_home <<<"$TG_ENV")"
runtime="$(jq -r .runtime <<<"$TG_ENV")"
mkdir -p "$runtime" 2>/dev/null && chmod 700 "$runtime" || runtime="$(mktemp -d)"

export TG_ENV
export TG_OUTBOX="$runtime/outbox-$run_id"
export PATH="$here/bin:$PATH"
: >"$TG_OUTBOX"
trap 'rm -f "$TG_OUTBOX"' EXIT

settings="$(jq -c '{permissions: {deny: (
  (.blocked.paths | map("Read(/\(.))", "Read(/\(.)/**)")) +
  (.blocked.names | map("Read(**/\(.))", "Read(**/\(.)/**)"))
)}}' <<<"$TG_ENV")"

prompt="$(cat <<EOF
You are answering a request sent from the user's phone through their personal Telegram bot.
Reply in Korean, short, as plain text: Telegram shows Markdown literally, so no tables, headers or code fences.
WSL home is ~ ($HOME); the Windows user folder is $win_home.
To deliver a file to the phone, run: tg-send <path> [<path>...] (files only, 50MB max each).
To check or change the Windows PC's speaker volume, run: tg-volume [get | <0-100> | +N | -N | mute | unmute | toggle] (it prints the resulting state).
Apart from tg-send and tg-volume you can only read and search files; you cannot edit, delete or run other commands, so say so if asked.
Credential stores (SSH keys, browser profiles, password vaults, .env files and similar) are blocked; do not try to work around that.
EOF
)"

args=(
  -p --output-format json
  --restricted --strict-mcp-config --permission-mode default
  --tools "Read,Glob,Grep,Bash"
  --allowedTools "Bash(tg-send:*),Bash(tg-volume:*)"
  --settings "$settings"
  --add-dir "$win_home"
  --append-system-prompt "$prompt"
)
[ "$session" = - ] || args+=(--resume "$session")
[ "$model" = - ] || args+=(--model "$model")

cd "$HOME" || exit 1
out="$(claude "${args[@]}")"
rc=$?
[ -n "$out" ] || exit "$rc"
jq -c --rawfile files "$TG_OUTBOX" '. + {files: ($files | split("\n") | map(select(length > 0)))}' <<<"$out"
