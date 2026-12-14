#!/usr/bin/env bash
set -euo pipefail

script="$(wslpath -w "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/1remote.ps1")"
args=(-NoProfile -ExecutionPolicy Bypass -File "$script" "$@")

# Anonymous GitHub API requests hit the shared office IP's rate limit.
if command -v gh >/dev/null && release="$(gh api --hostname github.com repos/1Remote/1Remote/releases/latest \
    --jq '{tag_name,draft,prerelease,assets:[.assets[] | {name,digest,browser_download_url}]}' 2>/dev/null)"; then
  powershell.exe "${args[@]}" -ReleaseFromStdin <<<"$release"
else
  powershell.exe "${args[@]}" </dev/null
fi
