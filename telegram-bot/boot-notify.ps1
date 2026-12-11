param([Parameter(Mandatory = $true)][string]$Config)
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $Config)) { exit 0 }
$cfg = Get-Content -Raw -Encoding UTF8 -LiteralPath $Config | ConvertFrom-Json
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$now = Get-Date
$text = "🟢 $env:COMPUTERNAME 켜짐 · $($now.ToString('HH:mm')) (로그인 대기 중)"
$payload = @{ chat_id = $cfg.user_id; text = $text }
if ($now.Hour -lt 8) { $payload.disable_notification = $true }
$body = [Text.Encoding]::UTF8.GetBytes(($payload | ConvertTo-Json -Compress))
$uri = "https://api.telegram.org/bot$($cfg.token)/sendMessage"

for ($i = 0; $i -lt 30; $i++) {
  try {
    Invoke-RestMethod -Method Post -Uri $uri -ContentType 'application/json; charset=utf-8' -Body $body -TimeoutSec 15 | Out-Null
    exit 0
  } catch {
    Start-Sleep -Seconds 10
  }
}
exit 1
