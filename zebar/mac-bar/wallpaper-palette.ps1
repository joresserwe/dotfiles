$ErrorActionPreference = 'Stop'
Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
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

    public static void Init() { SetProcessDpiAwarenessContext(new IntPtr(-4)); }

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

    static List<double[]> Sample(Image img, RectangleF src, int w, int h) {
        var pixels = new List<double[]>(w * h);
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
            for (int y = 0; y < h; y++)
                for (int x = 0; x < w; x++) {
                    int i = y * data.Stride + x * 4;
                    pixels.Add(new double[] { raw[i + 2] / 255.0, raw[i + 1] / 255.0, raw[i] / 255.0 });
                }
        }
        return pixels;
    }

    static double[] ToHsl(double[] c) {
        double max = Math.Max(c[0], Math.Max(c[1], c[2])), min = Math.Min(c[0], Math.Min(c[1], c[2]));
        double l = (max + min) / 2, d = max - min, h = 0, s = 0;
        if (d > 1e-6) {
            s = d / (1 - Math.Abs(2 * l - 1));
            if (max == c[0]) h = 60 * (((c[1] - c[2]) / d + 6) % 6);
            else if (max == c[1]) h = 60 * ((c[2] - c[0]) / d + 2);
            else h = 60 * ((c[0] - c[1]) / d + 4);
        }
        return new double[] { h, Math.Min(1, s), l };
    }

    static string FromHsl(double h, double s, double l) {
        double c = (1 - Math.Abs(2 * l - 1)) * s, x = c * (1 - Math.Abs(h / 60 % 2 - 1)), m = l - c / 2;
        double r = 0, g = 0, b = 0;
        if (h < 60) { r = c; g = x; } else if (h < 120) { r = x; g = c; } else if (h < 180) { g = c; b = x; }
        else if (h < 240) { g = x; b = c; } else if (h < 300) { r = x; b = c; } else { r = c; b = x; }
        return string.Format("{0} {1} {2}", (int)Math.Round((r + m) * 255), (int)Math.Round((g + m) * 255), (int)Math.Round((b + m) * 255));
    }

    static string Background(List<double[]> pixels) {
        double r = 0, g = 0, b = 0;
        foreach (var p in pixels) { r += p[0]; g += p[1]; b += p[2]; }
        var hsl = ToHsl(new double[] { r / pixels.Count, g / pixels.Count, b / pixels.Count });
        return FromHsl(hsl[0], Math.Min(0.45, hsl[1] * 1.5), 0.10);
    }

    static string Accent(List<double[]> pixels) {
        const int bins = 36;
        var weight = new double[bins];
        var hsls = new List<double[]>(pixels.Count);
        foreach (var p in pixels) {
            var hsl = ToHsl(p);
            if (hsl[1] < 0.2 || hsl[2] < 0.1 || hsl[2] > 0.92) continue;
            double w = hsl[1] * (1 - Math.Abs(2 * hsl[2] - 1));
            hsls.Add(new double[] { hsl[0], hsl[1], w });
            weight[(int)(hsl[0] / 360 * bins) % bins] += w;
        }
        int best = 0;
        double bestScore = 0;
        for (int i = 0; i < bins; i++) {
            double score = weight[(i + bins - 1) % bins] + weight[i] + weight[(i + 1) % bins];
            if (score > bestScore) { bestScore = score; best = i; }
        }
        if (bestScore < pixels.Count * 0.01) return null;
        double sx = 0, sy = 0, ss = 0, sw = 0;
        foreach (var p in hsls) {
            int bin = (int)(p[0] / 360 * bins) % bins;
            int dist = Math.Abs(bin - best);
            if (Math.Min(dist, bins - dist) > 1) continue;
            double rad = p[0] * Math.PI / 180;
            sx += Math.Cos(rad) * p[2]; sy += Math.Sin(rad) * p[2]; ss += p[1] * p[2]; sw += p[2];
        }
        double hue = (Math.Atan2(sy, sx) * 180 / Math.PI + 360) % 360;
        return FromHsl(hue, Math.Max(0.5, Math.Min(0.75, ss / sw)), 0.70);
    }

    public static string Compute(string path, bool span) {
        var monitors = Monitors();
        if (monitors.Count == 0) return "[]";
        var virt = monitors[0];
        foreach (var m in monitors) virt = Rectangle.Union(virt, m);
        using (var stream = new MemoryStream(File.ReadAllBytes(path)))
        using (var img = Image.FromStream(stream)) {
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
            return sb.Append(']').ToString();
        }
    }
}
'@
[WallpaperPalette]::Init()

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
    } elseif (([DateTime]::UtcNow - $beat).TotalSeconds -gt 20) { break }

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
    Start-Sleep -Seconds 2
}
