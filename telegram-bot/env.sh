#!/usr/bin/env bash
set -uo pipefail

die() { printf 'env.sh: %s\n' "$1" >&2; exit 1; }
here="$(cd "$(dirname "$0")" && pwd)"

mirror="$(cat "${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/mirror-path" 2>/dev/null)" \
  || die "dotfiles mirror not resolved (run install.linux.sh)"
win_home="$(dirname "$mirror")"

docs="$(xdg-user-dir DOCUMENTS 2>/dev/null || true)"
[ -n "$docs" ] && [ "$docs" != "$HOME" ] || docs="$HOME/Documents"

var_value() {
  case "$1" in
    XDG_CONFIG_HOME) printf '%s' "${XDG_CONFIG_HOME:-$HOME/.config}" ;;
    XDG_DATA_HOME) printf '%s' "${XDG_DATA_HOME:-$HOME/.local/share}" ;;
    XDG_STATE_HOME) printf '%s' "${XDG_STATE_HOME:-$HOME/.local/state}" ;;
    XDG_CACHE_HOME) printf '%s' "${XDG_CACHE_HOME:-$HOME/.cache}" ;;
    GNUPGHOME) printf '%s' "${GNUPGHOME:-$HOME/.gnupg}" ;;
    CLAUDE_CONFIG_DIR) printf '%s' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}" ;;
    *) printf '%s' "${!1:-}" ;;
  esac
}

paths=()
names=()
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    "") ;;
    name:*) names+=("${line#name:}") ;;
    win:*) paths+=("$win_home/${line#win:}") ;;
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

claude_default="$(jq -r '.model // empty' "$(var_value CLAUDE_CONFIG_DIR)/settings.json" 2>/dev/null)"

jq -cn \
  --arg home "$HOME" \
  --arg claude_default "$claude_default" \
  --arg win_home "$win_home" \
  --arg inbox "$docs/telegram-inbox" \
  --arg runtime "${XDG_RUNTIME_DIR:-/tmp}/telegram-bot" \
  --argjson paths "$(printf '%s\n' "${paths[@]}" | jq -R . | jq -cs .)" \
  --argjson names "$(printf '%s\n' "${names[@]}" | jq -R . | jq -cs .)" \
  '{home: $home, win_home: $win_home, inbox: $inbox, runtime: $runtime, claude_default: $claude_default,
    blocked: {paths: $paths, names: $names}}'
