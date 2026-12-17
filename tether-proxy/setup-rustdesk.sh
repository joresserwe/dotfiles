#!/bin/sh
set -eu
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

case "$*" in
  install|uninstall) ;;
  *) echo "Usage: $0 install | uninstall" >&2; exit 2 ;;
esac
[ "$(uname -s)" = Darwin ] || exit 1
dir=$(CDPATH='' cd "$(dirname "$0")" && pwd)
label=com.dotfiles.tether-proxy-rustdesk
helper=/Library/PrivilegedHelperTools/$label
plist=/Library/LaunchDaemons/$label.plist
socket=/var/run/$label.sock
state=/var/db/$label
client=$HOME/.local/bin/tether-proxy-rustdesk-client
pending=${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/tether-proxy.rustdesk-client
uid=${SUDO_UID:-$(id -u)}
if [ "$uid" = 0 ]; then uid=$(stat -f %u /dev/console); fi
case "$uid" in ''|0|*[!0-9]*) echo "No logged-in user" >&2; exit 1 ;; esac

if [ -e "$state" ] && { [ "$1" = uninstall ] ||
    [ "$(plutil -extract ProgramArguments.1 raw "$plist" 2>/dev/null || true)" != "$uid" ]; }; then
  echo "Run 'tp off' as the current owner with RustDesk running before removing or transferring the helper." >&2
  exit 1
fi

if [ "$1" = install ]; then
  build=$(mktemp -d /private/tmp/tether-proxy.XXXXXXXX)
  trap 'rm -f "$build/helper" "$build/client" "$build/agent.plist"; rmdir "$build"' EXIT
  if [ "$(id -u)" != 0 ]; then
    clang -Wall -Wextra -Werror -O2 -fobjc-arc -framework AppKit -framework CoreGraphics \
      "$dir/rustdesk-client.m" -o "$build/client"
    if ! cmp -s "$build/client" "$client"; then
      mkdir -p "$(dirname "$client")"
      install -S -m 755 "$build/client" "$client"
    fi
  fi
  clang -Wall -Wextra -Werror -O2 -fobjc-arc -framework Foundation -framework SystemConfiguration \
    "$dir/rustdesk.m" -o "$build/helper"
  cp "$dir/$label.plist" "$build/agent.plist"
  # plutil -replace can insert an array item while leaving the old argument in place.
  /usr/libexec/PlistBuddy -c "Set :ProgramArguments:1 $uid" \
    -c "Set :Sockets:Control:SockPathOwner $uid" "$build/agent.plist"
  plutil -lint "$build/agent.plist" >/dev/null
  if [ "$(plutil -extract ProgramArguments raw -expect array "$build/agent.plist")" != 2 ] ||
      [ "$(plutil -extract ProgramArguments.1 raw -expect string "$build/agent.plist")" != "$uid" ] ||
      [ "$(plutil -extract Sockets.Control.SockPathOwner raw -expect integer "$build/agent.plist")" != "$uid" ]; then
    echo "Invalid RustDesk helper arguments or socket owner." >&2
    exit 1
  fi
  if cmp -s "$build/helper" "$helper" && cmp -s "$build/agent.plist" "$plist" &&
      [ -S "$socket" ] && launchctl print "system/$label" >/dev/null 2>&1; then
    echo "RustDesk tether proxy helper is up to date."
    exit 0
  fi
fi

if [ "$(id -u)" != 0 ]; then
  sudo /bin/sh "$dir/setup-rustdesk.sh" "$1"
  if [ "$1" = uninstall ]; then rm -f "$client" "$pending"; fi
  exit
fi
if launchctl print "system/$label" >/dev/null 2>&1; then
  launchctl bootout "system/$label"
fi
if [ "$1" = uninstall ]; then
  rm -f "$plist" "$helper" "$socket"
  exit 0
fi
install -S -o root -g wheel -m 755 "$build/helper" "$helper"
install -S -o root -g wheel -m 644 "$build/agent.plist" "$plist"
launchctl bootstrap system "$plist"
for _ in 1 2 3 4 5 6 7 8 9 10; do
  if [ -S "$socket" ] && [ "$(stat -f %u "$socket")" = "$uid" ]; then
    echo "RustDesk tether proxy helper installed for user $uid."
    exit 0
  fi
  sleep 0.3
done
launchctl bootout "system/$label"
echo "RustDesk tether proxy socket did not start." >&2
exit 1
