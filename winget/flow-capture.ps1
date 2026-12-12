param(
    [string]$RepoPath = $env:DOTFILES_UNC,
    [string]$MirrorPath = $(if ($env:DOTFILES_WIN) { $env:DOTFILES_WIN } else { Join-Path $env:USERPROFILE '.dotfiles' })
)

$ErrorActionPreference = 'Continue'

$mainLive   = Join-Path $env:APPDATA 'FlowLauncher\Settings\Settings.json'
$pluginRoot = Join-Path $env:APPDATA 'FlowLauncher\Settings\Plugins'
$liveItems  = New-Object System.Collections.Generic.List[System.IO.FileInfo]
if (Test-Path -LiteralPath $mainLive) {
    $liveItems.Add((Get-Item -LiteralPath $mainLive))
}
if (Test-Path -LiteralPath $pluginRoot) {
    foreach ($dir in Get-ChildItem -LiteralPath $pluginRoot -Directory) {
        $ps = Join-Path $dir.FullName 'Settings.json'
        if (Test-Path -LiteralPath $ps) { $liveItems.Add((Get-Item -LiteralPath $ps)) }
    }
}
if ($liveItems.Count -eq 0) { exit 0 }

$maxTicks = 0L
foreach ($item in $liveItems) {
    $t = $item.LastWriteTimeUtc.Ticks
    if ($t -gt $maxTicks) { $maxTicks = $t }
}
$stamp     = ('{0}:{1}' -f $liveItems.Count, $maxTicks)
$stampFile = Join-Path $MirrorPath 'flow.applied\capture.stamp'
if ((Test-Path -LiteralPath $stampFile) -and ([IO.File]::ReadAllText($stampFile).Trim() -eq $stamp)) {
    exit 0
}

. (Join-Path $PSScriptRoot 'flow-allowlist.ps1')

if (-not $RepoPath) { $RepoPath = [Environment]::GetEnvironmentVariable('DOTFILES_UNC', 'User') }
if (-not $RepoPath -or -not (Test-Path -LiteralPath $RepoPath)) { exit 0 }

function ConvertTo-PortablePath([string]$Json) {
    $winHome = $env:USERPROFILE.Replace('\', '\\')
    $Json = $Json.Replace($winHome, '%USERPROFILE%')
    [regex]::Replace($Json, [regex]::Escape($winHome), '%userprofile%',
        [Text.RegularExpressions.RegexOptions]::IgnoreCase)
}

function Capture-Snapshot([string]$LivePath, [string[]]$Excluded, [string]$SnapName) {
    if (-not (Test-Path -LiteralPath $LivePath)) { return }
    $s = Get-Content -LiteralPath $LivePath -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($k in $Excluded) { $s.PSObject.Properties.Remove($k) }
    if ($SnapName -eq 'Settings.snapshot.json') {
        $s = Get-FlowSettingsSnapshotObject $s
    } elseif ($SnapName.StartsWith('plugins\')) {
        $pluginName = [IO.Path]::GetFileNameWithoutExtension($SnapName)
        $s = Get-FlowPluginSnapshotObject $s $pluginName
        if ($null -eq $s) { return }
    } else {
        return
    }
    $filtered = ConvertTo-PortablePath ($s | ConvertTo-Json -Depth 15)

    $appliedPath = Join-Path $MirrorPath ('flow.applied\{0}' -f $SnapName)
    if ((Test-Path -LiteralPath $appliedPath) -and
        ((Get-Content -LiteralPath $appliedPath -Raw -Encoding UTF8) -eq $filtered)) { return }

    $snapPath = Join-Path (Join-Path $RepoPath 'flowlauncher') $SnapName
    if ((Test-Path -LiteralPath $snapPath) -and
        ((Get-Content -LiteralPath $snapPath -Raw -Encoding UTF8) -eq $filtered)) { return }

    New-Item -ItemType Directory -Force (Split-Path $snapPath) | Out-Null
    [IO.File]::WriteAllText($snapPath, $filtered, (New-Object System.Text.UTF8Encoding($false)))
}

$excluded = @(
    'ActivateTimes', 'FirstLaunch', 'ReleaseNotesVersion',
    'WindowLeft', 'WindowTop',
    'SettingWindowLeft', 'SettingWindowTop', 'SettingWindowWidth',
    'SettingWindowHeight', 'SettingWindowState',
    'PreviousDpiX', 'PreviousDpiY', 'PreviousScreenWidth', 'PreviousScreenHeight',
    'CustomExplorerList', 'CustomExplorerIndex',
    'Proxy'
)
Capture-Snapshot $mainLive $excluded 'Settings.snapshot.json'

$pluginExcluded = @{
    'Flow.Launcher.Plugin.Program' = @('LastIndexTime')
    'Flow.Launcher.Plugin.Shell'   = @('CommandHistory')
}
if (Test-Path -LiteralPath $pluginRoot) {
    foreach ($dir in Get-ChildItem -LiteralPath $pluginRoot -Directory) {
        $ex = $pluginExcluded[$dir.Name]
        if (-not $ex) { $ex = @() }
        Capture-Snapshot (Join-Path $dir.FullName 'Settings.json') $ex ('plugins\{0}.json' -f $dir.Name)
    }
}

New-Item -ItemType Directory -Force (Split-Path $stampFile) | Out-Null
[IO.File]::WriteAllText($stampFile, $stamp, (New-Object System.Text.UTF8Encoding($false)))
