#!/bin/sh
set -eu
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
umask 027

here=/usr/local/libexec/dotfiles-guard
dir=/var/log/dotfiles-guard
max_bytes=33554432
. /etc/default/dotfiles-guard

mkdir -p "$dir"
chown "root:$GUARD_GROUP" "$dir"
chmod 2750 "$dir"

case "${1:-}" in
    conn)
        exec "$here/conntrace" "$here/conntrace.bpf.o" "$dir/conn.log" 2>"$dir/conn.err"
        ;;
    dns)
        if [ -f "$dir/dns.log" ] && [ "$(stat -c %s "$dir/dns.log")" -ge "$max_bytes" ]; then
            mv -f "$dir/dns.log" "$dir/dns.log.1"
        fi
        exec tcpdump -i any -n -tt -l --immediate-mode -c 100000 'udp port 53' >>"$dir/dns.log" 2>"$dir/dns.err"
        ;;
    *)
        echo "Usage: $0 conn | dns" >&2
        exit 2
        ;;
esac
