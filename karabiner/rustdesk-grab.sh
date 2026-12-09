#!/bin/sh
log="$HOME/Library/Logs/RustDesk/RustDesk_rCURRENT.log"
{
  echo '{"rustdesk_grab":0}'
  tail -n 0 -F "$log" 2>/dev/null | awk '
    /\[grab\] Run/ { print "{\"rustdesk_grab\":1}"; fflush() }
    /\[grab\] Wait/ { print "{\"rustdesk_grab\":0}"; fflush() }'
} | /Applications/Karabiner-Elements.app/Contents/Helpers/karabiner_cli --set-variables-from-stdin
