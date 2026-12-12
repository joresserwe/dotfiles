#Requires AutoHotkey v2.0
#NoTrayIcon

; SC_MONITORPOWER that lands while the launching key is still down is undone by its key-up event.
Sleep(700)
discard := 0
DllCall("user32\SendMessageTimeoutW", "Ptr", 0xFFFF, "UInt", 0x0112, "Ptr", 0xF170, "Ptr", 2, "UInt", 0x0002, "UInt", 2000, "UPtr*", &discard, "Ptr")
