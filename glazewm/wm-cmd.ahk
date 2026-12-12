#Requires AutoHotkey v2.0
#NoTrayIcon

if A_Args.Length < 1
    ExitApp(1)

cmd := A_Args[1]
if A_Args.Length >= 2
    cmd .= " " A_Args[2]

hPipe := DllCall("CreateFileW", "Str", "\\.\pipe\dotfiles-glazewm-cmd", "UInt", 0x40000000, "UInt", 0, "Ptr", 0, "UInt", 3, "UInt", 0, "Ptr", 0, "Ptr")
if (hPipe = -1 && A_LastError = 231 && DllCall("WaitNamedPipeW", "Str", "\\.\pipe\dotfiles-glazewm-cmd", "UInt", 50))
    hPipe := DllCall("CreateFileW", "Str", "\\.\pipe\dotfiles-glazewm-cmd", "UInt", 0x40000000, "UInt", 0, "Ptr", 0, "UInt", 3, "UInt", 0, "Ptr", 0, "Ptr")
if (hPipe != -1 && hPipe != 0) {
    payload := cmd "`n"
    buf := Buffer(StrPut(payload, "UTF-8"))
    written := 0
    ok := DllCall("WriteFile", "Ptr", hPipe, "Ptr", buf, "UInt", StrPut(payload, buf, "UTF-8") - 1, "UInt*", &written, "Ptr", 0)
    DllCall("CloseHandle", "Ptr", hPipe)
    if ok
        ExitApp(0)
}

ps1 := ""
extra := ""
switch A_Args[1] {
    case "toggle-tile-float": ps1 := A_ScriptDir "\toggle-tile-float.ps1"
    case "show-desktop":      ps1 := A_ScriptDir "\show-desktop.ps1"
    case "minimize":          ps1 := A_ScriptDir "\minimize-window.ps1"
    case "restore":           ps1 := A_ScriptDir "\restore-window.ps1"
    case "sync-border":       ps1 := A_ScriptDir "\..\tacky-borders\state-border.ps1", extra := " -Once"
    case "transpose":         ps1 := A_ScriptDir "\transpose.ps1"
    case "rehome":            ps1 := A_ScriptDir "\rehome-workspaces.ps1"
    case "swap-workspaces":
        dir := A_Args.Length >= 2 ? A_Args[2] : "right"
        ps1 := A_ScriptDir "\swap-displayed-workspaces.ps1"
        extra := " -Direction " dir
}
if ps1 != ""
    Run('powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' ps1 '"' extra, , "Hide")
