$ErrorActionPreference = 'Stop'
$utf8 = [Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = $utf8

function Import-CachedType([string]$Name, [string]$TypeName, [string]$Source, [string[]]$References) {
    if ($TypeName -as [type]) { return }
    foreach ($asm in $References) {
        if ($asm -notin @('System', 'System.Core')) {
            Add-Type -AssemblyName $asm
        }
    }
    $cacheDir = Join-Path $env:LOCALAPPDATA 'zebar-cache'
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Source))
    } finally {
        $sha.Dispose()
    }
    $hash = ([BitConverter]::ToString($bytes).Replace('-', '').Substring(0, 12)).ToLowerInvariant()
    $dll = Join-Path $cacheDir "$Name-$hash.dll"
    if (Test-Path -LiteralPath $dll) {
        try {
            [void][Reflection.Assembly]::LoadFrom($dll)
            if ($TypeName -as [type]) { return }
        } catch {}
    }
    try {
        if (!(Test-Path -LiteralPath $cacheDir)) {
            New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null
        }
        Get-ChildItem -LiteralPath $cacheDir -Filter "$Name-*.dll" -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -ne $dll } |
            Remove-Item -Force -ErrorAction SilentlyContinue
        $tmp = "$dll.tmp.$PID.dll"
        try {
            Add-Type -TypeDefinition $Source -ReferencedAssemblies $References -OutputAssembly $tmp
            try {
                Move-Item -LiteralPath $tmp -Destination $dll -Force -ErrorAction Stop
            } catch {
                if (!(Test-Path -LiteralPath $dll)) { throw }
            }
        } finally {
            if (Test-Path -LiteralPath $tmp) {
                Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
            }
        }
        [void][Reflection.Assembly]::LoadFrom($dll)
    } catch {
        if (!($TypeName -as [type])) {
            Add-Type -TypeDefinition $Source -ReferencedAssemblies $References
        }
    }
}

$csPath = Join-Path $PSScriptRoot 'task-windows.cs'
Import-CachedType 'task-windows' 'TaskWindows' ([IO.File]::ReadAllText($csPath, $utf8)) @('System', 'System.Core', 'System.Drawing', 'System.Web.Extensions')

$excluded = @(Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\DirectX' -ErrorAction SilentlyContinue | Get-ItemProperty |
    Where-Object { $_.VendorId -eq 0x1414 -and $_.DeviceId -eq 0x8C } | ForEach-Object {
        'luid_0x{0:X8}_0x{1:X8}' -f ($_.AdapterLuid -shr 32), ($_.AdapterLuid -band 0xFFFFFFFFL)
    })
$windows = [TaskWindows]::new([string[]]$excluded)
$serializer = [Web.Script.Serialization.JavaScriptSerializer]::new()
$serializer.MaxJsonLength = 16777216
$readers = @{}
$guestData = @{}
$registered = @()
$distroIds = @{}
$running = @()
$limit = ''
$clock = [Diagnostics.Stopwatch]::StartNew()
$discoverAt = -1
$wslGraceUntil = 0.0
$codexIcon = $null
$lastWpKey = ''
$wpJob = $null
$wpCheckAt = -1
$transcodedWp = Join-Path $env:APPDATA 'Microsoft\Windows\Themes\TranscodedWallpaper'

function New-WslProcess([string]$arguments) {
    $start = [Diagnostics.ProcessStartInfo]::new('wsl.exe', $arguments)
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.StandardOutputEncoding = $utf8
    $start.EnvironmentVariables['WSL_UTF8'] = '1'
    [Diagnostics.Process]::Start($start)
}
function Stop-Reader($name) {
    $r = $readers[$name]
    if ($r) {
        try { $r.child.StandardInput.Close() } catch {}
        try { if (!$r.child.WaitForExit(200)) { $r.child.Kill() } } catch {}
        $r.child.Dispose()
        $readers.Remove($name)
    }
}
function Stop-WallpaperJob {
    if ($script:wpJob) {
        try { if (!$script:wpJob.proc.HasExited) { $script:wpJob.proc.Kill() } } catch {}
        try { $script:wpJob.proc.Dispose() } catch {}
        $script:wpJob = $null
    }
}
function Harvest-WallpaperJob {
    if ($script:wpJob -and $script:wpJob.proc.HasExited) {
        try {
            if ($script:wpJob.proc.ExitCode -eq 0) {
                $wpOut = $script:wpJob.read.Result.Trim()
                if ($wpOut.StartsWith('{"screens":')) {
                    $script:lastWpKey = $script:wpJob.key
                    [Console]::WriteLine('{"kind":"palette","data":' + $wpOut + '}')
                }
            }
        } catch {} finally {
            try { $script:wpJob.proc.Dispose() } catch {}
            $script:wpJob = $null
        }
    }
}
function Check-Wallpaper([bool]$force) {
    Harvest-WallpaperJob
    if ($script:wpJob) { return }
    $nowSec = $clock.Elapsed.TotalSeconds
    if (!$force -and $nowSec -lt $script:wpCheckAt) { return }
    $script:wpCheckAt = $nowSec + 6
    try {
        $desk = Get-ItemProperty 'HKCU:\Control Panel\Desktop' -ErrorAction SilentlyContinue
        $wpPath = if ($desk -and $desk.WallPaper) { [string]$desk.WallPaper } else { '' }
        $wpStyle = if ($desk -and $desk.WallpaperStyle) { [string]$desk.WallpaperStyle } else { '' }
        $t1 = if ($wpPath -and [IO.File]::Exists($wpPath)) { [IO.File]::GetLastWriteTimeUtc($wpPath).Ticks } else { 0L }
        $t2 = if ([IO.File]::Exists($transcodedWp)) { [IO.File]::GetLastWriteTimeUtc($transcodedWp).Ticks } else { 0L }
        $latestTicks = [Math]::Max($t1, $t2)
        $key = "$wpPath|$wpStyle|$t1|$t2|$([TaskWindows]::ScreenSignature())"
        if (($force -or $key -ne $script:lastWpKey) -and ($latestTicks -eq 0L -or ([DateTime]::UtcNow.Ticks - $latestTicks) -gt 10000000L)) {
            $scriptPath = Join-Path $PSScriptRoot 'wallpaper-palette.ps1'
            $psi = [Diagnostics.ProcessStartInfo]::new('powershell.exe', ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" -Once' -f $scriptPath))
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $psi.RedirectStandardOutput = $true
            $psi.StandardOutputEncoding = $utf8
            $proc = [Diagnostics.Process]::Start($psi)
            $script:wpJob = @{ proc = $proc; read = $proc.StandardOutput.ReadToEndAsync(); key = $key }
        }
    } catch {}
}
function Update-Distros {
    $script:registered = @(Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' -ErrorAction SilentlyContinue |
        Get-ItemProperty | Where-Object { $_.DistributionName } | ForEach-Object { $distroIds[$_.DistributionName]=$_.PSChildName; $_.DistributionName })
    $script:running = @()
    if ($registered.Count) {
        if (Get-Process vmmemWSL, vmmem -ErrorAction SilentlyContinue) {
            $lister = New-WslProcess '--list --running --quiet'
            try {
                $out = $lister.StandardOutput.ReadToEndAsync()
                if ($lister.WaitForExit(2000) -and $lister.ExitCode -eq 0) {
                    $script:running = @(($out.Result.Replace([string][char]0,'')) -split '\r?\n' |
                        ForEach-Object { $_.Trim().Trim([char]0xfeff) } | Where-Object { $_ -in $registered })
                } elseif (!$lister.HasExited) { $lister.Kill() }
            } finally { $lister.Dispose() }
        }
        $config = Get-Content -LiteralPath (Join-Path $env:USERPROFILE '.wslconfig') -ErrorAction SilentlyContinue
        $section = ''
        $script:limit = ''
        foreach ($line in $config) {
            if ($line -match '^\s*\[([^\]]+)\]') { $section=$Matches[1] }
            if ($section -eq 'wsl2' -and $line -match '^\s*memory\s*=\s*(\d+\s*[kmg]b?)\b') { $script:limit=$Matches[1].ToUpper() }
        }
    }
    foreach ($name in (@($guestData.Keys) + @($readers.Keys))) {
        if ($name -notin $running) { Stop-Reader $name; $guestData.Remove($name) }
    }
}
function Start-Reader($name) {
    if ($name -notin $running -or $name.Contains('"')) { throw 'Distribution is not running' }
    $target=if ($name -match '^[a-zA-Z0-9_.-]+$') { '--distribution '+$name } else { '--distribution-id '+$distroIds[$name] }
    $child = New-WslProcess ('{0} --cd "{1}" --exec python3 -u task-wsl.py' -f $target,$PSScriptRoot)
    $readers[$name] = @{ child=$child; read=$null; sent=0 }
}
function Receive-Guest($name, $waitMs) {
    $r=$readers[$name]
    if (!$r -or !$r.read) { return }
    if (!$r.read.Wait($waitMs)) { return }
    $line=$r.read.Result
    $r.read=$null
    if (!$line) { throw 'WSL collector exited' }
    if ($line.StartsWith('{"groups"')) {
        $guestData[$name]='{"name":'+$serializer.Serialize($name)+',"data":'+$line+'}'
        return
    }
    $message=$serializer.DeserializeObject($line)
    if ($message.ContainsKey('error')) { throw $message['error'] }
    if ($message.ContainsKey('request')) { return $message }
}
function Expire-IdleGuests {
    if ($readers.Count -eq 0) { return }
    if ($clock.Elapsed.TotalSeconds -ge $script:wslGraceUntil) {
        foreach ($name in @($readers.Keys)) { Stop-Reader $name }
        $guestData.Clear()
        return
    }
    foreach ($name in @($readers.Keys)) {
        try { $null = Receive-Guest $name 0 } catch { Stop-Reader $name; $guestData.Remove($name) }
    }
}
function Refresh-Guests {
    $discovered = $false
    if ($clock.Elapsed.TotalSeconds -gt $discoverAt -or ($running.Count -and !$readers.Count)) {
        $discovered = $true
        $script:discoverAt = $clock.Elapsed.TotalSeconds + $(if ($readers.Count -gt 0) { 60 } else { 12 })
        try { Update-Distros } catch {}
    }
    foreach ($name in $running) {
        try {
            if (!$readers.ContainsKey($name)) { Start-Reader $name }
            $r=$readers[$name]
            $null=Receive-Guest $name 0
            if ($r.read -and $clock.Elapsed.TotalSeconds-$r.sent -gt 10) { throw 'WSL collector timed out' }
            if (!$r.read) {
                $r.child.StandardInput.WriteLine('{}')
                $r.read=$r.child.StandardOutput.ReadLineAsync()
                $r.sent=$clock.Elapsed.TotalSeconds
            }
        } catch { Stop-Reader $name; $guestData.Remove($name); $script:discoverAt=0; $discovered=$false }
    }
    if ($discovered -and $readers.Count -gt 0) {
        $script:discoverAt = $clock.Elapsed.TotalSeconds + 60
    }
}
function Control-Guest($cmd) {
    $name=$cmd['distro']
    if ($cmd['action'] -notin @('pause','resume','terminate','kill') -or !$readers.ContainsKey($name)) { throw 'WSL task is no longer active' }
    $r=$readers[$name]
    $null=Receive-Guest $name 1500
    if ($r.read) { throw 'WSL task is busy' }
    $r.child.StandardInput.WriteLine($serializer.Serialize($cmd))
    $r.read=$r.child.StandardOutput.ReadLineAsync()
    $reply=Receive-Guest $name 1500
    if (!$reply -or $reply['request'] -ne $cmd['request']) { throw 'WSL action could not be confirmed' }
    $reply['count']
}
function Control-Windows($cmd) {
    if (!$cmd['targets']) { $null=$windows.Control([int]$cmd['pid'],[string]$cmd['birth'],[string]$cmd['action']); return 1 }
    $count=0
    $failure=$null
    foreach ($t in $cmd['targets']) {
        try { $null=$windows.Control([int]$t['pid'],[string]$t['birth'],[string]$cmd['action']); $count++ } catch { $failure=$_ }
    }
    if (!$count -and $failure) { throw $failure }
    $count
}
$inputReader=[IO.StreamReader]::new([Console]::OpenStandardInput(),$utf8)
try {
    while ($true) {
        $pending=$inputReader.ReadLineAsync()
        if (!$pending.Wait(35000) -or !$pending.Result) { break }
        $cmd = $null
        try {
            $cmd=$serializer.DeserializeObject($pending.Result)
            if ($cmd.ContainsKey('action')) {
                $count=if ($cmd['distro']) { Control-Guest $cmd } else { Control-Windows $cmd }
                [Console]::WriteLine((ConvertTo-Json -Compress -InputObject @{request=$cmd['request'];ok=$true;count=[int]$count}))
                continue
            }
            if ($cmd.ContainsKey('gpu')) {
                Harvest-WallpaperJob
                Expire-IdleGuests
                [Console]::WriteLine($windows.SampleGpuOnly())
                continue
            }
            if ($cmd.ContainsKey('palette')) {
                Check-Wallpaper $true
                [Console]::WriteLine('{"kind":"ack"}')
                continue
            }
            $full=[bool]$cmd['full']
            Check-Wallpaper $false
            if ($full) {
                $script:wslGraceUntil = $clock.Elapsed.TotalSeconds + 20
                Refresh-Guests
            } else {
                Expire-IdleGuests
            }
            $icon=$null
            if ($null -eq $codexIcon -and $full) {
                $codexIcon=''
                try {
                    $app=Get-AppxPackage -Name OpenAI.Codex | Select-Object -First 1
                    if ($app) { $icon=[Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $app.InstallLocation 'assets\Square44x44Logo.targetsize-32_altform-unplated.png'))); $codexIcon=$icon }
                } catch {}
            }
            $state=ConvertTo-Json -Compress -InputObject @{installed=$registered;running=$running;limit=$limit;codexIcon=$icon}
            $guestsOut = if ($full) { $guestData.Values -join ',' } else { '' }
            [Console]::WriteLine('{"windows":'+$windows.Sample($full)+',"wsl":'+$state+',"guests":['+$guestsOut+']}')
        } catch {
            $id=if($cmd -and $cmd.ContainsKey('request')){$cmd['request']}else{$null}
            [Console]::WriteLine((ConvertTo-Json -Compress -InputObject @{request=$id;error=$_.Exception.GetBaseException().Message}))
        }
    }
} finally {
    Stop-WallpaperJob
    foreach ($name in @($readers.Keys)) { Stop-Reader $name }
}
