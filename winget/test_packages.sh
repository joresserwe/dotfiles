#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
source lib/apps.sh

for DOTFILES_APPS in ' ' ' telegram guard '; do
  packages="$(apps_filter_list winget/packages.txt)"
  entries="$(awk '$1 == "9PNMNF92JNFP"' <<<"$packages")"
  if [[ "$entries" != '9PNMNF92JNFP msstore' ]]; then
    echo 'Expected 1Remote exactly once from msstore, regardless of optional apps.' >&2
    exit 1
  fi
done
