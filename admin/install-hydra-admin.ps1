param([switch]$Uninstall)
$ErrorActionPreference = 'Stop'
$taskPath = '\Hydra\'
$taskName = 'AdminWorker'
$root = 'C:\ProgramData\HydraContour\admin'

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principalCheck = New-Object Security.Principal.WindowsPrincipal($identity)
$isAdmin = $principalCheck.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    $scriptPath = $MyInvocation.MyCommand.Path
    $argLine = "-NoProfile -ExecutionPolicy Bypass -File `"$scriptPath`""
    try {
        Start-Process -FilePath 'powershell.exe' -ArgumentList $argLine -Verb RunAs | Out-Null
    } catch {
        Write-Host "UAC_ELEVATION_FAILED: $($_.Exception.Message)"
    }
    exit 0
}

if ($Uninstall) {
    try { Unregister-ScheduledTask -TaskPath $taskPath -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue } catch { }
    Write-Host 'Hydra admin worker unregistered.'
    exit 0
}

$src = Join-Path $PSScriptRoot 'worker.ps1'
if (-not (Test-Path -LiteralPath $src)) { throw "worker.ps1 not found next to installer: $src" }

$queue = Join-Path $root 'queue'
$results = Join-Path $root 'results'
$logs = Join-Path $root 'logs'
foreach ($d in @($root, $queue, $results, $logs)) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
Copy-Item -LiteralPath $src -Destination (Join-Path $root 'worker.ps1') -Force

$userSid = $identity.User.Value
& icacls.exe $root /inheritance:r /grant:r "*S-1-5-18:(OI)(CI)F" "*S-1-5-32-544:(OI)(CI)F" "*${userSid}:(OI)(CI)F" /Q | Out-Null

$currentUser = "$env:USERDOMAIN\$env:USERNAME"
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$root\worker.ps1`""
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $currentUser
$principal = New-ScheduledTaskPrincipal -UserId $currentUser -LogonType Interactive -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -Hidden -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskPath $taskPath -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskPath $taskPath -TaskName $taskName
Start-Sleep -Seconds 2

$binDir = Join-Path $env:USERPROFILE '.local\bin'
New-Item -ItemType Directory -Force -Path $binDir | Out-Null
$wrapperSrc = Join-Path $PSScriptRoot 'hydra-admin.ps1'
$cmdSrc = Join-Path $PSScriptRoot 'hydra-admin.cmd'
if (Test-Path -LiteralPath $wrapperSrc) { Copy-Item -LiteralPath $wrapperSrc -Destination (Join-Path $binDir 'hydra-admin.ps1') -Force }
if (Test-Path -LiteralPath $cmdSrc) {
    $cmdText = "@echo off`r`npowershell.exe -NoProfile -ExecutionPolicy Bypass -File `"%USERPROFILE%\.local\bin\hydra-admin.ps1`" %*`r`n"
    [IO.File]::WriteAllText((Join-Path $binDir 'hydra-admin.cmd'), $cmdText, [Text.Encoding]::ASCII)
}

# ensure user PATH contains .local\bin (HKCU, no admin needed but done here as current user)
try {
    $envKey = 'HKCU:\Environment'
    $curPath = (Get-ItemProperty -Path $envKey -Name Path -ErrorAction SilentlyContinue).Path
    if ($null -eq $curPath) { $curPath = '' }
    if (($curPath -split ';') -notcontains $binDir) {
        $newPath = if ([string]::IsNullOrWhiteSpace($curPath)) { $binDir } else { ($curPath.TrimEnd(';') + ';' + $binDir) }
        Set-ItemProperty -Path $envKey -Name Path -Value $newPath -Type ExpandString
    }
} catch { }

$info = Get-ScheduledTaskInfo -TaskPath $taskPath -TaskName $taskName -ErrorAction SilentlyContinue
"INSTALLED user=$currentUser task=$taskPath$taskName state=$((Get-ScheduledTask -TaskPath $taskPath -TaskName $taskName).State) lastResult=$($info.LastTaskResult) runtime=$($info.LastRunTime)"
"LOG: $(Join-Path $root 'logs\worker.log')"
