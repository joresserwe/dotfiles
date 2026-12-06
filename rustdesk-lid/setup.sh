#!/bin/sh
set -eu
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

label=com.dotfiles.rustdesk-lid
helper=/Library/PrivilegedHelperTools/$label
plist=/Library/LaunchDaemons/$label.plist
marker=/var/db/$label.active
dir=$(CDPATH='' cd "$(dirname "$0")" && pwd)

case "$*" in
    install|'install --adopt'|uninstall) ;;
    *) echo "Usage: $0 install [--adopt] | uninstall" >&2; exit 2 ;;
esac
[ "$(uname -s)" = Darwin ] || exit 1

unload() {
    if ! launchctl print "system/$label" >/dev/null 2>&1; then return; fi
    launchctl bootout "system/$label"
    for attempt in 1 2 3 4 5 6 7 8 9 10; do
        if ! launchctl print "system/$label" >/dev/null 2>&1; then return; fi
        sleep 0.5
    done
    echo "Lid service is still unloading: system/$label" >&2
    return 1
}

if [ "$1" = uninstall ]; then
    if [ "$(id -u)" != 0 ]; then exec sudo /bin/sh "$dir/setup.sh" "$@"; fi
    unload
    if [ -f "$plist" ]; then unlink "$plist"; fi
    if [ -f "$helper" ]; then unlink "$helper"; fi
    if [ -f "$marker" ]; then
        pmset -a disablesleep 0
        unlink "$marker"
    fi
    exit 0
fi

build=$(mktemp -d /private/tmp/rustdesk-lid.XXXXXXXX)
trap 'if [ -f "$build/session" ]; then unlink "$build/session"; fi; rmdir "$build"' EXIT
clang -Wall -Wextra -Werror -O2 -fobjc-arc -framework Foundation -framework IOKit \
    "$dir/session.m" -o "$build/session"
plutil -lint "$dir/$label.plist" >/dev/null
if [ "$#" = 1 ] && cmp -s "$build/session" "$helper" && cmp -s "$dir/$label.plist" "$plist" &&
    launchctl print "system/$label" >/dev/null 2>&1; then
    echo "RustDesk lid service is up to date."
    exit 0
fi
if [ "$(id -u)" != 0 ]; then
    sudo /bin/sh "$dir/setup.sh" "$@"
    exit
fi
session=$("$build/session" status)
if [ "${2:-}" = --adopt ] && [ "$session" != connected ]; then
    echo "Connect a RustDesk desktop session before adopting the current sleep override." >&2
    exit 1
fi
install -S -o root -g wheel -m 755 "$build/session" "$helper"
install -S -o root -g wheel -m 644 "$dir/$label.plist" "$plist"
if [ "${2:-}" = --adopt ] && pmset -g | awk '$1 == "SleepDisabled" && $2 == 1 { on=1 } END { exit !on }'; then
    (umask 077; touch "$marker")
fi
unload
launchctl bootstrap system "$plist"
echo "RustDesk desktop session: $session"
