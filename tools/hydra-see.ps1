param(
    [string]$Path = '',
    [string]$Find = '',
    [switch]$Click,
    [switch]$Lines,
    [switch]$Json
)
$ErrorActionPreference = 'Stop'
$OutputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$bin = Join-Path $env:USERPROFILE '.local\bin'
$hd = Join-Path $bin 'hydra-desktop.exe'
if (-not $Path) {
    $Path = Join-Path $env:TEMP ('hydra-see-' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.png')
    & $hd screenshot $Path | Out-Null
}
if (-not (Test-Path -LiteralPath $Path)) { throw "screenshot not found: $Path" }
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$null = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType=WindowsRuntime]
$null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Foundation, ContentType=WindowsRuntime]
$null = [Windows.Storage.StorageFile, Windows.Foundation, ContentType=WindowsRuntime]
$asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
function Await($t, $rt) {
    $m = $asTaskGeneric.MakeGenericMethod($rt)
    $nt = $m.Invoke($null, @($t))
    $nt.Wait(-1) | Out-Null
    $nt.Result
}
$file = Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync($Path)) ([Windows.Storage.StorageFile])
$stream = Await ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
$decoder = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
$bitmap = Await ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
if (-not $engine) { $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage((New-Object Windows.Globalization.Language('ru'))) }
$result = Await ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
$items = @()
foreach ($line in $result.Lines) {
    $words = @($line.Words)
    if ($words.Count -eq 0) { continue }
    $minX = ($words | ForEach-Object { [double]$_.BoundingRect.X } | Measure-Object -Minimum).Minimum
    $minY = ($words | ForEach-Object { [double]$_.BoundingRect.Y } | Measure-Object -Minimum).Minimum
    $maxX = ($words | ForEach-Object { [double]$_.BoundingRect.X + [double]$_.BoundingRect.Width } | Measure-Object -Maximum).Maximum
    $maxY = ($words | ForEach-Object { [double]$_.BoundingRect.Y + [double]$_.BoundingRect.Height } | Measure-Object -Maximum).Maximum
    $items += [pscustomobject]@{
        text = $line.Text
        x = [int]$minX; y = [int]$minY
        w = [int]($maxX - $minX); h = [int]($maxY - $minY)
        cx = [int](($minX + $maxX) / 2); cy = [int](($minY + $maxY) / 2)
    }
}
if ($Json) {
    if ($Find) { $items = @($items | Where-Object { $_.text -like "*$Find*" }) }
    $items | ConvertTo-Json -Depth 4
    exit 0
}
if ($Find) {
    $m = $items | Where-Object { $_.text -like "*$Find*" } | Select-Object -First 1
    if (-not $m) { Write-Output "NOT_FOUND $Find"; exit 1 }
    if ($Click) {
        & $hd click $m.cx $m.cy | Out-Null
        Write-Output ("CLICKED x={0} y={1} text={2}" -f $m.cx, $m.cy, $m.text)
    } else {
        Write-Output ("FOUND x={0} y={1} w={2} h={3} text={4}" -f $m.cx, $m.cy, $m.w, $m.h, $m.text)
    }
    exit 0
}
foreach ($it in $items) { Write-Output ("{0},{1} {2}x{3} | {4}" -f $it.cx, $it.cy, $it.w, $it.h, $it.text) }
