#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon

if A_Args.Length < 1
    ExitApp(1)
multi := A_Args.Length > 1
targets := []
for name in A_Args
    targets.Push({ name: name, path: A_ScriptDir "\" name, previous: "" })

changes := DllCall("FindFirstChangeNotificationW", "Str", A_ScriptDir, "Int", false,
    "UInt", 0x11, "Ptr") ; FILE_NAME | LAST_WRITE
if changes = -1
    ExitApp(1)
stdin := DllCall("GetStdHandle", "Int", -10, "Ptr")
buf := Buffer(64)
count := 0
if !DllCall("ReadFile", "Ptr", stdin, "Ptr", buf, "UInt", 1, "UInt*", &count, "Ptr", 0) || !count
    ExitApp()
lastBeat := A_TickCount
loop {
    for target in targets {
        ; A rename can signal before the writer releases its handle.
        loop 3 {
            try {
                state := Trim(FileRead(target.path, "UTF-8"), " `t`r`n")
                if (state != "" && !InStr(state, "`n")) {
                    if state != target.previous {
                        out := multi ? (target.name "`t" state "`n") : (state "`n")
                        FileAppend(out, "*", "UTF-8-RAW")
                        target.previous := state
                    }
                    break
                }
            }
            if A_Index < 3
                Sleep(10)
        }
    }
    loop {
        ; A blocking file wait left AHK's hidden window unresponsive for up to 10 seconds.
        result := DllCall("user32\MsgWaitForMultipleObjects", "UInt", 1, "Ptr*", &changes,
            "Int", false, "UInt", 10000, "UInt", 0x04FF, "UInt") ; QS_ALLINPUT
        if result = 1
            Sleep(-1)
        ; Zebar's stdin pipe closes on restart, or goes silent if a destroyed WebView leaks the handle.
        avail := 0
        if !DllCall("PeekNamedPipe", "Ptr", stdin, "Ptr", 0, "UInt", 0, "Ptr", 0, "UInt*", &avail, "Ptr", 0)
            ExitApp()
        if avail > 0 {
            while avail > 0 {
                chunk := avail > 64 ? 64 : avail
                if !DllCall("ReadFile", "Ptr", stdin, "Ptr", buf, "UInt", chunk, "UInt*", &count, "Ptr", 0) || !count
                    ExitApp()
                avail -= count
            }
            lastBeat := A_TickCount
        } else if (A_TickCount - lastBeat > 35000)
            ExitApp()
        if result = 0
            break
        if result != 1 && result != 258 ; WAIT_TIMEOUT
            ExitApp(1)
    }
    if !DllCall("FindNextChangeNotification", "Ptr", changes)
        ExitApp(1)
}
