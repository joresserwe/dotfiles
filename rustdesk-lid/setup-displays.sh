#!/bin/sh
set -eu
label=com.dotfiles.rustdesk-displays
domain=gui/$(id -u)
dir=$(CDPATH='' cd "$(dirname "$0")" && pwd)
bin="$HOME/.local/bin/rustdesk-displays"
plist="$HOME/Library/LaunchAgents/$label.plist"

unload() {
    if ! launchctl print "$domain/$label" >/dev/null 2>&1; then return; fi
    launchctl bootout "$domain/$label"
    for attempt in 1 2 3 4 5 6 7 8 9 10; do
        if ! launchctl print "$domain/$label" >/dev/null 2>&1; then return; fi
        sleep 0.5
    done
    echo "Display agent is still unloading: $domain/$label" >&2
    return 1
}

case "${1:-}" in
    install)
        [ -x /Library/PrivilegedHelperTools/com.dotfiles.rustdesk-lid ] || exit 1
        mkdir -p "$(dirname "$bin")" "$(dirname "$plist")"
        build=$(mktemp -d)
        mounted=0
        cleanup() {
            if [ "$mounted" = 1 ]; then
                hdiutil detach "$build/volume" >/dev/null || return
            fi
            rm -rf "$build"
        }
        build=$(cd "$build" && pwd -P)
        trap cleanup EXIT
        if [ ! -d /Applications/SimpleDisplay.app ] && [ ! -d "$HOME/Applications/SimpleDisplay.app" ]; then
            curl -fLsS --retry 2 https://github.com/SamuelRioTz/SimpleDisplay/releases/download/v1.6.6/SimpleDisplay.dmg -o "$build/SimpleDisplay.dmg"
            (cd "$build" && echo 'f97284e24c51a6ab11c0a3b9069d13077278651f6302273ea31d39fbd5de2158  SimpleDisplay.dmg' | shasum -a 256 -c -)
            mkdir "$build/volume"
            hdiutil attach "$build/SimpleDisplay.dmg" -readonly -nobrowse -mountpoint "$build/volume" >/dev/null
            mounted=1
            codesign --verify --strict --deep "$build/volume/SimpleDisplay.app"
            spctl --assess --type execute "$build/volume/SimpleDisplay.app"
            dest=/Applications
            if [ ! -w "$dest" ]; then dest="$HOME/Applications"; mkdir -p "$dest"; fi
            ditto "$build/volume/SimpleDisplay.app" "$dest/SimpleDisplay.app"
        fi
        /usr/bin/swiftc -O "$dir/displays.swift" -o "$build/displays"
        plutil -lint "$dir/$label.plist" >/dev/null
        if ! cmp -s "$build/displays" "$bin" || ! cmp -s "$dir/$label.plist" "$plist"; then
            unload
            install -S -m 755 "$build/displays" "$bin"
            install -S -m 644 "$dir/$label.plist" "$plist"
        fi
        if ! launchctl print "$domain/$label" >/dev/null 2>&1; then launchctl bootstrap "$domain" "$plist"; fi
        ;;
    uninstall)
        unload
        if [ -x "$bin" ]; then "$bin" cleanup; fi
        rm -f "$bin" "$plist"
        ;;
    *) echo "Usage: $0 install | uninstall" >&2; exit 2 ;;
esac
