$ErrorActionPreference = 'Stop'
$ahk = Join-Path $env:ProgramFiles 'AutoHotkey\v2\AutoHotkey64.exe'
$source = Get-Content -Raw -Encoding UTF8 "$PSScriptRoot\winkey.ahk"

function Get-WinkeyCode([string]$pattern) {
  $match = [regex]::Match($source, "(?ms)$pattern")
  if (!$match.Success) { throw "Missing winkey block: $pattern" }
  $match.Value
}

$handlers = Get-WinkeyCode '^#HotIf [^\r\n]+\r?\n~\*LCtrl::.*?(?=^SessionModifierDown\()'
$helpers = @(
  Get-WinkeyCode '^RemoteInputActive\(\) => [^\r\n]+'
  Get-WinkeyCode '^TrackedF13\(\) =>.*?^StaleExpired\(.*?^\}'
  Get-WinkeyCode '^ResolveRustDeskSession\(hwnd\) \{.*?^CheckMacRustDesk\(.*?^\}'
  Get-WinkeyCode '^AsyncKeyDown\(vk\) => [^\r\n]+'
  Get-WinkeyCode '^ReleaseStuckF13\(.*?^ReleaseStuckLAlt\(.*?^\}'
  Get-WinkeyCode '^RecoverStuckModifiers\(.*?^\}'
) -join "`n"

$test = @'
#Requires AutoHotkey v2.0
#NoTrayIcon
#SingleInstance Off
OnError((err, *) => (FileAppend(err.Message "`n", "**"), ExitApp(1)))
isRemoteSession := false
isRustDeskInbound := false
sessForward := false
hyper := {held: false, mac: false, stale: false}
macMods := {optionHeld: false, optionStale: false, commandHeld: false, commandStale: false, lAltCarryover: false}
sessionMods := {ctrlHeld: false, shiftHeld: false, vmWinCtrl: 0, f13Held: false, f13Stale: false, lastFocusTick: 0, rehookTick: 0}
DbgLog(*) => 0
ReleaseTilonWin(*) => 0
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

fgIsSession := true
sessionMods.f13Stale := true
sessionMods.rehookTick := 2000
RecoverStuckModifiers(1500, 5000)
if !sessionMods.f13Stale
    throw Error("f13Stale expired before idle threshold")
RecoverStuckModifiers(2500, 3500)
if !sessionMods.f13Stale
    throw Error("f13Stale expired before rehook cooldown")
RecoverStuckModifiers(2500, 4500)
if sessionMods.f13Stale
    throw Error("f13Stale did not expire after idle recovery")

isRemoteSession := true
sessionMods.ctrlHeld := true
sessionMods.f13Held := true
RecoverStuckModifiers(1500, 5000)
if !sessionMods.ctrlHeld || !sessionMods.f13Held
    throw Error("Remote session modifiers cleared before 2s idle")
RecoverStuckModifiers(2500, 5000)
if sessionMods.ctrlHeld || sessionMods.f13Held
    throw Error("Remote session modifiers stayed stuck after idle")
isRemoteSession := false

tmpPeers := A_Temp "\rustdesk-peers-" DllCall("GetCurrentProcessId")
DirCreate(tmpPeers)
win := Gui(, "123456 - Remote Desktop")
win.Show("Hide")
try {
    FileAppend("[info]`nplatform = 'Mac OS'`n", tmpPeers "\123456.toml", "UTF-8-RAW")
    if !CheckMacRustDesk(win.Hwnd, tmpPeers, 1000)
        throw Error("RustDesk title without @alias not detected as Mac")
    FileDelete(tmpPeers "\123456.toml")
    if !CheckMacRustDesk(win.Hwnd, tmpPeers, 4000)
        throw Error("Transient peer config read failure dropped Mac state")
    win.Title := "654321 - Remote Desktop"
    if CheckMacRustDesk(win.Hwnd, tmpPeers, 5000)
        throw Error("Peer change did not reset cached Mac state")
} finally {
    win.Destroy()
    try DirDelete(tmpPeers, true)
}

ExitApp(0)
'@
# PowerShell only waits for the GUI executable when its output is piped.
($test + "`n" + $helpers + "`n" + $handlers) | & $ahk /ErrorStdOut=UTF-8 '*' | Out-Host
if ($LASTEXITCODE -ne 0) { throw "Session modifier test failed ($LASTEXITCODE)" }
