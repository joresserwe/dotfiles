#!/bin/sh
set -eu

app="${XDG_DATA_HOME:-$HOME/.local/share}/market-gauge/app"
logs="${XDG_STATE_HOME:-$HOME/.local/state}/market-gauge"
agents="$HOME/Library/LaunchAgents"
domain="gui/$(id -u)"
labels="com.dotfiles.market-gauge com.dotfiles.market-gauge-live com.dotfiles.market-quotes"

. "$(cd "$(dirname "$0")" && pwd)/../lib/menubar-app.sh"

agent() {
	label=$1 schedule=$2
	shift 2
	args=""
	for arg in "$@"; do
		args="$args<string>$arg</string>"
	done
	plist="$agents/$label.plist"
	cat >"$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$label</string>
	<key>ProgramArguments</key>
	<array>$args</array>
	<key>WorkingDirectory</key><string>$app</string>
	<key>EnvironmentVariables</key>
	<dict><key>PATH</key><string>/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin</string></dict>
	<key>ProcessType</key><string>Background</string>
	<key>StandardOutPath</key><string>/dev/null</string>
	<key>StandardErrorPath</key><string>$logs/$label.log</string>
$schedule
</dict>
</plist>
PLIST
	launchctl bootout "$domain/$label" 2>/dev/null || true
	launchd_wait_gone "$domain/$label"
	launchctl bootstrap "$domain" "$plist"
}

install() {
	mkdir -p "$agents" "$logs"
	export_cmd="uv run -q --with pandas --with openpyxl python -B export_market.py"
	agent com.dotfiles.market-gauge '	<key>RunAtLoad</key><true/>
	<key>StartCalendarInterval</key>
	<array>
		<dict><key>Hour</key><integer>6</integer><key>Minute</key><integer>40</integer></dict>
		<dict><key>Hour</key><integer>18</integer><key>Minute</key><integer>0</integer></dict>
	</array>' /bin/sh -c "exec $export_cmd"
	agent com.dotfiles.market-gauge-live \
		'	<key>StartInterval</key><integer>600</integer>' \
		/bin/sh -c "case \$(TZ=America/New_York date +%u%H%M) in [1-5]093[5-9]|[1-5]09[45][0-9]|[1-5]1[0-5][0-9][0-9]|[1-5]16[01][0-9]) exec $export_cmd --live ;; esac"
	agent com.dotfiles.market-quotes '	<key>RunAtLoad</key><true/>
	<key>StartInterval</key><integer>300</integer>' /usr/bin/python3 -B quotes.py
}

uninstall() {
	for label in $labels; do
		launchctl bootout "$domain/$label" 2>/dev/null || true
		rm -f "$agents/$label.plist"
	done
}

case "${1:-install}" in
	install) install ;;
	uninstall) uninstall ;;
	*) echo "Usage: $0 [install|uninstall]" >&2; exit 2 ;;
esac
