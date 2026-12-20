# NetTool.Mdns
# Service discovery (mDNS / DNS-SD, "Bonjour"): asks the LAN which services exist (AirPlay,
# Chromecast, printers, Spotify Connect, HomeKit, Sonos ...) and which device offers them.
# Devices announce their own friendly names and models this way, which is far more reliable than
# the router's DNS. Queries are sent from a normal UDP port, so devices answer by unicast
# ("legacy unicast", RFC 6762 6.7) and nothing needs port 5353. Runs in a background runspace.
# ASCII only.

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking

$script:MdnsModules = @(
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1'),
    (Join-Path $PSScriptRoot 'NetTool.Mdns.psm1')
)

# Friendly names for common service types, and the device kind each one implies.
$script:SvcInfo = @{
    '_googlecast._tcp'        = @('Chromecast / Google Cast', 'Chromecast / Google TV')
    '_airplay._tcp'           = @('AirPlay', 'Apple TV / AirPlay device')
    '_raop._tcp'              = @('AirPlay audio', 'AirPlay speaker')
    '_companion-link._tcp'    = @('Apple device link', 'Apple device')
    '_apple-mobdev2._tcp'     = @('Apple mobile sync', 'iPhone / iPad')
    '_ipp._tcp'               = @('Printer (IPP)', 'Printer')
    '_ipps._tcp'              = @('Printer (IPPS)', 'Printer')
    '_printer._tcp'           = @('Printer (LPD)', 'Printer')
    '_pdl-datastream._tcp'    = @('Printer (raw 9100)', 'Printer')
    '_uscan._tcp'             = @('Scanner', 'Printer / scanner')
    '_scanner._tcp'           = @('Scanner', 'Printer / scanner')
    '_spotify-connect._tcp'   = @('Spotify Connect', '')
    '_hap._tcp'               = @('HomeKit accessory', 'Smart-home device (HomeKit)')
    '_homekit._tcp'           = @('HomeKit', 'Smart-home hub')
    '_matter._tcp'            = @('Matter', 'Smart-home device (Matter)')
    '_matterc._udp'           = @('Matter (commissioning)', 'Smart-home device (Matter)')
    '_sonos._tcp'             = @('Sonos', 'Sonos speaker')
    '_amzn-wplay._tcp'        = @('Amazon Fire TV', 'Fire TV')
    '_androidtvremote2._tcp'  = @('Android TV remote', 'Android / Google TV')
    '_nvstream._tcp'          = @('NVIDIA GameStream', 'Gaming PC')
    '_smb._tcp'               = @('File sharing (SMB)', '')
    '_afpovertcp._tcp'        = @('File sharing (AFP)', 'Mac / NAS')
    '_adisk._tcp'             = @('Time Machine disk', 'NAS / Mac')
    '_ssh._tcp'               = @('SSH', '')
    '_sftp-ssh._tcp'          = @('SFTP', '')
    '_workstation._tcp'       = @('Workstation', 'Linux / NAS')
    '_device-info._tcp'       = @('Device info', '')
    '_http._tcp'              = @('Web page', '')
    '_https._tcp'             = @('Web page (HTTPS)', '')
    '_hue._tcp'               = @('Philips Hue', 'Philips Hue bridge')
    '_elg._tcp'               = @('Elgato', 'Elgato light')
    '_shelly._tcp'            = @('Shelly', 'Smart plug / relay (Shelly)')
    '_esphomelib._tcp'        = @('ESPHome', 'Smart-home device (ESPHome)')
    '_home-assistant._tcp'    = @('Home Assistant', 'Home Assistant server')
    '_plexmediasvr._tcp'      = @('Plex', 'Plex media server')
    '_daap._tcp'              = @('iTunes sharing', '')
    '_touch-able._tcp'        = @('Apple remote', 'Apple TV')
    '_mediaremotetv._tcp'     = @('Apple TV remote', 'Apple TV')
    '_rdlink._tcp'            = @('Apple remote desktop link', 'Apple device')
    '_sleep-proxy._udp'       = @('Bonjour sleep proxy', 'Apple TV / HomePod')
    '_meshcop._udp'           = @('Thread border router', 'Smart-home hub (Thread)')
    '_trel._udp'              = @('Thread', 'Smart-home hub (Thread)')
}

# ---------------------------------------------------------------------------- DNS wire format

# Reads a (possibly compressed) name; returns @(name, nextOffset).
function Read-NtMdnsName {
    param([byte[]]$B, [int]$Off)
    $labels = New-Object System.Collections.ArrayList
    $pos = $Off
    $next = -1
    $guard = 0
    while ($pos -lt $B.Length -and $guard -lt 64) {
        $guard++
        $len = [int]$B[$pos]
        if ($len -eq 0) { $pos++; break }
        if (($len -band 0xC0) -eq 0xC0) {
            if ($pos + 1 -ge $B.Length) { break }
            if ($next -lt 0) { $next = $pos + 2 }
            $pos = (($len -band 0x3F) * 256) + [int]$B[$pos + 1]
            continue
        }
        if ($pos + 1 + $len -gt $B.Length) { break }
        [void]$labels.Add([System.Text.Encoding]::UTF8.GetString($B, $pos + 1, $len))
        $pos += 1 + $len
    }
    if ($next -lt 0) { $next = $pos }
    , @(($labels.ToArray() -join '.'), $next)
}

# All resource records of a DNS message (answers + authority + additional).
function ConvertFrom-NtDnsMessage {
    param([byte[]]$B)
    $out = New-Object System.Collections.ArrayList
    if ($null -eq $B -or $B.Length -lt 12) { return , $out.ToArray() }
    $qd = [int]$B[4] * 256 + [int]$B[5]
    $rr = ([int]$B[6] * 256 + [int]$B[7]) + ([int]$B[8] * 256 + [int]$B[9]) + ([int]$B[10] * 256 + [int]$B[11])
    $pos = 12
    try {
        for ($i = 0; $i -lt $qd; $i++) { $n = Read-NtMdnsName $B $pos; $pos = [int]$n[1] + 4 }
        for ($i = 0; $i -lt $rr -and $pos + 10 -le $B.Length; $i++) {
            $n = Read-NtMdnsName $B $pos
            $pos = [int]$n[1]
            $type = [int]$B[$pos] * 256 + [int]$B[$pos + 1]
            $rdlen = [int]$B[$pos + 8] * 256 + [int]$B[$pos + 9]
            $rd = $pos + 10
            if ($rd + $rdlen -gt $B.Length) { break }
            $rec = @{ Name = [string]$n[0]; Type = $type; Data = $null }
            switch ($type) {
                12 { $rec.Data = [string](Read-NtMdnsName $B $rd)[0] }                                  # PTR
                33 { $rec.Data = @{ Port = ([int]$B[$rd + 4] * 256 + [int]$B[$rd + 5]); Target = [string](Read-NtMdnsName $B ($rd + 6))[0] } }   # SRV
                16 {                                                                                    # TXT
                    $kv = @{}
                    $p = $rd
                    while ($p -lt $rd + $rdlen) {
                        $l = [int]$B[$p]
                        if ($l -gt 0 -and $p + 1 + $l -le $B.Length) {
                            $t = [System.Text.Encoding]::UTF8.GetString($B, $p + 1, $l)
                            $eq = $t.IndexOf('=')
                            if ($eq -gt 0) { $kv[$t.Substring(0, $eq).ToLower()] = $t.Substring($eq + 1) } else { $kv[$t.ToLower()] = '' }
                        }
                        $p += 1 + $l
                    }
                    $rec.Data = $kv
                }
                1 { if ($rdlen -eq 4) { $rec.Data = '{0}.{1}.{2}.{3}' -f $B[$rd], $B[$rd + 1], $B[$rd + 2], $B[$rd + 3] } }   # A
            }
            [void]$out.Add($rec)
            $pos = $rd + $rdlen
        }
    } catch { }
    , $out.ToArray()
}

# Query packet; QU bit set (ask for unicast answers).
function New-NtMdnsQuery {
    param([string[]]$Names, [int]$Type = 12)
    $ms = New-Object System.IO.MemoryStream
    $id = Get-Random -Minimum 1 -Maximum 65535
    $hdr = [byte[]](([int][Math]::Floor($id / 256)), ($id % 256), 0, 0, 0, $Names.Count, 0, 0, 0, 0, 0, 0)
    $ms.Write($hdr, 0, 12)
    foreach ($nm in $Names) {
        foreach ($lab in $nm.TrimEnd('.').Split('.')) {
            $lb = [System.Text.Encoding]::UTF8.GetBytes($lab)
            $ms.WriteByte([byte]$lb.Length)
            $ms.Write($lb, 0, $lb.Length)
        }
        $ms.WriteByte(0)
        $tail = [byte[]](0, $Type, 0x80, 0x01)
        $ms.Write($tail, 0, 4)
    }
    , $ms.ToArray()
}

# Sends queries and collects answers for $Ms milliseconds. Returns an array of @{ From; Records }.
function Invoke-NtMdnsExchange {
    param([byte[][]]$Packets, [int]$Ms = 1500)
    $got = New-Object System.Collections.ArrayList
    $u = New-Object System.Net.Sockets.UdpClient(0)
    try {
        $u.Client.ReceiveTimeout = 200
        try { $u.Client.SetSocketOption([System.Net.Sockets.SocketOptionLevel]::IP, [System.Net.Sockets.SocketOptionName]::MulticastTimeToLive, 255) } catch { }
        $grp = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse('224.0.0.251'), 5353)
        foreach ($p in $Packets) { [void]$u.Send($p, $p.Length, $grp); Start-Sleep -Milliseconds 20 }
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while ($sw.ElapsedMilliseconds -lt $Ms) {
            try {
                $from = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
                $b = $u.Receive([ref]$from)
                $recs = ConvertFrom-NtDnsMessage $b
                [void]$got.Add(@{ From = $from.Address.ToString(); Records = $recs })
            } catch { }
        }
    } finally { $u.Close() }
    , $got.ToArray()
}

function Get-NtSvcType {
    param([string]$Name)
    # "_googlecast._tcp.local" -> "_googlecast._tcp"
    if ($Name -match '(_[^.]+\._(tcp|udp))\.local\.?$') { return $Matches[1] }
    ''
}

# Browses the LAN. Returns hashtable ip -> @{ Name; Model; Kind; Services (string[]); Raw (string[]) }.
function Invoke-NtMdnsBrowse {
    [CmdletBinding()]
    param([int]$Seconds = 4)
    $byIp = @{}
    $types = New-Object System.Collections.ArrayList
    $step1 = Invoke-NtMdnsExchange -Packets @(, (New-NtMdnsQuery -Names @('_services._dns-sd._udp.local'))) -Ms 1500
    foreach ($a in $step1) {
        foreach ($r in $a.Records) {
            if ($r.Type -eq 12 -and $r.Name -like '_services._dns-sd._udp.local*') {
                $t = Get-NtSvcType ([string]$r.Data)
                if ($t -ne '' -and -not $types.Contains($t)) { [void]$types.Add($t) }
            }
        }
    }
    # always ask for the well-known ones too (some devices do not answer the meta query)
    foreach ($t in @('_googlecast._tcp', '_airplay._tcp', '_raop._tcp', '_ipp._tcp', '_printer._tcp', '_spotify-connect._tcp', '_hap._tcp', '_sonos._tcp', '_companion-link._tcp', '_device-info._tcp', '_amzn-wplay._tcp', '_androidtvremote2._tcp', '_smb._tcp', '_workstation._tcp', '_hue._tcp', '_shelly._tcp', '_matter._tcp')) {
        if (-not $types.Contains($t)) { [void]$types.Add($t) }
    }
    $packets = New-Object System.Collections.ArrayList
    $list = @($types.ToArray())
    for ($i = 0; $i -lt $list.Count; $i += 8) {
        $chunk = @($list[$i..([Math]::Min($list.Count, $i + 8) - 1)] | ForEach-Object { $_ + '.local' })
        $q = New-NtMdnsQuery -Names $chunk
        [void]$packets.Add($q)
    }
    $step2 = Invoke-NtMdnsExchange -Packets ([byte[][]]$packets.ToArray()) -Ms ([Math]::Max(1500, $Seconds * 1000 - 1500))

    foreach ($a in @(@($step1) + @($step2))) {
        $ip = [string]$a.From
        if ($ip -eq '' -or $ip -like '*:*') { continue }
        if (-not $byIp.ContainsKey($ip)) { $byIp[$ip] = @{ Name = ''; Model = ''; Kind = ''; Services = (New-Object System.Collections.ArrayList); Instances = @{}; Host = '' } }
        $d = $byIp[$ip]
        foreach ($r in $a.Records) {
            switch ([int]$r.Type) {
                12 {
                    $t = Get-NtSvcType ([string]$r.Name)
                    if ($t -ne '' -and $r.Name -notlike '_services*') {
                        $inst = [string]$r.Data
                        if (-not $d.Instances.ContainsKey($inst)) { $d.Instances[$inst] = @{ Type = $t; Txt = @{}; Port = 0 } }
                        if (-not $d.Services.Contains($t)) { [void]$d.Services.Add($t) }
                    }
                }
                33 {
                    $inst = [string]$r.Name
                    $t = Get-NtSvcType $inst
                    if ($t -ne '') {
                        if (-not $d.Instances.ContainsKey($inst)) { $d.Instances[$inst] = @{ Type = $t; Txt = @{}; Port = 0 } }
                        $d.Instances[$inst].Port = [int]$r.Data.Port
                        if (-not $d.Services.Contains($t)) { [void]$d.Services.Add($t) }
                    }
                    if ($d.Host -eq '') { $d.Host = ([string]$r.Data.Target) -replace '\.local\.?$', '' }
                }
                16 {
                    $inst = [string]$r.Name
                    $t = Get-NtSvcType $inst
                    if ($t -ne '') {
                        if (-not $d.Instances.ContainsKey($inst)) { $d.Instances[$inst] = @{ Type = $t; Txt = @{}; Port = 0 } }
                        foreach ($k in @($r.Data.Keys)) { $d.Instances[$inst].Txt[$k] = $r.Data[$k] }
                    }
                }
            }
        }
    }

    # friendly name / model / kind per device
    $result = @{}
    foreach ($ip in @($byIp.Keys)) {
        $d = $byIp[$ip]
        if ($d.Instances.Count -eq 0 -and $d.Services.Count -eq 0) { continue }
        $name = ''; $model = ''; $kind = ''
        $prio = @('_googlecast._tcp', '_companion-link._tcp', '_airplay._tcp', '_hap._tcp', '_ipp._tcp', '_printer._tcp', '_sonos._tcp', '_spotify-connect._tcp', '_raop._tcp', '_amzn-wplay._tcp', '_device-info._tcp', '_workstation._tcp', '_smb._tcp')
        $insts = @($d.Instances.Keys | Sort-Object { $ix = [array]::IndexOf($prio, [string]$d.Instances[$_].Type); if ($ix -lt 0) { 99 } else { $ix } })
        foreach ($inst in $insts) {
            $e = $d.Instances[$inst]
            $t = [string]$e.Type
            $label = ($inst -replace ('\.' + [regex]::Escape($t) + '\.local\.?$'), '')
            if ($t -eq '_raop._tcp' -and $label -match '^[0-9A-Fa-f]{12}@(.+)$') { $label = $Matches[1] }
            if ($t -eq '_workstation._tcp') { $label = $label -replace '\s*\[[0-9a-f:]+\]$', '' }
            $tx = $e.Txt
            if ($name -eq '' -and $t -eq '_googlecast._tcp' -and $tx.ContainsKey('fn')) { $name = [string]$tx['fn'] }
            if ($name -eq '' -and $label -ne '' -and $label -notmatch '^[0-9a-f\-]{20,}$') { $name = $label }
            if ($model -eq '') {
                foreach ($k in 'md', 'model', 'ty', 'product', 'am') { if ($tx.ContainsKey($k) -and [string]$tx[$k] -ne '') { $model = ([string]$tx[$k]).Trim('()'); break } }
            }
            if ($kind -eq '' -and $script:SvcInfo.ContainsKey($t) -and [string]$script:SvcInfo[$t][1] -ne '') { $kind = [string]$script:SvcInfo[$t][1] }
        }
        if ($name -eq '' -and $d.Host -ne '') { $name = $d.Host }
        # Apple model codes from _device-info (e.g. MacBookPro18,1, AppleTV11,1, iPhone15,2)
        if ($model -match '^(iPhone|iPad|AppleTV|AudioAccessory|MacBook|Macmini|iMac|Mac)') {
            if ($model -like 'iPhone*') { $kind = 'iPhone' } elseif ($model -like 'iPad*') { $kind = 'iPad' } elseif ($model -like 'AppleTV*') { $kind = 'Apple TV' } elseif ($model -like 'AudioAccessory*') { $kind = 'HomePod' } else { $kind = 'Mac' }
        }
        $svcNames = @($d.Services | ForEach-Object { if ($script:SvcInfo.ContainsKey($_)) { [string]$script:SvcInfo[$_][0] } else { ([string]$_).TrimStart('_') -replace '\._(tcp|udp)$', '' } } | Select-Object -Unique)
        $result[$ip] = @{ Name = $name; Model = $model; Kind = $kind; Services = [string[]]$svcNames; Time = (Get-Date) }
    }
    $result
}

# Background job wrappers.
function Start-NtMdnsJob {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Runspace)
    Start-NtWorker -Runspace $Runspace -Modules $script:MdnsModules -Command 'Invoke-NtMdnsBrowse' -Arguments @{ Seconds = 4 }
}

function Merge-NtMdnsResult {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Result)
    if ($null -eq $Result) { return }
    $map = $Result
    if ($map -isnot [hashtable]) { try { $map = @($Result)[0] } catch { return } }
    if ($map -isnot [hashtable]) { return }
    if ($null -eq $State.Mdns) { $State.Mdns = @{} }
    foreach ($ip in @($map.Keys)) { $State.Mdns[[string]$ip] = $map[$ip] }
    $State.IntelVer = [int]$State.IntelVer + 1
    Write-NtLog -Message ('Service discovery (mDNS): {0} devices announced services' -f @($map.Keys).Count)
}

Export-ModuleMember -Function Read-NtMdnsName, ConvertFrom-NtDnsMessage, New-NtMdnsQuery, Invoke-NtMdnsExchange, Invoke-NtMdnsBrowse, Start-NtMdnsJob, Merge-NtMdnsResult
