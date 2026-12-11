#!/bin/sh
if [ -z "${TMUX_PANE:-}" ]; then
  [ -n "${KITTY_WINDOW_ID:-}" ] && [ -n "${KITTY_LISTEN_ON:-}" ] || exit 0
fi
input=""
[ -t 0 ] || input=$(cat)

case "${1:-}" in
start) badge=keep ;;
working) badge="#[fg=#1e66f5]" ;;
done) badge="#[fg=#40a02b]" ;;
attention)
  printf '%s' "$input" | grep -q 'waiting for your input' && exit 0
  badge="#[fg=#d20f39]!"
  ;;
clear)
  badge=""
  ;;
*) exit 0 ;;
esac

if [ -n "${TMUX_PANE:-}" ]; then
  [ "$badge" = keep ] && exit 0
  if [ -n "$badge" ]; then
    tmux set -w -t "$TMUX_PANE" @cc_state "$badge" 2>/dev/null || true
  else
    tmux set -wu -t "$TMUX_PANE" @cc_state 2>/dev/null || true
  fi
else
  session=$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null)
  case "$1" in
  start) set -- ;;
  clear) set -- cc_state cc_session ;;
  *) set -- "cc_state=$1" ;;
  esac
  [ "${1:-}" = cc_state ] || [ -z "$session" ] || set -- "$@" "cc_session=$session"
  [ $# -gt 0 ] || exit 0
  kitten @ --to "$KITTY_LISTEN_ON" set-user-vars --match "id:$KITTY_WINDOW_ID" "$@" 2>/dev/null || true
fi
