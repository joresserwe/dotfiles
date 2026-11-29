$ErrorActionPreference = 'Continue'

$mutex = New-Object System.Threading.Mutex($false, 'Local\dotfiles-telegram-bot')
if (-not $mutex.WaitOne(0)) { exit 0 }

$uv = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\uv.exe'
if (-not (Test-Path -LiteralPath $uv)) { $uv = (Get-Command uv.exe -ErrorAction SilentlyContinue).Source }
$dir = Join-Path $env:LOCALAPPDATA 'telegram-bot'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$log = Join-Path $dir 'launch.log'
$bot = Join-Path $PSScriptRoot 'bot.py'

$backoff = 5
while ($true) {
  $started = Get-Date
  "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') start" | Add-Content $log
  & $uv run --quiet --script $bot 2>&1 | Select-Object -Last 40 | Add-Content $log
  $rc = $LASTEXITCODE
  "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') exit $rc" | Add-Content $log
  if ($rc -eq 3) { break }
  if (((Get-Date) - $started).TotalMinutes -gt 10) { $backoff = 5 } else { $backoff = [Math]::Min($backoff * 2, 300) }
  Start-Sleep -Seconds $backoff
}
