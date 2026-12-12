#!/bin/sh
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 027

dir=/var/log/dotfiles-guard
max_bytes=33554432
filter='(udp port 53) or (not (net 127.0.0.0/8 or net 169.254.0.0/16 or net 224.0.0.0/4 or host ::1 or net fe80::/10 or net ff00::/8) and ((tcp[tcpflags] & tcp-syn != 0) or (ip6 and ip6[6] = 6 and ip6[53] & 0x02 != 0) or (udp dst port 443 and udp[8] & 0xf0 = 0xc0) or (ip6 and ip6[6] = 17 and ip6[42:2] = 443 and ip6[48] & 0xf0 = 0xc0)))'

mkdir -p "$dir"
chown root:admin "$dir"
chmod 750 "$dir"

while :; do
    if [ -f "$dir/conn.log" ] && [ "$(stat -f %z "$dir/conn.log")" -ge "$max_bytes" ]; then
        mv -f "$dir/conn.log" "$dir/conn.log.1"
    fi
    if ! tcpdump -i pktap -k INPD -n -tt -l -c 100000 "$filter" >>"$dir/conn.log" 2>"$dir/tcpdump.err"; then
        sleep 2
    fi
done
