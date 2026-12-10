#!/usr/bin/env bash
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
dotfiles=$(cd "$here/../.." && pwd)
macbar="$dotfiles/zebar/mac-bar"
marketbar="$dotfiles/market-bar"
cache="${XDG_CACHE_HOME:-$HOME/.cache}/dotfiles/web-build"
esbuild="$cache/node_modules/.bin/esbuild"

say() { printf '%s\n' "$*" >&2; }

deps=("$here/package.json" "$here/build.sh")

stale() { # stale <outfile> <input...>
  local out=$1 src
  shift
  [ -f "$out" ] || return 0
  for src in "$@"; do
    [ "$src" -nt "$out" ] && return 0
  done
  return 1
}

# Writing an unchanged bundle would retrigger wsl/mirror-watch.sh, which
# watches zebar/ recursively and calls this script through sync-mirror.sh.
if ! stale "$macbar/vendor.js" "${deps[@]}" \
  && ! stale "$macbar/bar.js" "$macbar/bar.jsx" "${deps[@]}" \
  && ! stale "$macbar/market.js" "$macbar/market.jsx" "${deps[@]}" \
  && ! stale "$marketbar/vendor.js" "${deps[@]}" \
  && ! stale "$marketbar/market-bar.js" "$marketbar/market-bar.jsx" "${deps[@]}"; then
  exit 0
fi

have_esbuild() { [ -x "$esbuild" ] && "$esbuild" --version >/dev/null 2>&1; }

if ! command -v pnpm >/dev/null 2>&1 && ! have_esbuild; then
  say "web-build: pnpm not found — keeping existing bundles"
  exit 0
fi

mkdir -p "$cache" || exit 1
deps_ok=1
if ! cmp -s "$here/package.json" "$cache/package.json" || ! have_esbuild; then
  cp "$here/package.json" "$cache/package.json" || exit 1
  if ! CI=1 pnpm install --dir "$cache" --ignore-workspace --ignore-scripts \
    --no-frozen-lockfile </dev/null; then
    rm -f "$cache/package.json"
    deps_ok=0
    say "web-build: dependency install failed (offline?) — keeping existing vendor bundles"
  fi
fi

if ! have_esbuild; then
  say "web-build: esbuild unavailable (offline?) — keeping existing bundles"
  exit 0
fi

status=0
common=(--target=chrome120,safari17 --define:process.env.NODE_ENV='"production"')

bundle() { # bundle <outfile> <entry source>
  stale "$1" "${deps[@]}" || return 0
  [ "$deps_ok" = 1 ] || { status=1; return; }
  printf '%s' "$2" > "$cache/entry.js" || { status=1; return; }
  "$esbuild" "$cache/entry.js" --bundle --format=iife --minify \
    "${common[@]}" --outfile="$1" || status=1
}

compile() { # compile <outfile> <jsx entry>
  stale "$1" "$2" "${deps[@]}" || return 0
  "$esbuild" "$2" --loader:.jsx=jsx --jsx=transform --format=iife \
    "${common[@]}" --outfile="$1" || status=1
}

bundle "$macbar/vendor.js" "
import React from 'react';
import { createRoot } from 'react-dom/client';
import { invoke } from '@tauri-apps/api/core';
import * as zebar from 'zebar';
window.barVendor = { React, createRoot, invoke, zebar };
"
compile "$macbar/bar.js" "$macbar/bar.jsx"
compile "$macbar/market.js" "$macbar/market.jsx"

bundle "$marketbar/vendor.js" "
import React from 'react';
import { createRoot } from 'react-dom/client';
window.barVendor = { React, createRoot };
"
compile "$marketbar/market-bar.js" "$marketbar/market-bar.jsx"

[ "$status" = 0 ] && say "web-build: bundles written"
exit "$status"
