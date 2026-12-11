#!/bin/sh
set -eu

here=$(cd "$(dirname "$0")" && pwd)
dotfiles=$(dirname "$here")
. "$dotfiles/lib/menubar-app.sh"

case "${1:-install}" in
	install)
		menubar_app_install RunnerBar com.dotfiles.runner-bar "$here/RunnerBar.swift" \
			--web "$here" --web "$dotfiles/zebar/mac-bar"
		echo "runner bar: running" ;;
	uninstall)
		menubar_app_uninstall RunnerBar com.dotfiles.runner-bar
		echo "runner bar: removed" ;;
	*) echo "Usage: $0 [install|uninstall]" >&2; exit 2 ;;
esac
