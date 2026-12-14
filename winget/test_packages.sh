#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
source lib/common.sh
source lib/apps.sh

for DOTFILES_APPS in ' ' ' telegram guard ' ' bitwarden '; do
  packages="$(apps_filter_list winget/packages.txt)"
  [[ "$(awk '$1 == "Clement.bottom"' <<<"$packages")" == 'Clement.bottom' ]]
  if grep -Eiq '9PNMNF92JNFP|1Remote' <<<"$packages"; then
    echo '1Remote must use the verified GitHub release, not WinGet.' >&2
    exit 1
  fi
  for browser in Perplexity.Comet Google.Chrome; do
    if [[ "$(awk -v id="$browser" '$1 == id' <<<"$packages")" != "$browser" ]]; then
      echo "Expected $browser exactly once, regardless of optional apps." >&2
      exit 1
    fi
  done
  expected=''
  if [[ "$DOTFILES_APPS" == ' bitwarden ' ]]; then
    expected='Bitwarden.Bitwarden winget nullsoft'
  fi
  [[ "$(awk '$1 == "Bitwarden.Bitwarden"' <<<"$packages")" == "$expected" ]]
done

winget_has_package Google.Chrome <<< 'Google Chrome   ARP\Machine\X86\Google Chrome   159.0.8154.58'
winget_has_package Google.Chrome <<< 'Google Chrome   Google.Chrome   157.0.8103.79   winget'
winget_has_package Perplexity.Comet <<< 'Comet   Perplexity.Comet   158.0.8127.333   winget'
winget_has_package Bitwarden.Bitwarden <<< 'Bitwarden   Bitwarden.Bitwarden   2026.11.0   winget'
if winget_has_package Google.Chrome <<< 'Google Chrome Beta   Google.Chrome.Beta   159.0' ||
   winget_has_package Perplexity.Comet <<< 'Comet   imLinguin.comet   0.4.1'; then
  echo 'Unexpected match for a different browser or release channel.' >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
HOME="$work"
appdata="$HOME/AppData/Local"
program_files="$HOME/Program Files"
link="$HOME/.local/bin/btm.exe"
winget_link_bottom "$appdata" "$program_files" >/dev/null
[[ ! -L "$link" && "${MANUAL_STEPS[0]}" == *Clement.bottom* ]]
for binary in \
  "$program_files/bottom/btm.exe" \
  "$program_files/bottom/bin/btm.exe" \
  "$appdata/Apps/bottom/bin/btm.exe" \
  "$appdata/Microsoft/WinGet/Links/btm.exe" \
  "$appdata/Microsoft/WinGet/Packages/Clement.bottom_source/btm.exe"; do
  mkdir -p "$(dirname "$binary")"
  touch "$binary"
  winget_link_bottom "$appdata" "$program_files" >/dev/null
  [[ "$(readlink "$link")" == "$binary" ]]
done

MANUAL_STEPS=()
winget_install_failed 9PNMNF92JNFP 231 --id 9PNMNF92JNFP --source msstore >/dev/null
winget_install_failed Bitwarden.Bitwarden 231 --id Bitwarden.Bitwarden --source winget --installer-type nullsoft >/dev/null
[[ "${MANUAL_STEPS[0]}" == *0x80072ee7*"winget install --id 9PNMNF92JNFP --source msstore" ]]
[[ "${MANUAL_STEPS[1]}" == *"winget install --id Bitwarden.Bitwarden --source winget --installer-type nullsoft" ]]

winget.exe() {
  echo "$*" >> "$work/calls"
  if [[ "$1" == list ]]; then
    printf 'Name   Id   Version\r\n-----------------------\r\n'
    [[ "$scenario" != empty ]] || return 0
    printf 'Google Chrome   ARP\\Machine\\X86\\Google Chrome   158.0\r\n'
    [[ "$scenario" != failed ]]
    return
  fi
  case "$scenario" in
    transient)
      if [[ "$(grep -c '^install ' "$work/calls")" == 3 ]]; then return 0; fi
      echo '0x80072EE7 : DNS failure'
      return 231 ;;
    timeout) echo '0x80072ee2 : timeout'; return 226 ;;
    certificate) echo '0x8a15005e : certificate mismatch'; return 94 ;;
    unknown) echo 'unknown error'; return 231 ;;
  esac
}

printf '%s\n' 'Google.Chrome' 'Bitwarden.Bitwarden winget nullsoft @bitwarden' > "$work/packages"
for scenario in failed empty transient timeout certificate unknown; do
  : > "$work/calls"
  MANUAL_STEPS=()
  DOTFILES_APPS=' bitwarden '
  winget_install_packages "$work/packages" > "$work/log"
  [[ "$(grep -c '^list ' "$work/calls")" == 1 ]]
  case "$scenario" in
    failed|empty) expected=0; [[ "${MANUAL_STEPS[0]}" == *deferred* ]] ;;
    transient) expected=3; [[ "${MANUAL_STEPS[0]}" == 'Bitwarden: in Settings'* ]] ;;
    timeout) expected=3; [[ "${MANUAL_STEPS[0]}" == *'exit 226'* ]] ;;
    certificate) expected=1; [[ "${MANUAL_STEPS[0]}" == *'certificate mismatch'* ]] ;;
    unknown) expected=1; [[ "${MANUAL_STEPS[0]}" == *'exit 231'* ]] ;;
  esac
  [[ "$(grep -c '^install ' "$work/calls")" == "$expected" ]]
  [[ "$(grep -c '^install --id Bitwarden.Bitwarden --source winget --no-upgrade .*--installer-type nullsoft$' "$work/calls")" == "$expected" ]]
done

export DOTFILES_PATH="$PWD"
[[ "$(WSL_DISTRO_NAME=Ubuntu bin/update -l)" == *' 1remote (opt-in: winget)' ]]
[[ "$(WSL_DISTRO_NAME= bin/update -l)" != *1remote* ]]
if command -v powershell.exe >/dev/null && command -v wslpath >/dev/null; then
  [[ "$(WSL_DISTRO_NAME=Ubuntu bin/update -n 1remote)" == *'1remote.sh -Update'* ]]
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$(wslpath -w "$PWD/winget/test_1remote.ps1")" </dev/null
fi
