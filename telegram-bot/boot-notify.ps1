param([Parameter(Mandatory = $true)][string]$Config)
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $Config)) { exit 0 }
$cfg = Get-Content -Raw -Encoding UTF8 -LiteralPath $Config | ConvertFrom-Json
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$now = Get-Date
$text = "🟢 $env:COMPUTERNAME 켜짐 · $($now.ToString('HH:mm')) (로그인 대기 중)"
$payload = @{ chat_id = $cfg.user_id; text = $text }
$qStart = 0; $qEnd = 8; $quietEnabled = $true
$statePath = Join-Path (Split-Path -Parent $Config) 'state.json'
if (Test-Path -LiteralPath $statePath) {
  try {
    $st = Get-Content -Raw -Encoding UTF8 -LiteralPath $statePath | ConvertFrom-Json
    if ($st.PSObject.Properties.Name -contains 'quiet_hours') {
      if ($null -eq $st.quiet_hours) {
        $quietEnabled = $false
      } elseif ($st.quiet_hours.Count -eq 2) {
        $qStart = [int]$st.quiet_hours[0]
        $qEnd = [int]$st.quiet_hours[1]
      }
    }
  } catch {}
}
if ($quietEnabled -and (
  ($qStart -lt $qEnd -and $now.Hour -ge $qStart -and $now.Hour -lt $qEnd) -or
  ($qStart -gt $qEnd -and ($now.Hour -ge $qStart -or $now.Hour -lt $qEnd))
)) {
  $payload.disable_notification = $true
}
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
