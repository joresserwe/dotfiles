#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
plugin="${XDG_CONFIG_HOME:-$HOME/.config}/tmux/plugins/vim-tmux-navigator/vim-tmux-navigator.tmux"
[[ -x "$plugin" ]] || { echo "Missing plugin: $plugin" >&2; exit 1; }

tmp="$(mktemp -d)"
export TMUX="$tmp/socket,0,0"
cleanup() {
  tmux kill-server 2>/dev/null || true
  if [[ -S "$tmp/socket" ]]; then unlink "$tmp/socket"; fi
  rmdir "$tmp"
}
trap cleanup EXIT
tmux -f /dev/null new-session -d 'sleep 30'
tmux source-file "$PWD/tmux.mapping.conf"
"$plugin"

for key in l C-l h C-h; do
  case "$key" in
    l|C-l) action=next-window ;;
    h|C-h) action=previous-window ;;
  esac
  binding="$(tmux list-keys -T prefix "$key")"
  [[ "$binding" == "bind-key -r -T prefix $key $action" ]] || {
    echo "Unexpected binding: $binding" >&2
    exit 1
  }
done
