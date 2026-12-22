$ErrorActionPreference = 'Continue'
$root = 'C:\ProgramData\HydraContour\admin'
$queue = Join-Path $root 'queue'
$results = Join-Path $root 'results'
$logs = Join-Path $root 'logs'
foreach ($d in @($root, $queue, $results, $logs)) {
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
}
$logFile = Join-Path $logs 'worker.log'
function Write-Log([string]$msg) {
    try {
        if ((Test-Path -LiteralPath $logFile) -and ((Get-Item -LiteralPath $logFile).Length -gt 1048576)) {
            Move-Item -LiteralPath $logFile -Destination ($logFile + '.1') -Force -ErrorAction SilentlyContinue
        }
        Add-Content -LiteralPath $logFile -Value ("[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg) -Encoding UTF8 -ErrorAction SilentlyContinue
    } catch { }
}
Write-Log ("worker started pid={0} user={1}" -f $PID, [Security.Principal.WindowsIdentity]::GetCurrent().Name)
while ($true) {
    try {
        $jobs = @(Get-ChildItem -LiteralPath $queue -Filter '*.ps1' -File -ErrorAction SilentlyContinue | Sort-Object Name)
        foreach ($job in $jobs) {
            $id = $job.BaseName
            $outFile = Join-Path $results ($id + '.out')
            $exitFile = Join-Path $results ($id + '.exit')
            $tmpOut = $outFile + '.tmp'
            Write-Log ("run {0}" -f $id)
            $code = 0
            try {
                & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $job.FullName *> $tmpOut
                if ($null -ne $LASTEXITCODE) { $code = [int]$LASTEXITCODE }
            } catch {
                ("WORKER ERROR: " + $_.Exception.Message) | Out-File -LiteralPath $tmpOut -Encoding UTF8 -Append -ErrorAction SilentlyContinue
                $code = 1
            }
            if (Test-Path -LiteralPath $tmpOut) {
                Move-Item -LiteralPath $tmpOut -Destination $outFile -Force -ErrorAction SilentlyContinue
            } else {
                '' | Out-File -LiteralPath $outFile -Encoding UTF8 -ErrorAction SilentlyContinue
            }
            [IO.File]::WriteAllText($exitFile, [string]$code, (New-Object System.Text.UTF8Encoding($false)))
            Remove-Item -LiteralPath $job.FullName -Force -ErrorAction SilentlyContinue
            Write-Log ("done {0} exit={1}" -f $id, $code)
        }
    } catch {
        Write-Log ("loop error: " + $_.Exception.Message)
    }
    Start-Sleep -Milliseconds 350
}
