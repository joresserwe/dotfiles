param(
    [string]$Providers = ''
)

$ErrorActionPreference = 'Stop'
$utf8 = [Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = $utf8
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$specs = @(
    @{ id = 'antigravity'; name = 'Antigravity'; short = 'AGY'; defaultEnabled = $true },
    @{ id = 'claude';      name = 'Claude';      short = 'CLD'; defaultEnabled = $true },
    @{ id = 'codex';       name = 'Codex';       short = 'CDX'; defaultEnabled = $true },
    @{ id = 'kiro';        name = 'Kiro';        short = 'KRO'; defaultEnabled = $false }
)

$validIds = @($specs | ForEach-Object { $_.id })
if ($Providers) {
    $enabledIds = @($Providers -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -and ($_ -in $validIds) } | Select-Object -Unique)
} else {
    $enabledIds = @($specs | Where-Object { $_.defaultEnabled } | ForEach-Object { $_.id })
}

# Keep runtime cache outside $PSScriptRoot so mirror watchers never re-trigger.
$cacheDir = Join-Path $env:LOCALAPPDATA 'ai-bar'
$cacheFile = Join-Path $cacheDir 'usage.json'
$prevCacheJson = ''
$prevById = @{}
$prevRefreshAt = $null

if (Test-Path -LiteralPath $cacheFile) {
    try {
        $prevCacheJson = [IO.File]::ReadAllText($cacheFile, $utf8)
        if ($prevCacheJson.Trim()) {
            $parsedPrev = ConvertFrom-Json $prevCacheJson
            if ($parsedPrev.lastRefreshAt) { $prevRefreshAt = [string]$parsedPrev.lastRefreshAt }
            foreach ($p in $parsedPrev.providers) {
                if ($p -and $p.id) { $prevById[[string]$p.id] = $p }
            }
        }
    } catch {
        $prevCacheJson = ''
    }
}

function Format-UtcIso([DateTimeOffset]$dto) {
    $dto.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ')
}

function Convert-ToUtcIso($val) {
    if ($null -eq $val -or "$val" -eq '') { return $null }
    if ($val -is [int] -or $val -is [long] -or $val -is [double] -or ("$val" -match '^\d+(\.\d+)?$')) {
        try { return Format-UtcIso ([DateTimeOffset]::FromUnixTimeSeconds([long][double]$val)) } catch { return $null }
    }
    try {
        $dto = [DateTimeOffset]::Parse([string]$val, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal)
        return Format-UtcIso $dto
    } catch {
        return [string]$val
    }
}

function Normalize-Window($w) {
    if ($null -eq $w -or $null -eq $w.usedPercent) { return $null }
    $mins = if ($null -ne $w.windowMinutes) { [int]$w.windowMinutes } else { $null }
    $resets = if ($w.resetsAt) { [string]$w.resetsAt } else { $null }
    [ordered]@{
        usedPercent   = [Math]::Round([Math]::Max(0.0, [Math]::Min(100.0, [double]$w.usedPercent)), 2)
        resetsAt      = $resets
        windowMinutes = $mins
    }
}

function Preserve-Reset($cur, $prevWin) {
    if ($null -eq $cur) { return $null }
    if (!$cur.resetsAt -and $prevWin -and $prevWin.resetsAt) {
        try {
            $dt = [DateTimeOffset]::Parse([string]$prevWin.resetsAt, [Globalization.CultureInfo]::InvariantCulture)
            if ($dt -gt [DateTimeOffset]::UtcNow) {
                $cur.resetsAt = [string]$prevWin.resetsAt
            }
        } catch {}
    }
    $cur
}

function Normalize-Provider($spec, $src) {
    [ordered]@{
        id        = $spec.id
        name      = $spec.name
        short     = $spec.short
        plan      = if ($src.plan) { [string]$src.plan } else { $null }
        h5        = Normalize-Window $src.h5
        d7        = Normalize-Window $src.d7
        updatedAt = if ($src.updatedAt) { [string]$src.updatedAt } else { $null }
        error     = if ($src.error) { [string]$src.error } else { $null }
        loading   = $false
    }
}

function Invoke-JsonGet([string]$uri, [hashtable]$headers, [string]$userAgent) {
    $req = [Net.HttpWebRequest]::Create($uri)
    $req.Method = 'GET'
    $req.Timeout = 10000
    $req.ReadWriteTimeout = 10000
    $req.Accept = 'application/json'
    if ($userAgent) { $req.UserAgent = $userAgent }
    foreach ($k in $headers.Keys) {
        $req.Headers.Add($k, $headers[$k])
    }
    $resp = $req.GetResponse()
    try {
        $reader = [IO.StreamReader]::new($resp.GetResponseStream(), $utf8)
        try {
            return ConvertFrom-Json ($reader.ReadToEnd())
        } finally {
            $reader.Dispose()
        }
    } finally {
        $resp.Close()
    }
}

function Get-HostClaudeUsage($spec, $prev) {
    $credPath = Join-Path $env:USERPROFILE '.claude\.credentials.json'
    if (!(Test-Path -LiteralPath $credPath)) { return $null }
    try {
        $cred = ConvertFrom-Json ([IO.File]::ReadAllText($credPath, $utf8))
        $oauth = $cred.claudeAiOauth
        $token = if ($oauth -and $oauth.accessToken) { [string]$oauth.accessToken } else { '' }
        if (!$token) { return $null }
        $resp = Invoke-JsonGet 'https://api.anthropic.com/api/oauth/usage' @{
            'Authorization'  = "Bearer $token"
            'anthropic-beta' = 'oauth-2025-04-20'
        } 'claude-code/2.1.0'
        $h5 = if ($resp.five_hour -and $null -ne $resp.five_hour.utilization) {
            Normalize-Window @{
                usedPercent   = [double]$resp.five_hour.utilization
                resetsAt      = Convert-ToUtcIso $resp.five_hour.resets_at
                windowMinutes = 300
            }
        } else { $null }
        $d7 = if ($resp.seven_day -and $null -ne $resp.seven_day.utilization) {
            Normalize-Window @{
                usedPercent   = [double]$resp.seven_day.utilization
                resetsAt      = Convert-ToUtcIso $resp.seven_day.resets_at
                windowMinutes = 10080
            }
        } else { $null }
        if ($prev) {
            $h5 = Preserve-Reset $h5 $prev.h5
            $d7 = Preserve-Reset $d7 $prev.d7
        }
        $plan = if ($oauth.subscriptionType) { [string]$oauth.subscriptionType } elseif ($prev -and $prev.plan) { [string]$prev.plan } else { $null }
        return [ordered]@{
            id        = $spec.id
            name      = $spec.name
            short     = $spec.short
            plan      = $plan
            h5        = $h5
            d7        = $d7
            updatedAt = Format-UtcIso ([DateTimeOffset]::UtcNow)
            error     = $null
            loading   = $false
        }
    } catch {
        return $null
    }
}

function Convert-CodexWindow($win) {
    if ($null -eq $win) { return $null }
    $used = if ($null -ne $win.used_percent) {
        [double]$win.used_percent
    } elseif ($null -ne $win.remaining_percent) {
        100.0 - [double]$win.remaining_percent
    } else {
        return $null
    }
    $mins = if ($null -ne $win.limit_window_seconds -and [double]$win.limit_window_seconds -gt 0) {
        [int][Math]::Round([double]$win.limit_window_seconds / 60.0)
    } else { $null }
    $resetRaw = if ($null -ne $win.reset_at) { $win.reset_at } else { $win.resets_at }
    Normalize-Window @{
        usedPercent   = $used
        resetsAt      = Convert-ToUtcIso $resetRaw
        windowMinutes = $mins
    }
}

function Get-HostCodexUsage($spec, $prev) {
    $authPath = Join-Path $env:USERPROFILE '.codex\auth.json'
    if (!(Test-Path -LiteralPath $authPath)) { return $null }
    try {
        $auth = ConvertFrom-Json ([IO.File]::ReadAllText($authPath, $utf8))
        $token = if ($auth.tokens -and $auth.tokens.access_token) { [string]$auth.tokens.access_token } else { '' }
        if (!$token) { return $null }
        $headers = @{ 'Authorization' = "Bearer $token" }
        if ($auth.tokens.account_id) { $headers['ChatGPT-Account-Id'] = [string]$auth.tokens.account_id }
        $resp = Invoke-JsonGet 'https://chatgpt.com/backend-api/wham/usage' $headers 'codex-cli'
        $rl = $resp.rate_limit
        $primary = if ($rl) { Convert-CodexWindow $rl.primary_window } else { $null }
        $secondary = if ($rl) { Convert-CodexWindow $rl.secondary_window } else { $null }
        $h5 = $null
        $d7 = $null
        foreach ($w in @($primary, $secondary)) {
            if ($null -eq $w) { continue }
            $m = if ($null -ne $w.windowMinutes) { [int]$w.windowMinutes } else { 0 }
            if ($m -gt 0 -and $m -le 480) { if ($null -eq $h5) { $h5 = $w } }
            elseif ($m -ge 1440) { if ($null -eq $d7) { $d7 = $w } }
        }
        if ($null -eq $h5 -and $null -eq $d7 -and $null -ne $primary) { $d7 = $primary }
        if ($prev) {
            $h5 = Preserve-Reset $h5 $prev.h5
            $d7 = Preserve-Reset $d7 $prev.d7
        }
        $plan = if ($resp.plan_type) { [string]$resp.plan_type } elseif ($prev -and $prev.plan) { [string]$prev.plan } else { $null }
        return [ordered]@{
            id        = $spec.id
            name      = $spec.name
            short     = $spec.short
            plan      = $plan
            h5        = $h5
            d7        = $d7
            updatedAt = Format-UtcIso ([DateTimeOffset]::UtcNow)
            error     = $null
            loading   = $false
        }
    } catch {
        return $null
    }
}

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

function Stop-WslProcess($proc) {
    if (!$proc) { return }
    try { $proc.StandardInput.Close() } catch {}
    try { if (!$proc.WaitForExit(200)) { $proc.Kill() } } catch {}
    $proc.Dispose()
}

function Get-RunningWslDistro {
    if (!(Get-Process vmmemWSL, vmmem -ErrorAction SilentlyContinue)) {
        return $null
    }
    $pauseFile = Join-Path $env:TEMP 'wsl-keepalive.pause'
    if (Test-Path -LiteralPath $pauseFile) {
        try {
            if (((Get-Date) - (Get-Item -LiteralPath $pauseFile).LastWriteTime).TotalMinutes -lt 75) {
                return $null
            }
        } catch {}
    }

    $lxssPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss'
    $defaultGuid = ''
    try {
        $lxssRoot = Get-ItemProperty -LiteralPath $lxssPath -ErrorAction SilentlyContinue
        if ($lxssRoot -and $lxssRoot.DefaultDistribution) { $defaultGuid = [string]$lxssRoot.DefaultDistribution }
    } catch {}

    $distroIds = @{}
    $defaultName = ''
    $registered = @(Get-ChildItem -LiteralPath $lxssPath -ErrorAction SilentlyContinue |
        Get-ItemProperty | Where-Object { $_.DistributionName } | ForEach-Object {
            $distroIds[$_.DistributionName] = $_.PSChildName
            if ($_.PSChildName -eq $defaultGuid) { $defaultName = $_.DistributionName }
            $_.DistributionName
        })
    if (!$registered.Count) { return $null }

    $running = @()
    $lister = $null
    try {
        $lister = New-WslProcess '--list --running --quiet'
        $outTask = $lister.StandardOutput.ReadToEndAsync()
        if ($lister.WaitForExit(2000) -and $lister.ExitCode -eq 0) {
            $running = @(($outTask.Result.Replace([string][char]0, '')) -split '\r?\n' |
                ForEach-Object { $_.Trim().Trim([char]0xfeff) } | Where-Object { $_ -in $registered })
        } elseif (!$lister.HasExited) {
            try { $lister.Kill() } catch {}
        }
    } catch {
        if ($lister -and !$lister.HasExited) { try { $lister.Kill() } catch {} }
    } finally {
        if ($lister) { $lister.Dispose() }
    }
    if (!$running.Count) { return $null }

    $chosen = if ($defaultName -and ($defaultName -in $running)) {
        $defaultName
    } else {
        $nonDocker = @($running | Where-Object { $_ -notlike 'docker-desktop*' })
        if ($nonDocker.Count) { $nonDocker[0] } else { $running[0] }
    }
    @{ name = $chosen; id = $distroIds[$chosen] }
}

$hostById = @{}
$didLiveFetch = $false
foreach ($spec in $specs) {
    if ($spec.id -notin $enabledIds) { continue }
    $prev = $prevById[$spec.id]
    $hostItem = if ($spec.id -eq 'claude') { Get-HostClaudeUsage $spec $prev }
                elseif ($spec.id -eq 'codex') { Get-HostCodexUsage $spec $prev }
                else { $null }
    if ($hostItem) {
        $hostById[$spec.id] = $hostItem
        $didLiveFetch = $true
    }
}

$wslNeededIds = @($enabledIds | Where-Object { !$hostById.ContainsKey($_) })
$wslById = @{}
$wslRefreshAt = $null
$wslOk = $false
$distro = if ($wslNeededIds.Count -gt 0) { Get-RunningWslDistro } else { $null }

if ($distro -and !$distro.name.Contains('"')) {
    $target = if ($distro.name -match '^[a-zA-Z0-9_.-]+$') { '--distribution ' + $distro.name } else { '--distribution-id ' + $distro.id }
    $providersArg = $wslNeededIds -join ','
    $child = $null
    try {
        # Keep stdin open until stdout replies; closing `wsl.exe` stdin early stalls the interop relay.
        $child = New-WslProcess ('{0} --cd "{1}" --exec python3 -u ai-usage.py --providers {2}' -f $target, $PSScriptRoot, $providersArg)
        $stdinLine = if ($prevCacheJson.Trim()) { ($prevCacheJson -replace '[\r\n]+', ' ') + "`n" } else { "{}`n" }
        $inBytes = $utf8.GetBytes($stdinLine)
        $child.StandardInput.BaseStream.Write($inBytes, 0, $inBytes.Length)
        $child.StandardInput.BaseStream.Flush()
        $lineTask = $child.StandardOutput.ReadLineAsync()
        if ($lineTask.Wait(25000) -and $lineTask.Result) {
            $rawOut = $lineTask.Result.Trim()
            if ($rawOut) {
                $wslPayload = ConvertFrom-Json $rawOut
                if ($wslPayload.lastRefreshAt) { $wslRefreshAt = [string]$wslPayload.lastRefreshAt }
                foreach ($p in $wslPayload.providers) {
                    if ($p -and $p.id) { $wslById[[string]$p.id] = $p }
                }
                if ($wslById.Count -gt 0) {
                    $wslOk = $true
                    $didLiveFetch = $true
                }
            }
        }
    } catch {
    } finally {
        Stop-WslProcess $child
    }
}

$outProviders = [Collections.Generic.List[object]]::new()

foreach ($spec in $specs) {
    $prev = $prevById[$spec.id]
    if ($spec.id -notin $enabledIds) {
        $outProviders.Add([ordered]@{
            id        = $spec.id
            name      = $spec.name
            short     = $spec.short
            plan      = if ($prev -and $prev.plan) { [string]$prev.plan } else { $null }
            h5        = if ($prev) { Normalize-Window $prev.h5 } else { $null }
            d7        = if ($prev) { Normalize-Window $prev.d7 } else { $null }
            updatedAt = if ($prev -and $prev.updatedAt) { [string]$prev.updatedAt } else { $null }
            error     = $null
            loading   = $false
        })
        continue
    }

    if ($hostById.ContainsKey($spec.id)) {
        $outProviders.Add($hostById[$spec.id])
        continue
    }

    $cur = $wslById[$spec.id]
    if ($wslOk -and $cur) {
        $outProviders.Add((Normalize-Provider $spec $cur))
        continue
    }

    $outProviders.Add([ordered]@{
        id        = $spec.id
        name      = $spec.name
        short     = $spec.short
        plan      = if ($prev -and $prev.plan) { [string]$prev.plan } else { $null }
        h5        = if ($prev) { Normalize-Window $prev.h5 } else { $null }
        d7        = if ($prev) { Normalize-Window $prev.d7 } else { $null }
        updatedAt = if ($prev -and $prev.updatedAt) { [string]$prev.updatedAt } else { $null }
        error     = if ($prev) { $null } else { 'WSL 대기 중' }
        loading   = $false
    })
}

$nowIso = Format-UtcIso ([DateTimeOffset]::UtcNow)
$lastRefreshAt = if ($wslRefreshAt) { $wslRefreshAt } elseif ($didLiveFetch -or !$prevRefreshAt) { $nowIso } else { $prevRefreshAt }

$resultObj = [ordered]@{
    providers     = @($outProviders)
    lastRefreshAt = $lastRefreshAt
}
$outJson = ConvertTo-Json -InputObject $resultObj -Depth 10 -Compress

$tmpFile = "$cacheFile.tmp.$PID"
try {
    if (!(Test-Path -LiteralPath $cacheDir)) {
        New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null
    }
    [IO.File]::WriteAllText($tmpFile, $outJson, $utf8)
    Move-Item -LiteralPath $tmpFile -Destination $cacheFile -Force
} catch {
    if (Test-Path -LiteralPath $tmpFile) {
        Remove-Item -LiteralPath $tmpFile -Force -ErrorAction SilentlyContinue
    }
}

[Console]::WriteLine($outJson)
