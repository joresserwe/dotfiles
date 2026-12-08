#!/bin/sh
set -eu
label=com.dotfiles.guard
domain=gui/$(id -u)
dir=$(CDPATH='' cd "$(dirname "$0")" && pwd)
bin="$HOME/.local/bin/guard"
plist="$HOME/Library/LaunchAgents/$label.plist"

unload() {
    if ! launchctl print "$domain/$label" >/dev/null 2>&1; then return; fi
    launchctl bootout "$domain/$label"
    for attempt in 1 2 3 4 5 6 7 8 9 10; do
        if ! launchctl print "$domain/$label" >/dev/null 2>&1; then return; fi
        sleep 0.5
    done
    echo "guard analyzer is still unloading: $domain/$label" >&2
    return 1
}

case "${1:-}" in
    install)
        [ -x "$bin" ] || { echo "guard: $bin is missing" >&2; exit 1; }
        plutil -lint "$dir/$label.plist" >/dev/null
        mkdir -p "$(dirname "$plist")"
        "$bin" init
        if ! cmp -s "$dir/$label.plist" "$plist"; then
            unload
            install -S -m 644 "$dir/$label.plist" "$plist"
        fi
        if launchctl print "$domain/$label" >/dev/null 2>&1; then
            launchctl kickstart -k "$domain/$label"
        else
            launchctl bootstrap "$domain" "$plist"
        fi
        ;;
    uninstall)
        unload
        rm -f "$plist"
        ;;
    *) echo "Usage: $0 install | uninstall" >&2; exit 2 ;;
esac
