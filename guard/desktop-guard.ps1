$ErrorActionPreference = 'Continue'
$root = Join-Path $env:LOCALAPPDATA 'hydra-contour'
$logDir = Join-Path $root 'logs'
if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Force -Path $logDir | Out-Null }
$logFile = Join-Path $logDir 'desktop-guard.log'
$stateFile = Join-Path $logDir 'desktop-guard.state'
$lastSyncFile = Join-Path $logDir 'desktop-guard.lastsync'

function Write-GuardLog([string]$msg) {
    try {
        if ((Test-Path -LiteralPath $logFile) -and ((Get-Item -LiteralPath $logFile).Length -gt 524288)) {
            Move-Item -LiteralPath $logFile -Destination ($logFile + '.1') -Force -ErrorAction SilentlyContinue
        }
        Add-Content -LiteralPath $logFile -Value ("[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg) -Encoding UTF8 -ErrorAction SilentlyContinue
    } catch { }
}

function Disable-OurProxy {
    $is = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
    try {
        Set-ItemProperty -Path $is -Name ProxyEnable -Value 0 -Type DWord -ErrorAction Stop
        Remove-ItemProperty -Path $is -Name ProxyServer -ErrorAction SilentlyContinue
        Remove-ItemProperty -Path $is -Name ProxyOverride -ErrorAction SilentlyContinue
        try {
            Add-Type -Namespace HydraGuard -Name WinInet -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("wininet.dll")] public static extern bool InternetSetOption(IntPtr h, int o, IntPtr b, int l);
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet=System.Runtime.InteropServices.CharSet.Auto)] public static extern IntPtr SendMessageTimeout(IntPtr h, uint m, UIntPtr w, string l, uint f, uint t, out UIntPtr r);
'@ -ErrorAction SilentlyContinue
            [HydraGuard.WinInet]::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0) | Out-Null
            [HydraGuard.WinInet]::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0) | Out-Null
            $r = [UIntPtr]::Zero
            [HydraGuard.WinInet]::SendMessageTimeout([IntPtr]0xffff, 0x001A, [UIntPtr]::Zero, 'Software\Microsoft\Windows\CurrentVersion\Internet Settings', 2, 1000, [ref]$r) | Out-Null
        } catch { }
    } catch { }
}

function Enable-OurProxy {
    $is = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
    $over = 'localhost;127.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.20.*;172.21.*;172.22.*;172.23.*;172.24.*;172.25.*;172.26.*;172.27.*;172.28.*;172.29.*;172.30.*;172.31.*;192.168.*;<local>'
    try {
        Set-ItemProperty -Path $is -Name ProxyEnable -Value 1 -Type DWord -ErrorAction Stop
        Set-ItemProperty -Path $is -Name ProxyServer -Value '127.0.0.1:20809' -ErrorAction Stop
        Set-ItemProperty -Path $is -Name ProxyOverride -Value $over -ErrorAction SilentlyContinue
        try {
            Add-Type -Namespace HydraGuard -Name WinInet2 -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("wininet.dll")] public static extern bool InternetSetOption(IntPtr h, int o, IntPtr b, int l);
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet=System.Runtime.InteropServices.CharSet.Auto)] public static extern IntPtr SendMessageTimeout(IntPtr h, uint m, UIntPtr w, string l, uint f, uint t, out UIntPtr r);
'@ -ErrorAction SilentlyContinue
            [HydraGuard.WinInet2]::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0) | Out-Null
            [HydraGuard.WinInet2]::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0) | Out-Null
            $r = [UIntPtr]::Zero
            [HydraGuard.WinInet2]::SendMessageTimeout([IntPtr]0xffff, 0x001A, [UIntPtr]::Zero, 'Software\Microsoft\Windows\CurrentVersion\Internet Settings', 2, 1000, [ref]$r) | Out-Null
        } catch { }
    } catch { }
}

$events = @()

# 1. Syncthing
$synOk = $false
try {
    if (Get-Process syncthing -ErrorAction SilentlyContinue) { $synOk = $true }
    else {
        $st = Join-Path $env:USERPROFILE '.local\bin\syncthing\syncthing.exe'
        if (Test-Path -LiteralPath $st) {
            Start-Process -FilePath $st -ArgumentList @('serve', '--home=' + "$env:LOCALAPPDATA\Syncthing", '--no-browser', '--gui-address=127.0.0.1:8384') -WindowStyle Hidden
            $events += 'started syncthing'
            Start-Sleep -Seconds 2
            $synOk = [bool](Get-Process syncthing -ErrorAction SilentlyContinue)
        }
    }
} catch { $events += ('syncthing error: ' + $_.Exception.Message) }

# 2. HydraContour
$appOk = $false
try {
    if (Get-Process HydraContour -ErrorAction SilentlyContinue) { $appOk = $true }
    else {
        $app = Join-Path $root 'HydraContour.exe'
        if (Test-Path -LiteralPath $app) {
            Start-Process -FilePath $app -ArgumentList @('--auto', '--minimized') -WindowStyle Hidden
            $events += 'started HydraContour --auto --minimized'
            Start-Sleep -Seconds 12
            $appOk = [bool](Get-Process HydraContour -ErrorAction SilentlyContinue)
        }
    }
} catch { $events += ('HydraContour error: ' + $_.Exception.Message) }

# 3. Admin worker task
$workerState = 'missing'
try {
    $t = Get-ScheduledTask -TaskPath '\Hydra\' -TaskName 'AdminWorker' -ErrorAction SilentlyContinue
    if ($t) {
        $workerState = [string]$t.State
        if ($t.State -ne 'Running') {
            Start-ScheduledTask -TaskPath '\Hydra\' -TaskName 'AdminWorker' -ErrorAction SilentlyContinue
            $events += 'started AdminWorker task'
            Start-Sleep -Seconds 1
            $t2 = Get-ScheduledTask -TaskPath '\Hydra\' -TaskName 'AdminWorker' -ErrorAction SilentlyContinue
            if ($t2) { $workerState = [string]$t2.State }
        }
    }
} catch { }

# 4. Local proxy health via contour
$proxyIp = ''
try {
    $trace = (& curl.exe -sS -m 8 -x http://127.0.0.1:20809 https://1.1.1.1/cdn-cgi/trace 2>$null) -join "`n"
    if ($trace -match '(?m)^ip=([0-9\.]+)') { $proxyIp = $Matches[1] }
} catch { }
$proxyOk = ($proxyIp -eq '192.177.26.105')

# 5. Dead proxy safety rollback (never leave WinINET pointed at a dead local port)
$is = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
$proxyEnabled = 0
$proxyServer = ''
try {
    $p = Get-ItemProperty -Path $is -ErrorAction SilentlyContinue
    if ($p) {
        $proxyEnabled = [int]$p.ProxyEnable
        $proxyServer = [string]$p.ProxyServer
    }
    if ($proxyEnabled -eq 1 -and $proxyServer -eq '127.0.0.1:20809' -and -not $proxyOk) {
        Disable-OurProxy
        $proxyEnabled = 0
        $events += "ROLLBACK system proxy 127.0.0.1:20809 -> disabled (proxyIp=$proxyIp)"
    }
} catch { }

# 5b. Third-party VPN compatibility (Incy TUN routes 0.0.0.0/1 + 128.0.0.0/1):
#     when Incy is active, pause our contour system proxy so all apps consistently use Incy;
#     when Incy is off, restore contour proxy automatically. Ethernet2 metric 10 stays (stable transport for Incy too).
$incyActive = $false
try {
    $incyActive = [bool](Get-NetRoute -ErrorAction SilentlyContinue | Where-Object {
        $_.DestinationPrefix -in @('0.0.0.0/1','128.0.0.0/1') -and $_.InterfaceAlias -match '(?i)incy|tun'
    })
} catch { }
$incyFlag = Join-Path $logDir 'incy-mode.flag'
if ($incyActive) {
    if ($proxyEnabled -eq 1 -and $proxyServer -eq '127.0.0.1:20809') {
        Disable-OurProxy
        $proxyEnabled = 0
        $events += 'Incy TUN active -> contour system proxy paused (all traffic via Incy)'
    }
    try { Set-Content -LiteralPath $incyFlag -Value 'incy' -Encoding ASCII -ErrorAction SilentlyContinue } catch { }
} else {
    if (Test-Path -LiteralPath $incyFlag) {
        if ($proxyOk -and $proxyEnabled -ne 1) {
            Enable-OurProxy
            $proxyEnabled = 1
            $events += 'Incy TUN off -> contour system proxy restored'
        }
        Remove-Item -LiteralPath $incyFlag -Force -ErrorAction SilentlyContinue
    }
}

# 6. Direct internet safety check (bypasses local proxy; uses default route)
$directCode = ''
try { $directCode = (& curl.exe -sS -m 6 -o NUL -w '%{http_code}' https://1.1.1.1 2>$null) -join '' } catch { }
$directOk = ($directCode -match '^[23][0-9][0-9]$')
if (-not $directOk) { $events += "WARN direct internet check http=$directCode" }

# 7. Wi-Fi signal strength (Windows Wi-Fi adapter)
$wifiSig = -1
try {
    $wi = (& netsh wlan show interfaces 2>$null) -join "`n"
    if ($wi -match '(?m)^[^:\r\n]+:\s*(\d+)\s*%\s*$') { $wifiSig = [int]$Matches[1] }
    if ($wifiSig -ge 0 -and $wifiSig -lt 25) { $events += "WARN Wi-Fi signal low: $wifiSig%" }
} catch { }

# 7. BE3600 gateway reachability + default-route failover (Ethernet 2 contour <-> Wi-Fi fallback)
$gwOk = $false
try { $gwOk = Test-Connection -ComputerName 192.168.2.1 -Count 1 -Quiet -ErrorAction SilentlyContinue } catch { }
if (-not $gwOk) { $events += 'WARN BE3600 gateway 192.168.2.1 unreachable' }
$routeMode = 'unknown'
try {
    $ethOk = $false
    if ($gwOk) {
        $et = (& curl.exe -sS -m 6 --interface 192.168.2.192 https://1.1.1.1/cdn-cgi/trace 2>$null) -join "`n"
        if ($et -match '(?m)^ip=192\.177\.26\.105\s*$') { $ethOk = $true }
    }
    $ipif = Get-NetIPInterface -InterfaceAlias 'Ethernet 2' -AddressFamily IPv4 -ErrorAction SilentlyContinue
    $metric = if ($ipif) { [int]$ipif.InterfaceMetric } else { 600 }
    if ($ethOk -and $metric -gt 100) {
        Set-NetIPInterface -InterfaceAlias 'Ethernet 2' -AddressFamily IPv4 -InterfaceMetric 10 -ErrorAction Stop
        $events += "ROUTE switched default to Ethernet 2 contour (metric 10)"
        $routeMode = 'contour'
    } elseif (-not $ethOk -and $metric -lt 100) {
        Set-NetIPInterface -InterfaceAlias 'Ethernet 2' -AddressFamily IPv4 -InterfaceMetric 600 -ErrorAction Stop
        $events += "ROUTE BE3600 contour unhealthy -> fallback to Wi-Fi (Ethernet 2 metric 600)"
        $routeMode = 'wifi-fallback'
    } elseif ($ethOk) { $routeMode = 'contour' } else { $routeMode = 'wifi-fallback' }
} catch { $events += ('ROUTE failover error: ' + $_.Exception.Message) }

# 7a. Keep management host route to hydra public IP pinned via Wi-Fi gateway.
#     The default route may point into the BE3600 AWG tunnel (whose remote endpoint is this same IP),
#     so SSH/Mesh-API/Syncthing to 192.177.26.105 must bypass the tunnel or they loop and time out.
try {
    $wifiIp = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {
        $_.InterfaceAlias -match 'Беспроводная' -and $_.IPAddress -notmatch '^(169\.254\.|127\.)'
    } | Select-Object -First 1
    if ($wifiIp) {
        $wifiIdx = [int]$wifiIp.InterfaceIndex
        $wifiDef = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.InterfaceIndex -eq $wifiIdx -and $_.NextHop -notmatch '^(0\.0\.0\.0|)$' } | Select-Object -First 1
        if ($wifiDef) {
            $wifiGw = $wifiDef.NextHop
            $hostRoute = Get-NetRoute -DestinationPrefix '192.177.26.105/32' -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                Where-Object { $_.InterfaceIndex -eq $wifiIdx -and $_.NextHop -eq $wifiGw -and $_.State -ne 'Invalid' } | Select-Object -First 1
            if (-not $hostRoute) {
                & route.exe delete 192.177.26.105 mask 255.255.255.255 2>$null | Out-Null
                & route.exe -p add 192.177.26.105 mask 255.255.255.255 $wifiGw metric 1 if $wifiIdx 2>$null | Out-Null
                $events += "ROUTE host 192.177.26.105 pinned via Wi-Fi $wifiGw (if $wifiIdx)"
            }
        }
    }
} catch { $events += ('ROUTE host pin error: ' + $_.Exception.Message) }

# 8. Time skew > 60s -> queue admin resync (throttled)
try {
    $skew = 0
    $hdr = (& curl.exe -sSI -m 6 https://1.1.1.1 2>$null) -join "`n"
    if ($hdr -match '(?im)^date:\s*(.+)$') {
        $dt = [DateTime]::Parse($Matches[1].Trim()).ToUniversalTime()
        $skew = [Math]::Abs(((Get-Date).ToUniversalTime() - $dt).TotalSeconds)
    }
    if ($skew -gt 60) {
        $last = 0
        try { $last = [DateTimeOffset]::Parse((Get-Content -LiteralPath $lastSyncFile -Raw -ErrorAction SilentlyContinue).Trim()).ToUnixTimeSeconds() } catch { }
        $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        if (($now - $last) -gt 1800 -and $workerState -eq 'Running') {
            $q = 'C:\ProgramData\HydraContour\admin\queue'
            if (Test-Path -LiteralPath $q) {
                $id = 'guard-time-' + (Get-Date -Format 'yyyyMMddHHmmss')
                $job = "Start-Service w32time -ErrorAction SilentlyContinue`r`nw32tm /resync /force`r`n"
                [IO.File]::WriteAllText((Join-Path $q ($id + '.ps1')), $job, (New-Object System.Text.UTF8Encoding($true)))
                [IO.File]::WriteAllText($lastSyncFile, (Get-Date).ToString('o'), [Text.Encoding]::ASCII)
                $events += ("queued time resync (skew={0:N0}s)" -f $skew)
            }
        }
    }
} catch { }

# 9. Log only on state change + hourly heartbeat
$summary = "syncthing=$synOk app=$appOk worker=$workerState proxyEnabled=$proxyEnabled proxyOk=$proxyOk proxyIp=$proxyIp directOk=$directOk directHttp=$directCode gateway=$gwOk route=$routeMode incy=$incyActive wifiSignal=$wifiSig"
$prev = ''
try { if (Test-Path -LiteralPath $stateFile) { $prev = (Get-Content -LiteralPath $stateFile -Raw -ErrorAction SilentlyContinue).Trim() } } catch { }
$changed = ($summary -ne $prev)
if ($changed -or $events.Count -gt 0) {
    try { [IO.File]::WriteAllText($stateFile, $summary, [Text.Encoding]::UTF8) } catch { }
    foreach ($e in $events) { Write-GuardLog $e }
    Write-GuardLog ("STATE " + $summary)
}
$lastLog = $null
try { $lastLog = (Get-Item -LiteralPath $logFile -ErrorAction SilentlyContinue).LastWriteTime } catch { }
if (-not $lastLog -or ((Get-Date) - $lastLog).TotalMinutes -ge 60) {
    Write-GuardLog ("HEARTBEAT " + $summary)
}
exit 0
