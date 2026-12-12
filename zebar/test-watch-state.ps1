$ErrorActionPreference = 'Stop'
Add-Type -Name WatchWindow -Namespace ZebarTest -MemberDefinition @'
[DllImport("user32.dll", CharSet = CharSet.Unicode)]
static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string title);
[DllImport("user32.dll")]
static extern uint GetWindowThreadProcessId(IntPtr hwnd, out int pid);
public static IntPtr FindWatcher(int pid) {
    IntPtr h = IntPtr.Zero;
    while ((h = FindWindowEx(IntPtr.Zero, h, "AutoHotkey", null)) != IntPtr.Zero) {
        int owner;
        GetWindowThreadProcessId(h, out owner);
        if (owner == pid) return h;
    }
    throw new System.Exception("Missing watcher window");
}
[DllImport("user32.dll")]
public static extern IntPtr SendMessageTimeout(IntPtr hwnd, uint msg, IntPtr wp, IntPtr lp,
    uint flags, uint timeout, out IntPtr result);
'@

function Assert-StateLine([string]$expected) {
    $line = $watcher.StandardOutput.ReadLineAsync()
    if (!$line.Wait(3000) -or $line.Result -cne $expected) {
        throw "Missing or incorrect watcher output for $expected"
    }
}

$dir = Join-Path $env:TEMP ([guid]::NewGuid().ToString())
$watcher = New-Object System.Diagnostics.Process
$started = $false
try {
    $null = New-Item -ItemType Directory -Path $dir
    Copy-Item "$PSScriptRoot\mac-bar\watch-state.ahk" $dir
    [IO.File]::WriteAllText("$dir\ime-state.txt", 'EN')
    [IO.File]::WriteAllText("$dir\session-state.txt", '{"local":true}')
    $watcher.StartInfo.FileName = "$env:ProgramFiles\AutoHotkey\v2\AutoHotkey64.exe"
    $watcher.StartInfo.Arguments = '/ErrorStdOut .\watch-state.ahk ime-state.txt session-state.txt'
    $watcher.StartInfo.WorkingDirectory = $dir
    $watcher.StartInfo.UseShellExecute = $false
    $watcher.StartInfo.RedirectStandardInput = $true
    $watcher.StartInfo.RedirectStandardOutput = $true
    $started = $watcher.Start()
    $watcher.StandardInput.WriteLine()
    Assert-StateLine "ime-state.txt`tEN"
    Assert-StateLine ("session-state.txt`t" + '{"local":true}')

    $hwnd = [ZebarTest.WatchWindow]::FindWatcher($watcher.Id)
    foreach ($state in 'KO', 'EN') {
        Start-Sleep -Milliseconds 150
        $result = [IntPtr]::Zero
        $ok = [ZebarTest.WatchWindow]::SendMessageTimeout(
            $hwnd, 0, [IntPtr]::Zero, [IntPtr]::Zero, 0, 750, [ref]$result)
        if ($ok -eq [IntPtr]::Zero) { throw 'Idle watcher did not answer WM_NULL within 750 ms' }
        $watcher.StandardInput.WriteLine()
        [IO.File]::WriteAllText("$dir\ime-state.tmp", $state)
        [IO.File]::Replace("$dir\ime-state.tmp", "$dir\ime-state.txt", "$dir\previous.txt")
        Assert-StateLine "ime-state.txt`t$state"
    }
    $watcher.StandardInput.Close()
    if (!$watcher.WaitForExit(12000) -or $watcher.ExitCode -ne 0) {
        throw 'Watcher did not exit cleanly after stdin closed'
    }
    'PASS: idle window response, state updates and pipe shutdown'
} finally {
    if ($started -and !$watcher.HasExited) {
        $watcher.Kill()
        $watcher.WaitForExit()
    }
    $watcher.Dispose()
    Remove-Item -LiteralPath $dir -Recurse -Force
}
