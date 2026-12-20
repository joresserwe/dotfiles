$ErrorActionPreference = 'Stop'
$ahk = Join-Path $env:ProgramFiles 'AutoHotkey\v2\AutoHotkey64.exe'
$source = Get-Content -Raw -Encoding UTF8 "$PSScriptRoot\winkey.ahk"
$vmHandlers = [regex]::Match($source, '(?ms)^#HotIf fgIsVm && !vmRawF13 .*?(?=^#HotIf fgIsVm\r?$)')
if (!$vmHandlers.Success) { throw 'Tilon F13 handlers not found' }
if ($vmHandlers.Value -match 'Send(?:Event|Input)?\(.*\{LWin (down|up)\}') {
    throw 'Tilon F13 sends Win to the host keyboard'
}
$setup = @'
#Requires AutoHotkey v2.0
#Warn All, StdOut
#SingleInstance Off
#NoTrayIcon
OnError((err, *) => (FileAppend(err.Message " (line " err.Line ")`n", "**"), ExitApp(1)))
DetectHiddenWindows(true)
global isRemoteSession := false, isRustDeskInbound := false
'@

$test = @'
first := Gui(), second := Gui()
a := first.AddText(), b := second.AddText()
if RawF13(first.Hwnd) || RawF13(second.Hwnd)
    throw Error("Tilon must default to Win")
if !RawF13(first.Hwnd, true) || RawF13(second.Hwnd) || !RawF13(first.Hwnd)
    throw Error("Raw F13 leaked between Tilon sessions")
if RawF13(first.Hwnd, true) || RawF13(first.Hwnd)
    throw Error("Disabling raw F13 did not restore Win")

events := []
RecordKey(vk, flags, msg, hwnd) {
    if hwnd = a.Hwnd || hwnd = b.Hwnd {
        events.Push([hwnd, msg, vk, flags & 0xFFFFFFFF])
        return 0
    }
}
OnMessage(0x100, RecordKey)
OnMessage(0x101, RecordKey)
CheckEvents(expected*) {
    Sleep(-1)
    if events.Length != expected.Length
        throw Error("Expected " expected.Length " key events, got " events.Length)
    for i, event in expected
        for j, field in event
            if events[i][j] != field
                throw Error("Wrong key event " i ", field " j)
    events.Length := 0
}

TilonWinDown(a.Hwnd)
TilonWinDown(a.Hwnd)
TilonWinDown(b.Hwnd)
CheckEvents([a.Hwnd, 0x100, 0x5B, 0x015B0001])
if !TrackedF13()
    throw Error("Ctrl+F13 needs the held key")
ReleaseF13()
ReleaseF13()
CheckEvents([a.Hwnd, 0x101, 0x5B, 0xC15B0001])
if TrackedF13()
    throw Error("Win still held after F13 up")

TilonWinDown(b.Hwnd)
ReleaseSessionModifiers()
if !TrackedF13() || sessionMods.vmWinCtrl
    throw Error("Host shortcut must release Win and retain F13 until key-up")
ReleaseF13()
CheckEvents([b.Hwnd, 0x100, 0x5B, 0x015B0001],
    [b.Hwnd, 0x100, 0x11, 0x001D0001], [b.Hwnd, 0x101, 0x11, 0xC01D0001],
    [b.Hwnd, 0x101, 0x5B, 0xC15B0001])
TilonWinDown(a.Hwnd)
first.Destroy()
ReleaseF13()
if TrackedF13()
    throw Error("Closed Tilon window left Win held")
ExitApp(0)
'@

$code = @(
    $setup
    [regex]::Match($source, '(?ms)^global hyper := .*?^PhysicalOrAsyncDown\([^\r\n]+').Value
    $test
    foreach ($name in 'RawF13','TilonCtrlTap','TilonWinDown','ReleaseTilonWin','ReleaseF13',
            'ReleaseSessionModifiers','ReleaseMacModifiers','MacModWatch','StaleExpired','RemoteInputActive','DbgLog','MarkHotkey','AsyncKeyDown') {
        $function = [regex]::Match($source, "(?ms)^${name}\([^\r\n]*?\) (?:=> [^\r\n]*|\{.*?^\})")
        if (!$function.Success) { throw "Missing function $name" }
        $function.Value
    }
)
($code -join "`n") | & $ahk /ErrorStdOut=UTF-8 '*' | Out-Host
if ($LASTEXITCODE -ne 0) { throw "Tilon F13 test failed ($LASTEXITCODE)" }
