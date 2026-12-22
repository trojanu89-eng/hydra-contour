param(
    [string]$Command,
    [string]$File,
    [int]$TimeoutSec = 120,
    [switch]$NoWait,
    [switch]$Raw
)
$ErrorActionPreference = 'Stop'
$root = 'C:\ProgramData\HydraContour\admin'
$queue = Join-Path $root 'queue'
$results = Join-Path $root 'results'
if (-not (Test-Path -LiteralPath $queue)) { throw 'Hydra admin worker is not installed. Run install-hydra-admin.ps1 elevated once.' }
if (-not $Command -and -not $File) {
    Write-Host 'Usage: hydra-admin -Command "<powershell code>" | -File <script.ps1> [-TimeoutSec N] [-NoWait]'
    exit 2
}
if ($File) {
    if (-not (Test-Path -LiteralPath $File)) { throw "File not found: $File" }
    $codeText = Get-Content -LiteralPath $File -Raw -Encoding UTF8
} else {
    $codeText = $Command
}
$id = (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + ([guid]::NewGuid().ToString('N').Substring(0, 8))
$tmp = Join-Path $queue ($id + '.tmp')
$final = Join-Path $queue ($id + '.ps1')
$outFile = Join-Path $results ($id + '.out')
$exitFile = Join-Path $results ($id + '.exit')
[IO.File]::WriteAllText($tmp, $codeText + "`r`n", (New-Object System.Text.UTF8Encoding($true)))
Move-Item -LiteralPath $tmp -Destination $final -Force
if ($NoWait) { Write-Output $id; exit 0 }
$deadline = (Get-Date).AddSeconds($TimeoutSec)
while (-not (Test-Path -LiteralPath $exitFile)) {
    if ((Get-Date) -gt $deadline) {
        Write-Error "TIMEOUT after $TimeoutSec s (job $id still queued/running)"
        exit 124
    }
    Start-Sleep -Milliseconds 200
}
$code = 0
try { $code = [int](Get-Content -LiteralPath $exitFile -Raw).Trim() } catch { }
$out = ''
if (Test-Path -LiteralPath $outFile) { $out = Get-Content -LiteralPath $outFile -Raw -ErrorAction SilentlyContinue }
if ($out) { [Console]::Out.Write($out.TrimEnd() + [Environment]::NewLine) }
Remove-Item -LiteralPath $outFile, $exitFile -Force -ErrorAction SilentlyContinue
exit $code
