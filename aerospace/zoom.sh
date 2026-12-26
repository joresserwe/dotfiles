#!/usr/bin/env bash
native=$(aerospace list-windows --all --format '%{window-id} %{app-pid} %{window-layout}' |
  awk '$3 == "macos_native_fullscreen" { print $1, $2 }')
[ -n "$native" ] || exec aerospace fullscreen

# AeroSpace can report no focused window (or one on another workspace) while a
# native fullscreen window is in front, so the front app comes from macOS.
front=$(lsappinfo info -only pid "$(lsappinfo front)" |
  sed -n 's/.*pid"\{0,1\} *= *\([0-9][0-9]*\).*/\1/p' | head -1)
read -r focused focused_pid < <(aerospace list-windows --focused --format '%{window-id} %{app-pid}' 2>/dev/null)

if [ -n "$focused" ] && [ "$focused_pid" = "$front" ]; then
  id=$(awk -v w="$focused" '$1 == w { print $1 }' <<<"$native")
else
  id=$(awk -v p="$front" '$2 == p { print $1; exit }' <<<"$native")
fi
[ -n "$id" ] || exec aerospace fullscreen

aerospace fullscreen off --window-id "$id"
aerospace macos-native-fullscreen off --window-id "$id"
aerospace focus --window-id "$id"
