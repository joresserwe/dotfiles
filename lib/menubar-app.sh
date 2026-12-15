# shellcheck shell=sh

launchd_wait_gone() {
	tries=0
	while launchctl print "$1" >/dev/null 2>&1 && [ "$tries" -lt 50 ]; do
		sleep 0.1
		tries=$((tries + 1))
	done
}

menubar_app_paths() {
	menubar_app="/Applications/$1.app"
	menubar_legacy_app="$HOME/Applications/$1.app"
	menubar_plist="$HOME/Library/LaunchAgents/$2.plist"
	menubar_state="${XDG_STATE_HOME:-$HOME/.local/state}/menubar-apps/$1"
}

menubar_app_build() {
	name=$1 label=$2 source=$3
	menubar_app_paths "$name" "$label"
	menubar_app_rebuilt=0
	stamp=$(shasum -a 256 <"$source" | cut -d' ' -f1)
	if [ -x "$menubar_app/Contents/MacOS/$name" ] && [ "$(cat "$menubar_state/build.sha256" 2>/dev/null)" = "$stamp" ]; then
		return 0
	fi
	tmp=$(mktemp -d)
	mkdir -p "$tmp/$name.app/Contents/MacOS"
	if ! swiftc -O -whole-module-optimization -swift-version 5 -o "$tmp/$name.app/Contents/MacOS/$name" "$source"; then
		rm -rf "$tmp"
		return 1
	fi
	cat >"$tmp/$name.app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleIdentifier</key><string>$label</string>
	<key>CFBundleName</key><string>$name</string>
	<key>CFBundleExecutable</key><string>$name</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>1.0</string>
	<key>LSUIElement</key><true/>
	<key>LSMinimumSystemVersion</key><string>14.0</string>
</dict>
</plist>
PLIST
	codesign --force --sign - "$tmp/$name.app" >/dev/null 2>&1
	mkdir -p "$(dirname "$menubar_app")" "$menubar_state"
	rm -rf "$menubar_app"
	mv "$tmp/$name.app" "$menubar_app"
	rm -rf "$tmp"
	printf '%s\n' "$stamp" >"$menubar_state/build.sha256"
	menubar_app_rebuilt=1
}

menubar_app_install() {
	name=$1 label=$2 source=$3
	shift 3
	menubar_app_build "$name" "$label" "$source" || return 1
	args=""
	for arg in "$menubar_app/Contents/MacOS/$name" "$@"; do
		args="$args
		<string>$arg</string>"
	done
	mkdir -p "$(dirname "$menubar_plist")" "$menubar_state"
	cat >"$menubar_plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$label</string>
	<key>ProgramArguments</key>
	<array>$args
	</array>
	<key>RunAtLoad</key><true/>
	<key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
	<key>ProcessType</key><string>Interactive</string>
	<key>StandardErrorPath</key><string>$menubar_state/$name.log</string>
</dict>
</plist>
PLIST
	launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
	launchd_wait_gone "gui/$(id -u)/$label"
	pkill -x "$name" 2>/dev/null || true
	rm -rf "$menubar_legacy_app"
	launchctl bootstrap "gui/$(id -u)" "$menubar_plist"
}

menubar_app_uninstall() {
	menubar_app_paths "$1" "$2"
	launchctl bootout "gui/$(id -u)/$2" 2>/dev/null || true
	rm -f "$menubar_plist"
	pkill -x "$1" 2>/dev/null || true
	rm -rf "$menubar_app" "$menubar_legacy_app" "$menubar_state"
}
