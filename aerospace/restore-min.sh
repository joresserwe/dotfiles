#!/usr/bin/env bash
# alt-shift-z — restore the most recently minimized window (stack written by
# minimize.sh, repeatable), falling back to the first minimized window of
# any app for windows minimized via Cmd+M / the yellow button.
#
# NOTE: written on the Windows side for parity with glazewm/restore-window.ps1
# (f13+shift+z), NOT yet tested on a real mac.

stack="${TMPDIR:-/tmp}/aerospace-minimize-stack.txt"

osascript - "$stack" <<'OSA' >/dev/null 2>&1
use framework "Foundation"
use scripting additions

on tryRestore(pname, wtitle)
  tell application "System Events"
    if not (exists process pname) then return false
    set fallbackWin to missing value
    repeat with w in windows of process pname
      try
        if value of attribute "AXMinimized" of w is true then
          if wtitle is "" or name of w is wtitle then
            set value of attribute "AXMinimized" of w to false
            set frontmost of process pname to true
            return true
          else if fallbackWin is missing value then
            set fallbackWin to w
          end if
        end if
      end try
    end repeat
    if fallbackWin is not missing value then
      try
        set value of attribute "AXMinimized" of fallbackWin to false
        set frontmost of process pname to true
        return true
      end try
    end if
  end tell
  return false
end tryRestore

on run argv
  set stackPath to item 1 of argv
  set rawNS to current application's NSString's stringWithContentsOfFile:stackPath encoding:(current application's NSUTF8StringEncoding) |error|:(missing value)
  if rawNS is not missing value then
    set raw to rawNS as text
    if raw is not "" then
      set AppleScript's text item delimiters to linefeed
      set entries to text items of raw
      repeat while (count of entries) > 0 and (last item of entries is "")
        if (count of entries) > 1 then
          set entries to items 1 thru -2 of entries
        else
          set entries to {}
        end if
      end repeat
      set origCount to count of entries
      if origCount > 0 then
        set keepCount to origCount
        set restored to false
        set sep to character id 31
        repeat with idx from origCount to 1 by -1
          set keepCount to idx - 1
          set entry to item idx of entries
          if entry is not "" then
            set AppleScript's text item delimiters to sep
            set parts to text items of entry
            set pname to item 1 of parts
            if (count of parts) > 1 then
              set wtitle to (items 2 thru -1 of parts) as text
            else
              set wtitle to ""
            end if
            if my tryRestore(pname, wtitle) then
              set restored to true
              exit repeat
            end if
          end if
        end repeat
        set AppleScript's text item delimiters to linefeed
        if keepCount > 0 then
          set outText to ((items 1 thru keepCount of entries) as text) & linefeed
        else
          set outText to ""
        end if
        (current application's NSString's stringWithString:outText)'s writeToFile:stackPath atomically:true encoding:(current application's NSUTF8StringEncoding) |error|:(missing value)
        if restored then return
      end if
    end if
  end if

  tell application "System Events"
    repeat with p in (processes whose background only is false)
      repeat with w in windows of p
        try
          if value of attribute "AXMinimized" of w is true then
            set value of attribute "AXMinimized" of w to false
            set frontmost of p to true
            return
          end if
        end try
      end repeat
    end repeat
  end tell
end run
OSA
