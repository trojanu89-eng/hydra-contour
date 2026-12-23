param([ValidateSet('auto','contour','incy')][string]$Mode = 'auto')
$ErrorActionPreference = 'Continue'
$is = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
function Notify {
    try {
        Add-Type -Namespace HydraMode -Name WinInet -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("wininet.dll")] public static extern bool InternetSetOption(IntPtr h, int o, IntPtr b, int l);
'@ -ErrorAction SilentlyContinue
        [HydraMode.WinInet]::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0) | Out-Null
        [HydraMode.WinInet]::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0) | Out-Null
    } catch { }
}
$incyActive = $false
try {
    $incyActive = [bool](Get-NetRoute -ErrorAction SilentlyContinue | Where-Object {
        $_.DestinationPrefix -in @('0.0.0.0/1','128.0.0.0/1') -and $_.InterfaceAlias -match '(?i)incy|tun'
    })
} catch { }
if ($Mode -eq 'auto') { if ($incyActive) { $Mode = 'incy' } else { $Mode = 'contour' } }
if ($Mode -eq 'incy') {
    $p = Get-ItemProperty -Path $is -ErrorAction SilentlyContinue
    if ($p -and $p.ProxyEnable -eq 1 -and $p.ProxyServer -eq '127.0.0.1:20809') {
        Set-ItemProperty -Path $is -Name ProxyEnable -Value 0 -Type DWord
        Remove-ItemProperty -Path $is -Name ProxyServer -ErrorAction SilentlyContinue
        Remove-ItemProperty -Path $is -Name ProxyOverride -ErrorAction SilentlyContinue
        Notify
    }
    Write-Output "MODE=incy incyActive=$incyActive (all apps use Incy TUN; contour xray stays up; Ethernet 2 metric 10 remains for stable transport)"
} else {
    $trace = ''
    try { $trace = (& curl.exe -sS -m 8 -x http://127.0.0.1:20809 https://1.1.1.1/cdn-cgi/trace 2>$null) -join "`n" } catch { }
    if ($trace -match '(?m)^ip=192\.177\.26\.105\s*$') {
        Set-ItemProperty -Path $is -Name ProxyEnable -Value 1 -Type DWord
        Set-ItemProperty -Path $is -Name ProxyServer -Value '127.0.0.1:20809'
        Set-ItemProperty -Path $is -Name ProxyOverride -Value 'localhost;127.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.20.*;172.21.*;172.22.*;172.23.*;172.24.*;172.25.*;172.26.*;172.27.*;172.28.*;172.29.*;172.30.*;172.31.*;192.168.*;<local>'
        Notify
        Write-Output "MODE=contour incyActive=$incyActive (system proxy 127.0.0.1:20809 enabled; exit 192.177.26.105)"
    } else {
        Write-Output "MODE=contour-test-failed incyActive=$incyActive (proxy left unchanged; check HydraContour xray)"
    }
}
