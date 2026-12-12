#!/bin/sh
log="$HOME/Library/Logs/RustDesk/RustDesk_rCURRENT.log"
{
  echo '{"rustdesk_grab":0}'
  tail -n 0 -F "$log" 2>/dev/null | awk '
    BEGIN { prev = 0 }
    /\[grab\] Run/ && prev != 1 { prev = 1; print "{\"rustdesk_grab\":1}"; fflush() }
    /\[grab\] Wait/ && prev != 0 { prev = 0; print "{\"rustdesk_grab\":0}"; fflush() }'
} | /Applications/Karabiner-Elements.app/Contents/Helpers/karabiner_cli --set-variables-from-stdin
