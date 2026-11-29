param([Parameter(Mandatory = $true)][string]$Config)
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $Config)) { exit 0 }
$cfg = Get-Content -Raw -Encoding UTF8 -LiteralPath $Config | ConvertFrom-Json
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$text = "🟢 $env:COMPUTERNAME 켜짐 · $(Get-Date -Format 'HH:mm') (로그인 대기 중)"
$body = [Text.Encoding]::UTF8.GetBytes((@{ chat_id = $cfg.user_id; text = $text } | ConvertTo-Json -Compress))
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
