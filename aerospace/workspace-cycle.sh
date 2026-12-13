#!/bin/sh
# Usage: workspace-cycle.sh next|prev [move|focus] [window-id]
set -f
dir="$1"
mode="$2"
window="$3"
aero=/opt/homebrew/bin/aerospace
[ -x "$aero" ] || aero=aerospace

out="$("$aero" eval 'list-monitors --count; list-workspaces --monitor focused --format "%{workspace} %{workspace-is-focused}"')" || exit 1
set -- $out
monitors="$1"
shift || exit 1
limit=$(( monitors * 4 > 8 ? monitors * 4 : 8 ))

n=0
idx=-1
list=""
while [ $# -ge 2 ]; do
  ws="$1"
  focused="$2"
  shift 2
  if [ "$ws" -le "$limit" ] 2>/dev/null; then
    eval "w_$n=\$ws"
    [ "$focused" = true ] && idx=$n
    list="${list:+$list
}$ws"
    n=$(( n + 1 ))
  fi
done

[ "$n" -gt 0 ] || exit 0

if [ "$idx" -ge 0 ]; then
  if [ "$dir" = prev ]; then
    next_idx=$(( (idx - 1 + n) % n ))
  else
    next_idx=$(( (idx + 1) % n ))
  fi
  eval "target=\$w_$next_idx"
  if [ "$mode" = move ]; then
    if [ -n "$window" ]; then
      exec "$aero" move-node-to-workspace --window-id "$window" --focus-follows-window "$target"
    fi
    exec "$aero" move-node-to-workspace --focus-follows-window "$target"
  else
    exec "$aero" workspace "$target"
  fi
fi

if [ "$mode" = move ]; then
  # AeroSpace rejects --window-id with relative next/prev targets.
  if [ -n "$window" ]; then
    [ "$("$aero" list-windows --focused --format '%{window-id}')" = "$window" ] || exit 1
  fi
  printf '%s\n' "$list" | "$aero" move-node-to-workspace --stdin --focus-follows-window --wrap-around "$dir"
else
  printf '%s\n' "$list" | "$aero" workspace --stdin --wrap-around "$dir"
fi
