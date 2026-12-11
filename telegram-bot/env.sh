#!/usr/bin/env bash
set -uo pipefail

die() { printf 'env.sh: %s\n' "$1" >&2; exit 1; }
here="$(cd "$(dirname "$0")" && pwd)"
mac=
[ "$(uname -s)" = Darwin ] && mac=1

if [ -n "$mac" ]; then
  win_home=""
  docs="$HOME/Documents"
  bot_config="${XDG_CONFIG_HOME:-$HOME/.config}/telegram-bot/config.json"
  runtime="${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/telegram-bot"
else
  mirror="$(cat "${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/mirror-path" 2>/dev/null)" \
    || die "dotfiles mirror not resolved (run install.linux.sh)"
  win_home="$(dirname "$mirror")"
  docs="$(xdg-user-dir DOCUMENTS 2>/dev/null || true)"
  [ -n "$docs" ] && [ "$docs" != "$HOME" ] || docs="$HOME/Documents"
  bot_config="$win_home/AppData/Local/telegram-bot/config.json"
  runtime="${XDG_RUNTIME_DIR:-/tmp}/telegram-bot"
fi

var_value() {
  case "$1" in
    XDG_CONFIG_HOME) printf '%s' "${XDG_CONFIG_HOME:-$HOME/.config}" ;;
    XDG_DATA_HOME) printf '%s' "${XDG_DATA_HOME:-$HOME/.local/share}" ;;
    XDG_STATE_HOME) printf '%s' "${XDG_STATE_HOME:-$HOME/.local/state}" ;;
    XDG_CACHE_HOME) printf '%s' "${XDG_CACHE_HOME:-$HOME/.cache}" ;;
    GNUPGHOME) printf '%s' "${GNUPGHOME:-$HOME/.gnupg}" ;;
    CLAUDE_CONFIG_DIR) printf '%s' "${CLAUDE_CONFIG_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/claude}" ;;
    *) printf '%s' "${!1:-}" ;;
  esac
}

paths=()
names=()
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    "") ;;
    name:*) names+=("${line#name:}") ;;
    win:*)
      [ -z "$win_home" ] || paths+=("$win_home/${line#win:}")
      ;;
    "~/"*) paths+=("$HOME/${line#\~/}") ;;
    '$'*)
      var="${line%%/*}"
      var="${var#\$}"
      value="$(var_value "$var")"
      [ -n "$value" ] || die "blocked-paths.txt: \$$var is unset"
      paths+=("$value${line#"\$$var"}")
      ;;
    /*) paths+=("$line") ;;
    *) die "blocked-paths.txt: unrecognized entry: $line" ;;
  esac
done <"$here/blocked-paths.txt"

workspaces=()
if [ -r "$bot_config" ]; then
  while IFS= read -r ws; do
    [ -n "$ws" ] || continue
    case "$ws" in
      "~") workspaces+=("$HOME") ;;
      "~/"*) workspaces+=("$HOME/${ws#\~/}") ;;
      *) workspaces+=("$ws") ;;
    esac
  done < <(jq -r '.workspaces[]? // empty' "$bot_config" 2>/dev/null)
fi
if [ "${#workspaces[@]}" -eq 0 ]; then
  for candidate in "$HOME/Workspace" "$HOME/workspace"; do
    if [ -d "$candidate" ]; then
      dup=
      for prev in "${workspaces[@]+"${workspaces[@]}"}"; do
        [ "$prev" -ef "$candidate" ] && dup=1 && break
      done
      [ -n "$dup" ] || workspaces+=("$candidate")
    fi
  done
  [ "${#workspaces[@]}" -gt 0 ] || workspaces=("$HOME/Workspace")
fi

agy_default="$(jq -r '.model // empty' "$HOME/.gemini/antigravity-cli/settings.json" 2>/dev/null)"

jq -cn \
  --arg home "$HOME" \
  --arg agy_default "$agy_default" \
  --arg win_home "$win_home" \
  --arg inbox "$docs/telegram-inbox" \
  --arg runtime "$runtime" \
  --argjson workspaces "$(printf '%s\n' "${workspaces[@]}" | jq -R . | jq -cs 'unique')" \
  --argjson paths "$(printf '%s\n' "${paths[@]}" | jq -R . | jq -cs .)" \
  --argjson names "$(printf '%s\n' "${names[@]}" | jq -R . | jq -cs .)" \
  '{home: $home, win_home: $win_home, inbox: $inbox, runtime: $runtime, agy_default: $agy_default,
    workspaces: $workspaces, blocked: {paths: $paths, names: $names}}'
