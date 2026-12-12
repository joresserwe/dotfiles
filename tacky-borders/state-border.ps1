# Syncs tacky-borders' border_offset with the focused window's glazewm state:
#   fullscreen -> -5 (border fully inside the window; a 5px-wide border can
#                     never bleed onto the neighboring monitor)
#   otherwise  -> -1 (classic look: border fills part of the tile gap)
#
# tacky-borders' file watcher hot-reloads the live config on write (the
# config lives on the NTFS mirror since the UNC days ended), so flips are
# instant — no process restart, no flicker. Only the ACTIVE window's border
# is visible (inactive_color alpha 0 in every theme), so this global flip
# effectively styles just the focused window.
#
# Two entry modes:
#   -Once  : single sync. Wired into the f13+m binding right after
#            toggle-fullscreen — glazewm emits no event on state changes, so
#            the binding itself triggers the sync.
#   daemon : (default) `glazewm sub -e focus_changed` loop — covers focusing
#            away from / back to a fullscreen window. Launched from glazewm's
#            startup_commands; exits when glazewm does (the sub pipe closes).
param([switch]$Once)

$ErrorActionPreference = 'SilentlyContinue'

# PS 5.1 decodes native stdout via the console codepage while glazewm emits
# UTF-8 — without this, a Korean window title (e.g. Explorer's 파일 탐색기)
# mis-decodes into invalid JSON and every query below parses to $null.
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

$glazewm = 'C:\Program Files\glzr.io\GlazeWM\cli\glazewm.exe'
$cfgHome = if ($env:TACKY_BORDERS_CONFIG_HOME) { $env:TACKY_BORDERS_CONFIG_HOME }
           else { Join-Path $env:USERPROFILE '.dotfiles\tacky-borders' }
$cfg = Join-Path $cfgHome 'config.yaml'

function Sync-BorderState {
  $res = & $glazewm query focused 2>$null | ConvertFrom-Json
  if (-not $res -or -not $res.success) { return }
  $f = $res.data.focused

  # Flag for winkey.ahk's floating-nav hotkeys: glazewm's focus --direction
  # is a no-op when the FOCUSED window is floating (verified live) and when
  # an EMPTY workspace has focus (no origin window), so AHK takes over
  # f13+hjkl only while this flag exists; the file CONTENT is the takeover
  # mode winkey.ahk reads ('floating' or 'workspace').
  $flag = Join-Path $env:TEMP 'glazewm-float-focus.flag'
  $mode = $null
  if ($f.type -eq 'workspace') { $mode = 'workspace' }
  elseif ($f.type -eq 'window' -and $f.state.type -eq 'minimized') { $mode = 'workspace' }
  elseif ($f.type -eq 'window' -and $f.state.type -eq 'floating') { $mode = 'floating' }
  if ($mode) {
    [IO.File]::WriteAllText($flag, $mode)
  } elseif (Test-Path $flag) {
    Remove-Item $flag -Force
  }

  if (-not (Test-Path $cfg)) { return }
  $offset = if ($f.state.type -eq 'fullscreen') { -5 } else { -1 }
  $text = [IO.File]::ReadAllText($cfg)
  $new = ([regex]'border_offset:\s*-?\d+').Replace($text, "border_offset: $offset", 1)
  if ($new -ne $text) { [IO.File]::WriteAllText($cfg, $new) }
}

if ($Once) {
  try {
    $pipe = New-Object System.IO.Pipes.NamedPipeClientStream('.', 'dotfiles-glazewm-cmd', [System.IO.Pipes.PipeDirection]::Out)
    $pipe.Connect(50)
    $bytes = [Text.Encoding]::UTF8.GetBytes("sync-border`n")
    $pipe.Write($bytes, 0, $bytes.Length)
    $pipe.Dispose()
    exit 0
  } catch {}
  Start-Sleep -Milliseconds 150
  Sync-BorderState
  exit 0
}

$mirrorDaemon = if ($env:DOTFILES_WIN) { Join-Path $env:DOTFILES_WIN 'glazewm\wm-daemon.ps1' }
                else { Join-Path (Split-Path $PSScriptRoot -Parent) 'glazewm\wm-daemon.ps1' }
if (Test-Path -LiteralPath $mirrorDaemon) {
  & $mirrorDaemon
  exit 0
}

# Daemon mode — single instance per session.
$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\tacky-state-border', [ref]$created)
if (-not $created) { exit 0 }

Sync-BorderState
& $glazewm sub --events focus_changed 2>$null | ForEach-Object { Sync-BorderState }
