# Refreshes the Windows-local dotfiles mirror from the WSL clone.
#
# Windows-side consumers (glazewm template + helper scripts, zebar pack,
# tacky-borders themes/launch.vbs/rotate.ps1, winkey.ahk) all
# read from the LOCAL mirror at %DOTFILES_WIN% (default %USERPROFILE%\.dotfiles).
# The WSL clone stays the single source of truth; this script is the only
# runtime consumer of the \\wsl.localhost UNC (%DOTFILES_UNC%), and it only
# runs when WSL is up — first step of the Hyper+C reload chain, plus once
# from install.linux.sh. Nothing dereferences UNC at logon anymore.
#
# Why: at logon the WSL VM is not up, so every UNC access fails — observed
# 2026-07-15 cold boot: glazewm crashed (0xc0000409), zebar never started,
# tacky-borders ran configless. A local mirror makes logon self-contained.
#
# tacky-borders/config.yaml is runtime state OWNED BY THE MIRROR (written by
# rotate.ps1 and the zsh tacky-theme helper) — excluded from /MIR so a sync
# can neither clobber nor delete it.

$ErrorActionPreference = 'Continue'
$src = $env:DOTFILES_UNC
$dst = if ($env:DOTFILES_WIN) { $env:DOTFILES_WIN } else { Join-Path $env:USERPROFILE '.dotfiles' }

if (-not $src -or -not (Test-Path -LiteralPath $src)) {
  exit 0  # WSL down or var unset — keep serving the existing mirror
}

$botDst = Join-Path $dst 'telegram-bot\bot.py'
$botBefore = if (Test-Path -LiteralPath $botDst) { (Get-FileHash -LiteralPath $botDst).Hash } else { '' }
foreach ($d in 'glazewm', 'winget', 'claude', 'surfingkeys', 'telegram-bot', 'guard') {
  $xd = if ($d -eq 'claude') { @('__pycache__', '.ruff_cache', 'skills', 'hooks') } else { @('__pycache__', '.ruff_cache') }
  robocopy "$src\$d" "$dst\$d" /MIR /XD @xd /XF '*.pyc' /R:1 /W:1 /NFL /NDL /NJH /NJS | Out-Null
}
$botAfter = if (Test-Path -LiteralPath $botDst) { (Get-FileHash -LiteralPath $botDst).Hash } else { '' }
if ($botBefore -and $botAfter -and ($botBefore -ne $botAfter)) {
  $reloadedFlag = Join-Path $env:LOCALAPPDATA 'telegram-bot\reloaded'
  if (Test-Path -LiteralPath (Split-Path $reloadedFlag)) {
    Set-Content -LiteralPath $reloadedFlag -Value '1' -NoNewline -ErrorAction SilentlyContinue
  }
  Get-CimInstance Win32_Process -Filter "Name = 'pythonw.exe' AND CommandLine LIKE '%telegram-bot%bot.py%'" -ErrorAction SilentlyContinue |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}
# profile.js is written into the mirror by install.linux.sh from WSL-side
# state ($XDG_STATE_HOME) that this script cannot read — /MIR must not
# delete it; preserve whatever install.linux.sh last wrote. ime-state.txt and
# session-state.txt are mirror-owned runtime state written by winkey.ahk, same deal.
robocopy "$src\zebar" "$dst\zebar" /MIR /XD __pycache__ .ruff_cache /XF '*.pyc' profile.js ime-state.txt session-state.txt market.json quotes.json quotes-hist.json /R:1 /W:1 /NFL /NDL /NJH /NJS | Out-Null
robocopy "$src\tacky-borders" "$dst\tacky-borders" /MIR /XD __pycache__ .ruff_cache /XF '*.pyc' config.yaml /R:1 /W:1 /NFL /NDL /NJH /NJS | Out-Null

# First-run bootstrap for the tacky runtime config.
$tackyCfg = Join-Path $dst 'tacky-borders\config.yaml'
if (-not (Test-Path $tackyCfg)) {
  Copy-Item (Join-Path $dst 'tacky-borders\themes\violet-pink.yaml') $tackyCfg -ErrorAction SilentlyContinue
  $profile_file = Join-Path $dst '.dotfiles-profile'
  if ((Test-Path -LiteralPath $tackyCfg) -and (Test-Path -LiteralPath $profile_file) -and
      ("$(Get-Content -LiteralPath $profile_file -Raw)".Trim() -eq 'light')) {
    $static = [IO.File]::ReadAllText($tackyCfg) `
      -replace '(?m)^([ \t]*enabled:[ \t]*)True[ \t]*(?=\r?$)', '${1}False'
    [IO.File]::WriteAllText($tackyCfg, $static, (New-Object System.Text.UTF8Encoding($true)))
  }
}

# ShareX settings flow the OPPOSITE direction to everything above: the live
# files in %LOCALAPPDATA%\ShareX (HKCU PersonalPath, winget/registry.ps1)
# are rewritten by ShareX itself, so the repo's sharex/ snapshot is pulled
# from them — changes surface as git diff in the WSL clone, committed by hand.
# UploadersConfig.json is excluded: it can hold upload tokens; repo is public.
#
# Capture ONLY real edits: skip when live matches the pristine copy
# install.linux.sh left in the mirror (sharex.applied). Without this guard a
# machine whose live config predates a `git pull` clobbers the freshly pulled
# snapshot with stale state on the next Hyper+C. No applied copy (pre-upgrade
# machine) → fall through and capture, matching the old behavior.
foreach ($f in 'ApplicationConfig.json', 'HotkeysConfig.json') {
  $live    = Join-Path $env:LOCALAPPDATA "ShareX\$f"
  $applied = Join-Path $dst "sharex.applied\$f"
  if (-not (Test-Path -LiteralPath $live)) { continue }
  if ((Test-Path -LiteralPath $applied) -and
      (Get-FileHash -LiteralPath $applied).Hash -eq (Get-FileHash -LiteralPath $live).Hash) { continue }
  $snap = Join-Path $src "sharex\$f"
  try {
    $text = [IO.File]::ReadAllText($live)
    $text = [regex]::Replace($text, '(?m)^ *"(MainFormPosition|MainFormSize|ScreenRecordRegion|MagnifierPixelCount|ToolbarPosition|IsWindowMaximized|WindowWidth|WindowHeight|WindowX|WindowY|TopToolbarOffsetX|TopToolbarOffsetY)": .*\n', '')
    $text = [regex]::Replace($text, ',(\r?\n *[}\]])', '$1')
    if ((Test-Path -LiteralPath $snap) -and ([IO.File]::ReadAllText($snap) -eq $text)) { continue }
    [IO.File]::WriteAllText($snap, $text, (New-Object System.Text.UTF8Encoding($false)))
  } catch { continue }
}

& (Join-Path $dst 'winget\flow-capture.ps1') -RepoPath $src -MirrorPath $dst

exit 0  # robocopy exit codes 1-7 are success variants; don't propagate them
