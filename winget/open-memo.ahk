#Requires AutoHotkey v2.0
#NoTrayIcon

b64 := ""
if A_Args.Length >= 1 && A_Args[1] != "" {
    target := A_Args[1]
    if !FileExist(target) || DirExist(target)
        ExitApp(1)
    u8 := Buffer(StrPut(target, "UTF-8"))
    cb := StrPut(target, u8, "UTF-8") - 1
    cch := 0
    DllCall("crypt32\CryptBinaryToStringW", "Ptr", u8, "UInt", cb, "UInt", 0x40000001, "Ptr", 0, "UInt*", &cch)
    b64Buf := Buffer(cch * 2)
    DllCall("crypt32\CryptBinaryToStringW", "Ptr", u8, "UInt", cb, "UInt", 0x40000001, "Ptr", b64Buf, "UInt*", &cch)
    b64 := Trim(StrGet(b64Buf, "UTF-16"))
}

wslExe := EnvGet("SystemRoot") "\System32\wsl.exe"
argSuffix := b64 != "" ? " " b64 : ""
tmpOut := A_Temp "\open-memo-" DllCall("GetCurrentProcessId", "UInt") ".out"
rc := RunWait(A_ComSpec ' /c ""' wslExe '" -d Ubuntu --cd ~ -e .local/bin/memo-target' argSuffix ' > "' tmpOut '" 2>nul"', , "Hide")
where := ""
try {
    if FileExist(tmpOut) {
        where := Trim(FileRead(tmpOut, "UTF-8"))
        FileDelete(tmpOut)
    }
}

if rc = 0 {
    title := (where = "tmux") ? "Terminal" : "memo-pad"
    ComObject("WScript.Shell").AppActivate(title)
    ExitApp(0)
}

wtExe := EnvGet("LOCALAPPDATA") "\Microsoft\WindowsApps\wt.exe"
Run('"' wtExe '" -w new -f nt -p Ubuntu --title memo-pad --suppressApplicationTitle --colorScheme "Catppuccin Mocha" "' wslExe '" -d Ubuntu --cd ~ -e .local/bin/memo-target --start' argSuffix)
