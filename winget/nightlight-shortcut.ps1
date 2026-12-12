$ahkExe   = 'C:\Program Files\AutoHotkey\v2\AutoHotkey64.exe'
$wscript  = Join-Path $env:WINDIR 'System32\wscript.exe'
$mirror   = if ($env:DOTFILES_WIN) { $env:DOTFILES_WIN } else { Join-Path $env:USERPROFILE '.dotfiles' }
$programs = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
$ahkAct   = Join-Path $mirror 'winget\nightlight.ahk'
$vbs      = Join-Path $mirror 'winget\run-hidden.vbs'
$psAct    = Join-Path $mirror 'winget\nightlight.ps1'

$ws  = New-Object -ComObject WScript.Shell
$lnk = $ws.CreateShortcut((Join-Path $programs 'Night Light.lnk'))
if ((Test-Path -LiteralPath $ahkExe) -and (Test-Path -LiteralPath $ahkAct)) {
  $lnk.TargetPath = $ahkExe
  $lnk.Arguments  = ('"{0}"' -f $ahkAct)
} elseif ((Test-Path -LiteralPath $vbs) -and (Test-Path -LiteralPath $psAct)) {
  $lnk.TargetPath = $wscript
  $lnk.Arguments  = ('"{0}" "{1}"' -f $vbs, $psAct)
} else {
  exit 0
}
$lnk.IconLocation = '{0},-26' -f (Join-Path $env:WINDIR 'System32\shell32.dll')
$lnk.Save()
Write-Host 'Night Light shortcut: applied'
