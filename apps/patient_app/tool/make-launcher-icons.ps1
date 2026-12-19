# Rebuilds the Android launcher icons from branding\logo-source.png (run from apps\patient_app: powershell -File tool\make-launcher-icons.ps1).
# Needs only Windows PowerShell (System.Drawing). If you replace the logo with a bigger, sharper picture, run this again.
Add-Type -AssemblyName System.Drawing
$app = Split-Path -Parent $PSScriptRoot
$src = [System.Drawing.Bitmap]::FromFile((Join-Path $app 'branding\logo-source.png'))
$res = Join-Path $app 'android\app\src\main\res'

# The picture's own flat background colour is also the icon's background.
$bg = $src.GetPixel(2, 2)
# Where the drawing is: everything that differs from the background.
$minx = $src.Width; $miny = $src.Height; $maxx = 0; $maxy = 0
for ($y = 0; $y -lt $src.Height; $y++) { for ($x = 0; $x -lt $src.Width; $x++) {
    $c = $src.GetPixel($x, $y)
    if ([Math]::Abs($c.R - $bg.R) + [Math]::Abs($c.G - $bg.G) + [Math]::Abs($c.B - $bg.B) -gt 40) {
      if ($x -lt $minx) { $minx = $x }; if ($x -gt $maxx) { $maxx = $x }; if ($y -lt $miny) { $miny = $y }; if ($y -gt $maxy) { $maxy = $y } } } }
$crop = New-Object System.Drawing.Rectangle $minx, $miny, ($maxx - $minx + 1), ($maxy - $miny + 1)

function New-Icon([int]$size, [double]$share, [bool]$round) {
  $bmp = New-Object System.Drawing.Bitmap $size, $size, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.SmoothingMode = 'HighQuality'; $g.InterpolationMode = 'HighQualityBicubic'; $g.PixelOffsetMode = 'HighQuality'
  $g.Clear([System.Drawing.Color]::Transparent)
  $brush = New-Object System.Drawing.SolidBrush $bg
  if ($round) {
    $r = [int]($size * 0.22); $d = $r * 2
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $path.AddArc(0, 0, $d, $d, 180, 90); $path.AddArc($size - $d, 0, $d, $d, 270, 90)
    $path.AddArc($size - $d, $size - $d, $d, $d, 0, 90); $path.AddArc(0, $size - $d, $d, $d, 90, 90); $path.CloseFigure()
    $g.FillPath($brush, $path)
  } else { $g.FillRectangle($brush, 0, 0, $size, $size) }
  # Fit the drawing inside $share of the square, centred.
  $scale = ($size * $share) / [Math]::Max($crop.Width, $crop.Height)
  $w = $crop.Width * $scale; $h = $crop.Height * $scale
  $dest = New-Object System.Drawing.RectangleF (($size - $w) / 2), (($size - $h) / 2), $w, $h
  $attr = New-Object System.Drawing.Imaging.ImageAttributes
  $attr.SetWrapMode([System.Drawing.Drawing2D.WrapMode]::TileFlipXY)
  $g.DrawImage($src, [System.Drawing.Point[]]@(
      (New-Object System.Drawing.Point ([int]$dest.Left), ([int]$dest.Top)),
      (New-Object System.Drawing.Point ([int]($dest.Left + $dest.Width)), ([int]$dest.Top)),
      (New-Object System.Drawing.Point ([int]$dest.Left), ([int]($dest.Top + $dest.Height)))), $crop, [System.Drawing.GraphicsUnit]::Pixel, $attr)
  $g.Dispose(); $bmp
}

$legacy = @{ mdpi = 48; hdpi = 72; xhdpi = 96; xxhdpi = 144; xxxhdpi = 192 }
$adaptive = @{ mdpi = 108; hdpi = 162; xhdpi = 216; xxhdpi = 324; xxxhdpi = 432 }
foreach ($d in $legacy.Keys) {
  $dir = Join-Path $res "mipmap-$d"; New-Item -ItemType Directory -Force $dir | Out-Null
  $b = New-Icon $legacy[$d] 0.74 $true;   $b.Save((Join-Path $dir 'ic_launcher.png'), [System.Drawing.Imaging.ImageFormat]::Png); $b.Dispose()
  # Adaptive icons are cropped to a shape by the phone; only the middle two thirds is always visible.
  $f = New-Icon $adaptive[$d] 0.52 $false; $f.Save((Join-Path $dir 'ic_launcher_foreground.png'), [System.Drawing.Imaging.ImageFormat]::Png); $f.Dispose()
}
$any = Join-Path $res 'mipmap-anydpi-v26'; New-Item -ItemType Directory -Force $any | Out-Null
$hex = '#{0:X2}{1:X2}{2:X2}' -f $bg.R, $bg.G, $bg.B
$utf8 = New-Object System.Text.UTF8Encoding($false)
[IO.File]::WriteAllText((Join-Path $any 'ic_launcher.xml'), @"
<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/ic_launcher_background"/>
    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>
</adaptive-icon>
"@, $utf8)
$values = Join-Path $res 'values'; New-Item -ItemType Directory -Force $values | Out-Null
[IO.File]::WriteAllText((Join-Path $values 'ic_launcher_background.xml'), @"
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="ic_launcher_background">$hex</color>
</resources>
"@, $utf8)
$src.Dispose()
"Icons written. Background $hex, drawing cropped to $($crop.Width)x$($crop.Height)."