#!/usr/bin/env bash
set -u

export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
export XDG_STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"
DOTFILES_PATH="${DOTFILES_PATH:-$XDG_CONFIG_HOME/.dotfiles}"
DOTFILES_PATH="${DOTFILES_PATH%/}"
state_dir="${XDG_STATE_HOME%/}/dotfiles"

grep -qi microsoft /proc/version 2>/dev/null || exit 0
mkdir -p "$state_dir"

watch_dirs=()
for d in glazewm zebar winget claude surfingkeys tacky-borders telegram-bot guard wsl; do
  watch_dirs+=("$DOTFILES_PATH/$d")
done
watch_dirs+=("$state_dir")

map_target() {
  case "$1" in
    "$state_dir"|"$state_dir"/*) printf 'state\n' ;;
    "$DOTFILES_PATH"/*)
      local rel="${1#"$DOTFILES_PATH"/}"
      local top="${rel%%/*}"
      case "$top" in
        glazewm|winget|claude|surfingkeys|telegram-bot|guard|zebar|tacky-borders|wsl)
          printf '%s\n' "$top"
          ;;
      esac
      ;;
  esac
}

"$DOTFILES_PATH/wsl/sync-mirror.sh" || true

inotifywait -m -r -q -e close_write,create,delete,move \
  --exclude '(/logs/|/__pycache__/|/\.ruff_cache/|/claude/skills/|/claude/hooks/|/\.git/|\.pyc$|~$|\.swp$|\.tmp$)' \
  --format '%w' "${watch_dirs[@]}" |
while IFS= read -r dir; do
  declare -A seen=()
  targets=()
  t="$(map_target "$dir")"
  if [[ -n "$t" && -z "${seen[$t]:-}" ]]; then
    seen[$t]=1
    targets+=("$t")
  fi
  while IFS= read -r -t 1 dir; do
    t="$(map_target "$dir")"
    if [[ -n "$t" && -z "${seen[$t]:-}" ]]; then
      seen[$t]=1
      targets+=("$t")
    fi
  done
  if (( ${#targets[@]} > 0 )); then
    "$DOTFILES_PATH/wsl/sync-mirror.sh" "${targets[@]}" || true
  fi
done
