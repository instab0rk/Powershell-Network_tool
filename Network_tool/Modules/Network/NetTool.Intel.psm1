# NetTool.Intel
# Extra LAN knowledge: MAC vendor lookup, open-port probe, UPnP/SSDP descriptions, adapter and
# Wi-Fi details, and a best-effort device type guess.
# Invoke-NtIntel runs in a background runspace; the other functions are cheap and run anywhere.
# ASCII only.

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Models.psm1') -DisableNameChecking

$script:IntelModules = @(
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1'),
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Models.psm1'),
    (Join-Path $PSScriptRoot 'NetTool.Intel.psm1')
)

# ---------------------------------------------------------------------------- vendor lookup

# Small built-in table (first three MAC bytes). It is partial on purpose: a wrong vendor is worse
# than none. Drop the IEEE list as oui.txt next to Network_tool.ps1 for full coverage.
$script:OuiBuiltin = @{
    '005056' = 'VMware'; '000C29' = 'VMware'; '000569' = 'VMware'
    '080027' = 'VirtualBox'; '00155D' = 'Microsoft Hyper-V'
    'B827EB' = 'Raspberry Pi'; 'DCA632' = 'Raspberry Pi'; 'E45F01' = 'Raspberry Pi'; 'D83ADD' = 'Raspberry Pi'; '2CCF67' = 'Raspberry Pi'
    '240AC4' = 'Espressif'; '30AEA4' = 'Espressif'; '84CCA8' = 'Espressif'; 'A4CF12' = 'Espressif'
    '246F28' = 'Espressif'; '3C71BF' = 'Espressif'; '5CCF7F' = 'Espressif'; '600194' = 'Espressif'; '18FE34' = 'Espressif'
    '001788' = 'Philips Hue'
    '000E58' = 'Sonos'; '5CAAFD' = 'Sonos'; '7828CA' = 'Sonos'; 'B8E937' = 'Sonos'
    '44650D' = 'Amazon'; '74C246' = 'Amazon'; '6854FD' = 'Amazon'; 'FC65DE' = 'Amazon'
    '001A11' = 'Google'; 'F4F5D8' = 'Google'; '3C5AB4' = 'Google'; '546009' = 'Google'
    '18B430' = 'Nest'
    '24A43C' = 'Ubiquiti'; '44D9E7' = 'Ubiquiti'; '788A20' = 'Ubiquiti'; '802AA8' = 'Ubiquiti'; 'FCECDA' = 'Ubiquiti'; '0418D6' = 'Ubiquiti'; '74ACB9' = 'Ubiquiti'
    '50C7BF' = 'TP-Link'; '14CC20' = 'TP-Link'; 'EC086B' = 'TP-Link'; 'F4F26D' = 'TP-Link'; '98DAC4' = 'TP-Link'
    '00146C' = 'Netgear'; '28C68E' = 'Netgear'; 'A04060' = 'Netgear'
    '00000C' = 'Cisco'
    '001132' = 'Synology'; '245EBE' = 'QNAP'
    '000085' = 'Canon'; '000048' = 'Epson'; '0026AB' = 'Epson'; '008077' = 'Brother'; '001BA9' = 'Brother'
    '0001E6' = 'HP'; '001708' = 'HP'
    '00041F' = 'Sony PlayStation'; '0013A9' = 'Sony'; '0019C5' = 'Sony PlayStation'
    '0009BF' = 'Nintendo'; '001656' = 'Nintendo'; '0017AB' = 'Nintendo'; '00191D' = 'Nintendo'; '001AE9' = 'Nintendo'
    '000393' = 'Apple'; '000A27' = 'Apple'; '000A95' = 'Apple'; '000D93' = 'Apple'; '001124' = 'Apple'; '001451' = 'Apple'
    '0016CB' = 'Apple'; '0017F2' = 'Apple'; '0019E3' = 'Apple'; '001B63' = 'Apple'; '001CB3' = 'Apple'; '001D4F' = 'Apple'
    '001E52' = 'Apple'; '001EC2' = 'Apple'; '001F5B' = 'Apple'; '001FF3' = 'Apple'; '0021E9' = 'Apple'; '002241' = 'Apple'
    '002312' = 'Apple'; '002332' = 'Apple'; '00236C' = 'Apple'; '0023DF' = 'Apple'; '002436' = 'Apple'; '002500' = 'Apple'
    '00254B' = 'Apple'; '0025BC' = 'Apple'; '002608' = 'Apple'; '00264A' = 'Apple'; '0026B0' = 'Apple'; '0026BB' = 'Apple'
}
$script:OuiFile = $null     # $null = not tried yet, hashtable once loaded
$script:OuiFileCount = 0

function Import-NtOuiFile {
    [CmdletBinding()]
    param([string]$Path)
    $map = @{}
    try {
        if ($Path -and $Path.EndsWith('.tsv') -and (Test-Path -LiteralPath $Path)) {
            # compact cache written by Update-NtOuiDatabase: HEX6<TAB>Vendor
            foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
                $t = $line.IndexOf("`t")
                if ($t -eq 6) { $map[$line.Substring(0, 6)] = $line.Substring(7) }
            }
        } elseif ($Path -and (Test-Path -LiteralPath $Path)) {
            foreach ($line in [System.IO.File]::ReadLines($Path)) {
                if ($line -match '^\s*([0-9A-Fa-f]{2})[-:]?([0-9A-Fa-f]{2})[-:]?([0-9A-Fa-f]{2})\s+(?:\(hex\)\s+|\(base 16\)\s+)?(\S.*)$') {
                    $key = ('{0}{1}{2}' -f $Matches[1], $Matches[2], $Matches[3]).ToUpper()
                    if (-not $map.ContainsKey($key)) { $map[$key] = $Matches[4].Trim() }
                }
            }
        }
    } catch {
        Write-NtLog -Level Warn -Message ('Could not read oui.txt: {0}' -f $_.Exception.Message)
    }
    $script:OuiFile = $map
    $script:OuiFileCount = $map.Count
    if ($map.Count -gt 0) { Write-NtLog -Message ('Loaded {0} vendor prefixes from oui.txt' -f $map.Count) }
}

# Downloads the official IEEE vendor list (MA-L, ~38 000 prefixes; Wireshark's list as a fallback)
# and writes Data\oui.tsv. Runs in a background runspace. Returns the number of prefixes (0 = failed).
function Update-NtOuiDatabase {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$OutPath)
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
    $lines = New-Object System.Collections.Generic.List[string]
    $wc = New-Object System.Net.WebClient
    $wc.Headers.Add('User-Agent', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) NetworkTool/1.0')
    try {
        $csv = $wc.DownloadString('https://standards-oui.ieee.org/oui/oui.csv')
        foreach ($m in [regex]::Matches($csv, '(?m)^MA-L,([0-9A-Fa-f]{6}),(?:"((?:[^"]|"")*)"|([^,\r\n]*))')) {
            $name = $m.Groups[2].Value
            if ($name -eq '') { $name = $m.Groups[3].Value }
            $name = ($name -replace '""', '"').Trim()
            if ($name -ne '') { $lines.Add(("{0}`t{1}" -f $m.Groups[1].Value.ToUpper(), $name)) }
        }
    } catch { Write-NtLog -Level Warn -Message ('IEEE vendor list download failed: {0}' -f $_.Exception.Message) }
    if ($lines.Count -lt 1000) {
        $lines.Clear()
        try {
            $txt = $wc.DownloadString('https://www.wireshark.org/download/automated/data/manuf')
            foreach ($m in [regex]::Matches($txt, '(?m)^([0-9A-Fa-f]{2}):([0-9A-Fa-f]{2}):([0-9A-Fa-f]{2})\t([^\t\r\n]*)(?:\t([^\r\n]*))?$')) {
                $name = $m.Groups[5].Value
                if ($name -eq '') { $name = $m.Groups[4].Value }
                $lines.Add(("{0}{1}{2}`t{3}" -f $m.Groups[1].Value.ToUpper(), $m.Groups[2].Value.ToUpper(), $m.Groups[3].Value.ToUpper(), $name.Trim()))
            }
        } catch { Write-NtLog -Level Warn -Message ('Wireshark vendor list download failed: {0}' -f $_.Exception.Message) }
    }
    $wc.Dispose()
    if ($lines.Count -lt 1000) { return 0 }
    $dir = Split-Path -Parent $OutPath
    if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
    [System.IO.File]::WriteAllLines($OutPath, $lines.ToArray())
    $lines.Count
}

function Get-NtOuiCount { [int]$script:OuiFileCount }

# Returns '' when unknown. OuiPath is only used on the first call.
function Get-NtVendor {
    [CmdletBinding()]
    param([string]$Mac, [string]$OuiPath = '')
    if ($null -eq $script:OuiFile) { Import-NtOuiFile -Path $OuiPath }
    $hex = ([string]$Mac -replace '[^0-9A-Fa-f]', '').ToUpper()
    if ($hex.Length -lt 6) { return '' }
    $p = $hex.Substring(0, 6)
    if ($script:OuiFile.ContainsKey($p)) { return [string]$script:OuiFile[$p] }
    if ($script:OuiBuiltin.ContainsKey($p)) { return [string]$script:OuiBuiltin[$p] }
    ''
}

# ---------------------------------------------------------------------------- ports

$script:PortNames = [ordered]@{
    21 = 'FTP'; 22 = 'SSH'; 23 = 'Telnet'; 53 = 'DNS'; 80 = 'HTTP'; 139 = 'NetBIOS'; 443 = 'HTTPS'; 445 = 'SMB'
    515 = 'LPD'; 548 = 'AFP'; 554 = 'RTSP'; 631 = 'IPP'; 1883 = 'MQTT'; 3389 = 'RDP'; 5000 = 'UPnP/NAS'
    5900 = 'VNC'; 7000 = 'AirPlay'; 8008 = 'Cast'; 8009 = 'Cast'; 8080 = 'HTTP-alt'; 8443 = 'HTTPS-alt'
    9100 = 'JetDirect'; 32400 = 'Plex'; 62078 = 'iOS sync'
}

function Get-NtPortName {
    [CmdletBinding()]
    param([int]$Port)
    if ($script:PortNames.Contains($Port)) { return [string]$script:PortNames[[object]$Port] }
    'tcp'
}

# Returns a hashtable: IP -> int[] of open ports. Hosts are probed in batches.
function Invoke-NtPortScan {
    [CmdletBinding()]
    param([string[]]$IPs, [int[]]$Ports, [int]$TimeoutMs = 900, [int]$BatchSize = 8)
    $found = @{}
    $list = @($IPs | Where-Object { $_ })
    for ($b = 0; $b -lt $list.Count; $b += $BatchSize) {
        $end = [Math]::Min($list.Count, $b + $BatchSize) - 1
        $batch = @($list[$b..$end])
        $jobs = New-Object System.Collections.ArrayList
        foreach ($ip in $batch) {
            $found[$ip] = New-Object System.Collections.ArrayList
            foreach ($port in $Ports) {
                $c = New-Object System.Net.Sockets.TcpClient
                try {
                    $ar = $c.BeginConnect($ip, [int]$port, $null, $null)
                    [void]$jobs.Add(@{ Ip = $ip; Port = [int]$port; Client = $c; Ar = $ar })
                } catch {
                    try { $c.Close() } catch { }
                }
            }
        }
        $deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMs)
        while ([DateTime]::UtcNow -lt $deadline) {
            $pending = 0
            foreach ($j in $jobs) { if (-not $j.Ar.IsCompleted) { $pending++ } }
            if ($pending -eq 0) { break }
            Start-Sleep -Milliseconds 40
        }
        foreach ($j in $jobs) {
            try {
                if ($j.Ar.IsCompleted) {
                    $j.Client.EndConnect($j.Ar)
                    if ($j.Client.Connected) { [void]$found[$j.Ip].Add($j.Port) }
                }
            } catch { }
            try { $j.Client.Close() } catch { }
        }
    }
    $out = @{}
    foreach ($k in $found.Keys) { $out[$k] = [int[]]@($found[$k].ToArray() | Sort-Object) }
    $out
}

# ---------------------------------------------------------------------------- SSDP / UPnP

function Get-NtXmlText {
    [CmdletBinding()]
    param([string]$Xml, [string]$Tag)
    $m = [regex]::Match($Xml, ('<{0}>\s*([^<]*?)\s*</{0}>' -f $Tag), 'IgnoreCase')
    if ($m.Success) { return [System.Net.WebUtility]::HtmlDecode($m.Groups[1].Value) }
    ''
}

function Get-NtUpnpDescription {
    [CmdletBinding()]
    param([string]$Url, [int]$TimeoutMs = 2000)
    $info = @{ Name = ''; Maker = ''; Model = ''; Type = '' }
    try {
        if ($Url -notmatch '^http://') { return $info }
        $req = [System.Net.HttpWebRequest]::Create($Url)
        $req.Timeout = $TimeoutMs
        $req.ReadWriteTimeout = $TimeoutMs
        $req.UserAgent = 'NetworkTool/1.0'
        $resp = $req.GetResponse()
        try {
            $sr = New-Object System.IO.StreamReader($resp.GetResponseStream())
            $buf = New-Object 'char[]' 20000
            $n = $sr.Read($buf, 0, $buf.Length)
            $xml = [string]::new($buf, 0, $n)
        } finally { $resp.Close() }
        $info.Name  = Get-NtXmlText $xml 'friendlyName'
        $info.Maker = Get-NtXmlText $xml 'manufacturer'
        $model = Get-NtXmlText $xml 'modelName'
        $num = Get-NtXmlText $xml 'modelNumber'
        if ($num -and $model -notlike "*$num*") { $model = ('{0} {1}' -f $model, $num).Trim() }
        $info.Model = $model
        $dt = Get-NtXmlText $xml 'deviceType'
        $m = [regex]::Match($dt, ':device:([^:]+):')
        if ($m.Success) { $info.Type = $m.Groups[1].Value }
    } catch { }
    $info
}

# Returns a hashtable: IP -> @{ Name; Maker; Model; Type; Server }.
function Invoke-NtSsdp {
    [CmdletBinding()]
    param([string[]]$LocalIPs = @(), [int]$WaitMs = 2500)
    $hits = @{}
    $clients = New-Object System.Collections.ArrayList
    $msgText = "M-SEARCH * HTTP/1.1`r`nHOST: 239.255.255.250:1900`r`nMAN: `"ssdp:discover`"`r`nMX: 2`r`nST: ssdp:all`r`n`r`n"
    $bytes = [System.Text.Encoding]::ASCII.GetBytes($msgText)
    $dest = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Parse('239.255.255.250'), 1900)

    $binds = @($LocalIPs | Where-Object { $_ })
    if ($binds.Count -eq 0) { $binds = @('0.0.0.0') }
    foreach ($ip in $binds) {
        try {
            $ep = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Parse($ip), 0)
            $u = New-Object System.Net.Sockets.UdpClient($ep)
            $u.Client.ReceiveTimeout = 200
            [void]$u.Send($bytes, $bytes.Length, $dest)
            [void]$u.Send($bytes, $bytes.Length, $dest)
            [void]$clients.Add($u)
        } catch {
            Write-NtLog -Level Warn -Message ('SSDP on {0}: {1}' -f $ip, $_.Exception.Message)
        }
    }

    $deadline = [DateTime]::UtcNow.AddMilliseconds($WaitMs)
    while ([DateTime]::UtcNow -lt $deadline -and $clients.Count -gt 0) {
        foreach ($u in $clients) {
            try {
                $remote = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any, 0)
                $data = $u.Receive([ref]$remote)
                $text = [System.Text.Encoding]::ASCII.GetString($data)
                $ipText = $remote.Address.ToString()
                if (-not $hits.ContainsKey($ipText)) { $hits[$ipText] = @{ Location = ''; Server = '' } }
                $loc = [regex]::Match($text, '(?im)^location:\s*(\S+)')
                $srv = [regex]::Match($text, '(?im)^server:\s*(.+?)\s*$')
                if ($loc.Success -and -not $hits[$ipText].Location) { $hits[$ipText].Location = $loc.Groups[1].Value }
                if ($srv.Success -and -not $hits[$ipText].Server) { $hits[$ipText].Server = $srv.Groups[1].Value }
            } catch { }
        }
    }
    foreach ($u in $clients) { try { $u.Close() } catch { } }

    $out = @{}
    foreach ($ipText in $hits.Keys) {
        $d = Get-NtUpnpDescription -Url $hits[$ipText].Location
        $d.Server = [string]$hits[$ipText].Server
        $d.Location = [string]$hits[$ipText].Location
        $out[$ipText] = $d
    }
    $out
}

# ---------------------------------------------------------------------------- adapters / Wi-Fi

# One object per active IPv4 adapter with the details Get-NtAdapters does not keep.
function Get-NtNetInfo {
    [CmdletBinding()]
    param()
    $list = New-Object System.Collections.ArrayList
    $nics = @()
    try { $nics = @([System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) } catch { }
    foreach ($nic in $nics) {
        try {
            if ([string]$nic.OperationalStatus -ne 'Up') { continue }
            if ([string]$nic.NetworkInterfaceType -in 'Loopback', 'Tunnel') { continue }
            $props = $nic.GetIPProperties()
            $uni = $null
            foreach ($u in $props.UnicastAddresses) {
                if ([string]$u.Address.AddressFamily -eq 'InterNetwork' -and $u.Address.ToString() -notmatch '^(127\.|169\.254\.)') { $uni = $u; break }
            }
            if ($null -eq $uni) { continue }

            $gw = @(); foreach ($g in $props.GatewayAddresses) { if ([string]$g.Address.AddressFamily -eq 'InterNetwork' -and $g.Address.ToString() -ne '0.0.0.0') { $gw += $g.Address.ToString() } }
            $dns = @(); foreach ($d in $props.DnsAddresses) { if ([string]$d.AddressFamily -eq 'InterNetwork') { $dns += $d.ToString() } }
            $dhcp = @(); foreach ($d in $props.DhcpServerAddresses) { if ([string]$d.AddressFamily -eq 'InterNetwork') { $dhcp += $d.ToString() } }
            $mtu = 0; $isDhcp = $false
            try { $v4 = $props.GetIPv4Properties(); $mtu = [int]$v4.Mtu; $isDhcp = [bool]$v4.IsDhcpEnabled } catch { }
            $mac = ''
            try { $raw = $nic.GetPhysicalAddress().ToString(); if ($raw.Length -eq 12) { $mac = ($raw -replace '(..)(?!$)', '$1-') } } catch { }
            $speed = 0
            try { $speed = [int]([long]$nic.Speed / 1000000) } catch { }

            [void]$list.Add([pscustomobject]@{
                Alias       = [string]$nic.Name
                Description = [string]$nic.Description
                Type        = [string]$nic.NetworkInterfaceType
                SpeedMbps   = $speed
                Mac         = $mac
                IP          = $uni.Address.ToString()
                Prefix      = [int]$uni.PrefixLength
                Gateways    = [string[]]$gw
                Dns         = [string[]]$dns
                DhcpServers = [string[]]$dhcp
                DhcpEnabled = $isDhcp
                DnsSuffix   = [string]$props.DnsSuffix
                Mtu         = $mtu
            })
        } catch { }
    }
    $list.ToArray()
}

if (-not ('NtWlanV1' -as [type])) {
    Add-NtType -Source @'
using System;
using System.Runtime.InteropServices;
// Wi-Fi signal and channel straight from the WLAN API. Since Windows 11 24H2, netsh and the
// "current connection" query need location permission; the signal (RSSI) and channel queries do
// not, so the tool can still show how good the Wi-Fi is. Returns null when not on Wi-Fi.
public static class NtWlanV1 {
    [DllImport("wlanapi.dll")] static extern uint WlanOpenHandle(uint ver, IntPtr res, out uint neg, out IntPtr h);
    [DllImport("wlanapi.dll")] static extern uint WlanCloseHandle(IntPtr h, IntPtr res);
    [DllImport("wlanapi.dll")] static extern uint WlanEnumInterfaces(IntPtr h, IntPtr res, out IntPtr list);
    [DllImport("wlanapi.dll")] static extern uint WlanQueryInterface(IntPtr h, ref Guid iface, int op, IntPtr res, out int size, out IntPtr data, out int type);
    [DllImport("wlanapi.dll")] static extern void WlanFreeMemory(IntPtr p);

    // { description, rssi dBm, signal 0-100, channel } of the first connected Wi-Fi adapter
    public static object[] Current() {
        IntPtr h = IntPtr.Zero, list = IntPtr.Zero;
        try {
            uint neg;
            if (WlanOpenHandle(2, IntPtr.Zero, out neg, out h) != 0) return null;
            if (WlanEnumInterfaces(h, IntPtr.Zero, out list) != 0) return null;
            int n = Marshal.ReadInt32(list);
            for (int i = 0; i < n; i++) {
                IntPtr item = new IntPtr(list.ToInt64() + 8 + (long)i * 532);
                byte[] g = new byte[16];
                Marshal.Copy(item, g, 0, 16);
                Guid id = new Guid(g);
                string desc = Marshal.PtrToStringUni(new IntPtr(item.ToInt64() + 16));
                int state = Marshal.ReadInt32(item, 16 + 512);
                if (state != 1) continue;                                  // wlan_interface_state_connected
                int rssi = 0, ch = 0, size, type;
                IntPtr data;
                if (WlanQueryInterface(h, ref id, 0x10000102, IntPtr.Zero, out size, out data, out type) == 0) { rssi = Marshal.ReadInt32(data); WlanFreeMemory(data); }
                if (WlanQueryInterface(h, ref id, 8, IntPtr.Zero, out size, out data, out type) == 0) { ch = Marshal.ReadInt32(data); WlanFreeMemory(data); }
                int q = -1;
                if (rssi < 0) q = Math.Max(0, Math.Min(100, 2 * (rssi + 100)));
                return new object[] { desc, rssi, q, ch };
            }
            return null;
        } catch { return null; }
        finally {
            if (list != IntPtr.Zero) WlanFreeMemory(list);
            if (h != IntPtr.Zero) WlanCloseHandle(h, IntPtr.Zero);
        }
    }
}
'@
}

$script:WifiProfileCache = @{ At = [DateTime]::MinValue; Name = '' }

# Name of the Windows network profile of the Wi-Fi adapter (normally the Wi-Fi name); cached 30 s.
function Get-NtWifiProfileName {
    param([string[]]$Aliases)
    $c = $script:WifiProfileCache
    if (((Get-Date) - [DateTime]$c.At).TotalSeconds -lt 30) { return [string]$c.Name }
    $c.At = Get-Date
    $c.Name = ''
    try {
        foreach ($p in @(Get-NetConnectionProfile -ErrorAction Stop)) {
            if ($Aliases -contains [string]$p.InterfaceAlias) { $c.Name = [string]$p.Name; break }
        }
    } catch { }
    [string]$c.Name
}

# Current Wi-Fi connection via netsh. Returns a hashtable (empty when not on Wi-Fi).
# Windows 11 24H2 and newer only give netsh the Wi-Fi details when Location is allowed. Without
# it the signal and channel come from the WLAN API and the Wi-Fi name from the Windows network
# profile; BSSID (access point), band details and nearby networks are then not available, and the
# key LocationBlocked = 'yes' is set.
function Get-NtWifiInfo {
    [CmdletBinding()]
    param()
    $wifi = @{}
    try {
        $aliases = @()
        foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
            if ([string]$nic.NetworkInterfaceType -eq 'Wireless80211' -and [string]$nic.OperationalStatus -eq 'Up') { $aliases += [string]$nic.Name }
        }
        if ($aliases.Count -eq 0) { return $wifi }
        $lines = @(Invoke-NtNative 'netsh.exe' 'wlan show interfaces')
        foreach ($line in $lines) {
            if ($line -match '^\s+([A-Za-z][A-Za-z0-9 \(\)/\-]*?)\s*:\s*(\S.*)$') {
                $key = $Matches[1].Trim()
                if (-not $wifi.ContainsKey($key)) { $wifi[$key] = $Matches[2].Trim() }
            }
        }
        $hasSignal = (@($wifi.Values | Where-Object { [string]$_ -match '^\d{1,3}%$' }).Count -gt 0)
        $hasSsid = ($wifi.ContainsKey('SSID') -and [string]$wifi['SSID'] -ne '')
        if (-not $hasSignal -or -not $hasSsid) {
            $blocked = ((@($lines) -join ' ') -match '(?i)location|plassering|posisjon|standort|ubicaci|emplacement')
            $cur = $null
            try { $cur = [NtWlanV1]::Current() } catch { }
            if ($null -ne $cur) {
                if (-not $hasSignal -and [int]$cur[2] -ge 0) { $wifi['Signal'] = ('{0}%' -f [int]$cur[2]); $wifi['Rssi'] = ('{0} dBm' -f [int]$cur[1]) }
                if (-not $wifi.ContainsKey('Channel') -and [int]$cur[3] -gt 0) { $wifi['Channel'] = [string][int]$cur[3] }
                if (-not $wifi.ContainsKey('State')) { $wifi['State'] = 'connected' }
            }
            if (-not $hasSsid) { $n = Get-NtWifiProfileName $aliases; if ($n -ne '') { $wifi['SSID'] = $n; $wifi['SsidFrom'] = 'network profile' } }
            if ($blocked -or ($null -ne $cur -and -not $hasSsid)) { $wifi['LocationBlocked'] = 'yes' }
        }
    } catch { }
    $wifi
}

# ---------------------------------------------------------------------------- device type guess

# Best effort from role, vendor, UPnP and open ports. Returns '' when there is nothing to go on.
function Get-NtDeviceGuess {
    [CmdletBinding()]
    param([string]$Role, [string]$Vendor, [string]$Mac, [int[]]$Ports = @(), $Upnp = $null)
    $up = ''
    if ($null -ne $Upnp) { $up = ([string]$Upnp.Type + ' ' + [string]$Upnp.Name + ' ' + [string]$Upnp.Model) }
    if ($Role -eq 'Gateway') { return 'Router / gateway' }
    if ($Role -eq 'This PC') { return 'This PC' }
    if ($up -match 'InternetGatewayDevice') { return 'Router / gateway' }
    if ($up -match '(?i)xbox') { return 'Game console (Xbox)' }
    if ($up -match '(?i)playstation|\bPS[345]\b') { return 'Game console (PlayStation)' }
    if ($up -match '(?i)nintendo') { return 'Game console (Nintendo)' }
    if ($Ports -contains 9100 -or $Ports -contains 631 -or $Ports -contains 515 -or $up -match 'Printer') { return 'Printer' }
    if ($Vendor -match 'Synology|QNAP') { return 'NAS' }
    if ($Ports -contains 8008 -or $Ports -contains 8009) { return 'Chromecast / Google TV' }
    if ($Vendor -match 'Sonos') { return 'Speaker (Sonos)' }
    if ($Vendor -match 'Philips Hue') { return 'Smart lighting' }
    if ($Vendor -match 'Nest') { return 'Smart home (Nest)' }
    if ($Vendor -match 'PlayStation|Nintendo') { return 'Game console' }
    if ($Ports -contains 554) { return 'IP camera / media' }
    if ($Ports -contains 32400) { return 'Media server (Plex)' }
    if ($up -match 'MediaRenderer') { return 'Media player / TV' }
    if ($up -match 'MediaServer') { return 'Media server' }
    if ($Vendor -match 'Raspberry') { return 'Raspberry Pi' }
    if ($Vendor -match 'Espressif') { return 'IoT device (ESP)' }
    if ($Vendor -match 'Ubiquiti|TP-Link|Netgear|Cisco') { return 'Network gear' }
    if ($Vendor -match 'VMware|VirtualBox|Hyper-V') { return 'Virtual machine' }
    if ($Ports -contains 3389) { return 'Windows PC (RDP)' }
    if ($Ports -contains 7000 -or $Ports -contains 62078 -or $Vendor -match '^Apple') { return 'Apple device' }
    if ($Vendor -match 'Amazon') { return 'Amazon device' }
    if ($Ports -contains 445 -or $Ports -contains 139) { return 'Windows / file server' }
    if ($Ports -contains 22) { return 'Linux / SSH host' }
    if (Test-NtPrivateMac $Mac) { return 'Phone / tablet (private MAC)' }
    if ($Ports -contains 80 -or $Ports -contains 443 -or $Ports -contains 8080) { return 'Web-managed device' }
    ''
}

# Everything the GUI wants to know about one host, never $null. Cheap; safe on the GUI thread.
function Get-NtHostIntel {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Device, [string]$OuiPath = '')
    $r = @{ Vendor = ''; Type = ''; Ports = [int[]]@(); PortText = ''; UpnpName = ''; UpnpModel = ''; UpnpMaker = ''; UpnpServer = ''
            MdnsName = ''; MdnsModel = ''; MdnsKind = ''; MdnsServices = '' }
    if ($null -eq $Device) { return $r }
    $mac = [string](Get-NtProp $Device 'Mac' '')
    $ip = [string](Get-NtProp $Device 'IP' '')
    $role = [string](Get-NtProp $Device 'Role' '')
    $r.Vendor = Get-NtVendor -Mac $mac -OuiPath $OuiPath

    $rec = $null
    if ($ip -ne '' -and $null -ne $State.Intel -and $State.Intel.ContainsKey($ip)) { $rec = $State.Intel[$ip] }
    $upnp = $null
    if ($null -ne $rec) {
        $r.Ports = [int[]]@($rec.Ports)
        $upnp = $rec.Upnp
        if ($null -ne $upnp) {
            $r.UpnpName = [string]$upnp.Name
            $r.UpnpModel = [string]$upnp.Model
            $r.UpnpMaker = [string]$upnp.Maker
            $r.UpnpServer = [string]$upnp.Server
        }
    }
    $names = @()
    foreach ($p in $r.Ports) { $names += ('{0}/{1}' -f $p, (Get-NtPortName $p)) }
    $r.PortText = ($names -join ', ')
    if ($r.Vendor -eq '' -and $r.UpnpMaker -ne '') { $r.Vendor = $r.UpnpMaker }
    $r.Type = Get-NtDeviceGuess -Role $role -Vendor $r.Vendor -Mac $mac -Ports $r.Ports -Upnp $upnp
    # what the device announces about itself over mDNS / DNS-SD (service discovery)
    if ($ip -ne '' -and $null -ne $State.Mdns -and $State.Mdns.ContainsKey($ip)) {
        $md = $State.Mdns[$ip]
        $r.MdnsName = [string]$md.Name
        $r.MdnsModel = [string]$md.Model
        $r.MdnsKind = [string]$md.Kind
        $r.MdnsServices = (@($md.Services) -join ', ')
        if ($r.MdnsKind -ne '' -and $role -ne 'Gateway' -and $r.Type -notmatch '^(Router|Game console)') { $r.Type = $r.MdnsKind }
    }
    $r
}


# ---------------------------------------------------------------------------- display name

# Brand words that often appear in device host names, and the MAC vendor they imply.
$script:NameBrands = @(
    @{ Rx = 'iphone|ipad|macbook|imac|apple-?tv|airpods|homepod'; Vendor = 'Apple' },
    @{ Rx = 'galaxy|samsung'; Vendor = 'Samsung' },
    @{ Rx = 'pixel|chromecast|google-?home|nest'; Vendor = 'Google|Nest' },
    @{ Rx = 'xbox|surface'; Vendor = 'Microsoft' },
    @{ Rx = 'playstation|\bps[345]\b'; Vendor = 'Sony' },
    @{ Rx = 'echo|kindle|fire-?tv|alexa'; Vendor = 'Amazon' }
)

# Strips home-network DNS suffixes such as .home, .lan, .local for display.
function Get-NtShortHostName {
    [CmdletBinding()]
    param([string]$Name)
    ($Name -replace '(?i)\.(home\.arpa|home|lan|local|localdomain|fritz\.box|router|domain|internal|ctc|gateway)$', '')
}

# The name to show for a device: your label first; else its resolved name - unless that name came
# from DNS and contradicts what the device says about itself (UPnP name, MAC vendor), in which case
# the device's own UPnP name wins and the DNS name is reported as probably stale.
# Returns @{ Name; Source; Note }.
function Get-NtDisplayName {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Device, [switch]$NoLabel)
    $r = @{ Name = ''; Source = ''; Note = '' }
    if ($null -eq $Device) { return $r }
    $label = ''
    if (-not $NoLabel) { $label = Get-NtDeviceLabel -State $State -Device $Device }
    if ($label -ne '') { $r.Name = $label; $r.Source = 'your label'; return $r }
    $entry = Get-NtNameEntry -Cache $State.Cache -Device $Device
    $name = [string](Get-NtProp $entry 'Name' '')
    $method = [string](Get-NtProp $entry 'Method' '')
    $intel = Get-NtHostIntel -State $State -Device $Device
    # the friendly name the device announces itself (e.g. "Living Room TV", "Kevin's iPhone") wins
    if ([string]$intel.MdnsName -ne '') {
        $r.Name = [string]$intel.MdnsName
        $r.Source = 'mDNS service (device itself)'
        if ($name -ne '' -and $method -match 'DNS' -and (Get-NtShortHostName $name) -ne $r.Name) { $r.Note = ('DNS says "{0}"' -f $name) }
        return $r
    }
    $upnp = [string]$intel.UpnpName
    $vendor = [string]$intel.Vendor
    if ($name -ne '' -and $method -match 'DNS') {
        $selfText = ('{0} {1} {2}' -f $upnp, $intel.UpnpModel, $vendor)
        $conflict = $false
        foreach ($b in $script:NameBrands) {
            if ($name -match ('(?i)' + $b.Rx)) {
                # the name claims a brand; the device's own data says otherwise
                if ($vendor -ne '' -and $vendor -notmatch ('(?i)' + $b.Vendor)) { $conflict = $true }
                if ($upnp -ne '' -and $selfText -notmatch ('(?i)' + $b.Rx + '|' + $b.Vendor)) { $conflict = $true }
            }
        }
        if ($conflict) {
            $short = Get-NtShortHostName $name
            if ($upnp -ne '') { $r.Name = $upnp; $r.Source = 'UPnP (device itself)' }
            elseif ($vendor -ne '') { $r.Name = ('{0} device' -f $vendor); $r.Source = 'MAC vendor' }
            else { $r.Name = $short; $r.Source = $method }
            $r.Note = ('DNS says "{0}" - probably a stale record from another device that had this IP' -f $name)
            return $r
        }
    }
    if ($name -ne '') { $r.Name = Get-NtShortHostName $name; $r.Source = $method; return $r }
    if ($upnp -ne '') { $r.Name = $upnp; $r.Source = 'UPnP (device itself)'; return $r }
    $r
}

# ---------------------------------------------------------------------------- job

# Runs in a worker. Targets: IPs to probe. LocalIPs: this PC's addresses (for SSDP).

# ---------------------------------------------------------------------------- router UPnP port forwards

# Reads the router's UPnP description, finds the WAN connection service and lists its port mappings.
# Returns @{ Found = bool; Maps = @(...); Error = '' }.
function Get-NtUpnpPortMaps {
    [CmdletBinding()]
    param([string]$Location, [int]$TimeoutMs = 3000)
    $res = @{ Found = $false; Maps = @(); Error = '' }
    try {
        if ($Location -notmatch '^(http://[^/]+)') { $res.Error = 'no description URL'; return $res }
        $base = $Matches[1]
        $req = [System.Net.HttpWebRequest]::Create($Location)
        $req.Timeout = $TimeoutMs
        $resp = $req.GetResponse()
        try {
            $sr = New-Object System.IO.StreamReader($resp.GetResponseStream())
            $xml = $sr.ReadToEnd()
        } finally { $resp.Close() }

        $svcType = ''
        $ctrl = ''
        foreach ($t in 'WANIPConnection', 'WANPPPConnection') {
            $m = [regex]::Match($xml, ('<serviceType>\s*(urn:schemas-upnp-org:service:{0}:\d)\s*</serviceType>.*?<controlURL>\s*([^<]+?)\s*</controlURL>' -f $t), 'Singleline,IgnoreCase')
            if ($m.Success) { $svcType = $m.Groups[1].Value; $ctrl = $m.Groups[2].Value; break }
        }
        if ($ctrl -eq '') { $res.Error = 'no WAN connection service'; return $res }
        if ($ctrl -notmatch '^http') {
            if (-not $ctrl.StartsWith('/')) { $ctrl = '/' + $ctrl }
            $ctrl = $base + $ctrl
        }
        $res.Found = $true

        $maps = New-Object System.Collections.ArrayList
        for ($i = 0; $i -lt 64; $i++) {
            $body = '<?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body>' +
                ('<u:GetGenericPortMappingEntry xmlns:u="{0}"><NewPortMappingIndex>{1}</NewPortMappingIndex></u:GetGenericPortMappingEntry>' -f $svcType, $i) +
                '</s:Body></s:Envelope>'
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
            $q = [System.Net.HttpWebRequest]::Create($ctrl)
            $q.Method = 'POST'
            $q.Timeout = $TimeoutMs
            $q.ContentType = 'text/xml; charset="utf-8"'
            $q.Headers.Add('SOAPAction', ('"{0}#GetGenericPortMappingEntry"' -f $svcType))
            $q.ContentLength = $bytes.Length
            $text = ''
            try {
                $st = $q.GetRequestStream()
                try { $st.Write($bytes, 0, $bytes.Length) } finally { $st.Close() }
                $r = $q.GetResponse()
                try { $text = (New-Object System.IO.StreamReader($r.GetResponseStream())).ReadToEnd() } finally { $r.Close() }
            } catch {
                break      # SOAP fault (index out of range) or error: end of the list
            }
            $get = {
                param($tag)
                $mm = [regex]::Match($text, ('<{0}>\s*([^<]*?)\s*</{0}>' -f $tag), 'IgnoreCase')
                if ($mm.Success) { $mm.Groups[1].Value } else { '' }
            }
            [void]$maps.Add([pscustomobject]@{
                External    = (& $get 'NewExternalPort')
                Protocol    = (& $get 'NewProtocol')
                Internal    = (& $get 'NewInternalPort')
                Client      = (& $get 'NewInternalClient')
                Enabled     = (& $get 'NewEnabled')
                Description = (& $get 'NewPortMappingDescription')
            })
        }
        $res.Maps = $maps.ToArray()
    } catch {
        $res.Error = $_.Exception.Message
    }
    $res
}

# Risky services from the open-port list. Returns short flags, e.g. 'Telnet', 'RDP'.
function Get-NtExposure {
    [CmdletBinding()]
    param([int[]]$Ports = @(), [string]$Role = '')
    $f = New-Object System.Collections.ArrayList
    if ($Ports -contains 23) { [void]$f.Add('Telnet (plaintext)') }
    if ($Ports -contains 21) { [void]$f.Add('FTP (plaintext)') }
    if ($Ports -contains 3389) { [void]$f.Add('RDP') }
    if ($Ports -contains 5900) { [void]$f.Add('VNC') }
    if ($Ports -contains 445 -or $Ports -contains 139) { [void]$f.Add('SMB file sharing') }
    if ($Ports -contains 1883) { [void]$f.Add('MQTT (often no auth)') }
    if ($Role -eq 'Gateway' -and $Ports -contains 80 -and -not ($Ports -contains 443)) { [void]$f.Add('Router admin over HTTP only') }
    if ($Ports -contains 554) { [void]$f.Add('RTSP camera stream') }
    , ([string[]]$f.ToArray())
}

# ---------------------------------------------------------------------------- device icons

# Icon names (key, label) for the edit dialog; '' = automatic.
$script:DeviceIcons = @(
    @('pc', 'Desktop PC'), @('laptop', 'Laptop'), @('phone', 'Phone'), @('tablet', 'Tablet'), @('watch', 'Watch'),
    @('tv', 'TV / media player'), @('speaker', 'Speaker'), @('console', 'Game console'), @('printer', 'Printer'),
    @('camera', 'Camera'), @('nas', 'NAS / storage'), @('server', 'Server'), @('router', 'Router'), @('ap', 'Access point / mesh'),
    @('switch', 'Switch'), @('light', 'Light'), @('plug', 'Smart plug'), @('thermostat', 'Thermostat / sensor'), @('iot', 'IoT gadget'), @('other', 'Other')
)

function Get-NtDeviceIconList { $script:DeviceIcons }

# The icon of a device: the one chosen in "Edit details", else a guess from what is known about it.
# '' when nothing fits (no icon is drawn then).
function Get-NtDeviceIcon {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Device, $Intel = $null)
    if ($null -eq $Device) { return '' }
    try {
        $key = Get-NtInventoryKey $Device
        if ($null -ne $State.Mon -and $null -ne $State.Mon.Inventory -and $State.Mon.Inventory.ContainsKey($key)) {
            $ic = [string]$State.Mon.Inventory[$key]['Icon']
            if ($ic -ne '') { return $ic }
        }
    } catch { }
    $role = [string](Get-NtProp $Device 'Role' '')
    if ($role -eq 'Gateway') { return 'router' }
    if ($role -eq 'This PC') { return 'pc' }
    if ($null -eq $Intel) { try { $Intel = Get-NtHostIntel -State $State -Device $Device } catch { return '' } }
    $hay = ('{0} | {1} | {2} {3} {4} | {5} | {6} {7} | {8}' -f $Intel.Type, $Intel.Vendor, $Intel.UpnpName, $Intel.UpnpModel, $Intel.UpnpMaker, $Intel.MdnsModel, $Intel.MdnsName, $Intel.MdnsKind, $Intel.MdnsServices)
    $hay += ' | ' + [string](Get-NtProp $Device 'Name' '')
    $rules = @(
        @('printer', 'Printer|LaserJet|OfficeJet|DeskJet|Brother|Epson|Canon|Kyocera|_ipp|_pdl-datastream|_printer'),
        @('console', 'Game console|PlayStation|Xbox|Nintendo|Steam ?Deck'),
        @('camera', 'camera|Hikvision|Dahua|Reolink|Axis Comm|Arlo|Wyze|Ring |Doorbell|_rtsp'),
        @('nas', '\bNAS\b|Synology|QNAP|DiskStation|TrueNAS|Western Digital|My Cloud|_afpovertcp'),
        @('tv', 'Chromecast|Google TV|Media player / TV|Smart ?TV|Bravia|webOS|Roku|Apple ?TV|SHIELD|Fire ?TV|Samsung.*TV|_googlecast|MediaRenderer'),
        @('speaker', 'Sonos|Speaker|HomePod|Echo|Google Home|Nest (Mini|Audio)|_raop'),
        @('light', 'Hue|Smart lighting|LIFX|Nanoleaf|bulb|light'),
        @('thermostat', 'thermostat|Nest Learning|Netatmo|tado|Smart home \(Nest\)|sensor'),
        @('plug', 'Shelly|Tasmota|smart plug|Tuya|Meross|TP-Link Kasa|Kasa'),
        @('ap', 'access point|UniFi AP|\bU6\b|Deco|eero|AiMesh|Orbi|mesh|Network gear'),
        @('switch', '\bswitch\b'),
        @('phone', 'iPhone|Phone / tablet|Android|Pixel|Galaxy S|OnePlus|Xiaomi|Huawei P|private MAC'),
        @('tablet', 'iPad|tablet|Galaxy Tab'),
        @('watch', 'Watch'),
        @('laptop', 'MacBook|laptop|ThinkPad|Latitude|XPS|Surface'),
        @('server', 'Raspberry|Linux / SSH|server|Proxmox|Virtual machine|Media server|Plex|Home ?Assistant'),
        @('pc', 'Windows PC|Windows / file|iMac|Mac mini|Mac Pro|DESKTOP-'),
        @('iot', 'IoT|Espressif|ESP|Tuya|Amazon device|Smart home')
    )
    foreach ($r in $rules) { if ($hay -match ('(?i)' + [string]$r[1])) { return [string]$r[0] } }
    ''
}

# Makers whose devices (at least older models) ship with a well-known factory login. The tool never
# tries to log in anywhere: this is only a reminder to check that the factory login was changed.
$script:FactoryLogin = @(
    @('Hikvision', 'camera'), @('Dahua', 'camera'), @('Foscam', 'camera'), @('Amcrest', 'camera'), @('Uniview', 'camera'), @('Axis Comm', 'camera'),
    @('TP-Link', 'router / access point'), @('TP-LINK', 'router / access point'), @('D-Link', 'router / camera'), @('NETGEAR', 'router'), @('Netgear', 'router'),
    @('Linksys', 'router'), @('Belkin', 'router'), @('Zyxel', 'router'), @('ZyXEL', 'router'), @('Tenda', 'router'), @('Huawei', 'router / modem'),
    @('ZTE', 'router / modem'), @('Sagemcom', 'router / modem'), @('Technicolor', 'router / modem'), @('Arris', 'modem'), @('ASUSTek', 'router'),
    @('Ubiquiti', 'network device'), @('MikroTik', 'router'), @('Routerboard', 'router'), @('Cisco', 'network device'), @('Edimax', 'network device'),
    @('Raspberry Pi', 'Raspberry Pi (old images: SSH login)'), @('QNAP', 'NAS (older firmware)'), @('Brother', 'printer'), @('Kyocera', 'printer'), @('Ricoh', 'printer')
)

# '' or a short hint like "factory login? (TP-Link router / access point)". Only for devices with
# an admin interface open (web, Telnet or SSH).
function Get-NtDefaultLoginHint {
    [CmdletBinding()]
    param([string]$Vendor = '', [string]$Model = '', [int[]]$Ports = @(), [string]$Role = '')
    if ($Role -eq 'This PC') { return '' }
    $admin = $false
    foreach ($p in 80, 443, 8080, 8443, 8000, 8081, 23, 22) { if ($Ports -contains $p) { $admin = $true } }
    if (-not $admin) { return '' }
    $hay = ('{0} {1}' -f $Vendor, $Model)
    foreach ($f in $script:FactoryLogin) {
        if ($hay.IndexOf([string]$f[0], [StringComparison]::OrdinalIgnoreCase) -ge 0) {
            if ([string]$f[0] -eq 'Raspberry Pi' -and -not ($Ports -contains 22)) { continue }
            return ('factory login? ({0} {1})' -f $f[0], $f[1])
        }
    }
    ''
}

function Invoke-NtIntel {
    [CmdletBinding()]
    param([string[]]$Targets = @(), [string[]]$LocalIPs = @(), [bool]$DoPorts = $true, [bool]$DoSsdp = $true, [string]$Gateway = '')
    $hosts = @{}
    $portMaps = @{ Found = $false; Maps = @(); Error = 'router UPnP not found'; Router = '' }
    foreach ($t in $Targets) { $hosts[$t] = @{ Ports = [int[]]@(); Upnp = $null } }

    if ($DoSsdp) {
        $ss = Invoke-NtSsdp -LocalIPs $LocalIPs
        foreach ($ip in $ss.Keys) {
            if ($hosts.ContainsKey($ip)) { $hosts[$ip].Upnp = $ss[$ip] }
        }
        # router port forwards (UPnP IGD)
        foreach ($ip in $ss.Keys) {
            $u = $ss[$ip]
            if ([string]$u.Type -match 'InternetGatewayDevice' -or ($Gateway -ne '' -and $ip -eq $Gateway)) {
                $pm = Get-NtUpnpPortMaps -Location ([string]$u.Location)
                if ($pm.Found) { $pm.Router = $ip; $portMaps = $pm; break }
            }
        }
    }
    if ($DoPorts -and $Targets.Count -gt 0) {
        $ports = [int[]]@($script:PortNames.Keys | ForEach-Object { [int]$_ } | Select-Object -Unique)
        $res = Invoke-NtPortScan -IPs $Targets -Ports $ports
        foreach ($ip in $res.Keys) {
            if ($hosts.ContainsKey($ip)) { $hosts[$ip].Ports = [int[]]@($res[$ip]) }
        }
    }
    [pscustomobject]@{
        Hosts = $hosts
        PortMaps = $portMaps
        Nets  = @(Get-NtNetInfo)
        Wifi  = (Get-NtWifiInfo)
        Time  = (Get-Date)
    }
}

function Start-NtIntelJob {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Runspace, [bool]$DoPorts = $true, [bool]$DoSsdp = $true)
    $targets = New-Object System.Collections.ArrayList
    $locals = New-Object System.Collections.ArrayList
    foreach ($s in @($State.Topology.Subnets)) {
        [void]$locals.Add([string]$s.Self.IP)
        foreach ($h in (@($s.Hosts) + $s.Hub)) {
            if ($h.Role -ne 'This PC' -and $h.IP) { [void]$targets.Add([string]$h.IP) }
        }
    }
    Start-NtWorker -Runspace $Runspace -Modules $script:IntelModules -Command 'Invoke-NtIntel' -Arguments @{
        Targets  = [string[]]@($targets | Select-Object -Unique)
        LocalIPs = [string[]]@($locals | Select-Object -Unique)
        DoPorts  = $DoPorts
        DoSsdp   = $DoSsdp
        Gateway  = [string]$State.GwIP
    }
}

function Merge-NtIntelResult {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Result)
    if ($null -eq $Result -or $null -eq $Result.PSObject.Properties['Hosts']) { return }
    foreach ($ip in @($Result.Hosts.Keys)) { $State.Intel[[string]$ip] = $Result.Hosts[$ip] }
    $State.IntelNets = @($Result.Nets)
    $State.IntelWifi = $Result.Wifi
    if ($null -ne $Result.PSObject.Properties['PortMaps'] -and $null -ne $Result.PortMaps) { $State.IntelPortMaps = $Result.PortMaps }
    $State.IntelTime = Get-Date
    $State.IntelVer = [int]$State.IntelVer + 1
    $withPorts = 0
    foreach ($ip in @($Result.Hosts.Keys)) { if (@($Result.Hosts[$ip].Ports).Count -gt 0) { $withPorts++ } }
    Write-NtLog -Message ('Intel scan done: {0} hosts probed, {1} with open ports' -f @($Result.Hosts.Keys).Count, $withPorts)
}

Export-ModuleMember -Function Get-NtDeviceIconList, Get-NtDeviceIcon, Get-NtDefaultLoginHint, Import-NtOuiFile, Update-NtOuiDatabase, Get-NtOuiCount, Get-NtShortHostName, Get-NtDisplayName, Get-NtVendor, Get-NtPortName, Invoke-NtPortScan, Invoke-NtSsdp, Get-NtNetInfo, Get-NtWifiInfo,
    Get-NtDeviceGuess, Get-NtHostIntel, Get-NtUpnpPortMaps, Get-NtExposure, Invoke-NtIntel, Start-NtIntelJob, Merge-NtIntelResult
