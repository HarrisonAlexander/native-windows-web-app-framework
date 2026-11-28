#requires -Version 5.1
<#
.SYNOPSIS
Draws the app icon (a rounded square with one or two letters) as a multi-size .ico: 16, 24, 32, 48, 64 and 256 px.
The window host (title bar + taskbar) and the page favicon both use app\ui\icon.ico.

.EXAMPLE
powershell -NoProfile -File build\New-AppIcon.ps1 -Text K -Color '#5aa9ff'
#>
param(
    [string]$Text = 'N',
    [string]$Color = '#5aa9ff',
    [string]$TextColor = '#06121f',
    [string]$OutFile = (Join-Path (Split-Path $PSScriptRoot -Parent) 'app\ui\icon.ico')
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

function New-IconBitmap([int]$Size) {
    $bmp = New-Object Drawing.Bitmap $Size, $Size, ([Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'; $g.TextRenderingHint = 'AntiAliasGridFit'; $g.Clear([Drawing.Color]::Transparent)
    $r = [single]($Size * 0.22); $d = 2 * $r; $s = [single]($Size - 1)
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $path.AddArc(0, 0, $d, $d, 180, 90); $path.AddArc($s - $d, 0, $d, $d, 270, 90)
    $path.AddArc($s - $d, $s - $d, $d, $d, 0, 90); $path.AddArc(0, $s - $d, $d, $d, 90, 90); $path.CloseFigure()
    $g.FillPath((New-Object Drawing.SolidBrush ([Drawing.ColorTranslator]::FromHtml($Color))), $path)
    $font = New-Object Drawing.Font 'Segoe UI', ([single]($Size * (0.62 - 0.14 * ($Text.Length - 1)))), ([Drawing.FontStyle]::Bold), ([Drawing.GraphicsUnit]::Pixel)
    $fmt = New-Object Drawing.StringFormat; $fmt.Alignment = 'Center'; $fmt.LineAlignment = 'Center'
    $g.DrawString($Text, $font, (New-Object Drawing.SolidBrush ([Drawing.ColorTranslator]::FromHtml($TextColor))),
        (New-Object Drawing.RectangleF 0, ([single]($Size * 0.03)), $Size, $Size), $fmt)
    $g.Dispose()
    $bmp
}

function ConvertTo-IconFrame([Drawing.Bitmap]$Bmp) {
    <# 256 px: PNG (Vista+). Smaller: a 32-bit DIB (BITMAPINFOHEADER, BGRA rows bottom-up, empty AND mask), which
       .NET Framework's Drawing.Icon (the window host) can draw - it fails on small PNG frames. #>
    $size = $Bmp.Width
    $ms = New-Object IO.MemoryStream
    if ($size -ge 256) { $Bmp.Save($ms, [Drawing.Imaging.ImageFormat]::Png); return , $ms.ToArray() }
    $w = New-Object IO.BinaryWriter $ms
    $maskRow = [int]([math]::Ceiling($size / 32) * 4)
    $w.Write([uint32]40); $w.Write([int32]$size); $w.Write([int32]($size * 2)); $w.Write([uint16]1); $w.Write([uint16]32)
    $w.Write([uint32]0); $w.Write([uint32]($size * $size * 4 + $maskRow * $size)); $w.Write([int32]0); $w.Write([int32]0); $w.Write([uint32]0); $w.Write([uint32]0)
    for ($y = $size - 1; $y -ge 0; $y--) {
        for ($x = 0; $x -lt $size; $x++) { $c = $Bmp.GetPixel($x, $y); $w.Write([byte]$c.B); $w.Write([byte]$c.G); $w.Write([byte]$c.R); $w.Write([byte]$c.A) }
    }
    $w.Write([byte[]]::new($maskRow * $size))
    $w.Flush()
    , $ms.ToArray()
}

# ICO = header + directory + frames.
$sizes = 16, 24, 32, 48, 64, 256
$images = @($sizes | ForEach-Object { $b = New-IconBitmap $_; , (ConvertTo-IconFrame $b); $b.Dispose() })
$out = New-Object IO.MemoryStream
$w = New-Object IO.BinaryWriter $out
$w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $dim = if ($sizes[$i] -ge 256) { 0 } else { $sizes[$i] }
    $w.Write([byte]$dim); $w.Write([byte]$dim); $w.Write([byte]0); $w.Write([byte]0)
    $w.Write([uint16]1); $w.Write([uint16]32); $w.Write([uint32]$images[$i].Length); $w.Write([uint32]$offset)
    $offset += $images[$i].Length
}
foreach ($img in $images) { $w.Write($img) }
$w.Flush()
[IO.File]::WriteAllBytes($OutFile, $out.ToArray())
Write-Output "Wrote $OutFile"
