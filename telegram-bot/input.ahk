#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon

Fail(msg) {
    FileAppend(msg "`n", "**", "UTF-8-RAW")
    ExitApp(2)
}

KEYS := Map(
    "f", "f", "t", "t", "m", "m", "k", "k", "j", "j", "l", "l", "c", "c",
    "space", "{Space}", "esc", "{Esc}",
    "left", "{Left}", "right", "{Right}", "up", "{Up}", "down", "{Down}",
    "pgup", "{PgUp}", "pgdn", "{PgDn}", "home", "{Home}", "end", "{End}",
    "f5", "{F5}", "f11", "{F11}",
    "tab_next", "^{Tab}", "tab_prev", "^+{Tab}", "back", "!{Left}", "forward", "!{Right}",
    "play_pause", "{Media_Play_Pause}", "next_track", "{Media_Next}", "prev_track", "{Media_Prev}",
)

OnError((e, *) => Fail(e.Message))
DllCall("SetThreadDpiAwarenessContext", "Ptr", -4, "Ptr")
CoordMode("Mouse", "Screen")
action := A_Args.Length ? A_Args[1] : ""
switch action {
    case "click", "dclick":
        if A_Args.Length != 3
            Fail("usage: input.ahk click|dclick <x> <y>")
        Click(Integer(A_Args[2]), Integer(A_Args[3]), action = "dclick" ? 2 : 1)
    case "scroll":
        if A_Args.Length != 5 || !(A_Args[4] = "up" || A_Args[4] = "down")
            Fail("usage: input.ahk scroll <x> <y> up|down <notches>")
        Click(Integer(A_Args[2]), Integer(A_Args[3]), A_Args[4] = "up" ? "WheelUp" : "WheelDown", Min(20, Integer(A_Args[5])))
    case "key":
        if A_Args.Length != 2 || !KEYS.Has(StrLower(A_Args[2]))
            Fail("allowed keys: f t m k j l c space esc left right up down pgup pgdn home end f5 f11 tab_next tab_prev back forward play_pause next_track prev_track")
        Send(KEYS[StrLower(A_Args[2])])
    default:
        Fail("usage: input.ahk click|dclick|scroll|key ...")
}
