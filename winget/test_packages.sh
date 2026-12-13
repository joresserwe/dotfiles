#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
source lib/apps.sh

for DOTFILES_APPS in ' ' ' telegram guard ' ' bitwarden '; do
  packages="$(apps_filter_list winget/packages.txt)"
  entries="$(awk '$1 == "9PNMNF92JNFP"' <<<"$packages")"
  if [[ "$entries" != '9PNMNF92JNFP msstore' ]]; then
    echo 'Expected 1Remote exactly once from msstore, regardless of optional apps.' >&2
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
