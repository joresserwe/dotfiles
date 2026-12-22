$ErrorActionPreference = 'Stop'
$ahk = Join-Path $env:ProgramFiles 'AutoHotkey\v2\AutoHotkey64.exe'
$source = Get-Content -Raw -Encoding UTF8 "$PSScriptRoot\winkey.ahk"

$setup = @'
#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon
OnError((err, *) => (FileAppend(err.Message " (line " err.Line ")`n", "**"), ExitApp(1)))

global isRemoteSession := false, isRustDeskInbound := false
global hyper := {held: false, mac: false, stale: false}
global macMods := {optionHeld: false, optionStale: false, commandHeld: false, commandStale: false, lAltCarryover: false}
global sessionMods := {ctrlHeld: false, shiftHeld: false, vmWinCtrl: 0, f13Held: false, f13Stale: false, lastFocusTick: 0, rehookTick: 0}
global sessForward := false, fgIsSession := false

sent := []
SendEvent(keys) => sent.Push(keys)
DbgLog(*) => 0
AsyncKeyDown(vk) => (vk = 0xA4 || vk = 0x7C)
F13HeldAcrossRehook() => false
PhysicalOrAsyncDown(key, vk) => AsyncKeyDown(vk)
ReleaseTilonWin(*) => 0
'@

$test = @'
isRemoteSession := false, isRustDeskInbound := true
ReleaseStuckLAlt()
ReleaseStuckLAlt(true)
ReleaseStuckF13()
ReleaseStuckF13(true)
RecoverStuckModifiers()
if sent.Length != 0
    throw Error("Inbound RustDesk must skip stuck-key releases, got " sent.Length)

if KeyboardInputMissed(0, 60000, 60000)
    throw Error("Injected RustDesk input must not count as missed keyboard input")

isRemoteSession := true, isRustDeskInbound := false
ReleaseStuckLAlt()
ReleaseStuckF13()
RecoverStuckModifiers()
if sent.Length != 0
    throw Error("RDP/Tilon remote session must skip stuck-key releases, got " sent.Length)

isRemoteSession := false, isRustDeskInbound := false
if !KeyboardInputMissed(0, 5000, 5000)
    throw Error("Missed local keyboard input not detected")
if KeyboardInputMissed(0, 5000, 0)
    throw Error("Mouse movement counted as missed keyboard input")
if KeyboardInputMissed(100, 120, 5000)
    throw Error("Seen keyboard input counted as missed")
RecoverStuckModifiers()
if sent.Length != 2 || sent[1] != "{Blind}{F13 up}" || sent[2] != "{Blind}{LAlt up}"
    throw Error("Local stuck-key recovery broken: len=" sent.Length)

ExitApp(0)
'@

$code = @(
    $setup
    foreach ($name in 'RemoteInputActive','KeyboardInputMissed','StaleExpired','ModifierDown','ReleaseStuckF13','ReleaseStuckLAlt','RecoverStuckModifiers') {
        $function = [regex]::Match($source, "(?ms)^${name}\([^\r\n]*?\) (?:=> [^\r\n]*|\{.*?^\})")
        if (!$function.Success) { throw "Missing function $name" }
        $function.Value
    }
    $test
)
($code -join "`n") | & $ahk /ErrorStdOut=UTF-8 '*' | Out-Host
if ($LASTEXITCODE -ne 0) { throw "Remote modifier test failed ($LASTEXITCODE)" }
