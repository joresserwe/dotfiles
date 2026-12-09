#!/bin/sh
set -eu
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
umask 022

. /etc/default/dotfiles-guard
state=/run/dotfiles-guard
[ -f "$GUARD_BLOCK_FILE" ] || exit 0

rules=$(mktemp)
trap 'rm -f "$rules"' EXIT
awk '
    /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ { v4[n4++] = $0; next }
    /^[0-9a-fA-F:]+$/ && /:/ { v6[n6++] = $0 }
    function set(name, type, items, count,    i) {
        printf "  set %s { type %s;", name, type
        if (count) {
            print " elements = {"
            for (i = 0; i < count; i++) print "    " items[i] ","
            printf "  }"
        }
        print " }"
    }
    END {
        print "table inet dotfiles_guard"
        print "delete table inet dotfiles_guard"
        print "table inet dotfiles_guard {"
        set("block4", "ipv4_addr", v4, n4)
        set("block6", "ipv6_addr", v6, n6)
        print "  chain output {"
        print "    type filter hook output priority filter; policy accept;"
        print "    ip daddr @block4 counter reject"
        print "    ip6 daddr @block6 counter reject"
        print "  }"
        print "}"
    }' "$GUARD_BLOCK_FILE" >"$rules"
nft -f "$rules"
mkdir -p "$state"
grep -c . "$GUARD_BLOCK_FILE" >"$state/block"
