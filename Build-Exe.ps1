#Requires -Version 5.1
<#
    Windows AIO Builder → TEK DOSYA exe oluşturur.
    Çıktı: dist\WindowsAIOBuilder.exe  (betik + oscdimg + önyükleme dosyaları içine gömülü)
    İnternet gerekmez: Windows ile gelen .NET Framework derleyicisi (csc.exe) kullanılır.
    -NoAdkTools: ADK dosyalarını gömme (herkese açık sürüm için; program eksik ADK'yı kendisi kurar).
#>
param([switch]$NoAdkTools)
$ErrorActionPreference = 'Stop'
$root  = Split-Path -Parent $PSCommandPath
$build = Join-Path $root 'build'
$out   = Join-Path $root 'dist'
$obj   = Join-Path $build 'obj'

$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
if (-not (Test-Path $csc)) { throw 'csc.exe (.NET Framework 4.x) bulunamadı.' }

if (Test-Path $out) { Remove-Item $out -Recurse -Force }
New-Item -ItemType Directory -Path $out, $obj -Force | Out-Null

# ---------- 1) Simge: turuncu kare + mürekkep renkli disk halkası (uygulama içindeki logo ile aynı)
Add-Type -AssemblyName System.Drawing
function New-IconPng([int]$s) {
    $bmp = New-Object System.Drawing.Bitmap $s, $s
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'; $g.PixelOffsetMode = 'HighQuality'; $g.Clear([System.Drawing.Color]::Transparent)
    $orange = [System.Drawing.Color]::FromArgb(255, 0xE8, 0x59, 0x0C)
    $ink    = [System.Drawing.Color]::FromArgb(255, 0x17, 0x15, 0x0F)
    $cream  = [System.Drawing.Color]::FromArgb(255, 0xF3, 0xEF, 0xE6)
    # yuvarlatılmış kare
    $r = [single]([math]::Max(2, $s * 0.16)); $w = [single]($s - 1)
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $path.AddArc(0, 0, $r * 2, $r * 2, 180, 90); $path.AddArc($w - $r * 2, 0, $r * 2, $r * 2, 270, 90)
    $path.AddArc($w - $r * 2, $w - $r * 2, $r * 2, $r * 2, 0, 90); $path.AddArc(0, $w - $r * 2, $r * 2, $r * 2, 90, 90)
    $path.CloseFigure()
    $g.FillPath((New-Object System.Drawing.SolidBrush $orange), $path)
    # disk halkası
    $c = $s / 2.0
    $ringD = $s * 0.62; $ringW = [single]([math]::Max(1.6, $s * 0.15))
    $pen = New-Object System.Drawing.Pen $ink, $ringW
    $g.DrawEllipse($pen, [single]($c - $ringD / 2), [single]($c - $ringD / 2), [single]$ringD, [single]$ringD)
    # merkez delik
    $dot = [single]([math]::Max(1.5, $s * 0.12))
    $g.FillEllipse((New-Object System.Drawing.SolidBrush $ink), [single]($c - $dot / 2), [single]($c - $dot / 2), $dot, $dot)
    # parlama yayı (büyük boyutlarda)
    if ($s -ge 48) {
        $hp = New-Object System.Drawing.Pen $cream, ([single]($s * 0.035))
        $hp.StartCap = 'Round'; $hp.EndCap = 'Round'
        $hd = $ringD * 0.62
        $g.DrawArc($hp, [single]($c - $hd / 2), [single]($c - $hd / 2), [single]$hd, [single]$hd, 200, 70)
    }
    $g.Dispose()
    $ms = New-Object IO.MemoryStream; $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
    return ,$ms.ToArray()
}
$sizes = 16, 20, 24, 32, 40, 48, 64, 256
$pngs = $sizes | ForEach-Object { ,(New-IconPng $_) }
$ico = Join-Path $obj 'app.ico'
$fs = [IO.File]::Create($ico); $bw = New-Object IO.BinaryWriter $fs
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $d = if ($sizes[$i] -ge 256) { 0 } else { $sizes[$i] }
    $bw.Write([byte]$d); $bw.Write([byte]$d); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([uint16]1); $bw.Write([uint16]32); $bw.Write([uint32]$pngs[$i].Length); $bw.Write([uint32]$offset)
    $offset += $pngs[$i].Length
}
foreach ($p in $pngs) { $bw.Write($p) }
$bw.Close()
[IO.File]::WriteAllBytes((Join-Path $obj 'icon_256.png'), $pngs[-1])
Write-Host "Simge oluşturuldu: $ico"

# ---------- 2) Gömülecek araçlar (Windows ADK · Deployment Tools)
$kits = "${env:ProgramFiles(x86)}\Windows Kits\10\Assessment and Deployment Kit\Deployment Tools"
$arch = if ([Environment]::Is64BitOperatingSystem) { 'amd64' } else { 'x86' }
$osc = Join-Path $kits "$arch\Oscdimg"
$toolRes = @()
foreach ($f in 'oscdimg.exe', 'etfsboot.com', 'efisys.bin', 'efisys_noprompt.bin') {
    $p = Join-Path $osc $f
    if (-not $NoAdkTools -and (Test-Path $p)) { $toolRes += "/resource:$p,tools/$f" }
}
if ($NoAdkTools) { Write-Host 'ADK araçları gömülmedi (-NoAdkTools).' }
if ($toolRes.Count) { Write-Host "Gömülecek araçlar: $($toolRes.Count) dosya ($osc)" }
else { Write-Warning 'Windows ADK (Deployment Tools) bulunamadı; araçlar gömülmedi (program ADK''yı kendisi kurabilir).' }

# ---------- 3) Derleme
$exe = Join-Path $out 'WindowsAIOBuilder.exe'
$ps1 = Join-Path $root 'AIO-Builder.ps1'
$cscArgs = @(
    '/nologo', '/target:winexe', '/platform:anycpu', '/optimize+', '/codepage:65001',
    "/out:$exe", "/win32icon:$ico", "/win32manifest:$(Join-Path $build 'app.manifest')",
    "/resource:$ps1,AIO-Builder.ps1") + $toolRes + @(
    '/reference:System.Windows.Forms.dll',
    (Join-Path $build 'Launcher.cs'))
& $csc @cscArgs
if ($LASTEXITCODE -ne 0) { throw "Derleme başarısız (csc kodu $LASTEXITCODE)." }
Write-Host "EXE oluşturuldu: $exe"
Get-Item $exe | Select-Object Name, @{ n = 'KB'; e = { [math]::Round($_.Length / 1KB) } }
