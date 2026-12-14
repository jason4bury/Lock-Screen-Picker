<#
.SYNOPSIS
    Draws Lock Screen Picker's icon: a white picture (hills and a sun) with a padlock on it, on a solid rounded tile in the app's colour.

.DESCRIPTION
    Writes assets\Lock-Screen-Picker.ico (16, 20, 24, 32, 40, 48 and 64 pixels as bitmaps, each drawn at its own
    size so small ones stay sharp, and 256 pixels as PNG) and assets\Lock-Screen-Picker.png (256 pixels, for the
    README and About box). The tile fills the whole square, so the taskbar icon is full size and solid. Run it
    again with -Colour when the app's colour changes ($script:AccentColour in src\Lock-Screen-Picker.ps1).

.EXAMPLE
    .\tools\Make-Icon.ps1 -Colour '#4A5A70'

.NOTES
    Copyright (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
#>

#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidatePattern('^#[0-9A-Fa-f]{6}$')][string]$Colour = '#4A5A70',
    [string]$OutDir = '',   # empty: the repo's assets folder
    [string]$Name = 'Lock-Screen-Picker'
)

$ErrorActionPreference = 'Stop'
if (-not $OutDir) { $OutDir = Join-Path (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)) 'assets' }
Add-Type -AssemblyName System.Drawing

function New-RoundRect([float]$X, [float]$Y, [float]$W, [float]$H, [float]$R) {
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    $d = 2 * $R
    $p.AddArc($X, $Y, $d, $d, 180, 90); $p.AddArc($X + $W - $d, $Y, $d, $d, 270, 90)
    $p.AddArc($X + $W - $d, $Y + $H - $d, $d, $d, 0, 90); $p.AddArc($X, $Y + $H - $d, $d, $d, 90, 90); $p.CloseFigure()
    return $p
}

function New-IconImage([int]$Size) {
    $bmp = New-Object Drawing.Bitmap $Size, $Size, ([Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'; $g.InterpolationMode = 'HighQualityBicubic'; $g.PixelOffsetMode = 'HighQuality'
    $g.Clear([Drawing.Color]::Transparent)
    $base = [Drawing.ColorTranslator]::FromHtml($Colour)
    $dark = [Drawing.Color]::FromArgb(255, [int]($base.R * 0.62), [int]($base.G * 0.62), [int]($base.B * 0.62))
    $top = [Drawing.Color]::FromArgb(255, [Math]::Min(255, $base.R + 26), [Math]::Min(255, $base.G + 26), [Math]::Min(255, $base.B + 26))
    # The tile: the whole square, rounded corners (less rounded when tiny, so the corners stay filled).
    $r = if ($Size -le 24) { $Size * 0.16 } else { $Size * 0.2 }
    $tile = New-RoundRect 0 0 $Size $Size $r
    $g.FillPath((New-Object Drawing.Drawing2D.LinearGradientBrush (New-Object Drawing.RectangleF 0, 0, $Size, $Size), $top, $base, 90.0), $tile)
    # A white picture frame with hills and a sun in the app's colour.
    $m = if ($Size -le 20) { $Size * 0.1 } else { $Size * 0.14 }
    $pw = $Size - 2 * $m; $ph = $pw * 0.72; $py = ($Size - $ph) / 2 - $Size * 0.03
    $g.FillPath([Drawing.Brushes]::White, (New-RoundRect $m $py $pw $ph ([Math]::Max(1.0, $Size * 0.05))))
    $brush = New-Object Drawing.SolidBrush $base
    $in = [Math]::Max(1.0, $Size * 0.06)
    $bot = $py + $ph - $in; $l = $m + $in; $rr = $m + $pw - $in
    $pts = [Drawing.PointF[]]@(
        (New-Object Drawing.PointF $l, $bot), (New-Object Drawing.PointF $l, ($bot - $ph * 0.28)),
        (New-Object Drawing.PointF ($l + $pw * 0.3), ($bot - $ph * 0.58)), (New-Object Drawing.PointF ($l + $pw * 0.52), ($bot - $ph * 0.3)),
        (New-Object Drawing.PointF ($l + $pw * 0.66), ($bot - $ph * 0.44)), (New-Object Drawing.PointF $rr, ($bot - $ph * 0.12)),
        (New-Object Drawing.PointF $rr, $bot))
    $g.FillPolygon($brush, $pts)
    $sd = $ph * 0.2
    if ($Size -ge 20) { $g.FillEllipse($brush, ($l + $pw * 0.58), ($py + $in + $ph * 0.06), $sd, $sd) }
    # A padlock at the bottom right, over the frame's corner.
    $lw = $Size * 0.36; $lh = $lw * 0.74; $lx = $Size - $lw - $Size * 0.07; $ly = $Size - $lh - $Size * 0.07
    $edge = [Math]::Max(1.0, $Size * 0.04)
    $ring = [Math]::Max(1.3, $Size * 0.055); $sh = $lw * 0.56; $sx = $lx + ($lw - $sh) / 2
    $g.DrawArc((New-Object Drawing.Pen $dark, ($ring + 2 * $edge)), $sx, ($ly - $sh * 0.6), $sh, ($sh * 1.1), 180, 180)
    $g.FillRectangle((New-Object Drawing.SolidBrush $dark), ($sx - $ring / 2 - $edge), ($ly - $sh * 0.06), ($ring + 2 * $edge), ($sh * 0.1 + 1))
    $g.FillRectangle((New-Object Drawing.SolidBrush $dark), ($sx + $sh - $ring / 2 - $edge), ($ly - $sh * 0.06), ($ring + 2 * $edge), ($sh * 0.1 + 1))
    $g.FillPath((New-Object Drawing.SolidBrush $dark), (New-RoundRect ($lx - $edge) ($ly - $edge) ($lw + 2 * $edge) ($lh + 2 * $edge) ([Math]::Max(1.0, $Size * 0.06))))
    $pen = New-Object Drawing.Pen ([Drawing.Color]::White), $ring
    $g.DrawArc($pen, $sx, ($ly - $sh * 0.6), $sh, ($sh * 1.1), 180, 180)
    $g.DrawLine($pen, $sx, ($ly - $sh * 0.06), $sx, ($ly + 1)); $g.DrawLine($pen, ($sx + $sh), ($ly - $sh * 0.06), ($sx + $sh), ($ly + 1))
    $g.FillPath([Drawing.Brushes]::White, (New-RoundRect $lx $ly $lw $lh ([Math]::Max(1.0, $Size * 0.045))))
    if ($Size -ge 24) { $kd = $lw * 0.2; $g.FillEllipse($brush, ($lx + $lw / 2 - $kd / 2), ($ly + $lh * 0.3), $kd, $kd) }
    $g.Dispose()
    return $bmp
}

function Get-DibBytes([Drawing.Bitmap]$Bmp) {
    <# A 32-bit bitmap .ico entry (BITMAPINFOHEADER, bottom-up BGRA rows, then the AND mask). #>
    $s = $Bmp.Width
    $ms = New-Object IO.MemoryStream; $w = New-Object IO.BinaryWriter $ms
    $w.Write([uint32]40); $w.Write([int32]$s); $w.Write([int32]($s * 2)); $w.Write([uint16]1); $w.Write([uint16]32)
    $w.Write([uint32]0); $w.Write([uint32]0); $w.Write([int32]0); $w.Write([int32]0); $w.Write([uint32]0); $w.Write([uint32]0)
    for ($y = $s - 1; $y -ge 0; $y--) { for ($x = 0; $x -lt $s; $x++) { $c = $Bmp.GetPixel($x, $y); $w.Write([byte]$c.B); $w.Write([byte]$c.G); $w.Write([byte]$c.R); $w.Write([byte]$c.A) } }
    $rowBytes = [int]([Math]::Ceiling($s / 32.0) * 4)
    for ($y = $s - 1; $y -ge 0; $y--) {
        $row = New-Object byte[] $rowBytes
        for ($x = 0; $x -lt $s; $x++) { if ($Bmp.GetPixel($x, $y).A -eq 0) { $row[[int][Math]::Floor($x / 8)] = $row[[int][Math]::Floor($x / 8)] -bor (0x80 -shr ($x % 8)) } }
        $w.Write($row)
    }
    $w.Flush()
    return , $ms.ToArray()
}

$sizes = 16, 20, 24, 32, 40, 48, 64, 256
$parts = foreach ($s in $sizes) {
    $img = New-IconImage $s
    if ($s -eq 256) {
        $ms = New-Object IO.MemoryStream
        $img.Save($ms, [Drawing.Imaging.ImageFormat]::Png)
        $img.Save((Join-Path $OutDir "$Name.png"), [Drawing.Imaging.ImageFormat]::Png)
        , $ms.ToArray()
    } else { , (Get-DibBytes $img) }
    $img.Dispose()
}
$out = New-Object IO.MemoryStream
$bw = New-Object IO.BinaryWriter $out
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $s = $sizes[$i]; $len = $parts[$i].Length
    $bw.Write([byte]($s % 256)); $bw.Write([byte]($s % 256)); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([uint16]1); $bw.Write([uint16]32); $bw.Write([uint32]$len); $bw.Write([uint32]$offset)
    $offset += $len
}
foreach ($p in $parts) { $bw.Write($p) }
$bw.Flush()
[IO.File]::WriteAllBytes((Join-Path $OutDir "$Name.ico"), $out.ToArray())
Write-Output "$Name.ico ($($sizes -join ', ') px) and $Name.png in $OutDir, colour $Colour"
