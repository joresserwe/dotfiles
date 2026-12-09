param(
  [Parameter(Position = 0)][ValidateSet('install', 'uninstall')][string]$Action = 'install',
  [switch]$Purge
)
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

$task = 'dotfiles-guard'
$state = Join-Path $env:LOCALAPPDATA 'guard'
$setupFile = Join-Path $state 'setup.json'
$analyzer = Join-Path $PSScriptRoot 'windows.py'
$sysmonConfig = Join-Path $PSScriptRoot 'sysmon.xml'
$sysmonPackage = 'Microsoft.Sysinternals.Sysmon'
$pythonVersion = '3.13'
$asrRules = [ordered]@{
  '9e6c4e1f-7d60-472f-ba1a-a39ef669e4b2' = 'credential theft from LSASS'
  'e6db77e5-3df2-4cf1-b95a-636979351e5b' = 'persistence through WMI event subscriptions'
  '56a863a9-875e-4185-98a7-b882c64b5ce5' = 'exploited vulnerable signed drivers'
  'b2b3f03d-6a65-4f7b-a9c7-1c7ef74a9ba4' = 'untrusted and unsigned programs run from USB'
  'be9ba2d9-53ea-4cdc-84e5-9b1eeee46550' = 'executable content from email and webmail'
}

$identity = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $identity.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  'guard: needs an elevated terminal'
  exit 1
}

function Invoke-Quiet([string]$Exe, [string[]]$Arguments) {
  $ErrorActionPreference = 'Continue'
  & $Exe @Arguments *> $null
  $LASTEXITCODE
}

function Read-Setup {
  $setup = @{ sysmon = ''; config = ''; asr = @(); python = '' }
  if (Test-Path -LiteralPath $setupFile) {
    $saved = Get-Content -LiteralPath $setupFile -Raw | ConvertFrom-Json
    foreach ($key in @($setup.Keys)) {
      if ($null -ne $saved.$key) { $setup[$key] = $saved.$key }
    }
  }
  $setup
}

function Write-Setup($setup) {
  New-Item -ItemType Directory -Force -Path $state | Out-Null
  [IO.File]::WriteAllText($setupFile, ($setup | ConvertTo-Json))
}

function Find-Sysmon {
  foreach ($name in 'sysmon.exe', 'Sysmon64.exe') {
    $found = Get-Command $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { return $found.Source }
    foreach ($links in "$env:LOCALAPPDATA\Microsoft\WinGet\Links", "$env:ProgramFiles\WinGet\Links") {
      $path = Join-Path $links $name
      if (Test-Path -LiteralPath $path) { return $path }
    }
  }
}

function Get-SysmonService {
  Get-Service -Name Sysmon, Sysmon64 -ErrorAction SilentlyContinue | Select-Object -First 1
}

function Stop-Analyzer {
  Stop-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue
  Get-CimInstance Win32_Process -Filter "Name LIKE 'python%'" |
    Where-Object { $_.CommandLine -like '*guard\winos\windows.py*watch*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}

function Install-Guard {
  $setup = Read-Setup

  if (-not (Get-SysmonService) -and -not (Find-Sysmon)) {
    if (Get-WindowsOptionalFeature -Online -FeatureName Sysmon -ErrorAction SilentlyContinue) {
      Enable-WindowsOptionalFeature -Online -FeatureName Sysmon -All -NoRestart | Out-Null
      $setup.sysmon = 'feature'
    } else {
      Invoke-Quiet 'winget.exe' @('install', '--id', $sysmonPackage, '--exact', '--silent', '--disable-interactivity',
        '--accept-package-agreements', '--accept-source-agreements') | Out-Null
      $setup.sysmon = 'winget'
    }
    Write-Setup $setup
  }
  $sysmon = Find-Sysmon
  if (-not $sysmon) { throw 'Sysmon is not available (neither the Windows feature nor the winget package installed)' }
  $digest = (Get-FileHash -LiteralPath $sysmonConfig -Algorithm SHA256).Hash
  if (-not (Get-SysmonService)) {
    if ((Invoke-Quiet $sysmon @('-accepteula', '-i', $sysmonConfig)) -ne 0) { throw 'sysmon -i failed' }
    'guard: Sysmon service installed'
  } elseif ($setup.config -ne $digest) {
    if ((Invoke-Quiet $sysmon @('-accepteula', '-c', $sysmonConfig)) -ne 0) { throw 'sysmon -c failed' }
    'guard: Sysmon configuration applied'
  }
  $setup.config = $digest
  Write-Setup $setup

  $active = @((Get-MpPreference).AttackSurfaceReductionRules_Ids)
  foreach ($id in $asrRules.Keys) {
    if ($active -contains $id) { continue }
    try {
      Add-MpPreference -AttackSurfaceReductionRules_Ids $id -AttackSurfaceReductionRules_Actions Enabled
      $setup.asr = @($setup.asr) + $id
      "guard: Defender now blocks $($asrRules[$id])"
    } catch {
      "guard: Defender rule not set ($($asrRules[$id])): $($_.Exception.Message)"
    }
  }
  Write-Setup $setup

  $uv = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\uv.exe'
  if (-not (Test-Path -LiteralPath $uv)) { $uv = (Get-Command uv.exe -ErrorAction SilentlyContinue).Source }
  if (-not $uv) { throw 'uv is missing (winget install astral-sh.uv)' }
  Invoke-Quiet $uv @('python', 'install', $pythonVersion) | Out-Null
  $python = & $uv python find --managed-python $pythonVersion | Select-Object -First 1
  if (-not $python -or -not (Test-Path -LiteralPath $python)) { throw "uv could not provide Python $pythonVersion" }
  $setup.python = "$python"
  Write-Setup $setup

  Stop-Analyzer
  if (-not (Test-Path -LiteralPath (Join-Path $state 'canary.json'))) {
    & $python -I -B $analyzer init
  }

  $pythonw = Join-Path (Split-Path $python) 'pythonw.exe'
  $act = New-ScheduledTaskAction -Execute $pythonw -Argument "-I -B `"$analyzer`" watch"
  $trg = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
  $trg.Repetition = (New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 10) -RepetitionDuration (New-TimeSpan -Days 3650)).Repetition
  $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero)
  $prn = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Highest
  Register-ScheduledTask -TaskName $task -Action $act -Trigger $trg -Settings $set -Principal $prn -Force | Out-Null
  Start-ScheduledTask -TaskName $task
  'guard: ready'
}

function Uninstall-Guard {
  $setup = Read-Setup
  Stop-Analyzer
  Unregister-ScheduledTask -TaskName $task -Confirm:$false -ErrorAction SilentlyContinue
  Get-NetFirewallRule -DisplayName 'dotfiles-guard-block-*' -ErrorAction SilentlyContinue | Remove-NetFirewallRule

  foreach ($id in @($setup.asr)) {
    Remove-MpPreference -AttackSurfaceReductionRules_Ids $id -ErrorAction SilentlyContinue
  }
  if ($setup.sysmon) {
    $sysmon = Find-Sysmon
    if ($sysmon -and (Get-SysmonService)) { Invoke-Quiet $sysmon @('-u') | Out-Null }
    if ($setup.sysmon -eq 'feature') {
      Disable-WindowsOptionalFeature -Online -FeatureName Sysmon -NoRestart | Out-Null
    } else {
      Invoke-Quiet 'winget.exe' @('uninstall', '--id', $sysmonPackage, '--exact', '--silent', '--disable-interactivity') | Out-Null
    }
  }
  foreach ($name in 'setup.json', 'firewall.json', 'heartbeat', 'bookmark-sysmon.xml', 'mirror-tree.json') {
    Remove-Item -LiteralPath (Join-Path $state $name) -Force -ErrorAction SilentlyContinue
  }
  if ($Purge) {
    Remove-Item -LiteralPath $state -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath (Join-Path $env:USERPROFILE 'aaa-records') -Recurse -Force -ErrorAction SilentlyContinue
  }
  'guard: removed'
}

try {
  if ($Action -eq 'install') { Install-Guard } else { Uninstall-Guard }
} catch {
  "guard: $($_.Exception.Message)"
  exit 1
}
