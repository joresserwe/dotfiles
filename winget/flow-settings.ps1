. (Join-Path $PSScriptRoot 'flow-allowlist.ps1')

$flow = Join-Path $env:LOCALAPPDATA 'FlowLauncher\Flow.Launcher.exe'
if (-not (Test-Path $flow)) { exit 0 }

$settingsPath = Join-Path $env:APPDATA 'FlowLauncher\Settings\Settings.json'
if (-not (Test-Path $settingsPath)) {
    Start-Process $flow
    for ($attempt = 0; $attempt -lt 30; $attempt++) {
        Start-Sleep -Milliseconds 500
        if (Test-Path $settingsPath) { break }
    }
    if (-not (Test-Path $settingsPath)) {
        throw 'flow-settings: Flow Launcher did not create Settings.json'
    }
}

# Flow only flushes settings (incl. per-plugin) on a graceful close and
# rewrites Settings.json from memory on exit, so it must be closed and waited
# on before this file is read (keys patched while it ran were lost — observed
# 2026-07-18); taskkill without /F never reaches its hidden WPF windows and a
# force kill drops the unsaved flush (observed 2026-07-23).
$proc = Get-Process Flow.Launcher -ErrorAction SilentlyContinue | Select-Object -First 1
if ($proc) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class FlowClose {
    delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr lp);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet=CharSet.Auto)] static extern int GetClassName(IntPtr h, StringBuilder sb, int max);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    const uint WM_CLOSE = 0x0010;
    public static void CloseWpfWindows(int targetPid) {
        var hwnds = new List<IntPtr>();
        EnumWindows((h, l) => {
            uint winPid;
            GetWindowThreadProcessId(h, out winPid);
            if (winPid == targetPid) {
                var sb = new StringBuilder(256);
                GetClassName(h, sb, 256);
                if (sb.ToString().StartsWith("HwndWrapper")) hwnds.Add(h);
            }
            return true;
        }, IntPtr.Zero);
        foreach (var h in hwnds) PostMessage(h, WM_CLOSE, IntPtr.Zero, IntPtr.Zero);
    }
}
'@
    [FlowClose]::CloseWpfWindows($proc.Id)
    if (-not $proc.WaitForExit(15000)) {
        $proc | Stop-Process -Force
        Start-Sleep -Seconds 2
    }
}

$repo = Split-Path $PSScriptRoot -Parent

function Expand-PortablePath([string]$Json) {
    $winHome = $env:USERPROFILE.Replace('\', '\\')
    $Json.Replace('%USERPROFILE%', $winHome).Replace('%userprofile%', $winHome.ToLower())
}

$plugins = @(
    [PSCustomObject]@{
        Name    = 'Volume Controller'
        Version = '1.0.0'
        Url     = 'https://github.com/z1nc0r3/Flow.Launcher.Plugin.VolumeController/releases/download/v1.0.0/VolumeController-1.0.0.zip'
    }
)
foreach ($p in $plugins) {
    $dest = Join-Path $env:APPDATA ('FlowLauncher\Plugins\{0}-{1}' -f $p.Name, $p.Version)
    if (Test-Path -LiteralPath $dest) { continue }
    $zip = Join-Path $env:TEMP ('flow-plugin-{0}.zip' -f $p.Version)
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest $p.Url -OutFile $zip
        Expand-Archive $zip $dest -Force
        Write-Host ('flow-settings: installed plugin {0} {1}' -f $p.Name, $p.Version)
    } catch {
        Write-Host ('flow-settings: plugin {0} failed — {1}' -f $p.Name, $_.Exception.Message)
    } finally {
        Remove-Item $zip -Force -ErrorAction SilentlyContinue
    }
}

$mirror = if ($env:DOTFILES_WIN) { $env:DOTFILES_WIN } else { Join-Path $env:USERPROFILE '.dotfiles' }
$profileFile = Join-Path $mirror '.dotfiles-profile'
if (-not (Test-Path -LiteralPath $profileFile)) {
    $profileFile = Join-Path $repo '.dotfiles-profile'
}
$profileName = if (Test-Path -LiteralPath $profileFile) {
    "$(Get-Content -LiteralPath $profileFile -Raw)".Trim()
} else { '' }

$themeSrc = Join-Path $repo 'flowlauncher\Themes'
if (Test-Path -LiteralPath $themeSrc) {
    $themeDst = Join-Path $env:APPDATA 'FlowLauncher\Themes'
    New-Item -ItemType Directory -Force $themeDst | Out-Null
    Copy-Item (Join-Path $themeSrc '*.xaml') $themeDst -Force
    if ($profileName -eq 'light') {
        foreach ($xf in Get-ChildItem -LiteralPath $themeDst -Filter '*.xaml') {
            $xaml = [IO.File]::ReadAllText($xf.FullName)
            $patched = $xaml -replace '(?i)(x:Key="ThemeBlurEnabled">\s*)true(\s*<)', '${1}False${2}' `
                             -replace '(?i)(ThemeBlurEnabled=")true(")', '${1}False${2}'
            $patched = [regex]::Replace(
                $patched,
                '(?is)(<Style\b[^>]*x:Key="WindowBorderStyle"[^>]*>.*?<SolidColorBrush\b[^>]*?)\bOpacity="[^"]+"\s+Color="[^"]+"([^>]*/?>)',
                '${1}Opacity="1" Color="#18181E"${2}'
            )
            $patched = [regex]::Replace(
                $patched,
                '(?is)(<Style\b[^>]*x:Key="WindowStyle"[^>]*>.*?<SolidColorBrush\b[^>]*?)\bOpacity="[^"]+"\s+Color="[^"]+"([^>]*/?>)',
                '${1}Color="Transparent"${2}'
            )
            if ($patched -ne $xaml) {
                [IO.File]::WriteAllText($xf.FullName, $patched, (New-Object System.Text.UTF8Encoding($false)))
            }
        }
    }
}

$s = Get-Content $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json

$appliedDir = Join-Path $mirror 'flow.applied'
New-Item -ItemType Directory -Force $appliedDir | Out-Null

$snapPath = Join-Path $repo 'flowlauncher\Settings.snapshot.json'
if (Test-Path -LiteralPath $snapPath) {
    $snapRaw = Get-Content -LiteralPath $snapPath -Raw -Encoding UTF8
    $snap = (Expand-PortablePath $snapRaw) | ConvertFrom-Json
    Set-FlowSettingsFromSnapshot $s $snap | Out-Null
    $safeSnap = Get-FlowSettingsSnapshotObject $snap
    if ($profileName -eq 'light') {
        $s | Add-Member -NotePropertyName 'BackdropType' -NotePropertyValue 0 -Force
        if ($safeSnap.PSObject.Properties['BackdropType']) {
            $safeSnap.BackdropType = 0
        }
    }
    $safeSnapRaw = $safeSnap | ConvertTo-Json -Depth 15
    [IO.File]::WriteAllText((Join-Path $appliedDir 'Settings.snapshot.json'), $safeSnapRaw,
        (New-Object System.Text.UTF8Encoding($false)))
}

$pluginSnapDir = Join-Path $repo 'flowlauncher\plugins'
if (Test-Path -LiteralPath $pluginSnapDir) {
    $appliedPluginDir = Join-Path $appliedDir 'plugins'
    New-Item -ItemType Directory -Force $appliedPluginDir | Out-Null
    foreach ($snapFile in Get-ChildItem -LiteralPath $pluginSnapDir -Filter '*.json') {
        if (-not $script:FlowPluginAllowedFields.ContainsKey($snapFile.BaseName)) { continue }
        $raw = Get-Content -LiteralPath $snapFile.FullName -Raw -Encoding UTF8
        $expanded = Expand-PortablePath $raw
        $safe = Get-FlowPluginSnapshotObject (($expanded | ConvertFrom-Json)) $snapFile.BaseName
        if ($null -eq $safe) { continue }
        $liveDir = Join-Path $env:APPDATA ('FlowLauncher\Settings\Plugins\{0}' -f $snapFile.BaseName)
        $livePath = Join-Path $liveDir 'Settings.json'
        if (Test-Path -LiteralPath $livePath) {
            $live = Get-Content -LiteralPath $livePath -Raw -Encoding UTF8 | ConvertFrom-Json
            Set-FlowPluginSnapshotProperties $live $safe $snapFile.BaseName
            $live | ConvertTo-Json -Depth 15 | Out-File $livePath -Encoding UTF8
        } else {
            New-Item -ItemType Directory -Force $liveDir | Out-Null
            $safe | ConvertTo-Json -Depth 15 | Out-File $livePath -Encoding UTF8
        }
        $safeRaw = $safe | ConvertTo-Json -Depth 15
        [IO.File]::WriteAllText((Join-Path $appliedPluginDir $snapFile.Name), $safeRaw,
            (New-Object System.Text.UTF8Encoding($false)))
    }
}

# %f / %d are Flow-side placeholders, substituted with the Windows path when
# Flow invokes the file manager.
$ahkExe    = 'C:\Program Files\AutoHotkey\v2\AutoHotkey64.exe'
$yaziAhk   = Join-Path $mirror 'winget\open-yazi.ahk'
$runHidden = Join-Path $mirror 'winget\run-hidden.vbs'
$yaziShim  = Join-Path $mirror 'winget\open-yazi.ps1'
$yazi = if ((Test-Path -LiteralPath $ahkExe) -and (Test-Path -LiteralPath $yaziAhk)) {
    [PSCustomObject]@{
        Name              = 'yazi'
        Path              = $ahkExe
        FileArgument      = ('"{0}" "%f"' -f $yaziAhk)
        DirectoryArgument = ('"{0}" "%d"' -f $yaziAhk)
        Editable          = $true
    }
} else {
    [PSCustomObject]@{
        Name              = 'yazi'
        Path              = Join-Path $env:WINDIR 'System32\wscript.exe'
        FileArgument      = ('"{0}" "{1}" "%f"' -f $runHidden, $yaziShim)
        DirectoryArgument = ('"{0}" "{1}" "%d"' -f $runHidden, $yaziShim)
        Editable          = $true
    }
}
$list = @($s.CustomExplorerList | Where-Object { $_.Name -ne $yazi.Name -and $_.Name -ne 'yazi (wsltty)' }) + $yazi
$s | Add-Member -NotePropertyName 'CustomExplorerList' -NotePropertyValue $list -Force
$s | Add-Member -NotePropertyName 'CustomExplorerIndex' -NotePropertyValue ($list.Count - 1) -Force

$s | ConvertTo-Json -Depth 15 | Out-File $settingsPath -Encoding UTF8

$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
if ($s.UseLogonTaskForStartup) {
    Remove-ItemProperty -Path $runKey -Name 'Flow-Launcher' -ErrorAction SilentlyContinue
} elseif ($s.StartFlowLauncherOnSystemStartup) {
    Set-ItemProperty -Path $runKey -Name 'Flow-Launcher' -Value "`"$flow`""
}

if ($proc) { Start-Process $flow }
Write-Host 'flow-settings: applied'
