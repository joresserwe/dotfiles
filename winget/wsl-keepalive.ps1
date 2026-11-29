param([string]$Distro = 'Ubuntu')
$ErrorActionPreference = 'Continue'

$mutex = New-Object System.Threading.Mutex($false, 'Local\dotfiles-wsl-keepalive')
if (-not $mutex.WaitOne(0)) { exit 0 }

$pause = Join-Path $env:TEMP 'wsl-keepalive.pause'
$log = Join-Path $env:TEMP 'wsl-keepalive.log'
function Write-Log([string]$m) {
  "{0:yyyy-MM-dd HH:mm:ss} {1}" -f (Get-Date), $m | Add-Content -Path $log
}

while ($true) {
  if ((Test-Path -LiteralPath $pause) -and (Get-Item -LiteralPath $pause).LastWriteTime -gt (Get-Date).AddMinutes(-75)) {
    Start-Sleep -Seconds 30
    continue
  }
  Write-Log "start $Distro"
  & wsl.exe -d $Distro --exec sleep infinity
  Write-Log "exit $LASTEXITCODE"
  Start-Sleep -Seconds 30
}
