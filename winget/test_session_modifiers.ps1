$ErrorActionPreference = 'Stop'
$ahk = Join-Path $env:ProgramFiles 'AutoHotkey\v2\AutoHotkey64.exe'
$source = Get-Content -Raw -Encoding UTF8 "$PSScriptRoot\winkey.ahk"
$handlers = [regex]::Match($source, '(?ms)^#HotIf [^\r\n]+\r?\n~\*LCtrl::.*?(?=^SessionModifierDown\()')
if (!$handlers.Success) { throw 'Session modifier hotkeys not found' }

$test = @'
#Requires AutoHotkey v2.0
#NoTrayIcon
#SingleInstance Off
OnError((err, *) => (FileAppend(err.Message "`n", "**"), ExitApp(1)))
sessionMods := {ctrlHeld: false, shiftHeld: false}
DetectHiddenWindows(true)
Critical("Off")

; WM_HOTKEY uses zero-based declaration order. Dispatch locally so the
; real #HotIf conditions run without sending keys to the active desktop.
Dispatch(id) {
    PostMessage(0x0312, id, 0, , A_ScriptHwnd)
    Sleep(-1)
}

for i, key in ["LCtrl", "RCtrl", "LShift", "RShift"] {
    held := i <= 2 ? "ctrlHeld" : "shiftHeld"
    fgIsSession := false
    Dispatch(i - 1)
    if sessionMods.%held%
        throw Error(key " tracked outside a session")
    fgIsSession := true
    loop 2 {
        Dispatch(i - 1)
        if A_ThisHotkey != "~*" key || !sessionMods.%held%
            throw Error(key " down not tracked")
        loop 100 {
            Dispatch(i - 1)
            if A_PriorHotkey = "~*" key
                throw Error(key " repeat reactivated the hotkey")
        }
        Dispatch(i - 1 + 4)
        if A_ThisHotkey != "~*" key " up" || sessionMods.%held%
            throw Error(key " up did not clear state")
    }
}
Dispatch(0)
Dispatch(2)
if !sessionMods.ctrlHeld || !sessionMods.shiftHeld
    throw Error("Ctrl+Shift must be tracked together")
Dispatch(4)
if sessionMods.ctrlHeld || !sessionMods.shiftHeld
    throw Error("Releasing Ctrl must preserve Shift")
fgIsSession := false
Dispatch(6)
if sessionMods.shiftHeld
    throw Error("Shift release lost after leaving session")
ExitApp(0)
'@
# PowerShell only waits for the GUI executable when its output is piped.
($test + "`n" + $handlers.Value) | & $ahk /ErrorStdOut=UTF-8 '*' | Out-Host
if ($LASTEXITCODE -ne 0) { throw "Session modifier test failed ($LASTEXITCODE)" }
