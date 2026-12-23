param(
    [string]$ScriptSource = (Join-Path $PSScriptRoot 'desktop-guard.ps1')
)
$ErrorActionPreference = 'Stop'
$root = Join-Path $env:LOCALAPPDATA 'hydra-contour'
$bin = Join-Path $root 'bin'
$logs = Join-Path $root 'logs'
New-Item -ItemType Directory -Force -Path $bin, $logs | Out-Null
if (-not (Test-Path -LiteralPath $ScriptSource)) { throw "desktop-guard.ps1 not found: $ScriptSource" }
$target = Join-Path $bin 'desktop-guard.ps1'
Copy-Item -LiteralPath $ScriptSource -Destination $target -Force

# ensure ACL allows the logged-in user (medium integrity) to read logs/write? logs are user-owned; script runs as user highest
$currentUser = "$env:USERDOMAIN\$env:USERNAME"
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-WindowStyle Hidden -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$target`""
$trigger1 = New-ScheduledTaskTrigger -Once -At ((Get-Date).AddMinutes(1)) -RepetitionInterval (New-TimeSpan -Minutes 2) -RepetitionDuration (New-TimeSpan -Days 3650)
$trigger2 = New-ScheduledTaskTrigger -AtLogOn -User $currentUser
$principal = New-ScheduledTaskPrincipal -UserId $currentUser -LogonType Interactive -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 2) -Hidden -MultipleInstances IgnoreNew -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
Register-ScheduledTask -TaskPath '\Hydra\' -TaskName 'DesktopGuard' -Action $action -Trigger @($trigger1, $trigger2) -Principal $principal -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskPath '\Hydra\' -TaskName 'DesktopGuard' -ErrorAction SilentlyContinue
Write-Output ("INSTALLED \Hydra\DesktopGuard script=$target")
