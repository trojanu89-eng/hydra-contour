param(
    [string]$ConfigPath,
    [string]$Uuid,
    [string]$PublicKey,
    [string]$ShortId,
    [string]$ServerName = 'www.vk.ru',
    [string]$Address = '192.177.26.105',
    [int]$Port = 8443,
    [string]$Network = 'xhttp',
    [string]$Path = '',
    [string]$Mode = 'auto',
    [string]$Flow = '',
    [string]$Interface = '',
    [string]$GatewayInterface = '',
    [switch]$SystemProxy,
    [switch]$NoAutostart
)
$ErrorActionPreference = 'Stop'
$OutputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$root = Join-Path $env:LOCALAPPDATA 'hydra-contour'
$xrayDir = Join-Path $root 'xray'
$runDir = Join-Path $root 'run'
New-Item -ItemType Directory -Force -Path $root, $xrayDir, $runDir | Out-Null

if ($ConfigPath) {
    $c = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $Uuid = $c.uuid; $PublicKey = $c.publicKey; $ShortId = $c.shortId
    if ($c.serverName) { $ServerName = $c.serverName }
    if ($c.address) { $Address = $c.address }
    if ($c.port) { $Port = [int]$c.port }
    if ($c.network) { $Network = $c.network }
    if ($c.path) { $Path = $c.path }
    if ($c.mode) { $Mode = $c.mode }
    if ($null -ne $c.flow) { $Flow = [string]$c.flow }
    if ($c.interface) { $Interface = $c.interface }
    if ($c.gatewayInterface) { $GatewayInterface = $c.gatewayInterface }
}

if (-not $Uuid) {
    $existing = Join-Path $root 'client.json'
    if (Test-Path -LiteralPath $existing) {
        $c = Get-Content -LiteralPath $existing -Raw -Encoding UTF8 | ConvertFrom-Json
        $Uuid = $c.uuid; $PublicKey = $c.publicKey; $ShortId = $c.shortId
        if ($c.serverName) { $ServerName = $c.serverName }
        if ($c.address) { $Address = $c.address }
        if ($c.port) { $Port = [int]$c.port }
        if ($c.network) { $Network = $c.network }
        if ($c.path) { $Path = $c.path }
        if ($c.mode) { $Mode = $c.mode }
        if ($null -ne $c.flow) { $Flow = [string]$c.flow }
        if ($c.interface) { $Interface = $c.interface }
        if ($c.gatewayInterface) { $GatewayInterface = $c.gatewayInterface }
    }
}
if (-not $Uuid -or -not $PublicKey -or -not $ShortId) {
    throw 'Provide -ConfigPath or -Uuid/-PublicKey/-ShortId (or existing client.json). Secrets are never stored in the repo.'
}
if ($Network -eq 'xhttp' -and -not $Path) { throw 'For xhttp network -Path is required.' }

if (-not $Interface) {
    $candidates = @()
    try {
        $candidates = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Where-Object {
            $_.NextHop -ne '0.0.0.0' -and $_.InterfaceAlias -notmatch '(?i)tun|wintun|incy|tailscale|vpn|hyper-v|wsl|npcap|loopback|bluetooth'
        } | Sort-Object RouteMetric
    } catch { }
    if ($candidates) { $Interface = $candidates[0].InterfaceAlias }
}

$xrayExe = Join-Path $xrayDir 'xray.exe'
if (-not (Test-Path -LiteralPath $xrayExe)) {
    $url = 'https://github.com/XTLS/Xray-core/releases/download/v26.3.27/Xray-windows-64.zip'
    $zip = Join-Path $env:TEMP 'Xray-windows-64-v26.3.27.zip'
    Write-Host "Downloading Xray-core v26.3.27..."
    & curl.exe -fsSL -m 240 -o $zip $url
    if ($LASTEXITCODE -ne 0) { throw 'Xray download failed.' }
    Expand-Archive -LiteralPath $zip -DestinationPath $xrayDir -Force
}
if (-not (Test-Path -LiteralPath $xrayExe)) { throw "xray.exe not found in $xrayDir" }

$client = [ordered]@{
    address = $Address
    port = $Port
    uuid = $Uuid
    publicKey = $PublicKey
    shortId = $ShortId
    serverName = $ServerName
    fingerprint = 'chrome'
    flow = $Flow
    network = $Network
    path = $Path
    mode = $Mode
    socksPort = 20808
    httpPort = 20809
    relayPort = 24443
    interface = $Interface
    localAddress = ''
    gatewayInterface = $GatewayInterface
    expectedIp = $Address
    autoSystemProxy = [bool]$SystemProxy
}
$clientJson = $client | ConvertTo-Json
[IO.File]::WriteAllText((Join-Path $root 'client.json'), $clientJson, (New-Object System.Text.UTF8Encoding($false)))

$xrayCfg = [ordered]@{
    log = @{ loglevel = 'warning' }
    inbounds = @(
        @{ tag = 'socks-in'; listen = '127.0.0.1'; port = 20808; protocol = 'socks'; settings = @{ auth = 'noauth'; udp = $true } },
        @{ tag = 'http-in'; listen = '127.0.0.1'; port = 20809; protocol = 'http'; settings = @{} }
    )
    outbounds = @(
        @{ tag = 'proxy'; protocol = 'freedom' },
        @{ tag = 'direct'; protocol = 'freedom' },
        @{ tag = 'block'; protocol = 'blackhole' }
    )
    routing = @{ domainStrategy = 'AsIs'; rules = @(@{ type = 'field'; ip = @('127.0.0.0/8','10.0.0.0/8','172.16.0.0/12','192.168.0.0/16','169.254.0.0/16','::1/128','fc00::/7','fe80::/10'); outboundTag = 'direct' }) }
}

if ($GatewayInterface) {
    $stream = [ordered]@{ sockopt = @{ interface = $GatewayInterface } }
    $xrayCfg.outbounds[0] = @{ tag = 'proxy'; protocol = 'freedom'; settings = @{ domainStrategy = 'UseIP' }; streamSettings = $stream }
} else {
    $stream = [ordered]@{
        network = $Network
        security = 'reality'
        realitySettings = [ordered]@{
            serverName = $ServerName
            fingerprint = 'chrome'
            publicKey = $PublicKey
            shortId = $ShortId
            spiderX = '/'
        }
    }
    if ($Network -eq 'xhttp') { $stream.xhttpSettings = [ordered]@{ path = $Path; mode = $Mode } }
    if ($Interface) { $stream.sockopt = [ordered]@{ interface = $Interface } }
    $vless = [ordered]@{ address = $Address; port = $Port; id = $Uuid; encryption = 'none' }
    if ($Flow) { $vless.flow = $Flow }
    $xrayCfg.outbounds[0] = @{ tag = 'proxy'; protocol = 'vless'; settings = $vless; streamSettings = $stream }
}
$cfgPath = Join-Path $runDir 'config.json'
[IO.File]::WriteAllText($cfgPath, ($xrayCfg | ConvertTo-Json -Depth 12), (New-Object System.Text.UTF8Encoding($false)))

Write-Host "Testing tunnel (gateway=$GatewayInterface, interface=$Interface)..."
Get-Process xray -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 300
$p = Start-Process -FilePath $xrayExe -ArgumentList @('run','-c',$cfgPath) -WorkingDirectory $xrayDir -WindowStyle Hidden -PassThru
$ok = $false
try {
    Start-Sleep -Seconds 2
    $trace = & curl.exe -sS -m 10 -x http://127.0.0.1:20809 https://1.1.1.1/cdn-cgi/trace 2>&1
    $ipLine = ($trace | Select-String ('^ip=' + [regex]::Escape($Address)) | Select-Object -First 1)
    if ($ipLine) { Write-Host ("OK: " + (($trace | Select-String '^ip=|^loc=|^colo=' | ForEach-Object { $_.Line }) -join ' | ')); $ok = $true }
    else { Write-Host "Tunnel test failed or exit IP mismatch: $trace" }
} catch { Write-Host "Tunnel test error: $($_.Exception.Message)" }
finally { Get-Process -Id $p.Id -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue }

if ($SystemProxy -and $ok) {
    $is = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
    Set-ItemProperty -Path $is -Name ProxyEnable -Value 1 -Type DWord
    Set-ItemProperty -Path $is -Name ProxyServer -Value '127.0.0.1:20809'
    Set-ItemProperty -Path $is -Name ProxyOverride -Value 'localhost;127.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.20.*;172.21.*;172.22.*;172.23.*;172.24.*;172.25.*;172.26.*;172.27.*;172.28.*;172.29.*;172.30.*;172.31.*;192.168.*;<local>'
    Write-Host 'System proxy enabled.'
} elseif ($SystemProxy -and -not $ok) {
    Write-Host 'System proxy NOT enabled because tunnel test failed (safe rollback).'
}

if (-not $NoAutostart) {
    $app = Join-Path $root 'HydraContour.exe'
    $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    if (Test-Path -LiteralPath $app) {
        Set-ItemProperty -Path $runKey -Name 'HydraContour' -Value "`"$app`" --auto --minimized" -Type String -Force
    } else {
        $vbsPath = Join-Path $xrayDir 'contour-run.vbs'
        $vbs = "Set sh = CreateObject(`"WScript.Shell`")`r`nsh.Run `"`"`"$xrayExe`"`" run -c `"`"$cfgPath`"`"`", 0, False`r`n"
        [IO.File]::WriteAllText($vbsPath, $vbs, [Text.Encoding]::Unicode)
        Set-ItemProperty -Path $runKey -Name 'HydraContour' -Value "wscript.exe `"$vbsPath`"" -Type String -Force
    }
}

Write-Host "Installed to $root"
Write-Host "Local proxies: HTTP 127.0.0.1:20809, SOCKS5 127.0.0.1:20808"
Write-Host "Test: curl.exe -x http://127.0.0.1:20809 https://1.1.1.1/cdn-cgi/trace"
