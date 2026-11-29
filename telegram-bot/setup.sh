#!/usr/bin/env bash
set -euo pipefail

DOTFILES_PATH="${DOTFILES_PATH:-${XDG_CONFIG_HOME:-$HOME/.config}/.dotfiles}"
die() { printf 'setup: %s\n' "$1" >&2; exit 1; }

[ -n "${WSL_DISTRO_NAME:-}" ] || die "run this inside WSL"
for tool in curl jq; do command -v "$tool" >/dev/null || die "$tool is not installed"; done
mirror="$(cat "${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/mirror-path" 2>/dev/null)" \
  || die "dotfiles mirror not resolved (run install.linux.sh first)"
config_dir="$(dirname "$mirror")/AppData/Local/telegram-bot"
config="$config_dir/config.json"

api() { curl -fsS --max-time 40 -K - <<<"url = \"https://api.telegram.org/bot$token/$1\""; }

read -rsp 'BotFather token: ' token
echo
[ -n "$token" ] || die "empty token"
me="$(api getMe)" || die "token rejected by Telegram"
bot_name="$(jq -r .result.username <<<"$me")"

offset=0
pending="$(api getUpdates | jq '[.result[].update_id] | max // empty')"
[ -z "$pending" ] || offset=$((pending + 1))

printf 'Open Telegram and send /start to @%s ...\n' "$bot_name"
user_id=
while [ -z "$user_id" ]; do
  updates="$(api "getUpdates?timeout=30&offset=$offset")" || continue
  read -r user_id user_name < <(jq -r '[.result[] | select(.message.text == "/start") | .message.from] | last | select(. != null) | "\(.id) \(.first_name)"' <<<"$updates") || true
  last="$(jq '[.result[].update_id] | max // empty' <<<"$updates")"
  [ -z "$last" ] || offset=$((last + 1))
done
api "getUpdates?offset=$offset" >/dev/null || true

mkdir -p "$config_dir"
jq -n --arg token "$token" --argjson user_id "$user_id" \
  --arg distro "$WSL_DISTRO_NAME" --arg dotfiles "$DOTFILES_PATH" \
  '{token: $token, user_id: $user_id, wsl_distro: $distro, wsl_dotfiles: $dotfiles}' >"$config"
printf 'Saved %s (owner: %s, id %s)\n' "$(wslpath -w "$config")" "$user_name" "$user_id"

if schtasks.exe /run /tn telegram-bot >/dev/null 2>&1; then
  echo "Started the telegram-bot task — @$bot_name should greet you shortly."
else
  echo "Task 'telegram-bot' is not registered yet: re-run install.linux.sh from an elevated terminal."
fi
