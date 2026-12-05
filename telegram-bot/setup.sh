#!/usr/bin/env bash
set -euo pipefail

DOTFILES_PATH="${DOTFILES_PATH:-${XDG_CONFIG_HOME:-$HOME/.config}/.dotfiles}"
die() { printf 'setup: %s\n' "$1" >&2; exit 1; }

# macOS runs the command bot locally. Its BotFather token must be separate from
# the Windows bot's token because both bots use Telegram polling.
mac=
[ "$(uname -s)" = Darwin ] && mac=1
[ -n "$mac" ] || [ -n "${WSL_DISTRO_NAME:-}" ] || die "run this inside WSL or on macOS"
for tool in curl jq; do command -v "$tool" >/dev/null || die "$tool is not installed"; done
if [ -n "$mac" ]; then
  config_dir="${XDG_CONFIG_HOME:-$HOME/.config}/telegram-bot"
else
  mirror="$(cat "${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/mirror-path" 2>/dev/null)" \
    || die "dotfiles mirror not resolved (run install.linux.sh first)"
  config_dir="$(dirname "$mirror")/AppData/Local/telegram-bot"
fi
config="$config_dir/config.json"

api() { curl -fsS --max-time 40 -K - <<<"url = \"https://api.telegram.org/bot$token/$1\""; }

if [ -n "$mac" ]; then
  printf '%s\n' 'macOS Telegram bot setup: use a new BotFather token; do not share the Windows bot token.'
fi
read -rsp 'BotFather token: ' token
echo
[ -n "$token" ] || die "empty token"
me="$(api getMe)" || die "token rejected by Telegram"
bot_name="$(jq -r .result.username <<<"$me")"

# A separate macOS token avoids competing with the Windows bot over getUpdates.
user_id=
pair_command=/start
if [ -n "$mac" ]; then
  existing_owner="$(jq -r '.user_id // empty' "$config" 2>/dev/null || true)"
  if [ -n "$existing_owner" ]; then
    read -rp 'Your Telegram user id (blank to keep existing owner): ' user_id
    user_id="${user_id:-$existing_owner}"
  else
    read -rp 'Your Telegram user id (blank to pair in a private chat): ' user_id
    pair_command="/start $(uuidgen)"
  fi
  [ -z "$user_id" ] || [[ "$user_id" =~ ^[0-9]+$ ]] || die "user id must be a number"
  user_name="$user_id"
fi

if [ -z "$user_id" ]; then
  offset=0
  pending="$(api getUpdates | jq '[.result[].update_id] | max // empty')"
  [ -z "$pending" ] || offset=$((pending + 1))

  printf 'Open a private chat with @%s and send %s ...\n' "$bot_name" "$pair_command"
  while [ -z "$user_id" ]; do
    updates="$(api "getUpdates?timeout=30&offset=$offset")" || continue
    read -r user_id user_name < <(jq -r --arg cmd "$pair_command" --arg mac "$mac" '[.result[] | select(.message.text == $cmd and ($mac == "" or .message.chat.type == "private")) | .message.from] | last | select(. != null) | "\(.id) \(.first_name)"' <<<"$updates") || true
    last="$(jq '[.result[].update_id] | max // empty' <<<"$updates")"
    [ -z "$last" ] || offset=$((last + 1))
  done
  api "getUpdates?offset=$offset" >/dev/null || true
fi

mkdir -p "$config_dir"
if [ -n "$mac" ]; then
  tmp="$(mktemp "$config_dir/config.XXXXXX")"
  trap 'rm -f "$tmp"' EXIT
  printf '%s' "$token" | jq -Rs --argjson user_id "$user_id" \
    '{token: ., user_id: $user_id, mac_command_bot: true}' >"$tmp"
  mv -f "$tmp" "$config"
  printf 'Saved %s (owner: %s)\n' "$config" "$user_name"
  python3 "$DOTFILES_PATH/telegram-bot/install-macos-agent.py" \
    || die "could not load the macOS Telegram bot LaunchAgent"
  echo "Started the macOS Telegram bot — @$bot_name is ready."
  exit 0
fi
jq -n --arg token "$token" --argjson user_id "$user_id" \
  --arg distro "$WSL_DISTRO_NAME" --arg dotfiles "$DOTFILES_PATH" \
  '{token: $token, user_id: $user_id, wsl_distro: $distro, wsl_dotfiles: $dotfiles}' >"$config"
printf 'Saved %s (owner: %s, id %s)\n' "$(wslpath -w "$config")" "$user_name" "$user_id"

if schtasks.exe /run /tn telegram-bot >/dev/null 2>&1; then
  echo "Started the telegram-bot task — @$bot_name should greet you shortly."
else
  echo "Task 'telegram-bot' is not registered yet: re-run install.linux.sh from an elevated terminal."
fi
