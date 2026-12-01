#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon

Fail(msg) {
    FileAppend(msg "`n", "**", "UTF-8-RAW")
    ExitApp(2)
}

arg := A_Args.Length ? StrLower(Trim(A_Args[1])) : "get"
try {
    switch arg {
        case "get":
        case "mute": SoundSetMute(1)
        case "unmute": SoundSetMute(0)
        case "toggle": SoundSetMute(-1)
        default:
            if !RegExMatch(arg, "^([+-]?)(\d{1,3})$", &m)
                Fail("usage: volume.ahk [get | 0-100 | +N | -N | mute | unmute | toggle]")
            if m[1]
                SoundSetVolume(m[1] Min(100, Integer(m[2])))
            else
                SoundSetVolume(Min(100, Integer(m[2])))
            if m[1] = "+" || (!m[1] && m[2] > 0)
                SoundSetMute(0)
    }
    FileAppend(Format("{} {} {}`n", Round(SoundGetVolume()), SoundGetMute(), SoundGetName()), "*", "UTF-8-RAW")
} catch Error as e {
    Fail("no playback device: " e.Message)
}
