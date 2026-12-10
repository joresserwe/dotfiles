#!/bin/sh
set -eu

here=$(cd "$(dirname "$0")" && pwd)
dotfiles=$(dirname "$here")
. "$dotfiles/lib/menubar-app.sh"

case "${1:-install}" in
	install)
		"$dotfiles/zebar/build/build.sh"
		menubar_app_install MarketBar com.dotfiles.market-bar "$here/MarketBar.swift" \
			--web "$here" --web "$dotfiles/zebar/mac-bar" \
			--data "${XDG_DATA_HOME:-$HOME/.local/share}/market-gauge/bar"
		echo "market bar: running" ;;
	uninstall)
		menubar_app_uninstall MarketBar com.dotfiles.market-bar
		echo "market bar: removed" ;;
	*) echo "Usage: $0 [install|uninstall]" >&2; exit 2 ;;
esac
