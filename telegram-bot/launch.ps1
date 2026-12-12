param([switch]$Prepare)
$ErrorActionPreference = 'Continue'

$uv = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\uv.exe'
if (-not (Test-Path -LiteralPath $uv)) { $uv = (Get-Command uv.exe -ErrorAction SilentlyContinue).Source }
$dir = Join-Path $env:LOCALAPPDATA 'telegram-bot'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$bot = Join-Path $PSScriptRoot 'bot.py'
$pywFile = Join-Path $dir 'pythonw.txt'
$runnerVbs = Join-Path $dir 'run.vbs'

if ($uv -and (Test-Path -LiteralPath $uv)) {
  $resolved = (& $uv run --quiet --script $bot --print-pythonw 2>$null | Select-Object -Last 1)
  if ($resolved) {
    $resolved = "$resolved".Trim()
    if (Test-Path -LiteralPath $resolved) {
      [IO.File]::WriteAllText($pywFile, $resolved, (New-Object System.Text.UTF8Encoding($false)))
    }
  }
}

$vbsContent = @'
Option Explicit

Dim shell, fso, localDir, dotfilesDir, pywFile, logPath, botPath, launchPs1, backoff, startedAt, pyw, rc
Set shell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")

localDir = fso.BuildPath(shell.ExpandEnvironmentStrings("%LOCALAPPDATA%"), "telegram-bot")
dotfilesDir = shell.ExpandEnvironmentStrings("%DOTFILES_WIN%")
If dotfilesDir = "%DOTFILES_WIN%" Or dotfilesDir = "" Then
  dotfilesDir = fso.BuildPath(shell.ExpandEnvironmentStrings("%USERPROFILE%"), ".dotfiles")
End If
pywFile = fso.BuildPath(localDir, "pythonw.txt")
logPath = fso.BuildPath(localDir, "launch.log")
botPath = fso.BuildPath(dotfilesDir, "telegram-bot\bot.py")
launchPs1 = fso.BuildPath(dotfilesDir, "telegram-bot\launch.ps1")

Sub WriteLog(msg)
  On Error Resume Next
  Dim dt, ts, stream
  dt = Now
  ts = Year(dt) & "-" & Right("0" & Month(dt), 2) & "-" & Right("0" & Day(dt), 2) & " " & _
       Right("0" & Hour(dt), 2) & ":" & Right("0" & Minute(dt), 2) & ":" & Right("0" & Second(dt), 2)
  Set stream = fso.OpenTextFile(logPath, 8, True)
  If Err.Number = 0 Then
    stream.WriteLine ts & " " & msg
    stream.Close
  End If
  Err.Clear
End Sub

Function ReadPyw()
  On Error Resume Next
  ReadPyw = ""
  If fso.FileExists(pywFile) Then
    Dim s
    Set s = fso.OpenTextFile(pywFile, 1, False)
    If Err.Number = 0 Then
      ReadPyw = Trim(Replace(Replace(s.ReadAll(), vbCr, ""), vbLf, ""))
      s.Close
    End If
    Err.Clear
  End If
End Function

backoff = 5
Do
  pyw = ReadPyw()
  If pyw = "" Or Not fso.FileExists(pyw) Then
    On Error Resume Next
    shell.Run "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File """ & launchPs1 & """ -Prepare", 0, True
    Err.Clear
    On Error GoTo 0
    pyw = ReadPyw()
  End If
  If pyw = "" Or Not fso.FileExists(pyw) Then
    WriteLog "prepare failed"
    WScript.Sleep backoff * 1000
    backoff = backoff * 2
    If backoff > 300 Then backoff = 300
  Else
    startedAt = Now
    WriteLog "start"
    On Error Resume Next
    rc = shell.Run("""" & pyw & """ -B """ & botPath & """", 0, True)
    If Err.Number <> 0 Then
      rc = -1
      Err.Clear
    End If
    On Error GoTo 0
    WriteLog "exit " & rc
    If rc = 3 Then Exit Do
    If DateDiff("s", startedAt, Now) > 600 Then
      backoff = 5
    Else
      backoff = backoff * 2
      If backoff > 300 Then backoff = 300
    End If
    WScript.Sleep backoff * 1000
  End If
Loop
'@

if (-not (Test-Path -LiteralPath $runnerVbs) -or ([IO.File]::ReadAllText($runnerVbs) -ne $vbsContent)) {
  [IO.File]::WriteAllText($runnerVbs, $vbsContent, [Text.Encoding]::ASCII)
}

if ($Prepare) { exit 0 }

if (Get-ScheduledTask -TaskName 'telegram-bot' -ErrorAction SilentlyContinue) {
  Start-ScheduledTask -TaskName 'telegram-bot' -ErrorAction SilentlyContinue
} else {
  Start-Process -FilePath 'wscript.exe' -ArgumentList @('//B', $runnerVbs) -WindowStyle Hidden
}
