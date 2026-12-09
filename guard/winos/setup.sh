#!/bin/sh
set -eu
export PATH=/usr/sbin:/usr/bin:/sbin:/bin

dir=$(CDPATH='' cd "$(dirname "$0")" && pwd)
libexec=/usr/local/libexec/dotfiles-guard
units=/etc/systemd/system
defaults=/etc/default/dotfiles-guard
log_dir=/var/log/dotfiles-guard
stamp=$libexec/installed.sha256
services='dotfiles-guard-capture@conn.service dotfiles-guard-capture@dns.service dotfiles-guard-block.path'
sources='conntrace.c conntrace.bpf.c conntrace.h capture.sh block.sh dotfiles-guard-capture@.service dotfiles-guard-block.service dotfiles-guard-block.path'

case "$*" in
    install|uninstall|'uninstall --purge') ;;
    *) echo "Usage: $0 install | uninstall [--purge]" >&2; exit 2 ;;
esac
[ -d /run/systemd/system ] || { echo "guard: systemd is not running (set systemd=true in /etc/wsl.conf)" >&2; exit 1; }

if [ "$(id -u)" != 0 ]; then
    exec sudo env GUARD_GROUP="$(id -gn)" \
        GUARD_BLOCK_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/guard/block.txt" \
        /bin/sh "$dir/setup.sh" "$@"
fi

if [ "$1" = uninstall ]; then
    systemctl disable --now $services dotfiles-guard-block.service >/dev/null 2>&1 || true
    rm -f "$units/dotfiles-guard-capture@.service" "$units/dotfiles-guard-block.service" \
        "$units/dotfiles-guard-block.path" "$defaults"
    rm -rf "$libexec" /run/dotfiles-guard
    systemctl daemon-reload
    nft delete table inet dotfiles_guard 2>/dev/null || true
    if [ "${2:-}" = --purge ]; then rm -rf "$log_dir"; fi
    exit 0
fi

[ "$(uname -m)" = x86_64 ] || { echo "guard: the connection tracer only builds on x86_64" >&2; exit 1; }
wanted=$( (cd "$dir" && cat $sources; printf '%s\n%s\n' "$GUARD_GROUP" "$GUARD_BLOCK_FILE") | sha256sum | cut -d' ' -f1)
current=1
for service in $services; do
    systemctl is-active --quiet "$service" || current=0
done
if [ "$current" = 1 ] && [ "$(cat "$stamp" 2>/dev/null)" = "$wanted" ]; then
    echo "guard capture services are up to date."
    exit 0
fi

build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
clang -O2 -g -target bpf -D__TARGET_ARCH_x86 -I/usr/include/x86_64-linux-gnu -I"$dir" \
    -c "$dir/conntrace.bpf.c" -o "$build/conntrace.bpf.o"
cc -O2 -Wall -Wextra -I"$dir" "$dir/conntrace.c" -o "$build/conntrace" -lbpf

systemctl stop $services >/dev/null 2>&1 || true
install -d -o root -g root -m 755 "$libexec"
install -o root -g root -m 755 "$build/conntrace" "$dir/capture.sh" "$dir/block.sh" "$libexec/"
install -o root -g root -m 644 "$build/conntrace.bpf.o" "$libexec/"
printf 'GUARD_GROUP=%s\nGUARD_BLOCK_FILE=%s\n' "$GUARD_GROUP" "$GUARD_BLOCK_FILE" >"$defaults"
chmod 644 "$defaults"
install -o root -g root -m 644 "$dir/dotfiles-guard-capture@.service" "$dir/dotfiles-guard-block.service" "$units/"
sed "s|@BLOCK_FILE@|$GUARD_BLOCK_FILE|" "$dir/dotfiles-guard-block.path" >"$units/dotfiles-guard-block.path"
chmod 644 "$units/dotfiles-guard-block.path"
systemctl daemon-reload
systemctl enable $services dotfiles-guard-block.service >/dev/null
systemctl restart $services
systemctl start dotfiles-guard-block.service
printf '%s\n' "$wanted" >"$stamp"
echo "guard capture services loaded."
