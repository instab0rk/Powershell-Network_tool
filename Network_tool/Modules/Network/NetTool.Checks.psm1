# NetTool.Checks
# Periodic network checks (run in a background runspace by Invoke-NtNetChecks):
#   - DHCP: active DHCPDISCOVER to count DHCP servers (rogue DHCP), plus the adapters' DHCP servers
#   - duplicate IP: Windows "IP address conflict" events (Tcpip 4199) in the last 24 h
#   - DNS integrity: known names must resolve to known addresses; a random non-existent name must
#     return NXDOMAIN (ISP "search page" redirection / hijacking)
#   - captive portal / interception, system proxy, active VPN adapters
#   - clock offset against internet time servers (SNTP)
#   - path MTU (largest unfragmented packet), on request
#   - router WAN status, uptime and link rates over UPnP IGD
# Each check returns @{ Key; Name; Status = ok|warn|bad|info|unknown; Value; Detail }. ASCII only.

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Intel.psm1') -DisableNameChecking

$script:ChecksModules = @(
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1'),
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Models.psm1'),
    (Join-Path $PSScriptRoot 'NetTool.Intel.psm1'),
    (Join-Path $PSScriptRoot 'NetTool.Checks.psm1')
)

function New-NtCheck {
    param([string]$Key, [string]$Name, [string]$Status = 'unknown', [string]$Value = '', [string]$Detail = '')
    [pscustomobject]@{ Key = $Key; Name = $Name; Status = $Status; Value = $Value; Detail = $Detail }
}

# ============================================================================ DNS with answers

# A-record lookup over UDP. Returns @{ Ok; Rcode; IPs; Ms; Error }.
function Invoke-NtDnsLookupA {
    [CmdletBinding()]
    param([string]$Server, [string]$Name, [int]$TimeoutMs = 2000)
    $udp = $null
    try {
        $id = Get-Random -Minimum 1 -Maximum 65535
        $b = New-Object 'System.Collections.Generic.List[byte]'
        foreach ($v in @(($id -shr 8), ($id -band 255), 1, 0, 0, 1, 0, 0, 0, 0, 0, 0)) { $b.Add([byte]$v) }
        foreach ($label in $Name.Split('.')) {
            if ($label -eq '') { continue }
            $b.Add([byte]$label.Length)
            $b.AddRange([byte[]][System.Text.Encoding]::ASCII.GetBytes($label))
        }
        foreach ($v in 0, 0, 1, 0, 1) { $b.Add([byte]$v) }
        $q = $b.ToArray()
        $udp = New-Object System.Net.Sockets.UdpClient
        $udp.Client.ReceiveTimeout = $TimeoutMs
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $udp.Connect($Server, 53)
        [void]$udp.Send($q, $q.Length)
        $ep = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any, 0)
        $r = $udp.Receive([ref]$ep)
        $sw.Stop()
        $rcode = [int]$r[3] -band 15
        $qd = [int]$r[4] * 256 + [int]$r[5]
        $an = [int]$r[6] * 256 + [int]$r[7]
        $pos = 12
        $skip = {
            param([int]$p)
            while ($p -lt $r.Length) {
                $len = [int]$r[$p]
                if ($len -eq 0) { return ($p + 1) }
                if (($len -band 192) -eq 192) { return ($p + 2) }
                $p += $len + 1
            }
            $p
        }
        for ($i = 0; $i -lt $qd; $i++) { $pos = (& $skip $pos) + 4 }
        $ips = New-Object System.Collections.ArrayList
        for ($i = 0; $i -lt $an -and $pos -lt $r.Length; $i++) {
            $pos = & $skip $pos
            if ($pos + 10 -gt $r.Length) { break }
            $type = [int]$r[$pos] * 256 + [int]$r[$pos + 1]
            $rdlen = [int]$r[$pos + 8] * 256 + [int]$r[$pos + 9]
            $pos += 10
            if ($type -eq 1 -and $rdlen -eq 4 -and $pos + 4 -le $r.Length) {
                [void]$ips.Add(('{0}.{1}.{2}.{3}' -f $r[$pos], $r[$pos + 1], $r[$pos + 2], $r[$pos + 3]))
            }
            $pos += $rdlen
        }
        @{ Ok = $true; Rcode = $rcode; IPs = [string[]]$ips.ToArray(); Ms = [int]$sw.ElapsedMilliseconds; Error = '' }
    } catch {
        @{ Ok = $false; Rcode = -1; IPs = [string[]]@(); Ms = $TimeoutMs; Error = 'no answer' }
    } finally {
        if ($null -ne $udp) { try { $udp.Close() } catch { } }
    }
}

# Known names must resolve to their published addresses through every resolver; a random name
# must not resolve (NXDOMAIN redirection).
function Test-NtDnsIntegrity {
    [CmdletBinding()]
    param([string[]]$Servers = @())
    $known = @(
        @{ Name = 'one.one.one.one'; Expect = @('1.1.1.1', '1.0.0.1') },
        @{ Name = 'dns.google'; Expect = @('8.8.8.8', '8.8.4.4') }
    )
    $bad = New-Object System.Collections.ArrayList
    $redirect = New-Object System.Collections.ArrayList
    $tested = 0
    foreach ($srv in $Servers) {
        if ([string]$srv -eq '') { continue }
        foreach ($k in $known) {
            $r = Invoke-NtDnsLookupA -Server $srv -Name $k.Name
            if (-not $r.Ok -or $r.Rcode -ne 0 -or @($r.IPs).Count -eq 0) { continue }
            $tested++
            $foreign = @($r.IPs | Where-Object { $k.Expect -notcontains $_ })
            if ($foreign.Count -gt 0) { [void]$bad.Add(('{0} via {1} -> {2}' -f $k.Name, $srv, ($foreign -join ' '))) }
        }
        $rand = 'nt-check-' + ([guid]::NewGuid().ToString('N').Substring(0, 16)) + '.com'
        $r = Invoke-NtDnsLookupA -Server $srv -Name $rand
        if ($r.Ok -and $r.Rcode -eq 0 -and @($r.IPs).Count -gt 0) {
            [void]$redirect.Add(('{0} answers non-existent names with {1}' -f $srv, (@($r.IPs) -join ' ')))
        }
    }
    $out = New-Object System.Collections.ArrayList
    if ($tested -eq 0) {
        [void]$out.Add((New-NtCheck 'dnsint' 'DNS answers genuine' 'unknown' 'not tested' 'no resolver answered'))
    } elseif ($bad.Count -gt 0) {
        [void]$out.Add((New-NtCheck 'dnsint' 'DNS answers genuine' 'bad' 'WRONG ANSWERS' ('Possible DNS hijacking: ' + ($bad.ToArray() -join '; '))))
    } else {
        [void]$out.Add((New-NtCheck 'dnsint' 'DNS answers genuine' 'ok' 'yes' ('Known names resolve correctly through ' + ($Servers -join ', '))))
    }
    if ($redirect.Count -gt 0) {
        [void]$out.Add((New-NtCheck 'nxdomain' 'Typo / NXDOMAIN redirect' 'warn' 'REDIRECTED' (($redirect.ToArray() -join '; ') + '. Your DNS sends mistyped names to a search or ad page.')))
    } elseif ($tested -gt 0) {
        [void]$out.Add((New-NtCheck 'nxdomain' 'Typo / NXDOMAIN redirect' 'ok' 'none' 'Non-existent names correctly return "not found"'))
    }
    $out.ToArray()
}

# ============================================================================ captive portal / proxy / VPN

function Test-NtCaptivePortal {
    [CmdletBinding()]
    param()
    $probes = @(
        @{ Url = 'http://www.msftconnecttest.com/connecttest.txt'; Code = 200; Body = 'Microsoft Connect Test' },
        @{ Url = 'http://connectivitycheck.gstatic.com/generate_204'; Code = 204; Body = '' }
    )
    $okCount = 0; $issues = New-Object System.Collections.ArrayList; $answered = 0
    foreach ($p in $probes) {
        $resp = $null
        try {
            $req = [System.Net.HttpWebRequest]::Create($p.Url)
            $req.AllowAutoRedirect = $false
            $req.Timeout = 6000
            $req.UserAgent = 'Microsoft NCSI'
            try { $resp = $req.GetResponse() } catch [System.Net.WebException] { $resp = $_.Exception.Response }
            if ($null -eq $resp) { [void]$issues.Add(('{0}: no response' -f $p.Url)); continue }
            $answered++
            $code = [int]$resp.StatusCode
            $body = ''
            try {
                $sr = New-Object System.IO.StreamReader($resp.GetResponseStream())
                $buf = New-Object 'char[]' 200
                $n = $sr.Read($buf, 0, 200)
                if ($n -gt 0) { $body = [string]::new($buf, 0, $n) }
            } catch { }
            if ($code -eq $p.Code -and ($p.Body -eq '' -or $body.Trim() -eq $p.Body)) { $okCount++ }
            elseif ($code -ge 300 -and $code -lt 400) { [void]$issues.Add(('redirected to {0}' -f $resp.Headers['Location'])) }
            else { [void]$issues.Add(('{0} returned HTTP {1} with unexpected content' -f ([Uri]$p.Url).Host, $code)) }
        } catch {
            [void]$issues.Add(('{0}: {1}' -f ([Uri]$p.Url).Host, $_.Exception.Message))
        } finally { if ($null -ne $resp) { try { $resp.Close() } catch { } } }
    }
    if ($okCount -eq $probes.Count) { return (New-NtCheck 'captive' 'Captive portal / interception' 'ok' 'none' 'Connectivity tests returned the expected answers') }
    if ($answered -eq 0) { return (New-NtCheck 'captive' 'Captive portal / interception' 'unknown' 'no answer' ($issues.ToArray() -join '; ')) }
    New-NtCheck 'captive' 'Captive portal / interception' 'warn' 'DETECTED' ('A login page or filter is intercepting web traffic: ' + ($issues.ToArray() -join '; '))
}

function Test-NtProxyVpn {
    [CmdletBinding()]
    param()
    $out = New-Object System.Collections.ArrayList
    # proxy (user / IE settings and WinHTTP)
    $proxies = New-Object System.Collections.ArrayList
    try {
        $u = [Uri]'http://www.msftconnecttest.com/'
        $pu = [System.Net.WebRequest]::GetSystemWebProxy().GetProxy($u)
        if ($null -ne $pu -and $pu.AbsoluteUri -ne $u.AbsoluteUri) { [void]$proxies.Add(('user proxy {0}' -f $pu.Authority)) }
    } catch { }
    try {
        $w = (@(Invoke-NtNative 'netsh.exe' 'winhttp show proxy') -join ' ')
        if ($w -match '(?i)proxy server\(s\)\s*:\s*(\S+)') { [void]$proxies.Add(('WinHTTP proxy {0}' -f $Matches[1])) }
    } catch { }
    if ($proxies.Count -gt 0) { [void]$out.Add((New-NtCheck 'proxy' 'Proxy' 'info' 'in use' (($proxies.ToArray() -join '; ') + '. Web tests go through it.'))) }
    else { [void]$out.Add((New-NtCheck 'proxy' 'Proxy' 'ok' 'none' 'Direct connection')) }

    # VPN adapters
    $vpns = New-Object System.Collections.ArrayList
    try {
        foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
            if ([string]$nic.OperationalStatus -ne 'Up') { continue }
            $d = [string]$nic.Description + ' ' + [string]$nic.Name
            if ([string]$nic.NetworkInterfaceType -eq 'Ppp' -or $d -match '(?i)vpn|wireguard|wintun|tap-|openvpn|tailscale|zerotier|anyconnect|fortinet|forticlient|nordlynx|proton|mullvad|pangp|globalprotect|juniper|pulse secure|cloudflare warp') {
                [void]$vpns.Add([string]$nic.Name)
            }
        }
    } catch { }
    if ($vpns.Count -gt 0) { [void]$out.Add((New-NtCheck 'vpn' 'VPN' 'info' 'active' (('Active VPN adapter(s): {0}. Speed, path and DNS results reflect the VPN.' -f ($vpns.ToArray() -join ', '))))) }
    else { [void]$out.Add((New-NtCheck 'vpn' 'VPN' 'ok' 'none' 'No VPN adapter active')) }
    $out.ToArray()
}

# ============================================================================ time (SNTP)

function Test-NtTimeOffset {
    [CmdletBinding()]
    param([string[]]$Servers = @('time.cloudflare.com', 'time.windows.com', 'pool.ntp.org'))
    foreach ($srv in $Servers) {
        $udp = $null
        try {
            $req = New-Object 'byte[]' 48
            $req[0] = 0x1B
            $udp = New-Object System.Net.Sockets.UdpClient
            $udp.Client.ReceiveTimeout = 3000
            $udp.Connect($srv, 123)
            $t1 = [DateTime]::UtcNow
            [void]$udp.Send($req, 48)
            $ep = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any, 0)
            $r = $udp.Receive([ref]$ep)
            $t4 = [DateTime]::UtcNow
            if ($r.Length -lt 48) { continue }
            $epoch = New-Object DateTime(1900, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)
            $ts = {
                param([int]$o)
                $sec = [double]$r[$o] * 16777216 + [double]$r[$o + 1] * 65536 + [double]$r[$o + 2] * 256 + [double]$r[$o + 3]
                $frac = [double]$r[$o + 4] * 16777216 + [double]$r[$o + 5] * 65536 + [double]$r[$o + 6] * 256 + [double]$r[$o + 7]
                $epoch.AddSeconds($sec + $frac / 4294967296.0)
            }
            $t2 = & $ts 32
            $t3 = & $ts 40
            $offset = ((($t2 - $t1).TotalMilliseconds) + (($t3 - $t4).TotalMilliseconds)) / 2.0
            $abs = [Math]::Abs($offset)
            $txt = ('{0:+0;-0} ms' -f $offset)
            if ($abs -ge 1000) { $txt = ('{0:+0.0;-0.0} s' -f ($offset / 1000.0)) }
            $status = 'ok'
            $detail = ('Clock agrees with {0}' -f $srv)
            if ($abs -ge 30000) { $status = 'bad'; $detail = ('Clock is off by {0} compared with {1}: HTTPS, VPN and sign-ins can fail. Sync it under Settings > Time.' -f $txt, $srv) }
            elseif ($abs -ge 2000) { $status = 'warn'; $detail = ('Clock is off by {0} compared with {1}. Consider "Sync now" under Settings > Time.' -f $txt, $srv) }
            return (New-NtCheck 'time' 'Clock (time sync)' $status $txt $detail)
        } catch {
            continue
        } finally {
            if ($null -ne $udp) { try { $udp.Close() } catch { } }
        }
    }
    New-NtCheck 'time' 'Clock (time sync)' 'unknown' 'no answer' 'No time server answered on UDP 123 (blocked by a firewall?)'
}

# ============================================================================ MTU

function Test-NtPathMtu {
    [CmdletBinding()]
    param([string]$Target = '1.1.1.1')
    $pg = New-Object System.Net.NetworkInformation.Ping
    try {
        $fits = {
            param([int]$size)
            $opt = New-Object System.Net.NetworkInformation.PingOptions(64, $true)
            foreach ($try in 1, 2) {
                try {
                    $r = $pg.Send($Target, 1500, (New-Object 'byte[]' $size), $opt)
                    if ([string]$r.Status -eq 'Success') { return $true }
                    if ([string]$r.Status -eq 'PacketTooBig') { return $false }
                } catch { }
            }
            $false
        }
        if (-not (& $fits 1200)) {
            return (New-NtCheck 'mtu' 'Path MTU' 'unknown' 'not measurable' ('{0} does not answer large pings' -f $Target))
        }
        $lo = 1200; $hi = 1472
        if (& $fits $hi) { $lo = $hi }
        else {
            while ($hi - $lo -gt 1) {
                $mid = [int](($lo + $hi) / 2)
                if (& $fits $mid) { $lo = $mid } else { $hi = $mid }
            }
        }
        $mtu = $lo + 28
        $status = 'ok'
        $detail = 'Full-size packets pass unfragmented'
        if ($mtu -lt 1500) {
            $status = 'info'
            $detail = ('Largest unfragmented packet is {0} bytes (payload {1}). Typical causes: PPPoE (1492), VPN or tunnel.' -f $mtu, $lo)
            if ($mtu -lt 1400) { $status = 'warn'; $detail += ' Unusually low: some sites or VPNs may hang.' }
        }
        New-NtCheck 'mtu' 'Path MTU' $status ('{0} bytes' -f $mtu) $detail
    } finally { $pg.Dispose() }
}

# ============================================================================ DHCP

function Get-NtMacBytes {
    param([string]$Mac)
    $hex = ([string]$Mac -replace '[^0-9A-Fa-f]', '')
    if ($hex.Length -ne 12) { return $null }
    $b = New-Object 'byte[]' 6
    for ($i = 0; $i -lt 6; $i++) { $b[$i] = [Convert]::ToByte($hex.Substring($i * 2, 2), 16) }
    , $b
}

# Sends one DHCPDISCOVER and lists every server that offers an address. Read-only: no lease is taken.
function Test-NtDhcpServers {
    [CmdletBinding()]
    param([string]$Mac = '', [string[]]$KnownServers = @(), [string]$Gateway = '')
    $known = @($KnownServers | Where-Object { $_ })
    $passive = 'none known'
    if ($known.Count -gt 0) { $passive = $known -join ', ' }
    $macBytes = Get-NtMacBytes $Mac
    if ($null -eq $macBytes) {
        return (New-NtCheck 'dhcp' 'DHCP servers' 'info' $passive 'Adapter DHCP server(s); active probe skipped (no MAC address)')
    }
    $udp = $null
    try {
        $udp = New-Object System.Net.Sockets.UdpClient
        $udp.Client.SetSocketOption([System.Net.Sockets.SocketOptionLevel]::Socket, [System.Net.Sockets.SocketOptionName]::ReuseAddress, $true)
        $udp.EnableBroadcast = $true
        $udp.Client.Bind([System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any, 68))
        $udp.Client.ReceiveTimeout = 500

        $xid = New-Object 'byte[]' 4
        (New-Object System.Random).NextBytes($xid)
        $p = New-Object 'byte[]' 300
        $p[0] = 1; $p[1] = 1; $p[2] = 6
        [Array]::Copy($xid, 0, $p, 4, 4)
        $p[10] = 0x80                                     # broadcast flag: servers answer by broadcast
        [Array]::Copy($macBytes, 0, $p, 28, 6)
        $p[236] = 99; $p[237] = 130; $p[238] = 83; $p[239] = 99
        $opts = [byte[]](@(53, 1, 1, 55, 4, 1, 3, 6, 54, 61, 7, 1) + @($macBytes) + @(255))
        [Array]::Copy($opts, 0, $p, 240, $opts.Length)
        [void]$udp.Send($p, $p.Length, [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Broadcast, 67))

        $servers = @{}
        $deadline = [DateTime]::UtcNow.AddSeconds(4)
        while ([DateTime]::UtcNow -lt $deadline) {
            try {
                $ep = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any, 0)
                $r = $udp.Receive([ref]$ep)
            } catch { continue }
            if ($r.Length -lt 244 -or $r[0] -ne 2) { continue }
            if ($r[4] -ne $xid[0] -or $r[5] -ne $xid[1] -or $r[6] -ne $xid[2] -or $r[7] -ne $xid[3]) { continue }
            $sid = $ep.Address.ToString()
            $offer = ('{0}.{1}.{2}.{3}' -f $r[16], $r[17], $r[18], $r[19])
            $router = ''
            $i = 240
            while ($i -lt $r.Length - 1) {
                $code = [int]$r[$i]
                if ($code -eq 255) { break }
                if ($code -eq 0) { $i++; continue }
                $len = [int]$r[$i + 1]
                if ($code -eq 54 -and $len -eq 4) { $sid = ('{0}.{1}.{2}.{3}' -f $r[$i + 2], $r[$i + 3], $r[$i + 4], $r[$i + 5]) }
                if ($code -eq 3 -and $len -ge 4) { $router = ('{0}.{1}.{2}.{3}' -f $r[$i + 2], $r[$i + 3], $r[$i + 4], $r[$i + 5]) }
                $i += 2 + $len
            }
            $servers[$sid] = ('{0} (offers {1}, gateway {2})' -f $sid, $offer, $router)
        }
        $list = @($servers.Values)
        if ($servers.Count -eq 0) {
            return (New-NtCheck 'dhcp' 'DHCP servers' 'info' $passive 'Adapter DHCP server(s). No reply to the active probe (Windows Firewall may block it); this is not an error.')
        }
        if ($servers.Count -gt 1) {
            return (New-NtCheck 'dhcp' 'DHCP servers' 'bad' ('{0} SERVERS' -f $servers.Count) ('More than one DHCP server answered - a rogue router or misconfigured device can hand out wrong addresses: ' + ($list -join '; ')))
        }
        $only = @($servers.Keys)[0]
        if ($known.Count -gt 0 -and $known -notcontains $only) {
            return (New-NtCheck 'dhcp' 'DHCP servers' 'warn' $only ('Answering DHCP server differs from the one your adapter got its address from ({0}): {1}' -f $passive, $list[0]))
        }
        New-NtCheck 'dhcp' 'DHCP servers' 'ok' '1 server' $list[0]
    } catch {
        New-NtCheck 'dhcp' 'DHCP servers' 'info' $passive ('Adapter DHCP server(s); active probe unavailable: {0}' -f $_.Exception.Message)
    } finally {
        if ($null -ne $udp) { try { $udp.Close() } catch { } }
    }
}

# ============================================================================ duplicate IP (Windows events)

function Test-NtIpConflicts {
    [CmdletBinding()]
    param()
    try {
        $ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 4199; StartTime = (Get-Date).AddDays(-1) } -MaxEvents 5 -ErrorAction Stop)
        if ($ev.Count -eq 0) { return (New-NtCheck 'dupip' 'Duplicate IP (Windows)' 'ok' 'none' 'No IP address conflicts reported by Windows in the last 24 h') }
        $msg = ([string]$ev[0].Message -replace '\s+', ' ')
        if ($msg.Length -gt 160) { $msg = $msg.Substring(0, 160) + '...' }
        New-NtCheck 'dupip' 'Duplicate IP (Windows)' 'bad' ('{0} conflict(s)' -f $ev.Count) ('Last {0}: {1}' -f $ev[0].TimeCreated.ToString('MM-dd HH:mm'), $msg)
    } catch {
        if ($_.Exception.Message -match 'No events were found') {
            return (New-NtCheck 'dupip' 'Duplicate IP (Windows)' 'ok' 'none' 'No IP address conflicts reported by Windows in the last 24 h')
        }
        New-NtCheck 'dupip' 'Duplicate IP (Windows)' 'unknown' 'n/a' ('Could not read the System event log: {0}' -f $_.Exception.Message)
    }
}

# ============================================================================ router over UPnP

# Calls one UPnP action on the router. Returns a hashtable of the New* response values, or $null.
function Invoke-NtUpnpAction {
    [CmdletBinding()]
    param([string]$Location, [string]$ServicePattern, [string]$Action, [int]$TimeoutMs = 3000)
    try {
        if ($Location -notmatch '^(http://[^/]+)') { return $null }
        $base = $Matches[1]
        $req = [System.Net.HttpWebRequest]::Create($Location)
        $req.Timeout = $TimeoutMs
        $resp = $req.GetResponse()
        try { $xml = (New-Object System.IO.StreamReader($resp.GetResponseStream())).ReadToEnd() } finally { $resp.Close() }
        $svcType = ''; $ctrl = ''
        foreach ($m in [regex]::Matches($xml, '(?s)<service>(.*?)</service>')) {
            $blk = $m.Groups[1].Value
            $t = [regex]::Match($blk, '<serviceType>\s*([^<]+?)\s*</serviceType>')
            $c = [regex]::Match($blk, '<controlURL>\s*([^<]+?)\s*</controlURL>')
            if ($t.Success -and $c.Success -and $t.Groups[1].Value -match $ServicePattern) { $svcType = $t.Groups[1].Value; $ctrl = $c.Groups[1].Value; break }
        }
        if ($ctrl -eq '') { return $null }
        if ($ctrl -notmatch '^http') { if (-not $ctrl.StartsWith('/')) { $ctrl = '/' + $ctrl }; $ctrl = $base + $ctrl }
        $body = '<?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body>' +
            ('<u:{0} xmlns:u="{1}"></u:{0}>' -f $Action, $svcType) + '</s:Body></s:Envelope>'
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
        $q = [System.Net.HttpWebRequest]::Create($ctrl)
        $q.Method = 'POST'
        $q.Timeout = $TimeoutMs
        $q.ContentType = 'text/xml; charset="utf-8"'
        $q.Headers.Add('SOAPAction', ('"{0}#{1}"' -f $svcType, $Action))
        $q.ContentLength = $bytes.Length
        $st = $q.GetRequestStream()
        try { $st.Write($bytes, 0, $bytes.Length) } finally { $st.Close() }
        $r = $q.GetResponse()
        try { $text = (New-Object System.IO.StreamReader($r.GetResponseStream())).ReadToEnd() } finally { $r.Close() }
        $vals = @{}
        foreach ($m in [regex]::Matches($text, '<(New\w+)>([^<]*)</\1>')) { $vals[$m.Groups[1].Value] = $m.Groups[2].Value }
        $vals
    } catch { $null }
}

function Test-NtRouterWan {
    [CmdletBinding()]
    param([string]$Location = '', [string]$PublicIP = '')
    $raw = @{ Uptime = -1; Status = ''; Received = -1; Sent = -1 }
    if ($Location -eq '') {
        return @{ Check = (New-NtCheck 'router' 'Router WAN (UPnP)' 'unknown' 'n/a' 'Router UPnP not found (UPnP off on the router, or not scanned yet)'); Raw = $raw }
    }
    $st = Invoke-NtUpnpAction -Location $Location -ServicePattern 'WAN(IP|PPP)Connection:\d' -Action 'GetStatusInfo'
    $lp = Invoke-NtUpnpAction -Location $Location -ServicePattern 'WANCommonInterfaceConfig:\d' -Action 'GetCommonLinkProperties'
    $rx = Invoke-NtUpnpAction -Location $Location -ServicePattern 'WANCommonInterfaceConfig:\d' -Action 'GetTotalBytesReceived'
    $tx = Invoke-NtUpnpAction -Location $Location -ServicePattern 'WANCommonInterfaceConfig:\d' -Action 'GetTotalBytesSent'
    $ext = Invoke-NtUpnpAction -Location $Location -ServicePattern 'WAN(IP|PPP)Connection:\d' -Action 'GetExternalIPAddress'
    if ($null -eq $st -and $null -eq $lp) {
        return @{ Check = (New-NtCheck 'router' 'Router WAN (UPnP)' 'unknown' 'no answer' 'The router has UPnP but did not answer status requests'); Raw = $raw }
    }
    $parts = New-Object System.Collections.ArrayList
    $status = 'ok'
    $value = ''
    if ($null -ne $st) {
        $raw.Status = [string]$st['NewConnectionStatus']
        $up = -1
        [void][int]::TryParse([string]$st['NewUptime'], [ref]$up)
        $raw.Uptime = $up
        $value = $raw.Status
        if ($raw.Status -ne '' -and $raw.Status -ne 'Connected') { $status = 'bad' }
        if ($up -ge 0) {
            $ts = [TimeSpan]::FromSeconds($up)
            [void]$parts.Add(('WAN up {0}d {1}h {2}m' -f [int]$ts.TotalDays, $ts.Hours, $ts.Minutes))
            if ($up -lt 3600) { $status = 'warn'; [void]$parts.Add('(reconnected within the last hour)') }
        }
        if ([string]$st['NewLastConnectionError'] -ne '' -and [string]$st['NewLastConnectionError'] -ne 'ERROR_NONE') { [void]$parts.Add(('last error ' + $st['NewLastConnectionError'])) }
    }
    if ($null -ne $lp) {
        $down = 0.0; $upr = 0.0
        [void][double]::TryParse([string]$lp['NewLayer1DownstreamMaxBitRate'], [ref]$down)
        [void][double]::TryParse([string]$lp['NewLayer1UpstreamMaxBitRate'], [ref]$upr)
        if ($down -gt 0) { [void]$parts.Add(('line {0:N0}/{1:N0} Mbit/s' -f ($down / 1e6), ($upr / 1e6))) }
        if ([string]$lp['NewWANAccessType'] -ne '') { [void]$parts.Add([string]$lp['NewWANAccessType']) }
        if ([string]$lp['NewPhysicalLinkStatus'] -ne '' -and [string]$lp['NewPhysicalLinkStatus'] -ne 'Up') { $status = 'bad'; [void]$parts.Add(('physical link ' + $lp['NewPhysicalLinkStatus'])) }
    }
    if ($null -ne $rx) { $v = [long]0; if ([long]::TryParse([string]$rx['NewTotalBytesReceived'], [ref]$v)) { $raw.Received = $v } }
    if ($null -ne $tx) { $v = [long]0; if ([long]::TryParse([string]$tx['NewTotalBytesSent'], [ref]$v)) { $raw.Sent = $v } }
    if ($null -ne $ext) {
        $e = [string]$ext['NewExternalIPAddress']
        if ($e -ne '') {
            if ($e -match '^(10\.|100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.|172\.(1[6-9]|2\d|3[01])\.|192\.168\.)') { [void]$parts.Add(('router WAN address {0} is private: your ISP uses CGNAT (port forwarding from outside will not work)' -f $e)) }
            elseif ($PublicIP -ne '' -and $e -ne $PublicIP) { [void]$parts.Add(('router WAN {0} differs from public IP {1} (double NAT or VPN?)' -f $e, $PublicIP)) }
            else { [void]$parts.Add(('WAN IP ' + $e)) }
        }
    }
    @{ Check = (New-NtCheck 'router' 'Router WAN (UPnP)' $status $value ($parts.ToArray() -join ', ')); Raw = $raw }
}


# ============================================================================ IPv6 health

function Test-NtIpv6 {
    [CmdletBinding()]
    param()
    $global6 = New-Object System.Collections.ArrayList
    $gw6 = $false
    try {
        foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
            if ([string]$nic.OperationalStatus -ne 'Up' -or [string]$nic.NetworkInterfaceType -in 'Loopback', 'Tunnel') { continue }
            $props = $nic.GetIPProperties()
            foreach ($u in $props.UnicastAddresses) {
                $a = $u.Address
                if ([string]$a.AddressFamily -ne 'InterNetworkV6') { continue }
                if ($a.IsIPv6LinkLocal -or $a.IsIPv6SiteLocal) { continue }
                $t = $a.ToString()
                if ($t -match '^(fd|fc)') { continue }           # unique local, not internet
                if (-not $global6.Contains($t)) { [void]$global6.Add($t) }
            }
            foreach ($g in $props.GatewayAddresses) { if ([string]$g.Address.AddressFamily -eq 'InterNetworkV6') { $gw6 = $true } }
        }
    } catch { }
    if ($global6.Count -eq 0) {
        return (New-NtCheck 'ipv6' 'IPv6' 'info' 'not available' 'No public IPv6 address: your ISP or router does not provide IPv6. Everything works over IPv4; nothing to fix.')
    }
    $ping = {
        param([string[]]$Targets)
        $pg = New-Object System.Net.NetworkInformation.Ping
        $ok = 0; $sum = 0; $n = 0
        try {
            foreach ($t in $Targets) {
                for ($i = 0; $i -lt 3; $i++) {
                    $n++
                    try { $r = $pg.Send($t, 1500); if ([string]$r.Status -eq 'Success') { $ok++; $sum += [int]$r.RoundtripTime } } catch { }
                }
            }
        } finally { $pg.Dispose() }
        $avg = -1.0
        if ($ok -gt 0) { $avg = $sum / [double]$ok }
        @{ Ok = $ok; N = $n; Avg = $avg }
    }
    $v6 = & $ping @('2606:4700:4700::1111', '2001:4860:4860::8888')
    $v4 = & $ping @('1.1.1.1', '8.8.8.8')
    $pub6 = ''
    try {
        $req = [System.Net.HttpWebRequest]::Create('https://api6.ipify.org')
        $req.Timeout = 5000
        $resp = $req.GetResponse()
        try { $pub6 = (New-Object System.IO.StreamReader($resp.GetResponseStream())).ReadToEnd().Trim() } finally { $resp.Close() }
    } catch { }
    if ($v6.Ok -eq 0 -and $pub6 -eq '') {
        return (New-NtCheck 'ipv6' 'IPv6' 'warn' 'BROKEN' ('This PC has an IPv6 address ({0}) but cannot reach the internet over IPv6. Apps try IPv6 first, so some sites start slowly or fail. Fix IPv6 on the router, or turn it off there.' -f $global6[0]))
    }
    $txt = ('works: public IPv6 {0}' -f $pub6)
    if ($pub6 -eq '') { $txt = ('works ({0})' -f $global6[0]) }
    $detail = ('IPv6 ping {0:N0} ms vs IPv4 {1:N0} ms; {2}/{3} IPv6 pings answered' -f $v6.Avg, $v4.Avg, $v6.Ok, $v6.N)
    $status = 'ok'
    if ($v6.Ok -lt $v6.N) { $status = 'warn'; $detail += '. Some IPv6 pings were lost.' }
    if ($v4.Avg -gt 0 -and $v6.Avg -gt 0 -and $v6.Avg -gt $v4.Avg + 30) { $status = 'warn'; $detail += ' IPv6 is clearly slower than IPv4 (poor IPv6 routing at the ISP?).' }
    if (-not $gw6) { $detail += ' (no IPv6 default gateway listed)' }
    New-NtCheck 'ipv6' 'IPv6' $status $txt $detail
}

# ============================================================================ this PC's security settings

function Test-NtPcSecurity {
    [CmdletBinding()]
    param()
    $out = New-Object System.Collections.ArrayList
    # firewall profiles
    try {
        $prof = @(Get-NetFirewallProfile -ErrorAction Stop)
        $off = @($prof | Where-Object { -not [bool]$_.Enabled } | ForEach-Object { [string]$_.Name })
        if ($off.Count -gt 0) { [void]$out.Add((New-NtCheck 'pcfw' 'PC: Windows Firewall' 'bad' ('OFF for ' + ($off -join ', ')) 'Turn the firewall on for every profile (Windows Security > Firewall & network protection), unless another firewall product manages it.')) }
        else { [void]$out.Add((New-NtCheck 'pcfw' 'PC: Windows Firewall' 'ok' 'on' 'On for Domain, Private and Public profiles')) }
    } catch { [void]$out.Add((New-NtCheck 'pcfw' 'PC: Windows Firewall' 'unknown' 'n/a' $_.Exception.Message)) }
    # network profile (Private / Public)
    try {
        $cp = @(Get-NetConnectionProfile -ErrorAction Stop)
        $txt = (@($cp | ForEach-Object { '{0} ({1}): {2}' -f $_.Name, $_.InterfaceAlias, $_.NetworkCategory }) -join '; ')
        $pub = @($cp | Where-Object { [string]$_.NetworkCategory -eq 'Public' })
        if ($pub.Count -gt 0) { [void]$out.Add((New-NtCheck 'pcprofile' 'PC: network profile' 'info' 'Public' ($txt + '. Public hides this PC and blocks sharing - right for cafes/hotels; at home "Private" lets you share files and printers.'))) }
        else { [void]$out.Add((New-NtCheck 'pcprofile' 'PC: network profile' 'ok' 'Private' ($txt + '. Make sure untrusted networks (cafes, hotels) are set to Public.'))) }
    } catch { }
    # SMBv1
    try {
        $smb1 = $null
        try { $smb1 = [bool](Get-SmbServerConfiguration -ErrorAction Stop).EnableSMB1Protocol } catch {
            $v = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters' -Name SMB1 -ErrorAction SilentlyContinue).SMB1
            if ($null -ne $v) { $smb1 = ([int]$v -ne 0) }
        }
        if ($smb1 -eq $true) { [void]$out.Add((New-NtCheck 'pcsmb1' 'PC: SMBv1 file sharing' 'bad' 'ENABLED' 'SMBv1 is obsolete and was used by WannaCry. Disable "SMB 1.0/CIFS File Sharing Support" in Windows Features.')) }
        elseif ($smb1 -eq $false) { [void]$out.Add((New-NtCheck 'pcsmb1' 'PC: SMBv1 file sharing' 'ok' 'disabled' 'Obsolete SMBv1 protocol is off')) }
        else { [void]$out.Add((New-NtCheck 'pcsmb1' 'PC: SMBv1 file sharing' 'ok' 'not enabled' 'No SMBv1 server setting found (off by default on current Windows)')) }
    } catch { }
    # Remote Desktop
    try {
        $deny = (Get-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -Name fDenyTSConnections -ErrorAction Stop).fDenyTSConnections
        if ([int]$deny -eq 0) { [void]$out.Add((New-NtCheck 'pcrdp' 'PC: Remote Desktop' 'warn' 'ENABLED' 'Others can log in to this PC remotely. Fine if you use it, but never forward port 3389 on the router; use a VPN instead.')) }
        else { [void]$out.Add((New-NtCheck 'pcrdp' 'PC: Remote Desktop' 'ok' 'off' 'Remote Desktop connections are not accepted')) }
    } catch { }
    # sharing / discovery open on Public networks (rule groups by resource id, so it works in any language)
    try {
        $risky = New-Object System.Collections.ArrayList
        foreach ($g in @(@('@FirewallAPI.dll,-28502', 'file and printer sharing'), @('@FirewallAPI.dll,-32752', 'network discovery'))) {
            $r = @(Get-NetFirewallRule -Group $g[0] -ErrorAction SilentlyContinue | Where-Object { [string]$_.Enabled -eq 'True' -and ([string]$_.Profile -match 'Public|Any') })
            if ($r.Count -gt 0) { [void]$risky.Add($g[1]) }
        }
        if ($risky.Count -gt 0) { [void]$out.Add((New-NtCheck 'pcsharing' 'PC: sharing on public networks' 'warn' 'ON' (('{0} is allowed on Public networks: others on a cafe or hotel Wi-Fi can see this PC. Turn it off for Public in Advanced sharing settings.' -f ($risky.ToArray() -join ' and '))))) }
        else { [void]$out.Add((New-NtCheck 'pcsharing' 'PC: sharing on public networks' 'ok' 'off' 'File sharing and network discovery are not allowed on Public networks')) }
    } catch { }
    # Microsoft Defender
    try {
        $mp = Get-MpComputerStatus -ErrorAction Stop
        $age = [int]$mp.AntivirusSignatureAge
        if (-not [bool]$mp.AntivirusEnabled) { [void]$out.Add((New-NtCheck 'pcav' 'PC: antivirus' 'info' 'Defender off' 'Microsoft Defender is not the active antivirus (another product may be installed).')) }
        elseif (-not [bool]$mp.RealTimeProtectionEnabled) { [void]$out.Add((New-NtCheck 'pcav' 'PC: antivirus' 'bad' 'REAL-TIME OFF' 'Defender real-time protection is switched off. Turn it on in Windows Security.')) }
        elseif ($age -gt 7) { [void]$out.Add((New-NtCheck 'pcav' 'PC: antivirus' 'warn' ('signatures {0} days old' -f $age) 'Defender definitions are out of date. Run Windows Update.')) }
        else { [void]$out.Add((New-NtCheck 'pcav' 'PC: antivirus' 'ok' 'Defender on' ('Real-time protection on, definitions {0} day(s) old' -f $age))) }
    } catch { [void]$out.Add((New-NtCheck 'pcav' 'PC: antivirus' 'info' 'unknown' 'Defender status not available (another antivirus product, or Defender is disabled by policy).')) }
    $out.ToArray()
}

# ============================================================================ HTTPS interception

# Connects to well-known sites and follows each certificate chain to its root. Roots from the
# public root programme are in Windows' "Third-Party Root CAs" (AuthRoot) store; a root that is
# not (and is not Microsoft's own) was installed locally - antivirus, company proxy or malware
# that decrypts HTTPS.
function Test-NtTlsInterception {
    [CmdletBinding()]
    param([string[]]$Sites = @('www.google.com', 'www.microsoft.com', 'www.cloudflare.com', 'github.com'))
    $auth = New-Object System.Security.Cryptography.X509Certificates.X509Store('AuthRoot', 'LocalMachine')
    $known = @{}
    try {
        $auth.Open('ReadOnly')
        foreach ($c in $auth.Certificates) { $known[$c.Thumbprint] = $true }
    } catch { } finally { $auth.Close() }
    $vendors = 'avast|avg |kaspersky|eset|bitdefender|norton|mcafee|trend micro|f-secure|fortinet|fortigate|zscaler|netskope|sophos|blue ?coat|palo alto|umbrella|cisco|check ?point|watchguard|sonicwall|untangle|mitmproxy|fiddler|charles|burp|do_not_trust|adguard|kidsafe|qustodio|netnanny'
    $bad = New-Object System.Collections.ArrayList
    $av = New-Object System.Collections.ArrayList
    $tested = 0
    foreach ($site in $Sites) {
        $c = New-Object System.Net.Sockets.TcpClient
        try {
            $ar = $c.BeginConnect($site, 443, $null, $null)
            if (-not $ar.AsyncWaitHandle.WaitOne(4000)) { continue }
            $c.EndConnect($ar)
            $cb = [System.Net.Security.RemoteCertificateValidationCallback] { param($s, $cert, $chain, $err) $true }
            $ssl = New-Object System.Net.Security.SslStream($c.GetStream(), $false, $cb)
            try {
                $ssl.AuthenticateAsClient($site)
                $leaf = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($ssl.RemoteCertificate)
                $ch = New-Object System.Security.Cryptography.X509Certificates.X509Chain
                $ch.ChainPolicy.RevocationMode = [System.Security.Cryptography.X509Certificates.X509RevocationMode]::NoCheck
                [void]$ch.Build($leaf)
                $root = $ch.ChainElements[$ch.ChainElements.Count - 1].Certificate
                $tested++
                $rootName = $root.GetNameInfo('SimpleName', $false)
                if ($rootName -match ('(?i)' + $vendors) -or $leaf.Issuer -match ('(?i)' + $vendors)) {
                    [void]$av.Add(('{0} via "{1}"' -f $site, $rootName))
                } elseif (-not $known.ContainsKey($root.Thumbprint) -and $root.Subject -notmatch 'Microsoft') {
                    [void]$bad.Add(('{0} via "{1}"' -f $site, $rootName))
                }
            } finally { $ssl.Dispose() }
        } catch { } finally { $c.Close() }
    }
    if ($tested -eq 0) { return (New-NtCheck 'tlsint' 'HTTPS interception' 'unknown' 'not tested' 'Could not open HTTPS connections to the test sites') }
    if ($bad.Count -gt 0) {
        return (New-NtCheck 'tlsint' 'HTTPS interception' 'bad' 'UNKNOWN CA' ('HTTPS traffic is decrypted by a locally installed certificate authority that is not a public one: {0}. If no antivirus or company software explains this, check installed root certificates (certmgr.msc) for malware.' -f ($bad.ToArray() -join '; ')))
    }
    if ($av.Count -gt 0) {
        return (New-NtCheck 'tlsint' 'HTTPS interception' 'warn' 'by security software' ('Your antivirus/filter inspects HTTPS ({0}). Usually intentional, but it weakens certificate checks; consider turning HTTPS scanning off.' -f ($av.ToArray() -join '; ')))
    }
    New-NtCheck 'tlsint' 'HTTPS interception' 'ok' 'none' ('{0} sites checked: certificates come from public certificate authorities' -f $tested)
}

# ============================================================================ worker entry

function Invoke-NtNetChecks {
    [CmdletBinding()]
    param(
        [string[]]$DnsServers = @(), [string]$Gateway = '', [string]$ProbeHost = '1.1.1.1', [string]$IgdLocation = '',
        [string]$PublicIP = '', [string]$Mac = '', [bool]$DoMtu = $false, [bool]$DoDhcp = $true
    )
    $items = New-Object System.Collections.ArrayList
    $nets = @()
    try { $nets = @(Get-NtNetInfo) } catch { }
    $knownDhcp = @($nets | ForEach-Object { @($_.DhcpServers) } | Where-Object { $_ } | Select-Object -Unique)

    if ($DoDhcp) { [void]$items.Add((Test-NtDhcpServers -Mac $Mac -KnownServers $knownDhcp -Gateway $Gateway)) }
    [void]$items.Add((Test-NtIpConflicts))
    foreach ($c in @(Test-NtDnsIntegrity -Servers $DnsServers)) { [void]$items.Add($c) }
    [void]$items.Add((Test-NtCaptivePortal))
    foreach ($c in @(Test-NtProxyVpn)) { [void]$items.Add($c) }
    [void]$items.Add((Test-NtTimeOffset))
    if ($DoMtu) { [void]$items.Add((Test-NtPathMtu -Target $ProbeHost)) }
    try { [void]$items.Add((Test-NtIpv6)) } catch { }
    try { foreach ($c in @(Test-NtPcSecurity)) { [void]$items.Add($c) } } catch { }
    try { [void]$items.Add((Test-NtTlsInterception)) } catch { }
    $router = Test-NtRouterWan -Location $IgdLocation -PublicIP $PublicIP
    [void]$items.Add($router.Check)
    [pscustomobject]@{ Items = $items.ToArray(); Router = $router.Raw; DhcpServers = $knownDhcp; Time = (Get-Date); DidMtu = $DoMtu }
}

# ============================================================================ GUI side

function Start-NtChecksJob {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Runspace, [bool]$DoMtu = $false)
    # DNS servers to verify: the adapters' DNS and the router
    $dns = New-Object System.Collections.ArrayList
    foreach ($n in @($State.IntelNets)) { foreach ($d in @($n.Dns)) { if ($d -and -not $dns.Contains([string]$d)) { [void]$dns.Add([string]$d) } } }
    foreach ($d in @($State.DnsServers)) { if ($d -and -not $dns.Contains([string]$d)) { [void]$dns.Add([string]$d) } }
    # router UPnP description URL, from the SSDP results
    $loc = ''
    foreach ($ip in @($State.Intel.Keys)) {
        $u = $State.Intel[$ip].Upnp
        if ($null -eq $u) { continue }
        if ([string]$u.Type -match 'InternetGatewayDevice' -or $ip -eq [string]$State.GwIP) {
            # only the description served by the router itself (any device can claim to be a gateway)
            $l = [string]$u.Location
            if ($l -ne '' -and (Test-NtWebUrl $l -LanOnly) -and ([System.Uri]$l).Host -eq [string]$State.GwIP) { $loc = $l; break }
        }
    }
    # MAC of the adapter that has the default gateway (for the DHCP probe)
    $mac = ''
    foreach ($n in @($State.IntelNets)) { if (@($n.Gateways).Count -gt 0 -and [string]$n.Mac -ne '') { $mac = [string]$n.Mac; break } }
    $pub = ''
    if ($null -ne $State.Public -and $State.Public.Found) { $pub = [string]$State.Public.IP }
    Start-NtWorker -Runspace $Runspace -Modules $script:ChecksModules -Command 'Invoke-NtNetChecks' -Arguments @{
        DnsServers = [string[]]$dns.ToArray(); Gateway = [string]$State.GwIP; ProbeHost = [string]$State.ProbeHost
        IgdLocation = $loc; PublicIP = $pub; Mac = $mac; DoMtu = $DoMtu; DoDhcp = $true
    }
}

Export-ModuleMember -Function Test-NtIpv6, Test-NtPcSecurity, Test-NtTlsInterception, Invoke-NtDnsLookupA, Test-NtDnsIntegrity, Test-NtCaptivePortal, Test-NtProxyVpn, Test-NtTimeOffset,
    Test-NtPathMtu, Test-NtDhcpServers, Test-NtIpConflicts, Invoke-NtUpnpAction, Test-NtRouterWan, Invoke-NtNetChecks, Start-NtChecksJob
