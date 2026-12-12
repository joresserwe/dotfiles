param(
    [switch]$Once
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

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

$wpSource = @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

public static class WallpaperPalette {
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left, Top, Right, Bottom; }
    delegate bool MonitorEnumProc(IntPtr monitor, IntPtr dc, ref RECT rect, IntPtr data);
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")] static extern bool EnumDisplayMonitors(IntPtr dc, IntPtr clip, MonitorEnumProc callback, IntPtr data);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)] static extern int RegOpenKeyEx(IntPtr hKey, string subKey, uint options, int samDesired, out IntPtr result);
    [DllImport("advapi32.dll")] static extern int RegNotifyChangeKeyValue(IntPtr hKey, bool watchSubtree, uint notifyFilter, IntPtr hEvent, bool asynchronous);
    [DllImport("advapi32.dll")] static extern int RegCloseKey(IntPtr hKey);
    [DllImport("kernel32.dll")] static extern IntPtr CreateEvent(IntPtr attrs, bool manualReset, bool initialState, string name);
    [DllImport("kernel32.dll")] static extern uint WaitForSingleObject(IntPtr handle, uint milliseconds);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);

    public static void Init() { SetProcessDpiAwarenessContext(new IntPtr(-4)); }

    public static void WaitForDesktopChange(int timeoutMs) {
        IntPtr key;
        if (RegOpenKeyEx(new IntPtr(unchecked((int)0x80000001)), @"Control Panel\Desktop", 0, 0x0010, out key) != 0) {
            System.Threading.Thread.Sleep(timeoutMs);
            return;
        }
        IntPtr evt = CreateEvent(IntPtr.Zero, true, false, null);
        try {
            if (evt != IntPtr.Zero && RegNotifyChangeKeyValue(key, false, 0x00000004u, evt, true) == 0) {
                WaitForSingleObject(evt, (uint)timeoutMs);
            } else {
                System.Threading.Thread.Sleep(timeoutMs);
            }
        } finally {
            if (evt != IntPtr.Zero) CloseHandle(evt);
            RegCloseKey(key);
        }
    }

    public static List<Rectangle> Monitors() {
        var list = new List<Rectangle>();
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (IntPtr m, IntPtr dc, ref RECT r, IntPtr d) => {
            list.Add(Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom));
            return true;
        }, IntPtr.Zero);
        return list;
    }

    public static string Signature() {
        var sb = new StringBuilder();
        foreach (var m in Monitors()) sb.Append(m.X).Append(',').Append(m.Y).Append(',').Append(m.Width).Append(',').Append(m.Height).Append(';');
        return sb.ToString();
    }

    struct Rgb { public double R, G, B; }

    static Rgb[] Sample(Image img, RectangleF src, int w, int h) {
        var pixels = new Rgb[w * h];
        using (var bmp = new Bitmap(w, h, PixelFormat.Format32bppArgb))
        using (var g = Graphics.FromImage(bmp))
        using (var attrs = new ImageAttributes()) {
            attrs.SetWrapMode(WrapMode.TileFlipXY);
            g.InterpolationMode = InterpolationMode.HighQualityBilinear;
            g.PixelOffsetMode = PixelOffsetMode.Half;
            g.DrawImage(img, new Rectangle(0, 0, w, h), src.X, src.Y, src.Width, src.Height, GraphicsUnit.Pixel, attrs);
            var data = bmp.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
            var raw = new byte[data.Stride * h];
            Marshal.Copy(data.Scan0, raw, 0, raw.Length);
            bmp.UnlockBits(data);
            int idx = 0;
            for (int y = 0; y < h; y++)
                for (int x = 0; x < w; x++) {
                    int i = y * data.Stride + x * 4;
                    pixels[idx++] = new Rgb { R = raw[i + 2] / 255.0, G = raw[i + 1] / 255.0, B = raw[i] / 255.0 };
                }
        }
        return pixels;
    }

    static void ToHsl(Rgb c, out double h, out double s, out double l) {
        double max = Math.Max(c.R, Math.Max(c.G, c.B)), min = Math.Min(c.R, Math.Min(c.G, c.B));
        l = (max + min) / 2;
        double d = max - min;
        h = 0; s = 0;
        if (d > 1e-6) {
            s = Math.Min(1, d / (1 - Math.Abs(2 * l - 1)));
            if (max == c.R) h = 60 * (((c.G - c.B) / d + 6) % 6);
            else if (max == c.G) h = 60 * ((c.B - c.R) / d + 2);
            else h = 60 * ((c.R - c.G) / d + 4);
        }
    }

    static string FromHsl(double h, double s, double l) {
        double c = (1 - Math.Abs(2 * l - 1)) * s, x = c * (1 - Math.Abs(h / 60 % 2 - 1)), m = l - c / 2;
        double r = 0, g = 0, b = 0;
        if (h < 60) { r = c; g = x; } else if (h < 120) { r = x; g = c; } else if (h < 180) { g = c; b = x; }
        else if (h < 240) { g = x; b = c; } else if (h < 300) { r = x; b = c; } else { r = c; b = x; }
        return string.Format("{0} {1} {2}", (int)Math.Round((r + m) * 255), (int)Math.Round((g + m) * 255), (int)Math.Round((b + m) * 255));
    }

    static string Background(Rgb[] pixels) {
        double r = 0, g = 0, b = 0;
        foreach (var p in pixels) { r += p.R; g += p.G; b += p.B; }
        double h, s, l;
        ToHsl(new Rgb { R = r / pixels.Length, G = g / pixels.Length, B = b / pixels.Length }, out h, out s, out l);
        return FromHsl(h, Math.Min(0.45, s * 1.5), 0.10);
    }

    struct WeightedHue { public double H, S, W; }

    static string Accent(Rgb[] pixels) {
        const int bins = 36;
        var weight = new double[bins];
        var hsls = new List<WeightedHue>(pixels.Length);
        foreach (var p in pixels) {
            double h, s, l;
            ToHsl(p, out h, out s, out l);
            if (s < 0.2 || l < 0.1 || l > 0.92) continue;
            double w = s * (1 - Math.Abs(2 * l - 1));
            hsls.Add(new WeightedHue { H = h, S = s, W = w });
            weight[(int)(h / 360 * bins) % bins] += w;
        }
        int best = 0;
        double bestScore = 0;
        for (int i = 0; i < bins; i++) {
            double score = weight[(i + bins - 1) % bins] + weight[i] + weight[(i + 1) % bins];
            if (score > bestScore) { bestScore = score; best = i; }
        }
        if (bestScore < pixels.Length * 0.01) return null;
        double sx = 0, sy = 0, ss = 0, sw = 0;
        foreach (var p in hsls) {
            int bin = (int)(p.H / 360 * bins) % bins;
            int dist = Math.Abs(bin - best);
            if (Math.Min(dist, bins - dist) > 1) continue;
            double rad = p.H * Math.PI / 180;
            sx += Math.Cos(rad) * p.W; sy += Math.Sin(rad) * p.W; ss += p.S * p.W; sw += p.W;
        }
        double hue = (Math.Atan2(sy, sx) * 180 / Math.PI + 360) % 360;
        return FromHsl(hue, Math.Max(0.5, Math.Min(0.75, ss / sw)), 0.70);
    }

    public static string Compute(string path, bool span) {
        var monitors = Monitors();
        if (monitors.Count == 0) return "[]";
        var virt = monitors[0];
        foreach (var m in monitors) virt = Rectangle.Union(virt, m);
        string result;
        using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
        using (var img = Image.FromStream(stream, false, false)) {
            var sb = new StringBuilder("[");
            foreach (var m in monitors) {
                RectangleF src = new RectangleF(0, 0, img.Width, img.Height);
                if (span) {
                    float kx = (float)img.Width / virt.Width, ky = (float)img.Height / virt.Height;
                    src = new RectangleF((m.X - virt.X) * kx, (m.Y - virt.Y) * ky, m.Width * kx, m.Height * ky);
                }
                var strip = new RectangleF(src.X, src.Y, src.Width, src.Height * 0.08f);
                string bg = Background(Sample(img, strip, 48, 6));
                string accent = Accent(Sample(img, src, 64, 36));
                if (sb.Length > 1) sb.Append(',');
                sb.AppendFormat("{{\"x\":{0},\"y\":{1},\"w\":{2},\"h\":{3},\"bg\":\"{4}\",\"accent\":{5}}}",
                    m.X, m.Y, m.Width, m.Height, bg, accent == null ? "null" : "\"" + accent + "\"");
            }
            result = sb.Append(']').ToString();
        }
        GC.Collect();
        return result;
    }
}
'@

Import-CachedType 'wallpaper-palette' 'WallpaperPalette' $wpSource @('System', 'System.Drawing')
[WallpaperPalette]::Init()

if ($Once) {
    $desktop = Get-ItemProperty 'HKCU:\Control Panel\Desktop'
    $path = $desktop.WallPaper
    $span = $desktop.WallpaperStyle -eq '22'
    $screens = if ($path -and (Test-Path -LiteralPath $path)) { [WallpaperPalette]::Compute($path, $span) } else { '[]' }
    [Console]::WriteLine("{`"screens`":$screens}")
    exit 0
}

$stdin = [Console]::OpenStandardInput()
$request = [byte[]]::new(1)
$read = $stdin.ReadAsync($request, 0, 1)
$beat = [DateTime]::UtcNow
$last = $null

while ($true) {
    if ($read.IsCompleted) {
        if ($read.IsFaulted -or $read.Result -eq 0) { break }
        $beat = [DateTime]::UtcNow
        $read = $stdin.ReadAsync($request, 0, 1)
    } elseif (([DateTime]::UtcNow - $beat).TotalSeconds -gt 75) { break }

    try {
        $desktop = Get-ItemProperty 'HKCU:\Control Panel\Desktop'
        $path = $desktop.WallPaper
        $span = $desktop.WallpaperStyle -eq '22'
        $stamp = if ($path -and (Test-Path -LiteralPath $path)) { (Get-Item -LiteralPath $path).LastWriteTimeUtc } else { $null }
        $key = "$path|$($stamp.Ticks)|$span|$([WallpaperPalette]::Signature())"
        if ($key -ne $last -and (!$stamp -or ([DateTime]::UtcNow - $stamp).TotalSeconds -gt 1)) {
            $screens = if ($stamp) { [WallpaperPalette]::Compute($path, $span) } else { '[]' }
            [Console]::WriteLine("{`"screens`":$screens}")
            $last = $key
        }
    } catch {}
    [WallpaperPalette]::WaitForDesktopChange(30000)
}
