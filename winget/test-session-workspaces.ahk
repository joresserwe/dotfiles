#Requires AutoHotkey v2.0
#NoTrayIcon
OnError((err, *) => (FileAppend(err.Message " (line " err.Line ")`n", "**"), ExitApp(1)))
gw := '"C:\Program Files\glzr.io\GlazeWM\cli\glazewm.exe"'
out := A_Temp "\session-workspaces-" DllCall("GetCurrentProcessId") ".json"

Workspaces() {
    if RunWait(A_ComSpec ' /c "' gw ' query workspaces > "' out '""', , "Hide")
        throw Error("GlazeWM query failed")
    data := FileRead(out, "UTF-8")
    result := Map()
    for part in StrSplit(data, '{"type":"workspace"') {
        if RegExMatch(part, '"name":"(\d+)"', &m)
            result[Integer(m[1])] := part
    }
    return result
}

TestWindow(x := 80, y := 120) {
    name := "DStation9_AccordD"
    instance := DllCall("GetModuleHandle", "Ptr", 0, "Ptr")
    wc := Buffer(80, 0)
    NumPut("UInt", wc.Size, wc)
    NumPut("Ptr", DllCall("GetProcAddress", "Ptr", DllCall("GetModuleHandle", "Str", "user32", "Ptr"),
        "AStr", "DefWindowProcW", "Ptr"), wc, 8)
    NumPut("Ptr", instance, wc, 24)
    NumPut("Ptr", StrPtr(name), wc, 64)
    if !DllCall("RegisterClassEx", "Ptr", wc) && A_LastError != 1410
        throw OSError()
    hwnd := DllCall("CreateWindowEx", "UInt", 0, "Str", name, "Str", "Workspace shortcut test",
        "UInt", 0x10CF0000, "Int", x, "Int", y, "Int", 420, "Int", 200,
        "Ptr", 0, "Ptr", 0, "Ptr", instance, "Ptr", 0, "Ptr")
    if !hwnd
        throw OSError()
    WinActivate(hwnd)
    return hwnd
}

SendChord(source, key, move) {
    Sleep(300)
    if !WinActive(source)
        throw Error("Test window lost focus")
    SendLevel(1)
    SendEvent("{F13 down}{LCtrl down}" (move ? "{LShift down}" : "") key
        (move ? "{LShift up}" : "") "{LCtrl up}{F13 up}")
}

CheckChord(key, move, expectedFocus, expectedWindow) {
    SendChord(hwnd, key, move)
    loop 20 {
        Sleep(60)
        ws := Workspaces()
        if ws.Has(expectedFocus) && InStr(ws[expectedFocus], '"hasFocus":true')
            && ws.Has(expectedWindow) && InStr(ws[expectedWindow], '"handle":' hwnd ',')
            && (!move || WinActive(hwnd))
            return
    }
    throw Error((move ? "Move " : "Focus ") key " failed")
}

CheckDirections() {
    for key in ["l", "j", "h", "k"] {
        WinGetPos(&x, &y, , , hwnd)
        SendChord(hwnd, key, true)
        loop 20 {
            Sleep(50)
            WinGetPos(&nx, &ny, , , hwnd)
            if nx != x || ny != y
                break
        }
        if !Map("l", nx > x, "j", ny > y, "h", nx < x, "k", ny < y)[key]
            throw Error("Wrong move direction: " key)
    }
    other := TestWindow(nx + 120, ny + 120)
    try {
        for key in ["h", "l", "k", "j"] {
            back := key = "h" || key = "k"
            SendChord(back ? other : hwnd, key, false)
            if !WinWaitActive(back ? hwnd : other, , 2)
                throw Error("Wrong focus direction: " key)
        }
    } finally {
        DllCall("DestroyWindow", "Ptr", other)
        WinActivate(hwnd)
    }
}

original := WinExist("A")
hwnd := 0
home := 0
try {
    ws := Workspaces()
    for num, part in ws
        if InStr(part, '"hasFocus":true')
            home := num
    if !home || home > 10 || !InStr(ws[home], '"type":"window"')
        throw Error("Start on a populated workspace 1-10")
    first := ((home - 1) // 5) * 5 + 1
    prev := home
    loop 5 {
        target := first + Mod(prev - first + 1, 5)
        if !ws.Has(target)
            break
        prev := target
    }
    if ws.Has(target)
        throw Error("Need a free workspace on this monitor")
    loop 5 {
        next := first + Mod(target - first + A_Index, 5)
        if ws.Has(next)
            break
    }
    hwnd := TestWindow()
    CheckChord(Mod(target, 10), true, target, target)
    CheckDirections()
    CheckChord("p", true, prev, prev)
    CheckChord(Mod(target, 10), true, target, target)
    CheckChord("n", false, next, target)
    RunWait(gw " command focus --workspace " target, , "Hide")
    CheckChord(Mod(home, 10), false, home, target)
} finally {
    if hwnd {
        DllCall("DestroyWindow", "Ptr", hwnd)
        if !InStr(Workspaces()[home], '"hasFocus":true')
            RunWait(gw " command focus --workspace " home, , "Hide")
        if WinExist(original)
            WinActivate(original)
    }
    try FileDelete(out)
}
ExitApp(0)
