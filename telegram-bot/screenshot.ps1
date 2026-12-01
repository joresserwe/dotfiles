param([int]$Only = -1, [int]$Width = 1280)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type 'using System;using System.Runtime.InteropServices;public static class Dpi{[DllImport("user32.dll")]public static extern bool SetProcessDpiAwarenessContext(IntPtr v);}'
[void][Dpi]::SetProcessDpiAwarenessContext([IntPtr](-4))

$dir = Join-Path $env:TEMP 'tg-screen'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
Get-ChildItem -LiteralPath $dir -Filter *.png | Remove-Item -Force
$stamp = Get-Date -Format 'HHmmssfff'
$screens = [System.Windows.Forms.Screen]::AllScreens | Sort-Object { $_.Bounds.X }
for ($i = 0; $i -lt $screens.Count; $i++) {
  if ($Only -ge 0 -and $i -ne $Only) { continue }
  $b = $screens[$i].Bounds
  $full = New-Object System.Drawing.Bitmap $b.Width, $b.Height
  $g = [System.Drawing.Graphics]::FromImage($full)
  $g.CopyFromScreen($b.X, $b.Y, 0, 0, $b.Size)
  $w = [Math]::Min($Width, $b.Width)
  $h = [int][Math]::Round($b.Height * $w / $b.Width)
  $small = New-Object System.Drawing.Bitmap $w, $h
  $sg = [System.Drawing.Graphics]::FromImage($small)
  $sg.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
  $sg.DrawImage($full, 0, 0, $w, $h)
  $path = Join-Path $dir "shot-$stamp-$i.png"
  $small.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
  $g.Dispose(); $sg.Dispose(); $full.Dispose(); $small.Dispose()
  "$i $($b.X) $($b.Y) $($b.Width) $($b.Height) $w $h $($screens.Count) $path"
}
