$ErrorActionPreference = 'SilentlyContinue'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

$glazewm = 'C:\Program Files\glzr.io\GlazeWM\cli\glazewm.exe'
$mirror  = if ($env:DOTFILES_WIN) { $env:DOTFILES_WIN } else { Join-Path $env:USERPROFILE '.dotfiles' }

$syncScript = Join-Path $mirror 'winget\sync-windows.ps1'
if (Test-Path -LiteralPath $syncScript) {
  try { & $syncScript } catch {}
  $ErrorActionPreference = 'SilentlyContinue'
}

$genScript = Join-Path $mirror 'glazewm\generate-config.ps1'
if (Test-Path -LiteralPath $genScript) {
  try { & $genScript -NoReload } catch {}
  $ErrorActionPreference = 'SilentlyContinue'
}

& $glazewm command wm-reload-config | Out-Null

$daemonScript = Join-Path $mirror 'glazewm\wm-daemon.ps1'
if (Test-Path -LiteralPath $daemonScript) {
  Start-Process -WindowStyle Hidden -FilePath 'powershell.exe' -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $daemonScript, '-Replace'
}

& schtasks.exe /run /tn tacky-borders 2>&1 | Out-Null

$zebarScript = Join-Path $mirror 'glazewm\reload-zebar.ps1'
if (Test-Path -LiteralPath $zebarScript) {
  try { & $zebarScript } catch {}
}

$ahkScript = Join-Path $mirror 'glazewm\reload-ahk.ps1'
if (Test-Path -LiteralPath $ahkScript) {
  try { & $ahkScript } catch {}
}

Start-Sleep -Seconds 2
& $glazewm command wm-disable-binding-mode --name reloaded | Out-Null
