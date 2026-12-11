#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon

if A_Args.Length != 1
    ExitApp(1)
target := A_ScriptDir "\" A_Args[1]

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
previous := ""
loop {
    ; A rename can signal before the writer releases its handle.
    loop 3 {
        try {
            state := Trim(FileRead(target, "UTF-8"), " `t`r`n")
            if (state != "" && !InStr(state, "`n")) {
                if state != previous {
                    FileAppend(state "`n", "*", "UTF-8-RAW")
                    previous := state
                }
                break
            }
        }
        if A_Index < 3
            Sleep(10)
    }
    loop {
        result := DllCall("WaitForSingleObject", "Ptr", changes, "UInt", 10000)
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
        if result != 258 ; WAIT_TIMEOUT
            ExitApp(1)
    }
    if !DllCall("FindNextChangeNotification", "Ptr", changes)
        ExitApp(1)
}
