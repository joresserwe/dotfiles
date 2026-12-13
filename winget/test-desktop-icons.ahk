#Requires AutoHotkey v2.0
#NoTrayIcon
OnError((err, *) => (FileAppend(err.Message "`n", "**"), ExitApp(1)))
DetectHiddenWindows(true)
SetTitleMatchMode(2)
target := WinExist("\winget\winkey.ahk - AutoHotkey ahk_class AutoHotkey")
if !target
    throw Error("Start winkey.ahk before running this test")

advanced := "HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
if RegRead(advanced, "HideIcons", 0) != 1
    throw Error("Desktop icons must be hidden at startup")

for signal in [[0x007E, 32], [0x02B1, 0x8], [0x02B1, 0x1]] {
    try {
        RegWrite(0, "REG_DWORD", advanced, "HideIcons")
        PostMessage(signal[1], signal[2], 0, , target)
        restored := WaitForHiddenSetting()
    } catch as err {
        FileAppend(err.Message "`n", "**")
        restored := false
    } finally {
        RegWrite(1, "REG_DWORD", advanced, "HideIcons")
    }
    if !restored {
        FileAppend(Format("HideIcons was not restored after 0x{:X} ({})`n", signal[1], signal[2]), "**")
        ExitApp(1)
    }
}
ExitApp(0)

WaitForHiddenSetting() {
    loop 40 {
        Sleep(50)
        if RegRead(advanced, "HideIcons", 0) = 1
            return true
    }
    return false
}
