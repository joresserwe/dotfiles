#!/usr/bin/env bash
# Usage: workspace-cycle.sh next|prev [move]
dir="$1"
monitors="$(aerospace list-monitors --count)"
limit=$(( monitors * 4 > 8 ? monitors * 4 : 8 ))
list="$(aerospace list-workspaces --monitor focused | awk -v limit="$limit" '$1 <= limit' | sort -n)"
if [ "$2" = move ]; then
  aerospace move-node-to-workspace --stdin --focus-follows-window --wrap-around "$dir" <<<"$list"
else
  aerospace workspace --stdin --wrap-around "$dir" <<<"$list"
fi
