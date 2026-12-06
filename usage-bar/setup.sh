#!/bin/sh
set -eu

here=$(cd "$(dirname "$0")" && pwd)
dotfiles=$(dirname "$here")
. "$dotfiles/lib/menubar-app.sh"

case "${1:-install}" in
	install)
		menubar_app_install UsageBar com.dotfiles.usage-bar "$here/UsageBar.swift" \
			--web "$here" --web "$dotfiles/zebar/mac-bar"
		echo "usage bar: running" ;;
	uninstall)
		menubar_app_uninstall UsageBar com.dotfiles.usage-bar
		echo "usage bar: removed" ;;
	*) echo "Usage: $0 [install|uninstall]" >&2; exit 2 ;;
esac
