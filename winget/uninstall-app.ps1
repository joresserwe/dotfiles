param(
  [string]$Tasks = '',
  [string]$KillCommandLine = '',
  [string]$KillName = '',
  [string]$Packages = '',
  [string]$Remove = ''
)
$ErrorActionPreference = 'Continue'
$failed = $false

function Split-List([string]$s) { @($s -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }

foreach ($t in Split-List $Tasks) {
  if (Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $t -Confirm:$false -ErrorAction SilentlyContinue
    if (Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue) { "task NOT removed: $t"; $failed = $true } else { "task removed: $t" }
  }
}

if ($KillCommandLine) {
  Get-CimInstance Win32_Process |
    Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match $KillCommandLine } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue; "stopped: $($_.Name) $($_.ProcessId)" }
}
foreach ($n in Split-List $KillName) {
  Get-Process -Name $n -ErrorAction SilentlyContinue | ForEach-Object { Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue; "stopped: $n $($_.Id)" }
}

function Test-Installed([string]$id) {
  winget list --id $id --exact --accept-source-agreements --disable-interactivity *> $null
  $LASTEXITCODE -eq 0
}

foreach ($id in Split-List $Packages) {
  if (-not (Test-Installed $id)) { continue }
  winget uninstall --id $id --exact --silent --disable-interactivity --accept-source-agreements *> $null
  if (Test-Installed $id) {
    $task = 'dotfiles-winget-uninstall'
    $winget = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe'
    $act = New-ScheduledTaskAction -Execute $winget -Argument "uninstall --id $id --exact --silent --disable-interactivity --accept-source-agreements"
    $prn = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Limited
    Register-ScheduledTask -TaskName $task -Action $act -Principal $prn -Force | Out-Null
    Start-ScheduledTask -TaskName $task
    Start-Sleep -Seconds 2
    for ($i = 0; $i -lt 180 -and (Get-ScheduledTask -TaskName $task).State -eq 'Running'; $i++) { Start-Sleep -Seconds 1 }
    Unregister-ScheduledTask -TaskName $task -Confirm:$false
  }
  if (Test-Installed $id) { "winget NOT removed: $id"; $failed = $true } else { "winget removed: $id" }
}

foreach ($p in Split-List $Remove) {
  $full = [Environment]::ExpandEnvironmentVariables($p)
  if (Test-Path -LiteralPath $full) {
    Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $full) { "NOT removed: $full"; $failed = $true } else { "removed: $full" }
  }
}

if ($failed) { exit 1 }
