#!/bin/sh
if [ "${1:-}" = "done" ]; then
  printf '{"decision":"stop"}\n'
else
  printf '{}\n'
fi
dotfiles="${DOTFILES_PATH:-${XDG_CONFIG_HOME:-$HOME/.config}/.dotfiles}"
exec sh "$dotfiles/claude/hooks/tmux-status.sh" "${1:-}" </dev/null
