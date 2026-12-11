#!/bin/sh
set -eu

here=$(cd "$(dirname "$0")" && pwd)
dotfiles=$(dirname "$here")
. "$dotfiles/lib/menubar-app.sh"

case "${1:-install}" in
	install)
		menubar_app_install AiBar com.dotfiles.ai-bar "$here/AiBar.swift" \
			--web "$here" --web "$dotfiles/zebar/mac-bar"
		echo "ai bar: running" ;;
	uninstall)
		menubar_app_uninstall AiBar com.dotfiles.ai-bar
		echo "ai bar: removed" ;;
	*) echo "Usage: $0 [install|uninstall]" >&2; exit 2 ;;
esac
