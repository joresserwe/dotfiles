#!/usr/bin/env bash
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
dotfiles=$(cd "$here/../.." && pwd)
macbar="$dotfiles/zebar/mac-bar"
marketbar="$dotfiles/market-bar"
cache="${XDG_CACHE_HOME:-$HOME/.cache}/dotfiles/web-build"
esbuild=
fonts="$cache/fonts"
pretendard_version=1.3.9
pretendard="$fonts/pretendard-$pretendard_version.woff2"
pretendard_url="https://cdn.jsdelivr.net/gh/orioncactus/pretendard@v$pretendard_version/packages/pretendard/dist/web/variable/woff2/PretendardVariable.woff2"
nerd_css="$fonts/nerd-webfont.css"
nerd_font="$fonts/nerd-symbols.woff2"
nerd_url=https://www.nerdfonts.com/assets

say() { printf '%s\n' "$*" >&2; }

deps=("$here/package.json" "$here/build.sh")
nf_srcs=(
  "$macbar"/*.jsx
  "$macbar"/*.html
  "$macbar/styles.css"
  "$macbar/task-monitor.css"
  "$macbar/panel-help.css"
  "$macbar/panel-help.js"
  "$macbar/runners.js"
  "$macbar/task-host.js"
  "$macbar/task-monitor.js"
)

stale() { # stale <outfile> <input...>
  local out=$1 src
  shift
  [ -f "$out" ] || return 0
  for src in "$@"; do
    [ "$src" -nt "$out" ] && return 0
  done
  return 1
}

market_fresh() {
  [ "${ZEBAR_ONLY:-0}" = 1 ] && return 0
  ! stale "$marketbar/vendor.js" "${deps[@]}" \
    && ! stale "$marketbar/market-bar.js" "$marketbar/market-bar.jsx" "${deps[@]}"
}

# Writing an unchanged bundle would retrigger wsl/mirror-watch.sh, which
# watches zebar/ recursively and calls this script through sync-mirror.sh.
if ! stale "$macbar/vendor.js" "${deps[@]}" \
  && ! stale "$macbar/bar.js" "$macbar/bar.jsx" "${deps[@]}" \
  && ! stale "$macbar/market.js" "$macbar/market.jsx" "${deps[@]}" \
  && ! stale "$macbar/ai.js" "$macbar/ai.jsx" "${deps[@]}" \
  && market_fresh \
  && ! stale "$macbar/pretendard.woff2" "$pretendard" "$here/build.sh" \
  && ! stale "$macbar/nerd-font.css" "$nerd_css" "$here/build.sh" "${nf_srcs[@]}" \
  && ! stale "$macbar/nerd-font.woff2" "$nerd_font" "$here/build.sh"; then
  exit 0
fi

have_esbuild() {
  local bin
  for bin in "$cache"/node_modules/esbuild/../@esbuild/*/bin/esbuild; do
    if [ -x "$bin" ] && "$bin" --version >/dev/null 2>&1; then
      esbuild=$bin
      return 0
    fi
  done
  return 1
}

if ! command -v pnpm >/dev/null 2>&1; then
  for brew_bin in /home/linuxbrew/.linuxbrew/bin /opt/homebrew/bin /usr/local/bin; do
    if [ -x "$brew_bin/pnpm" ]; then
      PATH="$brew_bin:$PATH"
      break
    fi
  done
fi

if ! command -v pnpm >/dev/null 2>&1 && ! have_esbuild; then
  say "web-build: pnpm not found — keeping existing bundles"
  exit 0
fi

mkdir -p "$cache" "$fonts" || exit 1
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
  "$esbuild" "$2" --loader:.jsx=jsx --jsx=transform --format=iife --minify \
    "${common[@]}" --outfile="$1" || status=1
}

subset_nerd_css() { # subset_nerd_css <src_css> <out_css>
  python3 - "$1" "$2" "$macbar"/*.jsx "$macbar"/*.js "$macbar"/*.html \
    "$macbar/styles.css" "$macbar/task-monitor.css" "$macbar/panel-help.css" <<'PY'
import pathlib, re, sys

src_css = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
out_path = pathlib.Path(sys.argv[2])
chunks = []
for arg in sys.argv[3:]:
    p = pathlib.Path(arg)
    if p.is_file() and p.name != "vendor.js":
        chunks.append(p.read_text(encoding="utf-8", errors="ignore"))
corpus = "\n".join(chunks)
exact = set(re.findall(r"\bnf-[a-z0-9_-]+", corpus))
prefixes = set(re.findall(r"\bnf-[a-z0-9_-]+(?=\$\{|['\"`]\s*\+)", corpus))

css = re.sub(r'url\("[^"]*"\)', 'url("./nerd-font.woff2")', src_css)
font_face = re.search(r"@font-face\{[^}]*\}", css)
base_nf = re.search(r"\.nf(?:\s*,\s*\.[a-z0-9_-]+)*\{[^}]*\}", css)
if not font_face or not base_nf:
    sys.exit(1)

rules = [font_face.group(0), base_nf.group(0)]
for m in re.finditer(r"\.(nf-[a-z0-9_-]+)::?before\{[^}]*\}", css):
    name = m.group(1)
    if name in exact or any(name.startswith(pref) for pref in prefixes):
        rules.append(m.group(0))

if len(rules) <= 2:
    sys.exit(1)

tmp = out_path.with_name(out_path.name + ".part")
tmp.write_text("".join(rules) + "\n", encoding="utf-8")
tmp.replace(out_path)
PY
}

fetch() { # fetch <outfile> <url>
  curl -fsSL --connect-timeout 5 --max-time 120 -o "$1.part" "$2" && mv "$1.part" "$1"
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
compile "$macbar/ai.js" "$macbar/ai.jsx"

if [ "${ZEBAR_ONLY:-0}" != 1 ]; then
  bundle "$marketbar/vendor.js" "
import React from 'react';
import { createRoot } from 'react-dom/client';
window.barVendor = { React, createRoot };
"
  compile "$marketbar/market-bar.js" "$marketbar/market-bar.jsx"
fi

if [ ! -s "$pretendard" ]; then
  fetch "$pretendard" "$pretendard_url" \
    || say "web-build: Pretendard download failed (offline?) — keeping existing font"
fi
if [ -s "$pretendard" ]; then
  if stale "$macbar/pretendard.woff2" "$pretendard" "$here/build.sh"; then
    cp "$pretendard" "$macbar/pretendard.woff2" || status=1
  fi
elif [ ! -f "$macbar/pretendard.woff2" ]; then
  status=1
fi

if [ ! -s "$nerd_css" ] || [ ! -s "$nerd_font" ]; then
  fetch "$nerd_font" "$nerd_url/fonts/Symbols-2048-em%20Nerd%20Font%20Complete.woff2" \
    && fetch "$nerd_css" "$nerd_url/css/webfont.css" \
    || say "web-build: Nerd Font download failed (offline?) — keeping existing icon font"
fi
if [ -s "$nerd_css" ] && [ -s "$nerd_font" ]; then
  if stale "$macbar/nerd-font.woff2" "$nerd_font" "$here/build.sh"; then
    cp "$nerd_font" "$macbar/nerd-font.woff2" || status=1
  fi
  if stale "$macbar/nerd-font.css" "$nerd_css" "$here/build.sh" "${nf_srcs[@]}"; then
    subset_nerd_css "$nerd_css" "$macbar/nerd-font.css" || status=1
  fi
elif [ ! -f "$macbar/nerd-font.css" ] || [ ! -f "$macbar/nerd-font.woff2" ]; then
  status=1
fi

[ "$status" = 0 ] && say "web-build: bundles written"
exit "$status"
