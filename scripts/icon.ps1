# Regenerate the FlowLens waveform logo for Android and Windows.
$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot)
Add-Type -AssemblyName System.Drawing
function New-FlowLensIconBytes([int]$size) {
    $bitmap = [Drawing.Bitmap]::new($size,$size)
    $g = [Drawing.Graphics]::FromImage($bitmap)
    $g.SmoothingMode = 'AntiAlias'
    $g.ScaleTransform(($size / 256),($size / 256))
    $shape = [Drawing.Drawing2D.GraphicsPath]::new()
    foreach ($corner in @(@(4,4,180),@(136,4,270),@(136,136,0),@(4,136,90))) {
        $shape.AddArc($corner[0],$corner[1],116,116,$corner[2],90)
    }
    $shape.CloseFigure()
    $base = [Drawing.Drawing2D.LinearGradientBrush]::new([Drawing.Rectangle]::new(0,0,256,256),[Drawing.Color]::FromArgb(25,55,64),[Drawing.Color]::FromArgb(13,22,36),65)
    $g.FillPath($base,$shape)
    $pen = [Drawing.Pen]::new([Drawing.Color]::FromArgb(98,225,188),19)
    $pen.StartCap='Round'
    $pen.EndCap='Round'
    foreach ($row in @(90,132,174)) {
        $g.DrawBezier($pen,50,$row,109,($row - 69),145,($row + 62),206,($row - 10))
    }
    $out = [IO.MemoryStream]::new()
    $bitmap.Save($out,[Drawing.Imaging.ImageFormat]::Png)
    $pen.Dispose()
    $shape.Dispose()
    $base.Dispose()
    $g.Dispose()
    $bitmap.Dispose()
    $out.Dispose()
    return ,$out.ToArray()
}
$sizes=@{mdpi=48;hdpi=72;xhdpi=96;xxhdpi=144;xxxhdpi=192}
foreach ($entry in $sizes.GetEnumerator()) {
    $path=Join-Path (Get-Location) "client/android/app/src/main/res/mipmap-$($entry.Key)/ic_launcher.png"
    [IO.File]::WriteAllBytes($path,(New-FlowLensIconBytes $entry.Value))
}
$icons = @(16,24,32,48,64,128,256)
$dir = [IO.MemoryStream]::new()
$writer = [IO.BinaryWriter]::new($dir)
$writer.Write([uint16]0)
$writer.Write([uint16]1)
$writer.Write([uint16]$icons.Count)
$offset = 6+16*$icons.Count
$images = @()
foreach ($n in $icons) {
    $bytes = New-FlowLensIconBytes $n
    $images += ,$bytes
    $writer.Write([byte]($n % 256))
    $writer.Write([byte]($n % 256))
    $writer.Write([uint16]0)
    $writer.Write([uint16]1)
    $writer.Write([uint16]32)
    $writer.Write([uint32]$bytes.Length)
    $writer.Write([uint32]$offset)
    $offset+=$bytes.Length
}
foreach ($img in $images) { $writer.Write($img) }
$writer.Flush()
[IO.File]::WriteAllBytes((Join-Path (Get-Location) 'client/windows/runner/resources/app_icon.ico'),$dir.ToArray())
$writer.Dispose()
$dir.Dispose()
