#!/usr/bin/env bash
# Keep the synced dir list in lockstep with winget/sync-windows.ps1
# (the Hyper+C robocopy counterpart).
set -uo pipefail

export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
export XDG_STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"
DOTFILES_PATH="${DOTFILES_PATH:-$XDG_CONFIG_HOME/.dotfiles}"

grep -qi microsoft /proc/version 2>/dev/null || exit 0

# Mirror path is cached because systemd services lack WSL_INTEROP and cannot
# run cmd.exe to resolve %USERPROFILE%; rsync onto /mnt/c needs no interop.
state_dir="$XDG_STATE_HOME/dotfiles"
mkdir -p "$state_dir"
mirror="$(cat "$state_dir/mirror-path" 2>/dev/null || true)"
if [ -z "$mirror" ] || [ ! -d "$(dirname "$mirror")" ]; then
  up="$(/mnt/c/Windows/System32/cmd.exe /c 'echo %USERPROFILE%' 2>/dev/null | tr -d '\r')"
  [ -n "$up" ] || exit 0
  mirror="$(wslpath "$up")/.dotfiles"
  printf '%s' "$mirror" > "$state_dir/mirror-path"
fi
mkdir -p "$mirror"

status=0
# .wslconfig lives at %USERPROFILE%, outside the Windows-local dotfiles
# mirror. Keep it synchronized here so its settings do not silently drift.
# WSL applies changes after the next `wsl --shutdown`.
# wslconfig.local: bare key=value lines only — a section header in the
# fragment would divert the injected keys out of [wsl2].
wslconfig_target="$(dirname "$mirror")/.wslconfig"
wslconfig_local="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/wslconfig.local"
wslconfig_tmp="$(mktemp)"
if [ -f "$wslconfig_local" ]; then
  awk -v frag="$wslconfig_local" \
    '{print} /^\[wsl2\]$/ {while ((getline line < frag) > 0) print line}' \
    "$DOTFILES_PATH/wsl/wslconfig" >"$wslconfig_tmp"
else
  cp "$DOTFILES_PATH/wsl/wslconfig" "$wslconfig_tmp"
fi
if ! cmp -s "$wslconfig_tmp" "$wslconfig_target"; then
  cp "$wslconfig_tmp" "$wslconfig_target" || status=1
fi
rm -f "$wslconfig_tmp"

# rsync without perms/owner flags — drvfs rejects chmod/chown metadata.
for d in glazewm winget claude surfingkeys telegram-bot guard; do
  rsync -rlt --delete "$DOTFILES_PATH/$d/" "$mirror/$d/" || status=1
done

"$DOTFILES_PATH/zebar/build/build.sh" || status=1

# profile.js is regenerated from WSL-side state that the Windows-side sync
# cannot read, ime-state.txt and session-state.txt are written into the mirror
# by winkey.ahk — both syncs must exclude them from deletion.
rsync -rlt --delete --exclude 'mac-bar/profile.js' --exclude 'mac-bar/ime-state.txt' \
  --exclude 'mac-bar/session-state.txt' --exclude 'mac-bar/market.json' \
  --exclude 'mac-bar/quotes.json' --exclude 'mac-bar/quotes-hist.json' \
  "$DOTFILES_PATH/zebar/" "$mirror/zebar/" || status=1
profile="$(cat "$state_dir/profile" 2>/dev/null || true)"
ai_bar_js="true"
if grep -qx -- '-ai-bar' "$state_dir/apps" 2>/dev/null; then
  ai_bar_js="false"
fi
{
  case "$profile" in
    light|full) printf 'window.DOTFILES_PROFILE = "%s";\n' "$profile" ;;
  esac
  printf 'window.DOTFILES_AI_BAR = %s;\n' "$ai_bar_js"
} > "$mirror/zebar/mac-bar/profile.js"
case "$profile" in
  light|full) printf '%s' "$profile" > "$mirror/.dotfiles-profile" ;;
esac

# tacky-borders/config.yaml is mirror-owned runtime state (rotate.ps1 and the
# zsh tacky-theme helper write it) — the sync must neither overwrite nor
# delete it.
rsync -rlt --delete --exclude 'config.yaml' \
  "$DOTFILES_PATH/tacky-borders/" "$mirror/tacky-borders/" || status=1
if [ ! -f "$mirror/tacky-borders/config.yaml" ]; then
  cp "$DOTFILES_PATH/tacky-borders/themes/violet-pink.yaml" \
     "$mirror/tacky-borders/config.yaml" || status=1
  if [ "$profile" = light ]; then
    sed -i 's/^\([[:blank:]]*enabled:[[:blank:]]*\)True[[:blank:]]*$/\1False/' \
      "$mirror/tacky-borders/config.yaml" || status=1
  fi
fi

# git reports a size-changed file as modified even when its clean filter yields
# identical content, and `git pull` then refuses to run until the index is refreshed.
if git -C "$DOTFILES_PATH" diff --quiet -- claude/settings.json 2>/dev/null; then
  git -C "$DOTFILES_PATH" add -- claude/settings.json 2>/dev/null || true
fi

{
  date -Is
  git -C "$DOTFILES_PATH" describe --always --dirty 2>/dev/null || true
} > "$mirror/.sync-stamp"

exit "$status"
