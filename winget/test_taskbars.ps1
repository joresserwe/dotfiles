$ErrorActionPreference = 'Stop'
$ahk = Join-Path $env:ProgramFiles 'AutoHotkey\v2\AutoHotkey64.exe'
$source = Get-Content -Raw -Encoding UTF8 "$PSScriptRoot\winkey.ahk"

$policy = Get-Item 'HKCU:\SOFTWARE\Policies\Microsoft\Windows\Explorer' -ErrorAction SilentlyContinue
if (!$policy -or $policy.GetValue('TaskbarNoMultimon') -ne 1 -or $policy.GetValueKind('TaskbarNoMultimon') -ne 'DWord') {
  throw 'Expected TaskbarNoMultimon (DWORD 1) for the current user'
}

function Get-ShellCode([string]$pattern) {
  $match = [regex]::Match($source, "(?ms)$pattern")
  if (!$match.Success) { throw "Missing shell handler: $pattern" }
  $match.Value
}

$setup = @'
#Requires AutoHotkey v2.0
#NoTrayIcon
#SingleInstance Off
OnError((err, *) => (FileAppend(err.Message "`n", "**"), ExitApp(1)))
DetectHiddenWindows(true)
primary := WinExist("ahk_class Shell_TrayWnd ahk_exe explorer.exe")
if !primary
    throw Error("An active Explorer shell is required")
if WinExist("ahk_class Shell_SecondaryTrayWnd ahk_exe explorer.exe")
    throw Error("Explorer still has a secondary taskbar, even with hidden windows included")
owner := WinGetPID(primary)
'@

$checks = @'
CheckTaskbars() {
    if taskbarExplorerPid != owner
        throw Error("Expected Explorer PID " owner ", got " taskbarExplorerPid)
    for cls in ["Shell_TrayWnd", "Shell_SecondaryTrayWnd"] {
        for hwnd in WinGetList("ahk_class " cls) {
            if taskbarHwnds.Has(hwnd) != (WinGetPID(hwnd) = owner)
                throw Error("Wrong taskbar selection for " cls " in " WinGetProcessName(hwnd))
        }
    }
}

CheckTaskbars()
taskbarHwnds.Clear()
for cls in ["Shell_TrayWnd", "Shell_SecondaryTrayWnd"] {
    for hwnd in WinGetList("ahk_class " cls)
        TaskbarShowHook(0, 0x8002, hwnd, 0, 0, 0, 0)
}
CheckTaskbars()
; Discard the handles to simulate Explorer replacing them without changing the desktop.
for signal in [[0x007E, 32], [0x001A, 0x2F], [0x02B1, 8], [0x02B1, 1]] {
    SetTimer(HideShellTaskbars, 0)
    taskbarHwnds.Clear()
    ; WM_SETTINGCHANGE requires synchronous delivery even with a null lParam.
    SendMessage(signal[1], signal[2], 0, , A_ScriptHwnd)
    loop 40 {
        Sleep(50)
        if taskbarHwnds.Has(primary)
            break
    }
    if !taskbarHwnds.Has(primary)
        throw Error(Format("Taskbars not refreshed after 0x{:X} ({})", signal[1], signal[2]))
    CheckTaskbars()
}
abd := Buffer(A_PtrSize = 8 ? 48 : 36, 0)
NumPut("UInt", abd.Size, abd)
if !(DllCall("shell32\SHAppBarMessage", "UInt", 4, "Ptr", abd, "UPtr") & 1)
    throw Error("Explorer auto-hide is off")
for hwnd in taskbarHwnds
    if DllCall("IsWindowVisible", "Ptr", hwnd)
        throw Error("Visible Explorer taskbar: " hwnd)
ExitApp(0)
'@

$code = @(
  $setup
  Get-ShellCode '^HideDesktopIcons\(\) \{.*?(?=^OnMessage\(DllCall\("RegisterWindowMessage")'
  Get-ShellCode '^TaskbarShowHook\(.*?^\}'
  Get-ShellCode '^OnMessage\(0x02B1, SessionChanged\).*?^ReviveZebar\(\) \{.*?^\}'
  $checks
)
($code -join "`n") | & $ahk /ErrorStdOut=UTF-8 '*' | Out-Host
if ($LASTEXITCODE -ne 0) { throw "Taskbar test failed ($LASTEXITCODE)" }
