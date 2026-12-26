#!/bin/sh
# AeroSpace 0.22.1 rebinds every workspace listed in
# workspace-to-monitor-force-assignment on every command and captures a stack
# trace each time, which costs over 100 ms per command. Keep that table out of
# aerospace.toml.
aero=/opt/homebrew/bin/aerospace
[ -x "$aero" ] || aero=aerospace

plan() {
  awk '
    $1 == "m" { count++; if ($3 == "true") main = $2; next }
    $1 == "w" && $2 ~ /^[0-9]+$/ && $2 >= 1 && $2 <= 12 {
      n++; ws[n] = $2; on[n] = $3; visible[n] = $4; focused[n] = $5
    }
    END {
      if (count < 2 || !main) exit
      for (i = 1; i <= n; i++) {
        group = int((ws[i] - 1) / 4) + 1
        target[i] = group <= count ? group : main
        if (target[i] != on[i])
          moves = moves "move-workspace-to-monitor --workspace " ws[i] " " target[i] "; "
        if (focused[i] == "true") { focus = ws[i]; show[target[i]] = ws[i] }
      }
      if (moves == "") exit
      # Each move changes the visible workspace on both monitors.
      for (i = 1; i <= n; i++)
        if (visible[i] == "true" && !(target[i] in show)) show[target[i]] = ws[i]
      for (i = 1; i <= n; i++)
        if (!(target[i] in show)) show[target[i]] = ws[i]
      for (m = 1; m <= count; m++)
        if ((m in show) && show[m] != focus) moves = moves "workspace " show[m] "; "
      if (focus != "") moves = moves "workspace " focus "; "
      sub(/; $/, "", moves)
      print moves
    }'
}

if [ "$1" = --plan ]; then
  plan
  exit
fi

for _ in 1 2 3; do
  state=$("$aero" eval 'list-monitors --format "m %{monitor-id} %{monitor-is-main}"; list-workspaces --all --format "w %{workspace} %{monitor-id} %{workspace-is-visible} %{workspace-is-focused}"') || { sleep 1; continue; }
  commands=$(printf '%s\n' "$state" | plan)
  [ -n "$commands" ] || exit 0
  "$aero" eval "$commands"
  sleep 0.3
done
