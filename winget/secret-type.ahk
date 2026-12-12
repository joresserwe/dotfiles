#Requires AutoHotkey v2.0
#SingleInstance Force
#NoTrayIcon

seconds := A_Args.Length ? Integer(A_Args[1]) : 30
encoded := Trim(FileOpen("*", "r", "UTF-8-RAW").ReadLine(), " `r`n")
if encoded != "" {
    DetectHiddenWindows(true)
    SetTitleMatchMode(2)
    if target := WinExist("\winget\winkey.ahk - AutoHotkey ahk_class AutoHotkey") {
        msg := seconds ":" encoded
        payload := Buffer(StrPut(msg, "UTF-8"))
        StrPut(msg, payload, "UTF-8")
        cds := Buffer(3 * A_PtrSize, 0)
        NumPut("UPtr", 0x53454354, cds, 0)
        NumPut("UInt", payload.Size, cds, A_PtrSize)
        NumPut("Ptr", payload.Ptr, cds, 2 * A_PtrSize)
        res := 0
        ok := DllCall("user32\SendMessageTimeoutW", "Ptr", target, "UInt", 0x004A, "Ptr", A_ScriptHwnd, "Ptr", cds.Ptr, "UInt", 0x0002, "UInt", 2000, "UPtr*", &res)
        DllCall("RtlZeroMemory", "Ptr", payload, "UPtr", payload.Size)
        msg := ""
        if ok && res = 1 {
            encoded := ""
            FileAppend("ready`n", "*", "UTF-8-RAW")
            ExitApp(0)
        }
    }
}
size := 0
if !DllCall("crypt32\CryptStringToBinaryW", "Str", encoded, "UInt", 0, "UInt", 1, "Ptr", 0, "UInt*", &size, "Ptr", 0, "Ptr", 0) || !size
    ExitApp(1)
secret := Buffer(size)
DllCall("crypt32\CryptStringToBinaryW", "Str", encoded, "UInt", 0, "UInt", 1, "Ptr", secret, "UInt*", &size, "Ptr", 0, "Ptr", 0)
encoded := ""

Wipe(*) {
    DllCall("RtlZeroMemory", "Ptr", secret, "UPtr", secret.Size)
}
OnExit(Wipe)
SetTimer(() => ExitApp(), -seconds * 1000)
FileAppend("ready`n", "*", "UTF-8-RAW")

#HotIf GetKeyState("F13") && GetKeyState("Ctrl") && GetKeyState("Alt")
*v:: {
    loop 60 {
        if !(GetKeyState("F13") || GetKeyState("Ctrl") || GetKeyState("Alt") || GetKeyState("v", "P"))
            break
        Sleep(50)
    }
    if GetKeyState("F13") || GetKeyState("Ctrl") || GetKeyState("Alt")
        return
    SendText(StrGet(secret, size, "UTF-8"))
}
#HotIf
~Esc::ExitApp()
