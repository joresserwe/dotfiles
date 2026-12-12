#Requires AutoHotkey v2.0
#NoTrayIcon

action := A_Args.Length >= 1 ? A_Args[1] : "Toggle"
subKey := "Software\Microsoft\Windows\CurrentVersion\CloudStore\Store\DefaultAccount\Current\default$windows.data.bluelightreduction.bluelightreductionstate\windows.data.bluelightreduction.bluelightreductionstate"

hKey := 0
if DllCall("advapi32\RegOpenKeyExW", "Ptr", -0x7FFFFFFF, "Str", subKey, "UInt", 0, "UInt", 0x0003, "Ptr*", &hKey) != 0
    ExitApp(1)

regType := 0, cb := 0
if DllCall("advapi32\RegQueryValueExW", "Ptr", hKey, "Str", "Data", "Ptr", 0, "UInt*", &regType, "Ptr", 0, "UInt*", &cb) != 0 || regType != 3 || cb < 41 {
    DllCall("advapi32\RegCloseKey", "Ptr", hKey)
    ExitApp(1)
}

data := Buffer(cb, 0)
if DllCall("advapi32\RegQueryValueExW", "Ptr", hKey, "Str", "Data", "Ptr", 0, "UInt*", &regType, "Ptr", data, "UInt*", &cb) != 0 {
    DllCall("advapi32\RegCloseKey", "Ptr", hKey)
    ExitApp(1)
}

enabled := NumGet(data, 18, "UChar") = 0x15
if enabled && cb < 43 {
    DllCall("advapi32\RegCloseKey", "Ptr", hKey)
    ExitApp(1)
}

target := (action = "On") ? true : (action = "Off") ? false : !enabled
if target = enabled {
    DllCall("advapi32\RegCloseKey", "Ptr", hKey)
    ExitApp(0)
}

if target {
    out := Buffer(43, 0)
    DllCall("ntdll\RtlMoveMemory", "Ptr", out.Ptr, "Ptr", data.Ptr, "UPtr", 22)
    DllCall("ntdll\RtlMoveMemory", "Ptr", out.Ptr + 25, "Ptr", data.Ptr + 23, "UPtr", 18)
    NumPut("UChar", 0x15, out, 18)
    NumPut("UChar", 0x10, out, 23)
} else {
    out := Buffer(41, 0)
    DllCall("ntdll\RtlMoveMemory", "Ptr", out.Ptr, "Ptr", data.Ptr, "UPtr", 22)
    DllCall("ntdll\RtlMoveMemory", "Ptr", out.Ptr + 23, "Ptr", data.Ptr + 25, "UPtr", 18)
    NumPut("UChar", 0x13, out, 18)
}

; CloudStore ignores the blob unless its timestamp region (bytes 10-14) advances.
loop 5 {
    idx := 9 + A_Index
    b := NumGet(out, idx, "UChar")
    if b != 0xFF {
        NumPut("UChar", b + 1, out, idx)
        break
    }
}

rc := DllCall("advapi32\RegSetValueExW", "Ptr", hKey, "Str", "Data", "UInt", 0, "UInt", 3, "Ptr", out, "UInt", out.Size)
DllCall("advapi32\RegCloseKey", "Ptr", hKey)
ExitApp(rc = 0 ? 0 : 1)
