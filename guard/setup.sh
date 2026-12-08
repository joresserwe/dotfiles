#!/bin/sh
set -eu
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

label=com.dotfiles.guard-capture
helper=/Library/PrivilegedHelperTools/$label
plist=/Library/LaunchDaemons/$label.plist
log_dir=/var/log/dotfiles-guard
firewall=/usr/libexec/ApplicationFirewall/socketfilterfw
dir=$(CDPATH='' cd "$(dirname "$0")" && pwd)

case "$*" in
    install|uninstall|'uninstall --purge') ;;
    *) echo "Usage: $0 install | uninstall [--purge]" >&2; exit 2 ;;
esac
[ "$(uname -s)" = Darwin ] || exit 1

unload() {
    if ! launchctl print "system/$label" >/dev/null 2>&1; then return; fi
    launchctl bootout "system/$label"
    for attempt in 1 2 3 4 5 6 7 8 9 10; do
        if ! launchctl print "system/$label" >/dev/null 2>&1; then return; fi
        sleep 0.5
    done
    echo "Capture service is still unloading: system/$label" >&2
    return 1
}

firewall_on() { "$firewall" --getglobalstate 2>/dev/null | grep -q 'State = [12]'; }

capture_current() {
    cmp -s "$dir/capture.sh" "$helper" && cmp -s "$dir/$label.plist" "$plist" &&
        launchctl print "system/$label" >/dev/null 2>&1
}

if [ "$1" = uninstall ]; then
    if [ "$(id -u)" != 0 ]; then exec sudo /bin/sh "$dir/setup.sh" "$@"; fi
    unload
    if [ -f "$plist" ]; then unlink "$plist"; fi
    if [ -f "$helper" ]; then unlink "$helper"; fi
    if [ "${2:-}" = --purge ]; then rm -rf "$log_dir"; fi
    exit 0
fi

sh -n "$dir/capture.sh"
plutil -lint "$dir/$label.plist" >/dev/null
if capture_current && firewall_on; then
    echo "guard capture service is up to date."
    exit 0
fi
if [ "$(id -u)" != 0 ]; then
    sudo /bin/sh "$dir/setup.sh" "$@"
    exit
fi
if ! capture_current; then
    install -S -o root -g wheel -m 755 "$dir/capture.sh" "$helper"
    install -S -o root -g wheel -m 644 "$dir/$label.plist" "$plist"
    unload
    launchctl bootstrap system "$plist"
    echo "guard capture service loaded."
fi
if ! firewall_on; then
    "$firewall" --setglobalstate on >/dev/null
    echo "macOS firewall turned on."
fi
