param([switch]$Replace)

$ErrorActionPreference = 'SilentlyContinue'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

$pipeName = 'dotfiles-glazewm-cmd'
$pipeFullPath = "\\.\pipe\$pipeName"
$pidFile = Join-Path $env:TEMP 'glazewm-daemon.pid'

function Send-LocalPipe([string]$Line) {
  try {
    $c = New-Object System.IO.Pipes.NamedPipeClientStream('.', $pipeName, [System.IO.Pipes.PipeDirection]::Out)
    $c.Connect(150)
    $bytes = [Text.Encoding]::UTF8.GetBytes("$Line`n")
    $c.Write($bytes, 0, $bytes.Length)
    $c.Dispose()
    return $true
  } catch {
    return $false
  }
}

if ($Replace) {
  Send-LocalPipe 'quit' | Out-Null
}

$mutex = New-Object System.Threading.Mutex($false, 'Local\dotfiles-glazewm-daemon')
$waitMs = if ($Replace) { 2000 } else { 0 }
$acquired = $false
try {
  $acquired = $mutex.WaitOne($waitMs)
} catch [System.Threading.AbandonedMutexException] {
  $acquired = $true
}

if (-not $acquired -and $Replace -and (Test-Path -LiteralPath $pidFile)) {
  $oldPid = 0
  if ([int]::TryParse(([IO.File]::ReadAllText($pidFile).Trim()), [ref]$oldPid) -and $oldPid -gt 0 -and $oldPid -ne $PID) {
    $oldProc = Get-Process -Id $oldPid -ErrorAction SilentlyContinue
    if ($oldProc -and $oldProc.ProcessName -match '^powershell|^pwsh') {
      Stop-Process -Id $oldPid -Force -ErrorAction SilentlyContinue
    }
  }
  try {
    $acquired = $mutex.WaitOne(1500)
  } catch [System.Threading.AbandonedMutexException] {
    $acquired = $true
  }
}

if (-not $acquired) { exit 0 }
[IO.File]::WriteAllText($pidFile, "$PID")

$csharpSource = @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.IO.Pipes;
using System.Net.WebSockets;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

public static class ShowDesk {
  delegate bool EnumProc(IntPtr h, IntPtr lp);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr lp);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
  [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool f);
  [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
  [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int idx);
  [DllImport("user32.dll")] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int attr, out int val, int size);

  public static IntPtr FindVisibleTilonOnMonitor(int mx, int my, int mw, int mh) {
    IntPtr found = IntPtr.Zero;
    EnumWindows(delegate(IntPtr h, IntPtr lp) {
      if (!IsWindowVisible(h) || IsIconic(h)) return true;
      int cloaked;
      DwmGetWindowAttribute(h, 14, out cloaked, 4);
      if (cloaked != 0) return true;
      StringBuilder sb = new StringBuilder(64);
      GetClassName(h, sb, 64);
      if (sb.ToString() != "DStation9_AccordD") return true;
      DpiFix.RECT r = DpiFix.Frame(h);
      int cx = (r.L + r.R) / 2, cy = (r.T + r.B) / 2;
      if (cx >= mx && cx < mx + mw && cy >= my && cy < my + mh) {
        found = h;
        return false;
      }
      return true;
    }, IntPtr.Zero);
    return found;
  }

  public static void FocusWindow(IntPtr h) {
    IntPtr fg = GetForegroundWindow();
    uint cur = GetCurrentThreadId(), pid = 0;
    uint fgTid = fg != IntPtr.Zero ? GetWindowThreadProcessId(fg, out pid) : 0;
    uint tgtTid = GetWindowThreadProcessId(h, out pid);
    bool a1 = fgTid != 0 && fgTid != cur && AttachThreadInput(cur, fgTid, true);
    bool a2 = tgtTid != 0 && tgtTid != cur && tgtTid != fgTid && AttachThreadInput(cur, tgtTid, true);
    try {
      BringWindowToTop(h);
      SetForegroundWindow(h);
    } finally {
      if (a2) AttachThreadInput(cur, tgtTid, false);
      if (a1) AttachThreadInput(cur, fgTid, false);
    }
  }

  public static List<long> Candidates() {
    List<long> list = new List<long>();
    EnumWindows(delegate(IntPtr h, IntPtr lp) {
      if (!IsWindowVisible(h) || IsIconic(h)) return true;
      if (GetWindow(h, 4) != IntPtr.Zero) return true;
      if ((GetWindowLong(h, -20) & 0x80) != 0) return true;
      int cloaked;
      DwmGetWindowAttribute(h, 14, out cloaked, 4);
      if (cloaked != 0) return true;
      StringBuilder sb = new StringBuilder(64);
      GetClassName(h, sb, 64);
      string cls = sb.ToString();
      if (cls == "Progman" || cls == "WorkerW" || cls == "Shell_TrayWnd") return true;
      list.Add(h.ToInt64());
      return true;
    }, IntPtr.Zero);
    return list;
  }
}

public static class DpiFix {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  delegate bool EnumProc(IntPtr h, IntPtr lp);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr lp);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
  [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int idx);
  [DllImport("user32.dll")] static extern int GetWindowTextLength(IntPtr h);
  [DllImport("user32.dll")] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr c);
  [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr c);
  [DllImport("user32.dll")] static extern IntPtr GetWindowDpiAwarenessContext(IntPtr h);
  [DllImport("user32.dll")] static extern int GetAwarenessFromDpiAwarenessContext(IntPtr c);
  [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int a, out RECT r, int s);
  [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint f);
  [DllImport("user32.dll")] static extern IntPtr SendMessageTimeout(IntPtr h, uint m, IntPtr w, IntPtr l, uint f, uint t, out IntPtr r);

  const uint SWP_NOZORDER = 0x4, SWP_NOACTIVATE = 0x10, SWP_NOOWNERZORDER = 0x200;

  public static bool IsUnaware(IntPtr h) {
    int a = GetAwarenessFromDpiAwarenessContext(GetWindowDpiAwarenessContext(h));
    return a == 0 || a == 1;
  }

  public static bool HasAnyUnawareWindow() {
    bool found = false;
    EnumWindows(delegate(IntPtr h, IntPtr lp) {
      if (!IsWindowVisible(h)) return true;
      if (GetWindow(h, 4) != IntPtr.Zero) return true;
      if ((GetWindowLong(h, -20) & 0x80) != 0) return true;
      if (GetWindowTextLength(h) <= 0) return true;
      StringBuilder sb = new StringBuilder(64);
      GetClassName(h, sb, 64);
      string cls = sb.ToString();
      if (cls == "Progman" || cls == "WorkerW" || cls == "Shell_TrayWnd" || cls == "Shell_SecondaryTrayWnd") return true;
      if (IsUnaware(h)) {
        found = true;
        return false;
      }
      return true;
    }, IntPtr.Zero);
    return found;
  }

  public static bool IsResponsive(IntPtr h) {
    IntPtr r;
    return SendMessageTimeout(h, 0, IntPtr.Zero, IntPtr.Zero, 0x2, 500, out r) != IntPtr.Zero;
  }

  public static RECT Frame(IntPtr h) {
    IntPtr prev = SetThreadDpiAwarenessContext((IntPtr)(-4));
    try {
      RECT r;
      if (DwmGetWindowAttribute(h, 9, out r, Marshal.SizeOf(typeof(RECT))) != 0) GetWindowRect(h, out r);
      return r;
    } finally {
      if (prev != IntPtr.Zero) SetThreadDpiAwarenessContext(prev);
    }
  }

  public static void Place(IntPtr h, int x, int y, int w, int hh) {
    const uint f = SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOOWNERZORDER;
    IntPtr prev = SetThreadDpiAwarenessContext((IntPtr)(-4));
    try {
      // Invisible resize-border margins scale with the window's DPI and can only be measured after landing on the target monitor.
      SetWindowPos(h, IntPtr.Zero, x, y, w, hh, f);
      RECT outer;
      GetWindowRect(h, out outer);
      RECT vis = Frame(h);
      SetWindowPos(h, IntPtr.Zero,
        x - (vis.L - outer.L), y - (vis.T - outer.T),
        w + (vis.L - outer.L) + (outer.R - vis.R),
        hh + (vis.T - outer.T) + (outer.B - vis.B), f);
    } finally {
      if (prev != IntPtr.Zero) SetThreadDpiAwarenessContext(prev);
    }
  }
}

public sealed class WmPipeRequest : IDisposable {
  public readonly string Command;
  private NamedPipeServerStream _pipe;

  public WmPipeRequest(string command, NamedPipeServerStream pipe) {
    Command = command;
    _pipe = pipe;
  }

  public void Reply(string line) {
    if (_pipe == null) return;
    try {
      if (_pipe.IsConnected) {
        byte[] b = Encoding.UTF8.GetBytes(line + "\n");
        _pipe.Write(b, 0, b.Length);
        _pipe.Flush();
      }
    } catch {}
  }

  public void Dispose() {
    if (_pipe != null) {
      try { _pipe.Dispose(); } catch {}
      _pipe = null;
    }
  }
}

public sealed class WmPipeServer : IDisposable {
  private readonly string _name;
  private readonly PipeSecurity _sec;
  private readonly ConcurrentQueue<WmPipeRequest> _queue = new ConcurrentQueue<WmPipeRequest>();
  private readonly SemaphoreSlim _sem = new SemaphoreSlim(0);
  private readonly CancellationTokenSource _cts = new CancellationTokenSource();

  public WmPipeServer(string name) {
    _name = name;
    _sec = new PipeSecurity();
    SecurityIdentifier sid = WindowsIdentity.GetCurrent().User;
    if (sid != null) {
      _sec.AddAccessRule(new PipeAccessRule(sid, PipeAccessRights.FullControl, AccessControlType.Allow));
    }
    for (int i = 0; i < 3; i++) {
      Task.Run(new Func<Task>(AcceptLoopAsync));
    }
  }

  private async Task AcceptLoopAsync() {
    while (!_cts.IsCancellationRequested) {
      NamedPipeServerStream srv = null;
      bool faulted = false;
      try {
        // Explicit current-user PipeSecurity allows Medium-integrity callers to write to this High-integrity server pipe.
        srv = new NamedPipeServerStream(_name, PipeDirection.InOut, NamedPipeServerStream.MaxAllowedServerInstances,
          PipeTransmissionMode.Byte, PipeOptions.Asynchronous, 4096, 4096, _sec);
        await srv.WaitForConnectionAsync(_cts.Token).ConfigureAwait(false);
        Task ignored = HandleClientAsync(srv);
      } catch {
        if (srv != null) { try { srv.Dispose(); } catch {} }
        faulted = true;
      }
      if (faulted) {
        if (_cts.IsCancellationRequested) break;
        await Task.Delay(50).ConfigureAwait(false);
      }
    }
  }

  private async Task HandleClientAsync(NamedPipeServerStream srv) {
    try {
      byte[] one = new byte[256];
      using (MemoryStream ms = new MemoryStream())
      using (CancellationTokenSource rcts = new CancellationTokenSource(1000)) {
        while (ms.Length < 4096) {
          int n = await srv.ReadAsync(one, 0, one.Length, rcts.Token).ConfigureAwait(false);
          if (n <= 0) break;
          int nl = Array.IndexOf(one, (byte)'\n', 0, n);
          if (nl >= 0) {
            if (nl > 0) ms.Write(one, 0, nl);
            break;
          }
          ms.Write(one, 0, n);
        }
        string line = Encoding.UTF8.GetString(ms.GetBuffer(), 0, (int)ms.Length).Trim();
        if (line.Length == 0) {
          srv.Dispose();
          return;
        }
        bool needsReply = line.StartsWith("focus-hwnd ") || line == "dump-workspaces-sync";
        if (!needsReply) {
          try { srv.Dispose(); } catch {}
          srv = null;
        }
        _queue.Enqueue(new WmPipeRequest(line, srv));
        srv = null;
        _sem.Release();
      }
    } catch {
      if (srv != null) { try { srv.Dispose(); } catch {} }
    }
  }

  public Task WaitAsync() {
    return _sem.WaitAsync(_cts.Token);
  }

  public void DrainSignal() {
    while (_sem.Wait(0)) {}
  }

  public WmPipeRequest TryDequeue() {
    WmPipeRequest req;
    return _queue.TryDequeue(out req) ? req : null;
  }

  public void Dispose() {
    _cts.Cancel();
    WmPipeRequest req;
    while (_queue.TryDequeue(out req)) { req.Dispose(); }
  }
}

public sealed class WmWsClient : IDisposable {
  private ClientWebSocket _ws = new ClientWebSocket();
  private readonly byte[] _buf = new byte[65536];

  public bool IsOpen {
    get { return _ws != null && _ws.State == WebSocketState.Open; }
  }

  public async Task ConnectAsync(string uri, int timeoutMs) {
    using (CancellationTokenSource cts = new CancellationTokenSource(timeoutMs)) {
      await _ws.ConnectAsync(new Uri(uri), cts.Token).ConfigureAwait(false);
    }
  }

  public async Task SendAsync(string text, int timeoutMs) {
    byte[] bytes = Encoding.UTF8.GetBytes(text);
    using (CancellationTokenSource cts = new CancellationTokenSource(timeoutMs)) {
      await _ws.SendAsync(new ArraySegment<byte>(bytes), WebSocketMessageType.Text, true, cts.Token).ConfigureAwait(false);
    }
  }

  public async Task<string> ReceiveAsync() {
    using (MemoryStream ms = new MemoryStream()) {
      while (true) {
        WebSocketReceiveResult res = await _ws.ReceiveAsync(new ArraySegment<byte>(_buf), CancellationToken.None).ConfigureAwait(false);
        if (res.MessageType == WebSocketMessageType.Close) return null;
        if (res.Count > 0) ms.Write(_buf, 0, res.Count);
        if (res.EndOfMessage) break;
      }
      return Encoding.UTF8.GetString(ms.GetBuffer(), 0, (int)ms.Length);
    }
  }

  public void Dispose() {
    if (_ws != null) {
      try { _ws.Dispose(); } catch {}
      _ws = null;
    }
  }
}
'@

$sha = [System.Security.Cryptography.SHA256]::Create()
$hashBytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($csharpSource))
$sha.Dispose()
$hash = ([BitConverter]::ToString($hashBytes) -replace '-', '').Substring(0, 16).ToLowerInvariant()

$cacheDir = Join-Path $env:LOCALAPPDATA 'glazewm-cache'
$dllPath  = Join-Path $cacheDir "wm-native-$hash.dll"
if (-not (Test-Path -LiteralPath $dllPath)) {
  New-Item -ItemType Directory -Force -Path $cacheDir | Out-Null
  Get-ChildItem -LiteralPath $cacheDir -Filter 'wm-native-*.dll' -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -ne $dllPath } |
    Remove-Item -Force -ErrorAction SilentlyContinue
  $tmpDll = Join-Path $cacheDir "wm-native-$hash.$PID.tmp.dll"
  Add-Type -TypeDefinition $csharpSource -ReferencedAssemblies @('System.dll', 'System.Core.dll') -OutputAssembly $tmpDll -ErrorAction Stop
  Move-Item -LiteralPath $tmpDll -Destination $dllPath -Force -ErrorAction SilentlyContinue
}
Add-Type -Path $dllPath -ErrorAction Stop
[DpiFix]::SetProcessDpiAwarenessContext([IntPtr](-4)) | Out-Null

$glazewmExe = 'C:\Program Files\glzr.io\GlazeWM\cli\glazewm.exe'
$cfgHome = if ($env:TACKY_BORDERS_CONFIG_HOME) { $env:TACKY_BORDERS_CONFIG_HOME }
           else { Join-Path $env:USERPROFILE '.dotfiles\tacky-borders' }
$tackyCfg = Join-Path $cfgHome 'config.yaml'
$floatFlag = Join-Path $env:TEMP 'glazewm-float-focus.flag'
$stackFile = Join-Path $env:TEMP 'glazewm-minimize-stack.txt'
$showDeskFile = Join-Path $env:TEMP 'glazewm-show-desktop.state'
$workspacesDumpFile = Join-Path $env:TEMP 'winkey-glazewm-workspaces.json'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

$floatLocked = @()
$wsPerMon = 5

$script:minStack = New-Object System.Collections.Generic.List[string]
if (Test-Path -LiteralPath $stackFile) {
  foreach ($line in [IO.File]::ReadAllLines($stackFile)) {
    if ($line) { $script:minStack.Add($line.Trim()) }
  }
}
$script:showDeskList = $null
if (Test-Path -LiteralPath $showDeskFile) {
  $loaded = @([IO.File]::ReadAllLines($showDeskFile) | Where-Object { $_ } | ForEach-Object { [long]$_ })
  if ($loaded.Count -gt 0) { $script:showDeskList = $loaded }
}

$script:lastMode = $null
$script:lastOffset = $null
$script:ws = $null
$script:wsTask = $null
$script:eventQueue = New-Object System.Collections.Generic.Queue[object]
$script:shouldExit = $false

$script:recenterAt = $null
$script:rehomeAt = $null
$script:borderSyncAt = $null
$script:borderForceSync = $false

$script:dpiActive = $false
$script:dpiNextAt = $null
$script:dpiDeadline = [DateTime]::MinValue
$script:dpiSeen = @{}
$script:dpiTries = @{}
$script:dpiUnresp = @{}

function Save-MinStack {
  if ($script:minStack.Count -eq 0) {
    Remove-Item -LiteralPath $stackFile -Force -ErrorAction SilentlyContinue
  } else {
    [IO.File]::WriteAllLines($stackFile, $script:minStack.ToArray(), $utf8NoBom)
  }
}

function Invoke-GlazeReqRaw([string]$Message) {
  if (-not $script:ws -or -not $script:ws.IsOpen) { return $null }
  try {
    $script:ws.SendAsync($Message, 2000).GetAwaiter().GetResult()
    $deadline = [DateTime]::UtcNow.AddMilliseconds(2500)
    while ([DateTime]::UtcNow -lt $deadline) {
      if ($null -eq $script:wsTask) { $script:wsTask = $script:ws.ReceiveAsync() }
      $rem = [int][Math]::Max(50, ($deadline - [DateTime]::UtcNow).TotalMilliseconds)
      if (-not $script:wsTask.Wait($rem)) {
        $script:ws.Dispose()
        $script:ws = $null
        $script:wsTask = $null
        return $null
      }
      $raw = $script:wsTask.GetAwaiter().GetResult()
      if ($null -eq $raw) {
        $script:ws.Dispose()
        $script:ws = $null
        $script:wsTask = $null
        return $null
      }
      $script:wsTask = $script:ws.ReceiveAsync()
      $parsed = $raw | ConvertFrom-Json
      if ($parsed.messageType -eq 'event_subscription') {
        if ($parsed.data) { $script:eventQueue.Enqueue($parsed.data) }
        continue
      }
      if ($parsed.messageType -eq 'client_response') {
        return [pscustomobject]@{ Raw = $raw; Json = $parsed }
      }
    }
  } catch {
    if ($script:ws) { $script:ws.Dispose() }
    $script:ws = $null
    $script:wsTask = $null
  }
  return $null
}

function Invoke-GlazeReq([string]$Message) {
  $r = Invoke-GlazeReqRaw $Message
  if ($r) { return $r.Json }
  return $null
}

function Sync-BorderState($Focused) {
  if (-not $Focused) {
    $res = Invoke-GlazeReq 'query focused'
    if (-not $res -or -not $res.success) { return }
    $Focused = $res.data.focused
  }
  if (-not $Focused) { return }

  $mode = ''
  if ($Focused.type -eq 'workspace') { $mode = 'workspace' }
  elseif ($Focused.type -eq 'window' -and $Focused.state.type -eq 'minimized') { $mode = 'workspace' }
  elseif ($Focused.type -eq 'window' -and $Focused.state.type -eq 'floating') { $mode = 'floating' }

  if ($mode -ne $script:lastMode) {
    if ($mode) {
      [IO.File]::WriteAllText($floatFlag, $mode, $utf8NoBom)
    } elseif (Test-Path -LiteralPath $floatFlag) {
      Remove-Item -LiteralPath $floatFlag -Force -ErrorAction SilentlyContinue
    }
    $script:lastMode = $mode
  }

  $offset = if ($Focused.type -eq 'window' -and $Focused.state.type -eq 'fullscreen') { -5 } else { -1 }
  if ($offset -ne $script:lastOffset) {
    if (Test-Path -LiteralPath $tackyCfg) {
      $text = [IO.File]::ReadAllText($tackyCfg)
      $new = ([regex]'border_offset:\s*-?\d+').Replace($text, "border_offset: $offset", 1)
      if ($new -ne $text) { [IO.File]::WriteAllText($tackyCfg, $new) }
    }
    $script:lastOffset = $offset
  }
}

function Get-WindowIds($Node) {
  if ($Node.type -eq 'window') { $Node.id; return }
  foreach ($c in $Node.children) { Get-WindowIds $c }
}

function Find-WorkspaceContainingId($Workspaces, [string]$TargetId) {
  foreach ($ws in $Workspaces) {
    if (@(Get-WindowIds $ws) -contains $TargetId) { return $ws }
  }
  return $null
}

function Find-WorkspaceContainingHwnd($Node, [long]$TargetHwnd) {
  if ($Node.type -eq 'window') {
    return ([long]$Node.handle -eq $TargetHwnd)
  }
  foreach ($c in $Node.children) {
    if (Find-WorkspaceContainingHwnd $c $TargetHwnd) { return $true }
  }
  return $false
}

function Get-FloatingWindows($Node) {
  if ($Node.type -eq 'window') {
    if ($Node.state.type -eq 'floating') { $Node }
    return
  }
  foreach ($c in $Node.children) { Get-FloatingWindows $c }
}

function Invoke-RecenterFloating {
  $res = Invoke-GlazeReq 'query monitors'
  if (-not $res -or -not $res.success) { return }
  foreach ($mon in $res.data.monitors) {
    foreach ($ws in $mon.children) {
      if ($ws.type -ne 'workspace') { continue }
      foreach ($w in @(Get-FloatingWindows $ws)) {
        $inside = ($w.x -ge $mon.x) -and ($w.y -ge $mon.y) -and
                  (($w.x + $w.width)  -le ($mon.x + $mon.width)) -and
                  (($w.y + $w.height) -le ($mon.y + $mon.height))
        if (-not $inside) {
          $cx = $mon.x + [int](($mon.width - $w.width) / 2)
          $cy = $mon.y + [int](($mon.height - $w.height) / 2)
          if ([math]::Abs($w.x - $cx) -gt 4 -or [math]::Abs($w.y - $cy) -gt 4) {
            Invoke-GlazeReq "command --id $($w.id) position --centered" | Out-Null
          }
        }
      }
    }
  }
}

function Invoke-RehomeWorkspaces {
  $origRes = Invoke-GlazeReq 'query focused'
  $orig = if ($origRes -and $origRes.success) { $origRes.data.focused } else { $null }

  for ($pass = 0; $pass -lt 12; $pass++) {
    $mRes = Invoke-GlazeReq 'query monitors'
    if (-not $mRes -or -not $mRes.success) { break }
    $mons = @($mRes.data.monitors | Sort-Object x)
    if ($mons.Count -lt 2) { break }
    $fix = $null
    for ($mi = 0; $mi -lt $mons.Count; $mi++) {
      foreach ($ws in $mons[$mi].children) {
        if ($ws.type -ne 'workspace') { continue }
        $wsNum = 0
        if (-not [int]::TryParse("$($ws.name)", [ref]$wsNum)) { continue }
        $target = [math]::Floor(($wsNum - 1) / $wsPerMon)
        if ($target -ge $mons.Count) { $target = $mons.Count - 1 }
        if ($target -ne $mi) {
          $fix = @{ name = $ws.name; dir = if ($target -lt $mi) { 'left' } else { 'right' } }
          break
        }
      }
      if ($fix) { break }
    }
    if (-not $fix) { break }
    Invoke-GlazeReq "command focus --workspace $($fix.name)" | Out-Null
    Start-Sleep -Milliseconds 100
    Invoke-GlazeReq "command move-workspace --direction $($fix.dir)" | Out-Null
    Start-Sleep -Milliseconds 100
  }

  if ($orig -and $orig.type -eq 'window') {
    Invoke-GlazeReq "command focus --container-id $($orig.id)" | Out-Null
  }
}

function Get-ManagedWindows($Node, $Ws) {
  if ($Node.type -eq 'workspace') { $Ws = $Node }
  if ($Node.type -eq 'window') {
    if ($Node.state.type -in 'tiling', 'floating', 'fullscreen') {
      [pscustomobject]@{ W = $Node; Ws = $Ws }
    }
    return
  }
  foreach ($c in $Node.children) { Get-ManagedWindows $c $Ws }
}

function Get-Spilled($Monitors) {
  foreach ($mon in $Monitors) {
    foreach ($e in @(Get-ManagedWindows $mon $null)) {
      $h = [IntPtr][long]$e.W.handle
      if (-not [DpiFix]::IsUnaware($h)) { continue }
      $f = [DpiFix]::Frame($h)
      $tol = 8
      $fw = $f.R - $f.L; $fh = $f.B - $f.T
      $st = $e.W.state.type
      $spill = if ($st -eq 'floating') {
        $fw -gt $mon.width -or $fh -gt $mon.height
      } else {
        $f.L -lt $mon.x - $tol -or $f.T -lt $mon.y - $tol -or
        $f.R -gt $mon.x + $mon.width + $tol -or $f.B -gt $mon.y + $mon.height + $tol
      }
      if (-not $spill) { continue }
      $key = "$($f.L),$($f.T),$($f.R),$($f.B)"
      $maxW = [int]($e.Ws.width * 0.9); $maxH = [int]($e.Ws.height * 0.9)
      if ($st -eq 'floating') {
        $t = [math]::Min($fw, $maxW), [math]::Min($fh, $maxH)
        [pscustomobject]@{ H = $h; Id = $e.W.id; T = $t; Key = $key }
        continue
      }
      if ($st -eq 'fullscreen' -and $e.W.prevState.type -eq 'floating') {
        $p = $e.W.floatingPlacement
        $pw = $p.right - $p.left; $ph = $p.bottom - $p.top
        $via = $Monitors | Where-Object { $_.id -ne $mon.id } | ForEach-Object { $_.children } |
          Where-Object { $_.type -eq 'workspace' -and $_.isDisplayed -and $_.width -ge $pw -and $_.height -ge $ph } |
          Select-Object -First 1
        $t = [math]::Min($pw, $maxW), [math]::Min($ph, $maxH)
        [pscustomobject]@{ H = $h; Id = $e.W.id; T = $t; Key = $key; Home = $e.Ws.name; Via = $via.name }
        continue
      }
      $t = if ($st -eq 'fullscreen') {
        ($e.Ws.x + 4), ($e.Ws.y + 4), ($e.Ws.width - 8), ($e.Ws.height - 8)
      } else {
        $e.W.x, $e.W.y, $e.W.width, $e.W.height
      }
      [pscustomobject]@{ H = $h; T = $t; Key = $key }
    }
  }
}

function Wait-Settled($H) {
  $last = ''; $same = 0
  for ($i = 0; $i -lt 20 -and $same -lt 3; $i++) {
    Start-Sleep -Milliseconds 80
    $f = [DpiFix]::Frame($H)
    $k = "$($f.L),$($f.T),$($f.R),$($f.B)"
    if ($k -eq $last) { $same++ } else { $same = 0; $last = $k }
  }
}

function Start-DpiCheck {
  if (-not [DpiFix]::HasAnyUnawareWindow()) { return }
  if (-not $script:dpiActive) {
    $script:dpiSeen = @{}
    $script:dpiTries = @{}
    $script:dpiUnresp = @{}
  }
  $script:dpiActive = $true
  $script:dpiDeadline = [DateTime]::UtcNow.AddSeconds(20)
  $script:dpiNextAt = [DateTime]::UtcNow.AddMilliseconds(400)
}

function Step-DpiRepair {
  if (-not [DpiFix]::HasAnyUnawareWindow()) {
    $script:dpiActive = $false
    $script:dpiNextAt = $null
    return
  }
  $mRes = Invoke-GlazeReq 'query monitors'
  if (-not $mRes -or -not $mRes.success) {
    $script:dpiActive = $false
    $script:dpiNextAt = $null
    return
  }
  $spilled = @(Get-Spilled $mRes.data.monitors)
  if (-not $spilled) {
    $script:dpiActive = $false
    $script:dpiNextAt = $null
    return
  }
  foreach ($s in $spilled) {
    $id = [long]$s.H
    if ($script:dpiSeen[$id] -eq $s.Key -and [int]$script:dpiTries[$id] -lt 3) {
      if ([DpiFix]::IsResponsive($s.H)) {
        if (-not $s.Id) {
          [DpiFix]::Place($s.H, $s.T[0], $s.T[1], $s.T[2], $s.T[3])
        } elseif (-not $s.Home) {
          Invoke-GlazeReq "command --id $($s.Id) size --width $($s.T[0])px --height $($s.T[1])px" | Out-Null
          Invoke-GlazeReq "command --id $($s.Id) position --centered" | Out-Null
        } elseif (-not $script:dpiTries[$id]) {
          Invoke-GlazeReq "command --id $($s.Id) set-floating --centered --width $($s.T[0])px --height $($s.T[1])px" | Out-Null
        } elseif ($s.Via) {
          Invoke-GlazeReq "command --id $($s.Id) move --workspace $($s.Via)" | Out-Null
          Wait-Settled $s.H
          Invoke-GlazeReq "command --id $($s.Id) set-floating" | Out-Null
          Wait-Settled $s.H
          Invoke-GlazeReq "command --id $($s.Id) size --width $($s.T[0])px --height $($s.T[1])px" | Out-Null
          Wait-Settled $s.H
          Invoke-GlazeReq "command --id $($s.Id) move --workspace $($s.Home)" | Out-Null
        }
        $script:dpiTries[$id] = [int]$script:dpiTries[$id] + 1
        $script:dpiUnresp[$id] = 0
      } else {
        $script:dpiUnresp[$id] = [int]$script:dpiUnresp[$id] + 1
        if ([int]$script:dpiUnresp[$id] -ge 5) {
          $script:dpiTries[$id] = 3
        }
      }
    }
    $script:dpiSeen[$id] = $s.Key
  }
  $remaining = @($spilled | Where-Object { [int]$script:dpiTries[[long]$_.H] -lt 3 })
  if (-not $remaining -or [DateTime]::UtcNow -ge $script:dpiDeadline) {
    $script:dpiActive = $false
    $script:dpiNextAt = $null
  } else {
    $script:dpiNextAt = [DateTime]::UtcNow.AddMilliseconds(400)
  }
}

function Invoke-ShowDesktop {
  if ($null -eq $script:showDeskList -and (Test-Path -LiteralPath $showDeskFile)) {
    $loaded = @([IO.File]::ReadAllLines($showDeskFile) | Where-Object { $_ } | ForEach-Object { [long]$_ })
    if ($loaded.Count -gt 0) { $script:showDeskList = $loaded }
  }
  if ($script:showDeskList -and $script:showDeskList.Count -gt 0) {
    foreach ($h in $script:showDeskList) {
      [ShowDesk]::ShowWindow([IntPtr][long]$h, 9) | Out-Null
    }
    $script:showDeskList = $null
    Remove-Item -LiteralPath $showDeskFile -Force -ErrorAction SilentlyContinue
  } else {
    $minimized = New-Object System.Collections.Generic.List[long]
    foreach ($h in [ShowDesk]::Candidates()) {
      if ([ShowDesk]::ShowWindow([IntPtr]$h, 6)) { $minimized.Add($h) }
    }
    if ($minimized.Count -gt 0) {
      $script:showDeskList = $minimized.ToArray()
      [IO.File]::WriteAllLines($showDeskFile, ($script:showDeskList | ForEach-Object { "$_" }), $utf8NoBom)
    } else {
      Remove-Item -LiteralPath $showDeskFile -Force -ErrorAction SilentlyContinue
    }
  }
}

function Find-AdjacentMonitor($Monitors, $CurMon, [string]$Dir) {
  $cx = $CurMon.x + $CurMon.width / 2.0
  $cy = $CurMon.y + $CurMon.height / 2.0
  $cands = foreach ($m in $Monitors) {
    if ($m.id -eq $CurMon.id) { continue }
    $dx = ($m.x + $m.width / 2.0) - $cx
    $dy = ($m.y + $m.height / 2.0) - $cy
    $ok = switch ($Dir) {
      'left'  { $dx -lt 0 }
      'right' { $dx -gt 0 }
      'up'    { $dy -lt 0 }
      'down'  { $dy -gt 0 }
    }
    if ($ok) {
      $primary = if ($Dir -in 'left', 'right') { [math]::Abs($dx) } else { [math]::Abs($dy) }
      $secondary = if ($Dir -in 'left', 'right') { [math]::Abs($dy) } else { [math]::Abs($dx) }
      [pscustomobject]@{ Mon = $m; Primary = $primary; Secondary = $secondary }
    }
  }
  $best = $cands | Sort-Object Primary, Secondary | Select-Object -First 1
  if ($best) { return $best.Mon }
  return $null
}

function Find-MonitorForWorkspace($Monitors, [string]$WsName) {
  foreach ($m in $Monitors) {
    if ($m.children | Where-Object { $_.type -eq 'workspace' -and $_.name -eq $WsName }) {
      return $m
    }
  }
  $wsNum = 0
  if ([int]::TryParse($WsName, [ref]$wsNum) -and $wsNum -ge 1) {
    $sorted = @($Monitors | Sort-Object x)
    $idx = [math]::Floor(($wsNum - 1) / $wsPerMon)
    if ($idx -ge 0 -and $idx -lt $sorted.Count) { return $sorted[$idx] }
  }
  return $null
}

function Find-FocusedOrFirstWindow($Node) {
  $first = $null
  $stack = New-Object System.Collections.Generic.Stack[object]
  $stack.Push($Node)
  while ($stack.Count -gt 0) {
    $cur = $stack.Pop()
    if ($cur.type -eq 'window') {
      if ($cur.hasFocus) { return $cur }
      if (-not $first) { $first = $cur }
    } elseif ($cur.children) {
      for ($i = $cur.children.Count - 1; $i -ge 0; $i--) { $stack.Push($cur.children[$i]) }
    }
  }
  return $first
}

function Focus-WorkspaceNoToggle($Monitors, [string]$WsName) {
  $ws = $null
  foreach ($m in $Monitors) {
    $hit = $m.children | Where-Object { $_.type -eq 'workspace' -and $_.name -eq $WsName } | Select-Object -First 1
    if ($hit) { $ws = $hit; break }
  }
  if ($ws -and $ws.hasFocus) {
    $win = Find-FocusedOrFirstWindow $ws
    if ($win) {
      Invoke-GlazeReq "command focus --container-id $($win.id)" | Out-Null
      [ShowDesk]::FocusWindow([IntPtr][long]$win.handle)
    }
    return
  }
  Invoke-GlazeReq "command focus --workspace $WsName" | Out-Null
}

function Invoke-PipeCommand([WmPipeRequest]$Req) {
  $line = $Req.Command
  if (-not $line) { return }

  if ($line -eq 'quit') {
    $script:shouldExit = $true
    return
  }

  if ($line -eq 'show-desktop') {
    Invoke-ShowDesktop
    return
  }

  if (-not $script:ws -or -not $script:ws.IsOpen) {
    if ($line -eq 'focus-hwnd' -or $line.StartsWith('focus-hwnd ') -or $line -eq 'dump-workspaces-sync') {
      $Req.Reply('0')
    }
    return
  }

  switch -Regex ($line) {
    '^toggle-tile-float$' {
      $res = Invoke-GlazeReq 'query focused'
      if (-not $res -or -not $res.success) { return }
      $f = $res.data.focused
      if (-not $f -or $f.type -ne 'window') { return }
      if ($floatLocked -contains $f.processName) { return }
      if ($f.state.type -eq 'floating') {
        Invoke-GlazeReq "command --id $($f.id) set-tiling" | Out-Null
      } else {
        Invoke-GlazeReq "command --id $($f.id) set-floating --centered" | Out-Null
      }
      $script:borderSyncAt = [DateTime]::UtcNow.AddMilliseconds(80)
      break
    }

    '^minimize$' {
      $res = Invoke-GlazeReq 'query focused'
      if (-not $res -or -not $res.success) { return }
      $f = $res.data.focused
      if (-not $f -or $f.type -ne 'window') { return }
      $script:minStack.Add([string]$f.id)
      Save-MinStack
      Invoke-GlazeReq "command --id $($f.id) set-minimized" | Out-Null
      break
    }

    '^restore$' {
      $wRes = Invoke-GlazeReq 'query windows'
      if (-not $wRes -or -not $wRes.success) { return }
      $minimized = @($wRes.data.windows | Where-Object { $_.state.type -eq 'minimized' })
      if (-not $minimized) {
        $script:minStack.Clear()
        Save-MinStack
        return
      }
      if ($script:minStack.Count -eq 0 -and (Test-Path -LiteralPath $stackFile)) {
        foreach ($sLine in [IO.File]::ReadAllLines($stackFile)) {
          if ($sLine) { $script:minStack.Add($sLine.Trim()) }
        }
      }
      $target = $null
      for ($i = $script:minStack.Count - 1; $i -ge 0; $i--) {
        $candId = $script:minStack[$i]
        $hit = $minimized | Where-Object { $_.id -eq $candId } | Select-Object -First 1
        if ($hit) {
          $target = $hit
          $script:minStack.RemoveRange($i, $script:minStack.Count - $i)
          Save-MinStack
          break
        }
      }
      $wsRes = Invoke-GlazeReq 'query workspaces'
      $workspaces = if ($wsRes -and $wsRes.success) { @($wsRes.data.workspaces) } else { @() }
      if (-not $target) {
        $focusedWs = $workspaces | Where-Object { $_.hasFocus } | Select-Object -First 1
        if ($focusedWs) {
          foreach ($cid in $focusedWs.childFocusOrder) {
            $hit = $minimized | Where-Object { $_.id -eq $cid } | Select-Object -First 1
            if ($hit) { $target = $hit; break }
          }
        }
        if (-not $target) { $target = $minimized[0] }
      }
      if ($workspaces.Count -gt 0) {
        $targetWs = Find-WorkspaceContainingId $workspaces $target.id
        if ($targetWs -and -not $targetWs.isDisplayed) {
          Invoke-GlazeReq "command focus --workspace $($targetWs.name)" | Out-Null
        }
      }
      Invoke-GlazeReq "command --id $($target.id) toggle-minimized" | Out-Null
      Invoke-GlazeReq "command focus --container-id $($target.id)" | Out-Null
      break
    }

    '^transpose$' {
      $wRes = Invoke-GlazeReq 'query windows'
      if (-not $wRes -or -not $wRes.success) { return }
      $wins = @($wRes.data.windows)
      $f = $wins | Where-Object { $_.hasFocus -eq $true } | Select-Object -First 1
      if (-not $f -or $f.state.type -ne 'tiling') {
        Invoke-GlazeReq 'command toggle-tiling-direction' | Out-Null
        return
      }
      $siblings = @($wins | Where-Object { $_.parentId -eq $f.parentId -and $_.state.type -eq 'tiling' })
      if ($siblings.Count -ne 2) {
        Invoke-GlazeReq 'command toggle-tiling-direction' | Out-Null
        return
      }
      $other = $siblings | Where-Object { $_.id -ne $f.id } | Select-Object -First 1
      $dir = if ([math]::Abs($f.y - $other.y) -lt 5) {
        if ($other.x -lt $f.x) { 'right' } else { 'left' }
      } else {
        if ($other.y -lt $f.y) { 'down' } else { 'up' }
      }
      Invoke-GlazeReq "command --id $($f.id) toggle-tiling-direction" | Out-Null
      Invoke-GlazeReq "command --id $($other.id) move --direction $dir" | Out-Null
      break
    }

    '^swap-workspaces\s+(left|right)$' {
      $dir = $Matches[1]
      $mRes = Invoke-GlazeReq 'query monitors'
      if (-not $mRes -or -not $mRes.success) { return }
      $mons = @($mRes.data.monitors | Sort-Object x)
      $curIdx = $null
      for ($i = 0; $i -lt $mons.Count; $i++) {
        if ($mons[$i].children | Where-Object { $_.type -eq 'workspace' -and $_.hasFocus }) { $curIdx = $i }
      }
      if ($null -eq $curIdx) { return }
      $adjIdx = if ($dir -eq 'left') { $curIdx - 1 } else { $curIdx + 1 }
      if ($adjIdx -lt 0 -or $adjIdx -ge $mons.Count) { return }
      $wsCur = $mons[$curIdx].children | Where-Object { $_.type -eq 'workspace' -and $_.isDisplayed } | Select-Object -First 1
      $wsAdj = $mons[$adjIdx].children | Where-Object { $_.type -eq 'workspace' -and $_.isDisplayed } | Select-Object -First 1
      if (-not $wsCur -or -not $wsAdj) { return }
      $curWins = @(Get-WindowIds $wsCur)
      $adjWins = @(Get-WindowIds $wsAdj)
      foreach ($id in $curWins) { Invoke-GlazeReq "command --id $id move --workspace $($wsAdj.name)" | Out-Null }
      foreach ($id in $adjWins) { Invoke-GlazeReq "command --id $id move --workspace $($wsCur.name)" | Out-Null }
      Invoke-GlazeReq "command focus --workspace $($wsCur.name)" | Out-Null
      $script:recenterAt = [DateTime]::UtcNow.AddMilliseconds(350)
      break
    }

    '^sync-border$' {
      $script:borderForceSync = $true
      $script:borderSyncAt = [DateTime]::UtcNow.AddMilliseconds(150)
      break
    }

    '^rehome$' {
      Invoke-RehomeWorkspaces
      break
    }

    '^dump-workspaces(-sync)?$' {
      $sync = [bool]$Matches[1]
      $rawRes = Invoke-GlazeReqRaw 'query workspaces'
      if ($rawRes -and $rawRes.Raw) {
        $tmp = "$workspacesDumpFile.tmp"
        [IO.File]::WriteAllText($tmp, $rawRes.Raw, $utf8NoBom)
        Move-Item -LiteralPath $tmp -Destination $workspacesDumpFile -Force -ErrorAction SilentlyContinue
        if ($sync) { $Req.Reply('1') }
      } elseif ($sync) {
        $Req.Reply('0')
      }
      break
    }

    '^session-workspace (\d+) (focus|move) ([np0-9]|left|down|up|right)( raw)?$' {
      $hwnd = [long]$Matches[1]
      $action = $Matches[2]
      $key = $Matches[3]
      $raw = $Matches[4]

      $f = (Invoke-GlazeReq 'query focused').data.focused
      $managed = $f -and $f.type -eq 'window' -and [long]$f.handle -eq $hwnd
      if (-not $managed -and [long][ShowDesk]::GetForegroundWindow() -ne $hwnd) { return }

      # GlazeWM ignores even IPC move/focus commands while raw F13 has it paused.
      $resume = $raw -and (Invoke-GlazeReq 'query paused').data
      if ($resume -and -not (Invoke-GlazeReq 'command wm-toggle-pause').success) { return }
      try {
        if ($managed) {
          if ($key -in 'left', 'down', 'up', 'right') {
            $flag = if ($action -eq 'focus' -and $f.state.type -eq 'floating') { '--workspace-in-direction' } else { '--direction' }
            Invoke-GlazeReq "command --id $($f.id) $action $flag $key" | Out-Null
            return
          }
          $target = switch ($key) {
            'n' { '--next-active-workspace-on-monitor' }
            'p' { '--prev-active-workspace-on-monitor' }
            '0' { '--workspace 10' }
            default { "--workspace $key" }
          }
          if ($action -eq 'move') {
            $result = Invoke-GlazeReq "command --id $($f.id) move $target"
            if (-not $result.success) { return }
          }
          Invoke-GlazeReq "command focus $target" | Out-Null
          return
        }

        $mRes = Invoke-GlazeReq 'query monitors'
        if (-not $mRes -or -not $mRes.success) { return }
        $mons = @($mRes.data.monitors | Sort-Object x)
        if (-not $mons.Count) { return }
        $rect = [DpiFix]::Frame([IntPtr]$hwnd)
        $cx = [int](($rect.L + $rect.R) / 2)
        $cy = [int](($rect.T + $rect.B) / 2)
        $curMon = $mons | Where-Object {
          $cx -ge $_.x -and $cx -lt ($_.x + $_.width) -and $cy -ge $_.y -and $cy -lt ($_.y + $_.height)
        } | Select-Object -First 1
        if (-not $curMon) { $curMon = $mons[0] }

        if ($action -eq 'focus') {
          if ($key -in 'left', 'down', 'up', 'right') {
            $targetMon = Find-AdjacentMonitor $mons $curMon $key
            if ($targetMon) {
              $ws = $targetMon.children | Where-Object { $_.type -eq 'workspace' -and $_.isDisplayed } | Select-Object -First 1
              if ($ws) { Focus-WorkspaceNoToggle $mons $ws.name }
            }
            return
          }
          if ($key -in 'n', 'p') {
            $activeWs = @($curMon.children | Where-Object { $_.type -eq 'workspace' } | Sort-Object {
              $n = 0; if ([int]::TryParse("$($_.name)", [ref]$n)) { $n } else { 999 }
            })
            if ($activeWs.Count -lt 2) { return }
            $curIdx = 0
            for ($i = 0; $i -lt $activeWs.Count; $i++) {
              if ($activeWs[$i].isDisplayed) { $curIdx = $i; break }
            }
            $step = if ($key -eq 'n') { 1 } else { -1 }
            $ws = $activeWs[($curIdx + $step + $activeWs.Count) % $activeWs.Count]
            [ShowDesk]::ShowWindow([IntPtr]$hwnd, 6) | Out-Null
            Focus-WorkspaceNoToggle $mons $ws.name
            return
          }
          $wsName = if ($key -eq '0') { '10' } else { $key }
          $targetMon = Find-MonitorForWorkspace $mons $wsName
          if ($targetMon -and $targetMon.id -eq $curMon.id) {
            [ShowDesk]::ShowWindow([IntPtr]$hwnd, 6) | Out-Null
          }
          Focus-WorkspaceNoToggle $mons $wsName
          return
        }

        $wsName = $null
        $targetMon = $null
        if ($key -in 'left', 'down', 'up', 'right') {
          $targetMon = Find-AdjacentMonitor $mons $curMon $key
        } elseif ($key -match '^[0-9]$') {
          $wsName = if ($key -eq '0') { '10' } else { $key }
          $targetMon = Find-MonitorForWorkspace $mons $wsName
        }
        if ($targetMon -and $targetMon.id -ne $curMon.id) {
          $focusWs = if ($wsName) { $wsName } else {
            ($targetMon.children | Where-Object { $_.type -eq 'workspace' -and $_.isDisplayed } | Select-Object -First 1).name
          }
          if ($focusWs) { Focus-WorkspaceNoToggle $mons $focusWs }
          [DpiFix]::Place([IntPtr]$hwnd, $targetMon.x, $targetMon.y, $targetMon.width, $targetMon.height)
          [ShowDesk]::FocusWindow([IntPtr]$hwnd)
        }
      } finally {
        if ($resume) { Invoke-GlazeReq 'command wm-toggle-pause' | Out-Null }
      }
      break
    }

    '^focus-hwnd\s+(\d+)$' {
      $hwnd = [long]$Matches[1]
      $wsRes = Invoke-GlazeReq 'query workspaces'
      if ($wsRes -and $wsRes.success) {
        foreach ($ws in $wsRes.data.workspaces) {
          if (Find-WorkspaceContainingHwnd $ws $hwnd) {
            $cRes = Invoke-GlazeReq "command focus --workspace $($ws.name)"
            $Req.Reply($(if ($cRes -and $cRes.success) { '1' } else { '0' }))
            return
          }
        }
      }
      $Req.Reply('0')
      break
    }

    '^glaze\s+(.+)$' {
      Invoke-GlazeReq "command $($Matches[1])" | Out-Null
      break
    }
  }
}

$script:lastFocusedMonId = $null

function Sync-IgnoredSessionFocus($Focused) {
  $mRes = Invoke-GlazeReq 'query monitors'
  if (-not $mRes -or -not $mRes.success) { return }
  $mon = $mRes.data.monitors | Where-Object { $_.hasFocus } | Select-Object -First 1
  if (-not $mon) { return }
  $changedMon = ($null -ne $script:lastFocusedMonId -and $mon.id -ne $script:lastFocusedMonId)
  $script:lastFocusedMonId = $mon.id
  if (($Focused -and $Focused.type -eq 'workspace') -or $changedMon) {
    $tilon = [ShowDesk]::FindVisibleTilonOnMonitor($mon.x, $mon.y, $mon.width, $mon.height)
    if ($tilon -ne [IntPtr]::Zero -and [ShowDesk]::GetForegroundWindow() -ne $tilon) {
      [ShowDesk]::FocusWindow($tilon)
    }
  }
}

function Invoke-GlazeEvent($Ev) {
  if (-not $Ev -or -not $Ev.eventType) { return }
  switch ($Ev.eventType) {
    'focus_changed' {
      if ($Ev.focusedContainer) {
        Sync-BorderState $Ev.focusedContainer
        Sync-IgnoredSessionFocus $Ev.focusedContainer
      } else {
        Sync-BorderState $null
      }
      break
    }
    'focused_container_moved' {
      $script:recenterAt = [DateTime]::UtcNow.AddMilliseconds(350)
      Start-DpiCheck
      break
    }
    'monitor_added' {
      $script:rehomeAt = [DateTime]::UtcNow.AddMilliseconds(2500)
      break
    }
    'monitor_removed' {
      $script:rehomeAt = [DateTime]::UtcNow.AddMilliseconds(2500)
      break
    }
    'window_managed' {
      Start-DpiCheck
      break
    }
    'workspace_updated' {
      Start-DpiCheck
      break
    }
    'application_exiting' {
      if ($script:ws) { $script:ws.Dispose() }
      $script:ws = $null
      $script:wsTask = $null
      break
    }
  }
}

function Get-NextTimerMs {
  $earliest = $null
  foreach ($dt in @($script:borderSyncAt, $script:recenterAt, $script:rehomeAt, $script:dpiNextAt)) {
    if ($null -ne $dt -and ($null -eq $earliest -or $dt -lt $earliest)) {
      $earliest = $dt
    }
  }
  if ($null -eq $earliest) { return -1 }
  $ms = [int][Math]::Ceiling(($earliest - [DateTime]::UtcNow).TotalMilliseconds)
  if ($ms -lt 0) { return 0 }
  return $ms
}

function Invoke-DueTimers {
  $now = [DateTime]::UtcNow
  if ($null -ne $script:borderSyncAt -and $now -ge $script:borderSyncAt) {
    $script:borderSyncAt = $null
    if ($script:borderForceSync) {
      $script:borderForceSync = $false
      $script:lastMode = $null
      $script:lastOffset = $null
    }
    Sync-BorderState $null
  }
  if ($null -ne $script:recenterAt -and [DateTime]::UtcNow -ge $script:recenterAt) {
    $script:recenterAt = $null
    Invoke-RecenterFloating
  }
  if ($null -ne $script:rehomeAt -and [DateTime]::UtcNow -ge $script:rehomeAt) {
    $script:rehomeAt = $null
    Invoke-RehomeWorkspaces
  }
  if ($script:dpiActive -and $null -ne $script:dpiNextAt -and [DateTime]::UtcNow -ge $script:dpiNextAt) {
    Step-DpiRepair
  }
}

$pipe = New-Object WmPipeServer($pipeName)
$pipeTask = $pipe.WaitAsync()
$backoffSchedule = @(500, 1000, 2000, 5000)
$backoffIdx = 0

try {
  while (-not $script:shouldExit) {
    if (-not $script:ws -or -not $script:ws.IsOpen) {
      $client = New-Object WmWsClient
      $connected = $false
      try {
        $client.ConnectAsync('ws://127.0.0.1:6123', 1500).GetAwaiter().GetResult()
        $connected = $client.IsOpen
      } catch {
        $connected = $false
      }

      if ($connected) {
        $backoffIdx = 0
        $script:ws = $client
        $script:wsTask = $script:ws.ReceiveAsync()
        $sub = Invoke-GlazeReq 'sub --events focus_changed monitor_added monitor_removed window_managed focused_container_moved workspace_updated application_exiting'
        if (-not $sub -or -not $sub.success) {
          $script:ws.Dispose()
          $script:ws = $null
          $script:wsTask = $null
        } else {
          $script:lastMode = $null
          $script:lastOffset = $null
          Sync-BorderState $null
          Start-DpiCheck
        }
      } else {
        $client.Dispose()
        $waitMs = $backoffSchedule[[Math]::Min($backoffIdx, $backoffSchedule.Count - 1)]
        $backoffIdx++
        $delayTask = [System.Threading.Tasks.Task]::Delay($waitMs)
        [void][System.Threading.Tasks.Task]::WhenAny($pipeTask, $delayTask).GetAwaiter().GetResult()
        if ($pipeTask.IsCompleted) {
          $pipe.DrainSignal()
          while ($null -ne ($req = $pipe.TryDequeue())) {
            try { Invoke-PipeCommand $req } finally { $req.Dispose() }
          }
          $pipeTask = $pipe.WaitAsync()
        }
        continue
      }
    }

    while ($script:eventQueue.Count -gt 0) {
      Invoke-GlazeEvent ($script:eventQueue.Dequeue())
    }
    Invoke-DueTimers
    if ($script:shouldExit -or -not $script:ws -or -not $script:ws.IsOpen) { continue }

    if ($null -eq $script:wsTask) {
      $script:wsTask = $script:ws.ReceiveAsync()
    }

    $nextMs = Get-NextTimerMs
    if ($nextMs -eq 0) {
      Invoke-DueTimers
      continue
    }

    if ($nextMs -gt 0) {
      $timerTask = [System.Threading.Tasks.Task]::Delay($nextMs)
      $done = [System.Threading.Tasks.Task]::WhenAny($script:wsTask, $pipeTask, $timerTask).GetAwaiter().GetResult()
    } else {
      $done = [System.Threading.Tasks.Task]::WhenAny($script:wsTask, $pipeTask).GetAwaiter().GetResult()
    }

    if ($pipeTask.IsCompleted) {
      $pipe.DrainSignal()
      while ($null -ne ($req = $pipe.TryDequeue())) {
        try { Invoke-PipeCommand $req } finally { $req.Dispose() }
      }
      $pipeTask = $pipe.WaitAsync()
    }

    if ($null -ne $script:wsTask -and $script:wsTask.IsCompleted) {
      $raw = $null
      try { $raw = $script:wsTask.GetAwaiter().GetResult() } catch { $raw = $null }
      if ($null -eq $raw) {
        if ($script:ws) { $script:ws.Dispose() }
        $script:ws = $null
        $script:wsTask = $null
        continue
      }
      $script:wsTask = $script:ws.ReceiveAsync()
      $msg = $raw | ConvertFrom-Json
      if ($msg -and $msg.messageType -eq 'event_subscription' -and $msg.data) {
        Invoke-GlazeEvent $msg.data
      }
    }

    while ($script:eventQueue.Count -gt 0) {
      Invoke-GlazeEvent ($script:eventQueue.Dequeue())
    }
    Invoke-DueTimers
  }
} finally {
  $pipe.Dispose()
  if ($script:ws) { $script:ws.Dispose() }
  if (Test-Path -LiteralPath $pidFile) {
    if ([IO.File]::ReadAllText($pidFile).Trim() -eq "$PID") {
      Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
    }
  }
  try { $mutex.ReleaseMutex() } catch {}
  $mutex.Dispose()
}
