#!/bin/sh
if [ -z "${TMUX_PANE:-}" ]; then
  [ -n "${KITTY_WINDOW_ID:-}" ] && [ -n "${KITTY_LISTEN_ON:-}" ] || exit 0
fi

case "${1:-}" in
working) badge="#[fg=#1e66f5]" ;;
done) badge="#[fg=#40a02b]" ;;
attention)
  grep -q 'waiting for your input' && exit 0
  badge="#[fg=#d20f39]!"
  ;;
clear)
  badge=""
  ;;
*) exit 0 ;;
esac

if [ -n "${TMUX_PANE:-}" ]; then
  if [ -n "$badge" ]; then
    tmux set -w -t "$TMUX_PANE" @cc_state "$badge" 2>/dev/null || true
  else
    tmux set -wu -t "$TMUX_PANE" @cc_state 2>/dev/null || true
  fi
else
  var=cc_state
  [ -z "$badge" ] || var="cc_state=$1"
  kitten @ --to "$KITTY_LISTEN_ON" set-user-vars --match "id:$KITTY_WINDOW_ID" "$var" 2>/dev/null || true
fi
