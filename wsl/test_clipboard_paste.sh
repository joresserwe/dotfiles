#!/usr/bin/env bash
set -euo pipefail

if [[ ${1:-} != --isolated ]]; then
  exec xvfb-run -a -n 120 -s '-screen 0 1x1x8 -noreset' bash "$0" --isolated "$@"
fi

bridge="$(dirname "$(realpath "$0")")/../bin/wsl-clipboard-paste"
work="$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/paste-test.XXXXXXXX")"
trap 'tmux -S "$work/socket" kill-server 2>/dev/null || true; rm -rf "$work"' EXIT
unset TMUX TMUX_PANE
export XDG_RUNTIME_DIR="$work" TEST_DISPLAY="$DISPLAY"
export REAL_XCLIP REAL_POWERSHELL
REAL_XCLIP="$(command -v xclip)"
REAL_POWERSHELL="$(command -v powershell.exe)"
ln -s "$XAUTHORITY" "$work/kiro-clipboard.Xauthority"

# Delay only the owner. A fixed 100 ms sleep used to send Ctrl+V before
# xclip had finished reading a large screenshot.
cat >"$work/xclip" <<'EOF'
#!/usr/bin/env bash
if [[ " $* " == *" -in "* ]]; then sleep 0.3; fi
exec "$REAL_XCLIP" -display "$TEST_DISPLAY" "$@"
EOF
cat >"$work/fixture" <<'EOF'
#!/usr/bin/env bash
case "$INPUT" in
  png) cat "$XDG_RUNTIME_DIR/native.png" ;;
  bitmap) printf '\211PNG\r\n\032\ntruncated' ;;
  *) exit 1 ;;
esac
EOF
# Exercise the real PowerShell conversion on an in-process DataObject without
# replacing the user's Windows clipboard.
cat >"$work/powershell.exe" <<'EOF'
#!/usr/bin/env bash
set -eu
case "$INPUT" in
  png) touch "$XDG_RUNTIME_DIR/unexpected-powershell"; exit 1 ;;
  bitmap) seed='$data.SetImage([Drawing.Bitmap]::new(2, 3))' ;;
  text) seed='$data.SetText("첫 줄`r`nsecond`rlast`n")' ;;
  empty) seed='' ;;
esac
command_text="${!#}"
command_text="${command_text//'[System.Windows.Forms.Clipboard]::'/'$data.'}"
exec "$REAL_POWERSHELL" -Sta -NoProfile -NonInteractive -Command "
  Add-Type -AssemblyName System.Windows.Forms, System.Drawing
  \$data = [System.Windows.Forms.DataObject]::new()
  $seed
  $command_text"
EOF
chmod +x "$work"/{xclip,fixture,powershell.exe}
export PATH="$work:$PATH"
if [[ ${2:-} == --live-png ]]; then
  # shellcheck disable=SC2016
  "$REAL_POWERSHELL" -Sta -NoProfile -NonInteractive -Command '
    $ErrorActionPreference = "Stop"
    Add-Type -AssemblyName System.Windows.Forms
    $png = [System.Windows.Forms.Clipboard]::GetDataObject().GetData("PNG", $false)
    if ($png -isnot [IO.MemoryStream]) { throw "Copy a PNG to the Windows clipboard first" }
    $png.WriteTo([Console]::OpenStandardOutput())
  ' </dev/null | sha256sum >"$work/expected.sha256"
else
  ln -s fixture "$work/AutoHotkey64.exe"
  base64 --decode >"$work/native.png" <<< 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='
  sha256sum <"$work/native.png" >"$work/expected.sha256"
fi
printf '\033[200~첫 줄\nsecond\nlast\n\033[201~' >"$work/expected.txt"

# shellcheck disable=SC2016
pane="$(tmux -S "$work/socket" -f /dev/null new-session -d -P -F '#{pane_id}' /bin/bash -c '
  set -euo pipefail
  cd "$XDG_RUNTIME_DIR"
  stty raw -echo
  printf "\033[?2004h"
  touch ready
  head -c 1 >png.key
  xclip -selection clipboard -target image/png -out | sha256sum >png.received
  head -c 1 >bitmap.key
  xclip -selection clipboard -target image/png -out >bitmap.received
  cat >text.received
')"
export TMUX="$work/socket,0,0"
for _ in {1..100}; do [[ -e "$work/ready" ]] && break; sleep 0.02; done
[[ -e "$work/ready" ]]
printf 'previous selection' | "$REAL_XCLIP" -selection clipboard -target image/png -in
for name in png bitmap; do
  INPUT="$name" "$bridge" "$pane"
  [[ ! -e "$work/unexpected-powershell" ]] || { echo "Native PNG started PowerShell" >&2; exit 1; }
  cmp <(printf '\026') "$work/$name.key"
  [[ -s "$work/$name.received" ]] || { echo "No PNG at Ctrl+V" >&2; exit 1; }
  if [[ "$name" == png ]]; then
    cmp "$work/expected.sha256" "$work/png.received"
    ln -sf fixture "$work/AutoHotkey64.exe"
  fi
  if xclip -selection clipboard -target TARGETS -out 2>/dev/null | grep -Fxq image/png; then
    echo "Image retained after paste" >&2
    exit 1
  fi
done
cmp -n 24 <(printf '\211PNG\r\n\032\n\0\0\0\rIHDR\0\0\0\2\0\0\0\3') "$work/bitmap.received"
INPUT=text "$bridge" "$pane"
INPUT=empty "$bridge" "$pane"
cmp "$work/expected.txt" "$work/text.received"
[[ -z "$(tmux list-buffers)" ]]
echo "PASS: native PNG, delayed xclip, bitmap fallback, cleanup, text and empty clipboard"
