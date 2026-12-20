# NetTool.ToolsEngine
# Work behind the Tools tab. Functions that take -Sync run in a background runspace and report
# progress by adding lines to $Sync.Lines; they stop early when $Sync.Cancel is set.
#   Wake-on-LAN, subnet calculator (both instant, GUI thread)
#   port scan with service banners / TLS certificates
#   DNS lookup (any record type, any resolver, compare resolvers)
#   IP / domain info (reverse DNS, ASN via Team Cymru, RDAP registry data)
#   LAN throughput test (server + client over TCP)
#   Wi-Fi walk test sample
#   packet capture with Windows pktmon -> .pcapng
# ASCII only.

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Intel.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Checks.psm1') -DisableNameChecking

function Write-NtToolLine {
    param($Sync, [string]$Text)
    if ($null -ne $Sync) { [void]$Sync.Lines.Add($Text) }
}

function New-NtToolSync {
    [hashtable]::Synchronized(@{ Lines = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList)); Cancel = $false; Result = $null })
}

# ============================================================================ Wake-on-LAN

function Send-NtWakeOnLan {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Mac, [string[]]$Broadcasts = @())
    $hex = ($Mac -replace '[^0-9A-Fa-f]', '')
    if ($hex.Length -ne 12) { throw ('"{0}" is not a MAC address' -f $Mac) }
    $macBytes = New-Object 'byte[]' 6
    for ($i = 0; $i -lt 6; $i++) { $macBytes[$i] = [Convert]::ToByte($hex.Substring($i * 2, 2), 16) }
    $packet = New-Object 'byte[]' 102
    for ($i = 0; $i -lt 6; $i++) { $packet[$i] = 255 }
    for ($r = 1; $r -le 16; $r++) { [Array]::Copy($macBytes, 0, $packet, $r * 6, 6) }
    $targets = @(@($Broadcasts) + '255.255.255.255' | Where-Object { $_ } | Select-Object -Unique)
    $udp = New-Object System.Net.Sockets.UdpClient
    $sent = New-Object System.Collections.ArrayList
    try {
        $udp.EnableBroadcast = $true
        foreach ($t in $targets) {
            foreach ($port in 9, 7) {
                try {
                    [void]$udp.Send($packet, $packet.Length, [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Parse($t), $port))
                    [void]$sent.Add(('{0}:{1}' -f $t, $port))
                } catch { }
            }
        }
    } finally { $udp.Close() }
    $pretty = (($hex.ToUpper() -split '(..)' | Where-Object { $_ }) -join '-')
    ('Magic packet for {0} sent to {1}' -f $pretty, ($sent.ToArray() -join ', '))
}

# ============================================================================ subnet calculator

function Get-NtSubnetInfo {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Text)
    $t = $Text.Trim()
    $ip = ''; $prefix = -1
    if ($t -match '^(\d{1,3}(\.\d{1,3}){3})\s*/\s*(\d{1,2})$') { $ip = $Matches[1]; $prefix = [int]$Matches[3] }
    elseif ($t -match '^(\d{1,3}(\.\d{1,3}){3})\s+(\d{1,3}(\.\d{1,3}){3})$') {
        $ip = $Matches[1]
        $maskL = ConvertTo-NtIPLong $Matches[3]
        $bits = [Convert]::ToString([long]$maskL, 2).PadLeft(32, '0')
        if ($bits -notmatch '^1*0*$') { throw 'That subnet mask is not contiguous' }
        $prefix = ($bits.ToCharArray() | Where-Object { $_ -eq '1' }).Count
    }
    elseif ($t -match '^(\d{1,3}(\.\d{1,3}){3})$') { $ip = $Matches[1]; $prefix = 24 }
    else { throw 'Use 192.168.1.10/24 or 192.168.1.10 255.255.255.0' }
    if (-not (Test-NtIPv4 $ip)) { throw ('"{0}" is not a valid IPv4 address' -f $ip) }
    if ($prefix -lt 0 -or $prefix -gt 32) { throw 'Prefix must be 0-32' }

    $ipL = [long](ConvertTo-NtIPLong $ip)
    $maskL = [long]0
    if ($prefix -gt 0) { $maskL = ([long]4294967295 -shl (32 - $prefix)) -band [long]4294967295 }
    $wild = (-bnot $maskL) -band [long]4294967295
    $net = $ipL -band $maskL
    $bc = $net -bor $wild
    $total = [Math]::Pow(2, 32 - $prefix)
    $first = $net + 1; $last = $bc - 1; $usable = $total - 2
    if ($prefix -eq 32) { $first = $net; $last = $net; $usable = 1 }
    elseif ($prefix -eq 31) { $first = $net; $last = $bc; $usable = 2 }
    $kind = 'public internet address'
    if ($ip -match '^10\.|^192\.168\.|^172\.(1[6-9]|2\d|3[01])\.') { $kind = 'private (RFC 1918)' }
    elseif ($ip -match '^100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.') { $kind = 'carrier-grade NAT (RFC 6598)' }
    elseif ($ip -match '^127\.') { $kind = 'loopback' }
    elseif ($ip -match '^169\.254\.') { $kind = 'link-local (no DHCP answer)' }
    elseif ($ip -match '^(22[4-9]|23\d)\.') { $kind = 'multicast' }
    elseif ($ip -match '^(24\d|25[0-5])\.') { $kind = 'reserved' }
    $bin = {
        param([long]$v)
        $s = [Convert]::ToString($v, 2).PadLeft(32, '0')
        ('{0}.{1}.{2}.{3}' -f $s.Substring(0, 8), $s.Substring(8, 8), $s.Substring(16, 8), $s.Substring(24, 8))
    }
    @(
        ('Address      {0}/{1}   ({2})' -f $ip, $prefix, $kind),
        ('Netmask      {0}  =  /{1}' -f (ConvertFrom-NtIPLong $maskL), $prefix),
        ('Wildcard     {0}' -f (ConvertFrom-NtIPLong $wild)),
        ('Network      {0}/{1}' -f (ConvertFrom-NtIPLong $net), $prefix),
        ('Broadcast    {0}' -f (ConvertFrom-NtIPLong $bc)),
        ('First host   {0}' -f (ConvertFrom-NtIPLong $first)),
        ('Last host    {0}' -f (ConvertFrom-NtIPLong $last)),
        ('Usable hosts {0:N0}   (total addresses {1:N0})' -f $usable, $total),
        '',
        ('Address bits {0}' -f (& $bin $ipL)),
        ('Mask bits    {0}' -f (& $bin $maskL)),
        ('Network bits {0}' -f (& $bin $net))
    )
}

# ============================================================================ port scan

$script:TopPorts = @(7, 9, 13, 21, 22, 23, 25, 26, 37, 53, 79, 80, 81, 88, 106, 110, 111, 113, 119, 135, 139, 143, 144, 179, 199,
    389, 427, 443, 444, 445, 465, 513, 514, 515, 543, 544, 548, 554, 587, 631, 646, 873, 990, 993, 995, 1025, 1026, 1027, 1028,
    1029, 1110, 1433, 1720, 1723, 1755, 1883, 1900, 2000, 2001, 2049, 2121, 2717, 3000, 3128, 3306, 3389, 3986, 4899, 5000, 5009,
    5051, 5060, 5101, 5190, 5357, 5432, 5631, 5666, 5800, 5900, 6000, 6001, 6646, 7000, 7070, 8000, 8008, 8009, 8080, 8081, 8443,
    8888, 9000, 9100, 9999, 10000, 32400, 49152, 62078)

function ConvertTo-NtPortList {
    [CmdletBinding()]
    param([string]$Spec)
    $s = ([string]$Spec).Trim().ToLower()
    if ($s -eq '' -or $s -like 'top*') { return , ([int[]]$script:TopPorts) }
    $list = New-Object System.Collections.Generic.HashSet[int]
    foreach ($part in $s.Split(',')) {
        $p = $part.Trim()
        if ($p -match '^(\d+)\s*-\s*(\d+)$') {
            $a = [int]$Matches[1]; $b = [int]$Matches[2]
            if ($b -lt $a) { $tmp = $a; $a = $b; $b = $tmp }
            for ($i = [Math]::Max(1, $a); $i -le [Math]::Min(65535, $b); $i++) { [void]$list.Add($i) }
        } elseif ($p -match '^\d+$') {
            $v = [int]$p
            if ($v -ge 1 -and $v -le 65535) { [void]$list.Add($v) }
        } elseif ($p -ne '') { throw ('Cannot read port "{0}"' -f $p) }
    }
    if ($list.Count -gt 5000) { throw 'Please scan at most 5000 ports at a time' }
    $arr = New-Object 'int[]' $list.Count
    $list.CopyTo($arr)
    [Array]::Sort($arr)
    , $arr
}

function Get-NtServiceBanner {
    [CmdletBinding()]
    param([string]$Target, [int]$Port, [int]$TimeoutMs = 2000)
    $tls = @(443, 465, 636, 853, 989, 990, 993, 995, 5986, 8443, 9443)
    $http = @(80, 81, 3000, 5000, 7070, 8000, 8008, 8080, 8081, 8888, 9000, 9100, 10000, 32400)
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $ar = $c.BeginConnect($Target, $Port, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne($TimeoutMs)) { return '' }
        $c.EndConnect($ar)
        $ns = $c.GetStream()
        $ns.ReadTimeout = $TimeoutMs
        $ns.WriteTimeout = $TimeoutMs
        if ($tls -contains $Port) {
            $cb = [System.Net.Security.RemoteCertificateValidationCallback] { param($s, $cert, $chain, $err) $true }
            $ssl = New-Object System.Net.Security.SslStream($ns, $false, $cb)
            try {
                $ssl.AuthenticateAsClient($Target)
                $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($ssl.RemoteCertificate)
                $days = [int]($cert.NotAfter - (Get-Date)).TotalDays
                $warn = ''
                if ($days -lt 0) { $warn = '  EXPIRED' } elseif ($days -lt 21) { $warn = '  (expires soon)' }
                $self = ''
                if ($cert.Subject -eq $cert.Issuer) { $self = ', self-signed' }
                return ('TLS {0}, cert {1} by {2}{3}, expires {4} ({5} days){6}' -f $ssl.SslProtocol, $cert.GetNameInfo('SimpleName', $false), $cert.GetNameInfo('SimpleName', $true), $self, $cert.NotAfter.ToString('yyyy-MM-dd'), $days, $warn)
            } finally { $ssl.Dispose() }
        }
        if ($http -contains $Port) {
            $req = [System.Text.Encoding]::ASCII.GetBytes(('HEAD / HTTP/1.0{0}Host: {1}{0}User-Agent: NetworkTool{0}{0}' -f "`r`n", $Target))
            $ns.Write($req, 0, $req.Length)
        }
        $buf = New-Object 'byte[]' 1024
        $sb = New-Object System.Text.StringBuilder
        $deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMs)
        while ([DateTime]::UtcNow -lt $deadline -and $sb.Length -lt 1024) {
            if ($ns.DataAvailable) {
                $n = $ns.Read($buf, 0, $buf.Length)
                if ($n -le 0) { break }
                [void]$sb.Append([System.Text.Encoding]::ASCII.GetString($buf, 0, $n))
                if ($http -notcontains $Port) { break }
            } else { Start-Sleep -Milliseconds 50 }
        }
        $text = $sb.ToString()
        if ($text -eq '') { return '' }
        if ($text -match '^HTTP/') {
            $status = ($text -split "`r?`n")[0]
            $server = ''
            if ($text -match '(?im)^Server:\s*(.+?)\s*$') { $server = ', server ' + $Matches[1] }
            return ($status + $server)
        }
        $line = (($text -split "`r?`n") | Where-Object { $_.Trim() -ne '' } | Select-Object -First 1)
        ($line -replace '[^\x20-\x7E]', '.').Trim()
    } catch {
        ''
    } finally { $c.Close() }
}

function Invoke-NtToolPortScan {
    [CmdletBinding()]
    param($Sync, [string]$Target, [string]$PortSpec = 'top', [int]$TimeoutMs = 800)
    try {
        $ports = ConvertTo-NtPortList $PortSpec
    } catch { Write-NtToolLine $Sync ('ERROR: ' + $_.Exception.Message); return }
    $ip = $Target
    try {
        $tmp = $null
        if (-not [System.Net.IPAddress]::TryParse($Target, [ref]$tmp)) {
            $ip = (@([System.Net.Dns]::GetHostAddresses($Target) | Where-Object { [string]$_.AddressFamily -eq 'InterNetwork' })[0]).ToString()
        }
    } catch { Write-NtToolLine $Sync ('ERROR: cannot resolve {0}' -f $Target); return }
    Write-NtToolLine $Sync ('Scanning {0} ({1}): {2} TCP port(s), timeout {3} ms' -f $Target, $ip, $ports.Count, $TimeoutMs)
    $open = New-Object System.Collections.ArrayList
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $batch = 200
    for ($b = 0; $b -lt $ports.Count; $b += $batch) {
        if ($Sync.Cancel) { Write-NtToolLine $Sync 'Stopped.'; break }
        $end = [Math]::Min($ports.Count, $b + $batch) - 1
        $jobs = New-Object System.Collections.ArrayList
        foreach ($p in $ports[$b..$end]) {
            $c = New-Object System.Net.Sockets.TcpClient
            try { [void]$jobs.Add(@{ Port = $p; Client = $c; Ar = $c.BeginConnect($ip, $p, $null, $null) }) } catch { $c.Close() }
        }
        $deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMs)
        while ([DateTime]::UtcNow -lt $deadline) {
            $pending = @($jobs | Where-Object { -not $_.Ar.IsCompleted }).Count
            if ($pending -eq 0) { break }
            Start-Sleep -Milliseconds 30
        }
        foreach ($j in $jobs) {
            try {
                if ($j.Ar.IsCompleted) { $j.Client.EndConnect($j.Ar); if ($j.Client.Connected) { [void]$open.Add([int]$j.Port) } }
            } catch { }
            try { $j.Client.Close() } catch { }
        }
        $done = $end + 1
        if ($ports.Count -gt $batch) { Write-NtToolLine $Sync ('  ... {0}/{1} ports checked, {2} open so far' -f $done, $ports.Count, $open.Count) }
    }
    Write-NtToolLine $Sync ''
    if ($open.Count -eq 0) {
        Write-NtToolLine $Sync ('No open ports found ({0:N1} s). The device may be off, firewalled, or not reachable.' -f $sw.Elapsed.TotalSeconds)
        return
    }
    Write-NtToolLine $Sync ('{0} open port(s) - reading service banners:' -f $open.Count)
    Write-NtToolLine $Sync ('PORT    SERVICE      BANNER / CERTIFICATE')
    foreach ($p in ($open | Sort-Object)) {
        if ($Sync.Cancel) { break }
        $name = Get-NtPortName $p
        if ($name -eq 'tcp') { $name = '' }
        $banner = Get-NtServiceBanner -Target $ip -Port $p
        Write-NtToolLine $Sync ('{0,-7} {1,-12} {2}' -f $p, $name, $banner)
    }
    $risk = Get-NtExposure -Ports ([int[]]$open.ToArray())
    if (@($risk).Count -gt 0) { Write-NtToolLine $Sync ('Risky services: ' + (@($risk) -join ', ')) }
    Write-NtToolLine $Sync ('Done in {0:N1} s.' -f $sw.Elapsed.TotalSeconds)
}

# ============================================================================ DNS lookup

function Format-NtDnsRecord {
    param($R)
    $t = [string]$R.Type
    $data = ''
    switch ($t) {
        'A'     { $data = [string]$R.IPAddress }
        'AAAA'  { $data = [string]$R.IPAddress }
        'CNAME' { $data = [string]$R.NameHost }
        'NS'    { $data = [string]$R.NameHost }
        'PTR'   { $data = [string]$R.NameHost }
        'MX'    { $data = ('{0} {1}' -f $R.Preference, $R.NameExchange) }
        'TXT'   { $data = ('"' + (@($R.Strings) -join '" "') + '"') }
        'SRV'   { $data = ('{0} {1} {2}:{3}' -f $R.Priority, $R.Weight, $R.NameTarget, $R.Port) }
        'SOA'   { $data = ('{0} {1} serial {2}' -f $R.PrimaryServer, $R.NameAdministrator, $R.SerialNumber) }
        default { $data = (($R | Out-String).Trim() -replace '\s+', ' ') }
    }
    ('{0,-6} {1,-7} {2}' -f $t, ('ttl ' + $R.TTL), $data)
}

function Invoke-NtToolDns {
    [CmdletBinding()]
    param($Sync, [string]$Name, [string]$Type = 'A', [string[]]$Servers = @(''), [string[]]$Labels = @())
    $n = $Name.Trim()
    $tmp = $null
    if ([System.Net.IPAddress]::TryParse($n, [ref]$tmp) -and $Type -in 'A', 'AAAA', 'PTR') {
        $Type = 'PTR'
        $b = $tmp.GetAddressBytes()
        [Array]::Reverse($b)
        $n = (($b | ForEach-Object { [string]$_ }) -join '.') + '.in-addr.arpa'
        Write-NtToolLine $Sync ('{0} is an IP address: looking up its name (PTR {1})' -f $Name, $n)
    }
    for ($i = 0; $i -lt $Servers.Count; $i++) {
        if ($Sync.Cancel) { break }
        $srv = [string]$Servers[$i]
        $label = 'Windows default resolver'
        if ($srv -ne '') { $label = $srv }
        if ($i -lt $Labels.Count -and [string]$Labels[$i] -ne '') { $label = $Labels[$i] }
        Write-NtToolLine $Sync ''
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $args2 = @{ Name = $n; Type = $Type; DnsOnly = $true; NoHostsFile = $true; ErrorAction = 'Stop' }
            if ($srv -ne '') { $args2.Server = $srv; $args2.QuickTimeout = $true }
            $res = @(Resolve-DnsName @args2)
            $sw.Stop()
            $answers = @($res | Where-Object { $null -eq $_.PSObject.Properties['Section'] -or [string]$_.Section -eq 'Answer' })
            Write-NtToolLine $Sync ('{0}  ({1} ms, {2} record(s))' -f $label, $sw.ElapsedMilliseconds, $answers.Count)
            foreach ($r in $answers) { Write-NtToolLine $Sync ('  ' + (Format-NtDnsRecord $r)) }
        } catch {
            $sw.Stop()
            $msg = $_.Exception.Message
            if ($msg -match 'does not exist|DNS name does not exist') { $msg = 'NXDOMAIN (name does not exist)' }
            Write-NtToolLine $Sync ('{0}  ({1} ms): {2}' -f $label, $sw.ElapsedMilliseconds, $msg)
        }
    }
}

# ============================================================================ IP / domain info

function Invoke-NtRdap {
    param([string]$Url)
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
    $req = [System.Net.HttpWebRequest]::Create($Url)
    $req.Accept = 'application/rdap+json, application/json'
    $req.UserAgent = 'NetworkTool/1.0'
    $req.Timeout = 12000
    $req.AllowAutoRedirect = $true
    $resp = $req.GetResponse()
    try { $text = (New-Object System.IO.StreamReader($resp.GetResponseStream())).ReadToEnd() } finally { $resp.Close() }
    $text | ConvertFrom-Json
}

function Get-NtVcardValue {
    param($Entity, [string]$Field)
    try {
        foreach ($item in @($Entity.vcardArray[1])) {
            if ([string]$item[0] -eq $Field) { return [string]$item[3] }
        }
    } catch { }
    ''
}

function Get-NtRdapEntities {
    param($Obj)
    $out = New-Object System.Collections.ArrayList
    foreach ($e in @($Obj.entities)) {
        if ($null -eq $e) { continue }
        [void]$out.Add($e)
        foreach ($sub in @($e.entities)) { if ($null -ne $sub) { [void]$out.Add($sub) } }
    }
    $out.ToArray()
}

function Get-NtAsnInfo {
    param([string]$IP, $Sync)
    try {
        $rev = ($IP.Split('.')[3..0]) -join '.'
        $o = @(Resolve-DnsName -Name ($rev + '.origin.asn.cymru.com') -Type TXT -DnsOnly -ErrorAction Stop | Where-Object { [string]$_.Type -eq 'TXT' })
        if ($o.Count -eq 0) { return }
        $f = ((@($o[0].Strings) -join '') -split '\|') | ForEach-Object { $_.Trim() }
        $asn = ($f[0] -split ' ')[0]
        $name = ''
        try {
            $a = @(Resolve-DnsName -Name ('AS' + $asn + '.asn.cymru.com') -Type TXT -DnsOnly -ErrorAction Stop | Where-Object { [string]$_.Type -eq 'TXT' })
            if ($a.Count -gt 0) { $name = (((@($a[0].Strings) -join '') -split '\|')[-1]).Trim() }
        } catch { }
        Write-NtToolLine $Sync ('Network (ASN)  AS{0} {1}' -f $asn, $name)
        Write-NtToolLine $Sync ('Prefix         {0}   country {1}   registry {2}   allocated {3}' -f $f[1], $f[2], $f[3], $f[4])
    } catch {
        Write-NtToolLine $Sync 'Network (ASN)  lookup failed'
    }
}

function Invoke-NtToolWhois {
    [CmdletBinding()]
    param($Sync, [string]$Query)
    $q = $Query.Trim()
    $tmp = $null
    $isIP = [System.Net.IPAddress]::TryParse($q, [ref]$tmp)
    if ($isIP) {
        $ip = $tmp.ToString()
        Write-NtToolLine $Sync ('IP address     {0}' -f $ip)
        try { Write-NtToolLine $Sync ('Name (PTR)     {0}' -f [System.Net.Dns]::GetHostEntry($ip).HostName) } catch { Write-NtToolLine $Sync 'Name (PTR)     none' }
        if ($ip -match '^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|127\.|169\.254\.)') {
            Write-NtToolLine $Sync 'This is a private/local address: it has no public owner record.'
            return
        }
        Get-NtAsnInfo -IP $ip -Sync $Sync
        try {
            $r = Invoke-NtRdap ('https://rdap.org/ip/' + $ip)
            Write-NtToolLine $Sync ('Registry name  {0}   handle {1}' -f $r.name, $r.handle)
            Write-NtToolLine $Sync ('Range          {0} - {1}   country {2}' -f $r.startAddress, $r.endAddress, $r.country)
            foreach ($e in (Get-NtRdapEntities $r)) {
                $roles = (@($e.roles) -join ',')
                $fn = Get-NtVcardValue $e 'fn'
                $mail = Get-NtVcardValue $e 'email'
                if ($fn -ne '' -or $mail -ne '') { Write-NtToolLine $Sync ('  {0,-22} {1} {2}' -f ('[' + $roles + ']'), $fn, $mail) }
            }
        } catch {
            Write-NtToolLine $Sync ('Registry (RDAP) lookup failed: {0}' -f $_.Exception.Message)
        }
        return
    }
    # domain
    $domain = $q.ToLower().TrimEnd('.')
    if ($domain -match '^https?://([^/:]+)') { $domain = $Matches[1] }
    Write-NtToolLine $Sync ('Domain         {0}' -f $domain)
    $firstIP = ''
    try {
        $ips = @([System.Net.Dns]::GetHostAddresses($domain) | ForEach-Object { $_.ToString() })
        Write-NtToolLine $Sync ('Addresses      {0}' -f ($ips -join ', '))
        $firstIP = @($ips | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' } | Select-Object -First 1)[0]
    } catch { Write-NtToolLine $Sync 'Addresses      none (does not resolve)' }
    $parts = $domain.Split('.')
    $reg = $domain
    if ($parts.Count -gt 2) { $reg = ($parts[-2..-1]) -join '.' }
    if ($parts.Count -gt 2 -and $parts[-1].Length -eq 2 -and @('co', 'com', 'net', 'org', 'gov', 'ac', 'edu', 'ltd', 'plc', 'or', 'ne', 'go') -contains $parts[-2]) { $reg = ($parts[-3..-1]) -join '.' }      # e.g. example.co.uk
    try {
        $r = Invoke-NtRdap ('https://rdap.org/domain/' + $reg)
        if ($reg -ne $domain) { Write-NtToolLine $Sync ('Registered as  {0}' -f $reg) }
        foreach ($ev in @($r.events)) {
            if ($null -eq $ev) { continue }
            $d = [string]$ev.eventDate
            if ($d.Length -ge 10) { $d = $d.Substring(0, 10) }
            Write-NtToolLine $Sync ('{0,-14} {1}' -f ([string]$ev.eventAction), $d)
        }
        Write-NtToolLine $Sync ('Status         {0}' -f (@($r.status) -join ', '))
        Write-NtToolLine $Sync ('Name servers   {0}' -f (@($r.nameservers | ForEach-Object { $_.ldhName }) -join ', '))
        foreach ($e in (Get-NtRdapEntities $r)) {
            $roles = (@($e.roles) -join ',')
            $fn = Get-NtVcardValue $e 'fn'
            if ($fn -ne '') { Write-NtToolLine $Sync ('  {0,-22} {1}' -f ('[' + $roles + ']'), $fn) }
        }
    } catch {
        Write-NtToolLine $Sync ('Registry (RDAP) lookup failed for {0}: {1}' -f $reg, $_.Exception.Message)
    }
    if ($firstIP) {
        Write-NtToolLine $Sync ''
        Write-NtToolLine $Sync ('Hosted at {0}:' -f $firstIP)
        Get-NtAsnInfo -IP $firstIP -Sync $Sync
    }
}

# ============================================================================ LAN throughput test

function Read-NtLine {
    param($Stream, [int]$Max = 128)
    $sb = New-Object System.Text.StringBuilder
    while ($sb.Length -lt $Max) {
        $b = $Stream.ReadByte()
        if ($b -lt 0 -or $b -eq 10) { break }
        if ($b -ne 13) { [void]$sb.Append([char]$b) }
    }
    $sb.ToString()
}

function Format-NtMbps {
    param([double]$Bytes, [double]$Ms)
    if ($Ms -le 0) { return '0' }
    '{0:N0}' -f ($Bytes * 8.0 / ($Ms / 1000.0) / 1e6)
}

# Server: accepts test connections until $Sync.Cancel. Protocol (one line, then data):
#   "UP <s>"   client sends for s seconds; server answers "RESULT <bytes> <ms>" after the client half-closes
#   "DOWN <s>" server sends for s seconds, then closes
function Invoke-NtToolPerfServer {
    [CmdletBinding()]
    param($Sync, [int]$Port = 5201)
    $listener = $null
    try {
        $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Any, $Port)
        $listener.Start()
    } catch {
        Write-NtToolLine $Sync ('ERROR: cannot listen on port {0}: {1}' -f $Port, $_.Exception.Message)
        return
    }
    $ips = @()
    try {
        $ips = @([System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object { [string]$_.OperationalStatus -eq 'Up' } |
            ForEach-Object { $_.GetIPProperties().UnicastAddresses } | Where-Object { [string]$_.Address.AddressFamily -eq 'InterNetwork' -and $_.Address.ToString() -notmatch '^(127|169\.254)\.' } |
            ForEach-Object { $_.Address.ToString() })
    } catch { }
    Write-NtToolLine $Sync ('Server listening on TCP port {0}. On the other PC, enter one of: {1}' -f $Port, ($ips -join ', '))
    Write-NtToolLine $Sync 'If Windows asks whether to allow PowerShell on the network, choose Allow (private networks).'
    $buf = New-Object 'byte[]' 131072
    (New-Object System.Random).NextBytes($buf)
    try {
        while (-not $Sync.Cancel) {
            if (-not $listener.Pending()) { Start-Sleep -Milliseconds 100; continue }
            $client = $listener.AcceptTcpClient()
            $peer = [string]$client.Client.RemoteEndPoint
            try {
                $client.ReceiveBufferSize = 1048576
                $client.SendBufferSize = 1048576
                $ns = $client.GetStream()
                $ns.ReadTimeout = 15000
                $hdr = Read-NtLine $ns
                if ($hdr -match '^UP (\d+)$') {
                    $total = [long]0
                    $sw = $null
                    while ($true) {
                        $n = $ns.Read($buf, 0, $buf.Length)
                        if ($n -le 0) { break }
                        if ($null -eq $sw) { $sw = [System.Diagnostics.Stopwatch]::StartNew() }
                        $total += $n
                    }
                    $ms = 0.0
                    if ($null -ne $sw) { $ms = $sw.Elapsed.TotalMilliseconds }
                    $line = [System.Text.Encoding]::ASCII.GetBytes(('RESULT {0} {1}{2}' -f $total, [int]$ms, "`n"))
                    $ns.Write($line, 0, $line.Length)
                    Write-NtToolLine $Sync ('{0}  {1}: received {2:N1} MB -> {3} Mbit/s (client to this PC)' -f (Get-Date).ToString('HH:mm:ss'), $peer, ($total / 1MB), (Format-NtMbps $total $ms))
                } elseif ($hdr -match '^DOWN (\d+)$') {
                    $secs = [Math]::Min(60, [int]$Matches[1])
                    $total = [long]0
                    $sw = [System.Diagnostics.Stopwatch]::StartNew()
                    while ($sw.Elapsed.TotalSeconds -lt $secs -and -not $Sync.Cancel) {
                        $ns.Write($buf, 0, $buf.Length)
                        $total += $buf.Length
                    }
                    Write-NtToolLine $Sync ('{0}  {1}: sent {2:N1} MB -> {3} Mbit/s (this PC to client)' -f (Get-Date).ToString('HH:mm:ss'), $peer, ($total / 1MB), (Format-NtMbps $total $sw.Elapsed.TotalMilliseconds))
                } else {
                    Write-NtToolLine $Sync ('{0}: unknown request "{1}"' -f $peer, $hdr)
                }
            } catch {
                Write-NtToolLine $Sync ('{0}: {1}' -f $peer, $_.Exception.Message)
            } finally { $client.Close() }
        }
    } finally {
        $listener.Stop()
        Write-NtToolLine $Sync 'Server stopped.'
    }
}

function Invoke-NtToolPerfClient {
    [CmdletBinding()]
    param($Sync, [string]$Server, [int]$Port = 5201, [int]$Seconds = 10)
    $buf = New-Object 'byte[]' 131072
    (New-Object System.Random).NextBytes($buf)
    Write-NtToolLine $Sync ('Testing against {0}:{1}, {2} s each way...' -f $Server, $Port, $Seconds)
    # upload: this PC -> server
    $up = ''
    try {
        $c = New-Object System.Net.Sockets.TcpClient
        $c.SendBufferSize = 1048576
        $c.Connect($Server, $Port)
        $ns = $c.GetStream()
        $hdr = [System.Text.Encoding]::ASCII.GetBytes(('UP {0}{1}' -f $Seconds, "`n"))
        $ns.Write($hdr, 0, $hdr.Length)
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $total = [long]0; $mark = [long]0; $nextTick = 1.0
        while ($sw.Elapsed.TotalSeconds -lt $Seconds -and -not $Sync.Cancel) {
            $ns.Write($buf, 0, $buf.Length)
            $total += $buf.Length
            if ($sw.Elapsed.TotalSeconds -ge $nextTick) {
                Write-NtToolLine $Sync ('  upload   {0,2} s  {1,6} Mbit/s' -f [int]$nextTick, (Format-NtMbps ($total - $mark) 1000))
                $mark = $total; $nextTick += 1
            }
        }
        $c.Client.Shutdown([System.Net.Sockets.SocketShutdown]::Send)
        $ns.ReadTimeout = 15000
        $res = Read-NtLine $ns
        $c.Close()
        if ($res -match '^RESULT (\d+) (\d+)$') { $up = Format-NtMbps ([double]$Matches[1]) ([double]$Matches[2]) }
        else { $up = Format-NtMbps $total $sw.Elapsed.TotalMilliseconds }
    } catch {
        Write-NtToolLine $Sync ('ERROR: could not reach the server: {0}' -f $_.Exception.Message)
        Write-NtToolLine $Sync 'Is "Start server" running on the other PC, and did Windows Firewall allow it?'
        return
    }
    if ($Sync.Cancel) { Write-NtToolLine $Sync 'Stopped.'; return }
    # download: server -> this PC
    $down = ''
    try {
        $c = New-Object System.Net.Sockets.TcpClient
        $c.ReceiveBufferSize = 1048576
        $c.Connect($Server, $Port)
        $ns = $c.GetStream()
        $ns.ReadTimeout = 15000
        $hdr = [System.Text.Encoding]::ASCII.GetBytes(('DOWN {0}{1}' -f $Seconds, "`n"))
        $ns.Write($hdr, 0, $hdr.Length)
        $total = [long]0; $mark = [long]0; $nextTick = 1.0
        $sw = $null
        while (-not $Sync.Cancel) {
            $n = $ns.Read($buf, 0, $buf.Length)
            if ($n -le 0) { break }
            if ($null -eq $sw) { $sw = [System.Diagnostics.Stopwatch]::StartNew() }
            $total += $n
            if ($sw.Elapsed.TotalSeconds -ge $nextTick) {
                Write-NtToolLine $Sync ('  download {0,2} s  {1,6} Mbit/s' -f [int]$nextTick, (Format-NtMbps ($total - $mark) 1000))
                $mark = $total; $nextTick += 1
            }
        }
        $c.Close()
        if ($null -ne $sw) { $down = Format-NtMbps $total $sw.Elapsed.TotalMilliseconds }
    } catch {
        Write-NtToolLine $Sync ('ERROR during download: {0}' -f $_.Exception.Message)
    }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync ('RESULT  this PC -> {0}: {1} Mbit/s    {0} -> this PC: {2} Mbit/s' -f $Server, $up, $down)
    $Sync.Result = @{ Server = $Server; Up = $up; Down = $down }
}

# ============================================================================ Wi-Fi walk test sample

function Invoke-NtToolWalk {
    [CmdletBinding()]
    param($Sync, [string]$Location, [string]$Gateway = '', [string]$Probe = '1.1.1.1', [int]$Count = 20)
    Write-NtToolLine $Sync ('Measuring at "{0}" ({1} pings each to router and internet)...' -f $Location, $Count)
    $w1 = @{}
    try { $w1 = Get-NtWifiInfo } catch { }
    $pg = New-Object System.Net.NetworkInformation.Ping
    $res = @{}
    foreach ($t in @($Gateway, $Probe)) {
        if ([string]$t -eq '') { continue }
        $ok = 0; $sum = 0; $vals = New-Object System.Collections.ArrayList
        for ($i = 0; $i -lt $Count -and -not $Sync.Cancel; $i++) {
            try {
                $r = $pg.Send($t, 1000)
                if ([string]$r.Status -eq 'Success') { $ok++; $sum += [int]$r.RoundtripTime; [void]$vals.Add([int]$r.RoundtripTime) }
            } catch { }
            Start-Sleep -Milliseconds 150
        }
        $jit = 0.0
        for ($i = 1; $i -lt $vals.Count; $i++) { $jit += [Math]::Abs($vals[$i] - $vals[$i - 1]) }
        if ($vals.Count -gt 1) { $jit = $jit / ($vals.Count - 1) }
        $avg = -1.0
        if ($ok -gt 0) { $avg = $sum / [double]$ok }
        $res[$t] = @{ Avg = $avg; Loss = (100.0 * ($Count - $ok) / $Count); Jitter = $jit }
    }
    $pg.Dispose()
    $w2 = @{}
    try { $w2 = Get-NtWifiInfo } catch { }
    # no signal in netsh's answer: keep what Windows said, to explain it (e.g. location permission)
    $raw = ''
    if (($w1.Count -eq 0 -or -not (@($w1.Values) -match '^\d{1,3}%$')) -and ($w2.Count -eq 0 -or -not (@($w2.Values) -match '^\d{1,3}%$'))) {
        try { $raw = ((@(Invoke-NtNative 'netsh.exe' 'wlan show interfaces') | ForEach-Object { [string]$_ } | Where-Object { $_.Trim() -ne '' } | Select-Object -First 4) -join ' / ') } catch { $raw = $_.Exception.Message }
    }
    [pscustomobject]@{ Time = (Get-Date); Location = $Location; Wifi1 = $w1; Wifi2 = $w2; Pings = $res; Gateway = $Gateway; Probe = $Probe; WifiRaw = $raw }
}

# ============================================================================ packet capture (pktmon)

# ============================================================================ quick commands
# Runs one command line (cmd.exe) or PowerShell snippet and streams its output. cmd output is read
# in the console code page so letters like ae/oe/aa come out right. Stop kills the whole process tree.
function Invoke-NtToolCommand {
    [CmdletBinding()]
    param($Sync, [string]$Mode = 'cmd', [string]$Command = '')
    $t0 = Get-Date
    if ($Mode -eq 'ps') {
        try {
            $sb = [scriptblock]::Create($Command)
            & $sb 2>&1 | Out-String -Stream -Width 240 | ForEach-Object { Write-NtToolLine $Sync ([string]$_) }
        } catch { Write-NtToolLine $Sync ('ERROR: ' + $_.Exception.Message) }
        Write-NtToolLine $Sync ('(done in {0:0.0} s)' -f ((Get-Date) - $t0).TotalSeconds)
        return
    }
    $p = $null
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = Join-Path $env:SystemRoot 'System32\cmd.exe'
        $psi.Arguments = '/d /s /c "(' + $Command + ') 2>&1"'
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.CreateNoWindow = $true
        try { $psi.StandardOutputEncoding = [System.Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage) } catch { }
        $p = [System.Diagnostics.Process]::Start($psi)
        $task = $p.StandardOutput.ReadLineAsync()
        $stopped = $false
        while ($true) {
            if ($Sync.Cancel) {
                $stopped = $true
                try { & (Join-Path $env:SystemRoot 'System32\taskkill.exe') /T /F /PID $p.Id 2>&1 | Out-Null } catch { }
                break
            }
            if ($task.Wait(200)) {
                $line = $task.Result
                if ($null -eq $line) { break }
                Write-NtToolLine $Sync $line
                $task = $p.StandardOutput.ReadLineAsync()
            }
        }
        $code = ''
        try { if ($p.WaitForExit(3000)) { $code = [string]$p.ExitCode } } catch { }
        $sec = ((Get-Date) - $t0).TotalSeconds
        if ($stopped) { Write-NtToolLine $Sync ('(stopped after {0:0.0} s)' -f $sec) }
        else { Write-NtToolLine $Sync ('(exit code {0}, {1:0.0} s)' -f $code, $sec) }
    } catch { Write-NtToolLine $Sync ('ERROR: ' + $_.Exception.Message) }
    finally { if ($null -ne $p) { try { $p.Dispose() } catch { } } }
}

function Test-NtIsAdmin {
    try {
        $p = New-Object System.Security.Principal.WindowsPrincipal([System.Security.Principal.WindowsIdentity]::GetCurrent())
        $p.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { $false }
}

function Invoke-NtPktmon {
    param($Sync, [string[]]$Arguments)
    $exe = Join-Path $env:SystemRoot 'System32\PktMon.exe'
    $out = @(& $exe @Arguments 2>&1 | ForEach-Object { [string]$_ })
    foreach ($l in ($out | Where-Object { $_.Trim() -ne '' } | Select-Object -First 6)) { Write-NtToolLine $Sync ('  pktmon: ' + $l.Trim()) }
    $LASTEXITCODE
}

function Invoke-NtToolCapture {
    [CmdletBinding()]
    param($Sync, [int]$Seconds = 30, [string]$IP = '', [string]$Port = '', [string]$Dir = '')
    if (-not (Test-NtIsAdmin)) { Write-NtToolLine $Sync 'ERROR: packet capture needs administrator rights. Use "Restart as administrator".'; return }
    if (-not (Test-Path -LiteralPath (Join-Path $env:SystemRoot 'System32\PktMon.exe'))) { Write-NtToolLine $Sync 'ERROR: pktmon is not available (needs Windows 10 2004 or newer).'; return }
    if (-not (Test-Path -LiteralPath $Dir)) { [void](New-Item -ItemType Directory -Path $Dir -Force) }
    $stamp = (Get-Date).ToString('yyyy-MM-dd_HHmmss')
    $etl = Join-Path $Dir ('capture_' + $stamp + '.etl')
    $pcap = Join-Path $Dir ('capture_' + $stamp + '.pcapng')
    [void](Invoke-NtPktmon $Sync @('filter', 'remove'))
    $fargs = New-Object System.Collections.ArrayList
    if ($IP -ne '') { [void]$fargs.AddRange(@('-i', $IP)) }
    if ($Port -ne '') { [void]$fargs.AddRange(@('-p', $Port)) }
    if ($fargs.Count -gt 0) {
        Write-NtToolLine $Sync ('Filter: {0}' -f ($fargs.ToArray() -join ' '))
        [void](Invoke-NtPktmon $Sync (@('filter', 'add', 'NetworkTool') + $fargs.ToArray()))
    } else { Write-NtToolLine $Sync 'Filter: none (all traffic on all adapters)' }
    Write-NtToolLine $Sync ('Capturing for {0} s...' -f $Seconds)
    $rc = Invoke-NtPktmon $Sync @('start', '--capture', '--comp', 'nics', '--pkt-size', '0', '--file-name', $etl)
    if ($rc -ne 0) {
        Write-NtToolLine $Sync 'Retrying with the older pktmon syntax...'
        $rc = Invoke-NtPktmon $Sync @('start', '--etw', '-p', '0', '-f', $etl)
        if ($rc -ne 0) { Write-NtToolLine $Sync 'ERROR: pktmon could not start.'; [void](Invoke-NtPktmon $Sync @('filter', 'remove')); return }
    }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $next = 5
    while ($sw.Elapsed.TotalSeconds -lt $Seconds -and -not $Sync.Cancel) {
        Start-Sleep -Milliseconds 250
        if ($sw.Elapsed.TotalSeconds -ge $next) { Write-NtToolLine $Sync ('  {0} s' -f $next); $next += 5 }
    }
    [void](Invoke-NtPktmon $Sync @('stop'))
    [void](Invoke-NtPktmon $Sync @('filter', 'remove'))
    if (-not (Test-Path -LiteralPath $etl)) { Write-NtToolLine $Sync 'ERROR: no capture file was written.'; return }
    Write-NtToolLine $Sync 'Converting to .pcapng (opens in Wireshark)...'
    [void](Invoke-NtPktmon $Sync @('etl2pcap', $etl, '--out', $pcap))
    if (Test-Path -LiteralPath $pcap) {
        Write-NtToolLine $Sync ('Saved {0} ({1:N1} MB)' -f $pcap, ((Get-Item -LiteralPath $pcap).Length / 1MB))
        $Sync.Result = $pcap
        try { Remove-Item -LiteralPath $etl -Force } catch { }
    } else {
        Write-NtToolLine $Sync ('Saved {0} (conversion to pcapng failed; open the .etl with Microsoft Network Monitor or convert with "pktmon etl2pcap")' -f $etl)
    }
}


# ============================================================================ connections of this PC

# Team Cymru bulk whois (one TCP connection for all addresses). Returns ip -> @{ Asn; Cc; Org }.
function Get-NtBulkAsn {
    param([string[]]$IPs)
    $map = @{}
    if (@($IPs).Count -eq 0) { return $map }
    try {
        $c = New-Object System.Net.Sockets.TcpClient
        $iar = $c.BeginConnect('whois.cymru.com', 43, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne(4000)) { $c.Close(); throw 'timeout' }
        $c.EndConnect($iar)
        $c.ReceiveTimeout = 8000
        $st = $c.GetStream()
        $q = "begin`nverbose`n" + (@($IPs) -join "`n") + "`nend`n"
        $b = [System.Text.Encoding]::ASCII.GetBytes($q)
        $st.Write($b, 0, $b.Length)
        $rd = New-Object System.IO.StreamReader($st)
        $text = $rd.ReadToEnd()
        $c.Close()
        foreach ($line in ($text -split "`n")) {
            $f = @($line -split '\|' | ForEach-Object { $_.Trim() })
            if ($f.Count -ge 7 -and $f[0] -match '^\d+$') { $map[$f[1]] = @{ Asn = 'AS' + $f[0]; Cc = $f[3]; Org = $f[6] } }
        }
    } catch {
        # fall back to DNS TXT lookups (slower, one per address)
        foreach ($ip in @($IPs | Select-Object -First 40)) {
            try {
                $rev = ($ip.Split('.')[3..0]) -join '.'
                $o = @(Resolve-DnsName -Name ($rev + '.origin.asn.cymru.com') -Type TXT -DnsOnly -ErrorAction Stop | Where-Object { [string]$_.Type -eq 'TXT' })
                if ($o.Count -eq 0) { continue }
                $f = @(((@($o[0].Strings) -join '') -split '\|') | ForEach-Object { $_.Trim() })
                $asn = ($f[0] -split ' ')[0]
                $org = ''
                try {
                    $a = @(Resolve-DnsName -Name ('AS' + $asn + '.asn.cymru.com') -Type TXT -DnsOnly -ErrorAction Stop | Where-Object { [string]$_.Type -eq 'TXT' })
                    if ($a.Count -gt 0) { $org = (((@($a[0].Strings) -join '') -split '\|')[-1]).Trim() }
                } catch { }
                $map[$ip] = @{ Asn = 'AS' + $asn; Cc = $f[2]; Org = $org }
            } catch { }
        }
    }
    $map
}

function Test-NtPrivateAddr {
    param([string]$IP)
    ($IP -match '^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|127\.|169\.254\.|0\.|224\.|239\.|255\.)' -or $IP -match '^(::1|fe80:|fc|fd|::$)')
}

# Which programs on this PC talk to which servers right now.
function Invoke-NtToolConnections {
    [CmdletBinding()]
    param($Sync, [bool]$IncludeWaiting = $false, [string]$Filter = '')
    $states = @('Established')
    if ($IncludeWaiting) { $states += @('TimeWait', 'CloseWait', 'SynSent', 'FinWait1', 'FinWait2', 'LastAck') }
    $conns = @()
    try { $conns = @(Get-NetTCPConnection -State $states -ErrorAction Stop) } catch {
        Write-NtToolLine $Sync ('ERROR: Get-NetTCPConnection failed: {0}' -f $_.Exception.Message); return
    }
    $conns = @($conns | Where-Object { [string]$_.RemoteAddress -notmatch '^(127\.|::1$|0\.0\.0\.0$|::$)' })
    $procs = @{}
    foreach ($p in @(Get-Process -ErrorAction SilentlyContinue)) { $procs[[int]$p.Id] = [string]$p.ProcessName }
    $svc = @{}
    try { foreach ($s in @(Get-CimInstance -ClassName Win32_Service -Filter 'State = "Running"' -ErrorAction Stop)) { $k = [int]$s.ProcessId; if (-not $svc.ContainsKey($k)) { $svc[$k] = [string]$s.Name } else { $svc[$k] = [string]$svc[$k] + ',' + [string]$s.Name } } } catch { }
    $rows = New-Object System.Collections.ArrayList
    foreach ($c in $conns) {
        $procId = [int]$c.OwningProcess
        $pn = 'pid ' + $procId
        if ($procs.ContainsKey($procId)) { $pn = $procs[$procId] }
        if ($pn -eq 'svchost' -and $svc.ContainsKey($procId)) { $pn = 'svchost:' + (([string]$svc[$procId]).Split(',')[0]) }
        if ($Filter -ne '' -and $pn -notlike ('*' + $Filter + '*') -and [string]$c.RemoteAddress -notlike ('*' + $Filter + '*')) { continue }
        [void]$rows.Add([pscustomobject]@{ Proc = $pn; Pid = $procId; Remote = [string]$c.RemoteAddress; RPort = [int]$c.RemotePort; LPort = [int]$c.LocalPort; State = [string]$c.State })
    }
    if ($rows.Count -eq 0) { Write-NtToolLine $Sync 'No matching connections.'; return }
    $public = @($rows | ForEach-Object { $_.Remote } | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' -and -not (Test-NtPrivateAddr $_) } | Select-Object -Unique)
    Write-NtToolLine $Sync ('{0} connections, {1} public servers. Looking up owners and names...' -f $rows.Count, $public.Count)
    $asn = Get-NtBulkAsn -IPs $public
    # reverse names in parallel, at most 2 s in total
    $tasks = @{}
    foreach ($ip in @($rows | ForEach-Object { $_.Remote } | Select-Object -Unique)) {
        try { $tasks[$ip] = [System.Net.Dns]::GetHostEntryAsync($ip) } catch { }
    }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 2000 -and @($tasks.Values | Where-Object { -not $_.IsCompleted }).Count -gt 0) { Start-Sleep -Milliseconds 100 }
    $names = @{}
    foreach ($k in @($tasks.Keys)) {
        $t = $tasks[$k]
        if ($t.IsCompleted -and [string]$t.Status -eq 'RanToCompletion') { $names[$k] = [string]$t.Result.HostName }
    }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync ('{0,-26} {1,-39} {2,5}  {3,-34} {4,-2}  {5}' -f 'PROGRAM', 'REMOTE ADDRESS / NAME', 'PORT', 'NETWORK (ASN)', 'CC', 'STATE')
    $byProc = @{}
    $byCc = @{}
    foreach ($r in @($rows | Sort-Object Proc, Remote)) {
        $who = '-'; $cc = ''
        if (Test-NtPrivateAddr $r.Remote) { $who = 'your LAN / local'; $cc = '' }
        elseif ($asn.ContainsKey($r.Remote)) {
            $a = $asn[$r.Remote]
            $who = ('{0} {1}' -f $a.Asn, $a.Org)
            $cc = [string]$a.Cc
        }
        if ($who.Length -gt 34) { $who = $who.Substring(0, 33) + '~' }
        $nm = $r.Remote
        if ($names.ContainsKey($r.Remote) -and $names[$r.Remote] -ne $r.Remote) { $nm = $names[$r.Remote] }
        if ($nm.Length -gt 39) { $nm = '~' + $nm.Substring($nm.Length - 38) }
        $pn = [string]$r.Proc
        if ($pn.Length -gt 26) { $pn = $pn.Substring(0, 25) + '~' }
        $stt = ''
        if ($r.State -ne 'Established') { $stt = $r.State }
        Write-NtToolLine $Sync ('{0,-26} {1,-39} {2,5}  {3,-34} {4,-2}  {5}' -f $pn, $nm, $r.RPort, $who, $cc, $stt)
        $byProc[[string]$r.Proc] = 1 + [int]$byProc[[string]$r.Proc]
        if ($cc -ne '') { $byCc[$cc] = 1 + [int]$byCc[$cc] }
    }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync ('Per program: ' + ((@($byProc.Keys | Sort-Object { -[int]$byProc[$_] }) | Select-Object -First 12 | ForEach-Object { '{0} {1}' -f $_, $byProc[$_] }) -join ', '))
    if ($byCc.Count -gt 0) { Write-NtToolLine $Sync ('Per country: ' + ((@($byCc.Keys | Sort-Object { -[int]$byCc[$_] }) | ForEach-Object { '{0} {1}' -f $_, $byCc[$_] }) -join ', ')) }
    Write-NtToolLine $Sync 'Tip: an unknown program, or one you closed, still talking to the internet is worth a closer look (right-click it in Task Manager -> Open file location).'
}

# ============================================================================ listening ports on this PC

$script:RiskyPorts = @{
    21 = 'FTP (plain-text logins)'; 23 = 'Telnet (plain text)'; 135 = 'Windows RPC'; 139 = 'NetBIOS file sharing'
    445 = 'SMB file sharing'; 3389 = 'Remote Desktop'; 5900 = 'VNC remote control'; 5985 = 'WinRM (remote PowerShell)'
    5986 = 'WinRM over HTTPS'; 22 = 'SSH'; 3306 = 'MySQL database'; 1433 = 'SQL Server'; 5432 = 'PostgreSQL'; 6379 = 'Redis'; 27017 = 'MongoDB'
}

# What this PC itself offers to the network: listening TCP ports and UDP endpoints, per program,
# whether they are reachable from the LAN (bound to all addresses) and whether the firewall lets them in.
function Invoke-NtToolListening {
    [CmdletBinding()]
    param($Sync)
    $procs = @{}
    $paths = @{}
    foreach ($p in @(Get-Process -ErrorAction SilentlyContinue)) {
        $procs[[int]$p.Id] = [string]$p.ProcessName
        try { if ($p.Path) { $paths[[int]$p.Id] = [string]$p.Path } } catch { }
    }
    $svc = @{}
    try { foreach ($s in @(Get-CimInstance -ClassName Win32_Service -Filter 'State = "Running"' -ErrorAction Stop)) { $k = [int]$s.ProcessId; if (-not $svc.ContainsKey($k)) { $svc[$k] = [string]$s.Name } else { $svc[$k] = [string]$svc[$k] + ',' + [string]$s.Name } } } catch { }

    # firewall: inbound allow rules -> ports and programs
    Write-NtToolLine $Sync 'Reading firewall rules...'
    $fwOn = $true
    $allowPort = @{}; $allowAny = $false; $allowProg = @{}
    try {
        $profiles = @(Get-NetFirewallProfile -ErrorAction Stop)
        $active = @()
        try { $active = @(Get-NetConnectionProfile -ErrorAction Stop | ForEach-Object { [string]$_.NetworkCategory }) } catch { }
        $fwOn = (@($profiles | Where-Object { [bool]$_.Enabled }).Count -eq $profiles.Count)
        $rules = @{}
        foreach ($r in @(Get-NetFirewallRule -Direction Inbound -Enabled True -Action Allow -ErrorAction Stop)) { $rules[[string]$r.Name] = $r }
        foreach ($f in @(Get-NetFirewallPortFilter -All -ErrorAction Stop)) {
            if (-not $rules.ContainsKey([string]$f.InstanceID)) { continue }
            foreach ($lp in @($f.LocalPort)) {
                $t = [string]$lp
                if ($t -eq 'Any') { continue }
                if ($t -match '^(\d+)-(\d+)$') { $allowPort[('{0}/{1}' -f $f.Protocol, $t)] = $true }
                elseif ($t -match '^\d+$') { $allowPort[('{0}/{1}' -f $f.Protocol, $t)] = $true }
            }
        }
        foreach ($f in @(Get-NetFirewallApplicationFilter -All -ErrorAction Stop)) {
            if (-not $rules.ContainsKey([string]$f.InstanceID)) { continue }
            $prog = [Environment]::ExpandEnvironmentVariables([string]$f.Program)
            if ($prog -ne '' -and $prog -ne 'Any') { $allowProg[$prog.ToLower()] = $true }
        }
    } catch {
        Write-NtToolLine $Sync ('(firewall rules could not be read: {0})' -f $_.Exception.Message)
    }
    $fwText = {
        param([string]$proto, [int]$port, [int]$procId)
        if (-not $fwOn) { return 'FIREWALL OFF' }
        if ($allowPort.ContainsKey(('{0}/{1}' -f $proto, $port))) { return 'allowed (port rule)' }
        foreach ($k in @($allowPort.Keys)) {
            if ($k -match ('^' + $proto + '/(\d+)-(\d+)$') -and $port -ge [int]$Matches[1] -and $port -le [int]$Matches[2]) { return 'allowed (port range)' }
        }
        if ($paths.ContainsKey($procId) -and $allowProg.ContainsKey(([string]$paths[$procId]).ToLower())) { return 'allowed (program rule)' }
        'blocked (no allow rule)'
    }

    $rows = New-Object System.Collections.ArrayList
    $add = {
        param([string]$proto, [string]$addr, [int]$port, [int]$procId)
        $scope = 'that adapter only'
        if ($addr -match '^(0\.0\.0\.0|::)$') { $scope = 'all networks' }
        elseif ($addr -match '^(127\.|::1$)') { $scope = 'this PC only' }
        $pn = 'pid ' + $procId
        if ($procs.ContainsKey($procId)) { $pn = $procs[$procId] }
        if ($procId -eq 4) { $pn = 'System (Windows)' }
        if ($pn -eq 'svchost' -and $svc.ContainsKey($procId)) { $pn = 'svchost:' + (([string]$svc[$procId]).Split(',')[0]) }
        $fw = '-'
        if ($scope -ne 'this PC only') { $fw = & $fwText $proto $port $procId }
        $risk = ''
        if ($script:RiskyPorts.ContainsKey($port)) { $risk = [string]$script:RiskyPorts[$port] }
        [void]$rows.Add([pscustomobject]@{ Proto = $proto; Addr = $addr; Port = $port; Proc = $pn; Scope = $scope; Fw = $fw; Risk = $risk })
    }
    try { foreach ($c in @(Get-NetTCPConnection -State Listen -ErrorAction Stop)) { & $add 'TCP' ([string]$c.LocalAddress) ([int]$c.LocalPort) ([int]$c.OwningProcess) } } catch { Write-NtToolLine $Sync ('TCP list failed: {0}' -f $_.Exception.Message) }
    try { foreach ($c in @(Get-NetUDPEndpoint -ErrorAction Stop)) { & $add 'UDP' ([string]$c.LocalAddress) ([int]$c.LocalPort) ([int]$c.OwningProcess) } } catch { }

    # one line per program/port (IPv4 and IPv6 merged)
    $seen = @{}
    $list = New-Object System.Collections.ArrayList
    foreach ($r in @($rows | Sort-Object Proto, Port)) {
        $k = '{0}|{1}|{2}' -f $r.Proto, $r.Port, $r.Proc
        if ($seen.ContainsKey($k)) {
            $o = $seen[$k]
            if ($r.Scope -eq 'all networks') { $o.Scope = 'all networks'; $o.Fw = $r.Fw }
            continue
        }
        $seen[$k] = $r
        [void]$list.Add($r)
    }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync ('Firewall: {0}' -f $(if ($fwOn) { 'on for all profiles' } else { 'OFF for at least one profile - every "all networks" port below is reachable' }))
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync ('{0,-5} {1,6}  {2,-30} {3,-18} {4,-24} {5}' -f 'PROTO', 'PORT', 'PROGRAM', 'REACHABLE FROM', 'FIREWALL', 'NOTE')
    $exposed = 0
    foreach ($r in @($list | Sort-Object @{ Expression = { if ($_.Scope -eq 'this PC only') { 1 } else { 0 } } }, Proto, Port)) {
        if ($r.Proto -eq 'UDP' -and $r.Scope -eq 'this PC only') { continue }
        $note = $r.Risk
        $open = ($r.Scope -ne 'this PC only' -and $r.Fw -notlike 'blocked*')
        if ($open -and $r.Risk -ne '') { $note = '! ' + $r.Risk + ' is open to your LAN'; $exposed++ }
        $pn = [string]$r.Proc
        if ($pn.Length -gt 30) { $pn = $pn.Substring(0, 29) + '~' }
        Write-NtToolLine $Sync ('{0,-5} {1,6}  {2,-30} {3,-18} {4,-24} {5}' -f $r.Proto, $r.Port, $pn, $r.Scope, $r.Fw, $note)
    }
    Write-NtToolLine $Sync ''
    if ($exposed -gt 0) { Write-NtToolLine $Sync ('{0} sensitive service(s) are reachable from your LAN. Turn off what you do not use (e.g. Settings -> System -> Remote Desktop, or file sharing in Advanced sharing settings).' -f $exposed) }
    else { Write-NtToolLine $Sync 'No sensitive services are open to the LAN.' }
    Write-NtToolLine $Sync '"all networks" = listens on every adapter; whether others can connect then depends on the firewall column. "this PC only" ports cannot be reached from other devices.'
}

# ============================================================================ fix-it actions

function Invoke-NtFixCommand {
    param($Sync, [string]$Exe, [string[]]$Arguments)
    Write-NtToolLine $Sync ('> {0} {1}' -f $Exe, ($Arguments -join ' '))
    $out = @(& $Exe @Arguments 2>&1 | ForEach-Object { [string]$_ } | Where-Object { $_.Trim() -ne '' })
    foreach ($l in ($out | Select-Object -First 25)) { Write-NtToolLine $Sync ('  ' + $l.Trim()) }
    $LASTEXITCODE
}

function Invoke-NtToolFix {
    [CmdletBinding()]
    param($Sync, [string]$Action, [string]$Adapter = '')
    $admin = Test-NtIsAdmin
    Write-NtToolLine $Sync ('{0}  {1}' -f (Get-Date).ToString('HH:mm:ss'), $Action)
    switch ($Action) {
        'flushdns' {
            $rc = Invoke-NtFixCommand $Sync 'ipconfig.exe' @('/flushdns')
            if ($rc -eq 0) { Write-NtToolLine $Sync 'Done: Windows forgot its cached DNS answers. Sites now get looked up fresh.' }
            elseif (-not $admin) { Write-NtToolLine $Sync 'Needs administrator rights on this PC: use "Restart as administrator".' }
        }
        'renew' {
            Write-NtToolLine $Sync 'Asking the router (DHCP) for a fresh address lease...'
            $rc = Invoke-NtFixCommand $Sync 'ipconfig.exe' @('/renew')
            if ($rc -eq 0) { Write-NtToolLine $Sync 'Done. If the address changed, the tool rescans by itself.' }
            elseif (-not $admin) { Write-NtToolLine $Sync 'Failed; on some PCs this needs administrator rights.' }
        }
        'release' {
            Write-NtToolLine $Sync 'Releasing and renewing the address: the connection drops for a few seconds.'
            [void](Invoke-NtFixCommand $Sync 'ipconfig.exe' @('/release'))
            Start-Sleep -Seconds 2
            $rc = Invoke-NtFixCommand $Sync 'ipconfig.exe' @('/renew')
            if ($rc -eq 0) { Write-NtToolLine $Sync 'Done.' } elseif (-not $admin) { Write-NtToolLine $Sync 'Failed; try again as administrator.' }
        }
        'adapter' {
            if (-not $admin) { Write-NtToolLine $Sync 'Restarting an adapter needs administrator rights: use "Restart as administrator".'; return }
            if ($Adapter -eq '') { Write-NtToolLine $Sync 'Pick an adapter first.'; return }
            Write-NtToolLine $Sync ('Restarting "{0}" (disable + enable). The connection drops for 5-20 s...' -f $Adapter)
            try { Restart-NetAdapter -Name $Adapter -Confirm:$false -ErrorAction Stop; Write-NtToolLine $Sync 'Done. Give it a few seconds to reconnect.' }
            catch { Write-NtToolLine $Sync ('ERROR: {0}' -f $_.Exception.Message) }
        }
        'winsock' {
            if (-not $admin) { Write-NtToolLine $Sync 'Resetting Winsock / TCP-IP needs administrator rights: use "Restart as administrator".'; return }
            [void](Invoke-NtFixCommand $Sync 'netsh.exe' @('winsock', 'reset'))
            [void](Invoke-NtFixCommand $Sync 'netsh.exe' @('int', 'ip', 'reset'))
            [void](Invoke-NtFixCommand $Sync 'netsh.exe' @('int', 'ipv6', 'reset'))
            Write-NtToolLine $Sync 'Done. RESTART WINDOWS for the reset to take effect. Static IP settings and some VPN/security software may need setting up again.'
        }
        'diag' {
            Write-NtToolLine $Sync 'Quick check of the usual suspects:'
            try {
                $cfg = @(Get-NetIPConfiguration -ErrorAction Stop | Where-Object { $null -ne $_.IPv4DefaultGateway })
                if ($cfg.Count -eq 0) { Write-NtToolLine $Sync '  ! no adapter has a default gateway (not connected, or no DHCP answer)' }
                foreach ($c in $cfg) {
                    Write-NtToolLine $Sync ('  {0}: IP {1}, gateway {2}, DNS {3}' -f $c.InterfaceAlias, (@($c.IPv4Address | ForEach-Object { $_.IPAddress }) -join ','), $c.IPv4DefaultGateway.NextHop, (@($c.DNSServer | Where-Object { $_.AddressFamily -eq 2 } | ForEach-Object { $_.ServerAddresses }) -join ','))
                    if (@($c.IPv4Address | Where-Object { [string]$_.IPAddress -like '169.254.*' }).Count -gt 0) { Write-NtToolLine $Sync '  ! 169.254.x.x address: the router did not hand out an address -> try "Renew IP address"' }
                }
            } catch { Write-NtToolLine $Sync ('  could not read IP configuration: {0}' -f $_.Exception.Message) }
            try { $px = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction Stop; if ([int]$px.ProxyEnable -eq 1) { Write-NtToolLine $Sync ('  ! a proxy is set: {0}' -f $px.ProxyServer) } } catch { }
            try { [void](Resolve-DnsName -Name 'www.microsoft.com' -DnsOnly -ErrorAction Stop); Write-NtToolLine $Sync '  DNS lookup works' } catch { Write-NtToolLine $Sync '  ! DNS lookup failed -> try "Flush DNS cache", or another DNS server' }
            try { $pg = (New-Object System.Net.NetworkInformation.Ping).Send('1.1.1.1', 1500); Write-NtToolLine $Sync ('  ping 1.1.1.1: {0}' -f $pg.Status) } catch { }
        }
    }
}


# ============================================================================ NAT type (Xbox style) and double NAT

# One STUN binding request (RFC 5389) from an existing UDP socket. Returns @{ Ok; Server; ServerIP; MappedIP; MappedPort; Ms; Error }.
function Invoke-NtStun {
    param([System.Net.Sockets.UdpClient]$Udp, [string]$Server, [int]$Port = 3478, [int]$TimeoutMs = 1500)
    $r = @{ Ok = $false; Server = $Server; ServerIP = ''; MappedIP = ''; MappedPort = 0; Ms = -1; Error = '' }
    try {
        $addr = @([System.Net.Dns]::GetHostAddresses($Server) | Where-Object { [string]$_.AddressFamily -eq 'InterNetwork' })[0]
        if ($null -eq $addr) { $r.Error = 'no IPv4 address'; return $r }
        $r.ServerIP = $addr.ToString()
        $tx = New-Object byte[] 12
        (New-Object System.Random).NextBytes($tx)
        $req = New-Object byte[] 20
        $req[0] = 0x00; $req[1] = 0x01; $req[2] = 0; $req[3] = 0
        $req[4] = 0x21; $req[5] = 0x12; $req[6] = 0xA4; $req[7] = 0x42
        [Array]::Copy($tx, 0, $req, 8, 12)
        $ep = New-Object System.Net.IPEndPoint($addr, $Port)
        $Udp.Client.ReceiveTimeout = $TimeoutMs
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        [void]$Udp.Send($req, $req.Length, $ep)
        while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
            $from = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
            $b = $Udp.Receive([ref]$from)
            if ($b.Length -lt 20) { continue }
            $same = $true
            for ($i = 0; $i -lt 12; $i++) { if ($b[8 + $i] -ne $tx[$i]) { $same = $false; break } }
            if (-not $same) { continue }
            $r.Ms = [int]$sw.ElapsedMilliseconds
            $pos = 20
            $end = 20 + ([int]$b[2] * 256 + [int]$b[3])
            while ($pos + 4 -le $end -and $pos + 4 -le $b.Length) {
                $type = [int]$b[$pos] * 256 + [int]$b[$pos + 1]
                $len = [int]$b[$pos + 2] * 256 + [int]$b[$pos + 3]
                $v = $pos + 4
                if (($type -eq 0x0020 -or $type -eq 0x8020) -and $len -ge 8 -and $b[$v + 1] -eq 1) {
                    $r.MappedPort = ([int]$b[$v + 2] * 256 + [int]$b[$v + 3]) -bxor 0x2112
                    $r.MappedIP = '{0}.{1}.{2}.{3}' -f ($b[$v + 4] -bxor 0x21), ($b[$v + 5] -bxor 0x12), ($b[$v + 6] -bxor 0xA4), ($b[$v + 7] -bxor 0x42)
                    $r.Ok = $true
                } elseif ($type -eq 0x0001 -and $len -ge 8 -and $b[$v + 1] -eq 1 -and -not $r.Ok) {
                    $r.MappedPort = [int]$b[$v + 2] * 256 + [int]$b[$v + 3]
                    $r.MappedIP = '{0}.{1}.{2}.{3}' -f $b[$v + 4], $b[$v + 5], $b[$v + 6], $b[$v + 7]
                    $r.Ok = $true
                }
                $pos = $v + $len + ((4 - ($len % 4)) % 4)
            }
            return $r
        }
        $r.Error = 'timeout'
    } catch { $r.Error = $_.Exception.Message }
    $r
}

function Test-NtCgnatOrPrivate {
    param([string]$IP)
    if ($IP -match '^100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.') { return 'cgnat' }
    if ($IP -match '^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)') { return 'private' }
    ''
}

# NAT behaviour as games see it: mapping type via STUN, UPnP availability, double NAT / CGNAT.
function Invoke-NtToolNat {
    [CmdletBinding()]
    param($Sync, [string]$IgdLocation = '', [string]$Gateway = '', [string]$PublicIP = '')
    Write-NtToolLine $Sync 'NAT TYPE CHECK'
    Write-NtToolLine $Sync ''
    $udp = New-Object System.Net.Sockets.UdpClient(0)
    $localPort = ([System.Net.IPEndPoint]$udp.Client.LocalEndPoint).Port
    $localIP = ''
    try {
        $s = New-Object System.Net.Sockets.Socket([System.Net.Sockets.AddressFamily]::InterNetwork, [System.Net.Sockets.SocketType]::Dgram, [System.Net.Sockets.ProtocolType]::Udp)
        $s.Connect('1.1.1.1', 53); $localIP = ([System.Net.IPEndPoint]$s.LocalEndPoint).Address.ToString(); $s.Close()
    } catch { }
    $servers = @(@('stun.l.google.com', 19302), @('stun.cloudflare.com', 3478), @('stun1.l.google.com', 19302), @('global.stun.twilio.com', 3478))
    $res = New-Object System.Collections.ArrayList
    foreach ($sv in $servers) {
        if ($Sync.Cancel) { break }
        $r = Invoke-NtStun -Udp $udp -Server $sv[0] -Port $sv[1]
        [void]$res.Add($r)
        if ($r.Ok) { Write-NtToolLine $Sync ('  STUN {0,-24} -> you appear as {1}:{2}  ({3} ms)' -f ('{0}:{1}' -f $sv[0], $sv[1]), $r.MappedIP, $r.MappedPort, $r.Ms) }
        else { Write-NtToolLine $Sync ('  STUN {0,-24} -> no answer ({1})' -f ('{0}:{1}' -f $sv[0], $sv[1]), $r.Error) }
    }
    $udp.Close()
    $ok = @($res | Where-Object { $_.Ok })
    Write-NtToolLine $Sync ('  this PC: {0}, UDP port {1}' -f $localIP, $localPort)
    Write-NtToolLine $Sync ''

    $mapping = 'unknown'
    if ($ok.Count -eq 0) {
        $mapping = 'blocked'
    } else {
        $ips = @($ok | ForEach-Object { $_.MappedIP } | Select-Object -Unique)
        $ports = @($ok | ForEach-Object { $_.MappedPort } | Select-Object -Unique)
        $difServers = @($ok | ForEach-Object { $_.ServerIP } | Select-Object -Unique).Count
        if ($ips.Count -eq 1 -and $ips[0] -eq $localIP) { $mapping = 'none' }
        elseif ($ips.Count -eq 1 -and $ports.Count -eq 1 -and $difServers -ge 2) { $mapping = 'cone' }
        elseif ($ips.Count -eq 1 -and $ports.Count -eq 1) { $mapping = 'cone?' }
        else { $mapping = 'symmetric' }
    }
    $mappedIP = ''
    if ($ok.Count -gt 0) { $mappedIP = [string]$ok[0].MappedIP }

    # UPnP on the router (what the Xbox uses to open ports by itself)
    $upnp = $false; $wanIP = ''
    if ($IgdLocation -ne '') {
        try {
            $ext = Invoke-NtUpnpAction -Location $IgdLocation -ServicePattern 'WAN(IP|PPP)Connection:\d' -Action 'GetExternalIPAddress'
            if ($null -ne $ext) { $upnp = $true; $wanIP = [string]$ext['NewExternalIPAddress'] }
        } catch { }
    }
    # second hop: a private address right after your router = another router in front of it
    $hop2 = ''
    try {
        $p = New-Object System.Net.NetworkInformation.Ping
        $opt = New-Object System.Net.NetworkInformation.PingOptions(2, $true)
        $rep = $p.Send('1.1.1.1', 1500, (New-Object byte[] 32), $opt)
        if ($null -ne $rep.Address) { $hop2 = $rep.Address.ToString() }
    } catch { }

    $double = $false; $cgnat = $false
    $notes = New-Object System.Collections.ArrayList
    if ($wanIP -ne '') {
        $k = Test-NtCgnatOrPrivate $wanIP
        if ($k -eq 'cgnat') { $cgnat = $true; [void]$notes.Add(('Router WAN address {0} is in the carrier-grade NAT range: your ISP shares one public address between customers.' -f $wanIP)) }
        elseif ($k -eq 'private') { $double = $true; [void]$notes.Add(('Router WAN address {0} is private: there is another router/modem in front of yours (double NAT).' -f $wanIP)) }
        elseif ($mappedIP -ne '' -and $wanIP -ne $mappedIP) { [void]$notes.Add(('Router WAN {0} differs from the address the internet sees ({1}): VPN, or NAT further upstream.' -f $wanIP, $mappedIP)) }
    }
    if ($hop2 -ne '' -and $hop2 -ne $Gateway) {
        $k = Test-NtCgnatOrPrivate $hop2
        if ($k -eq 'private' -and -not $double) { $double = $true; [void]$notes.Add(('The hop after your router ({0}) is a private address: double NAT (modem/router in router mode + your router).' -f $hop2)) }
        if ($k -eq 'cgnat' -and -not $cgnat) { $cgnat = $true; [void]$notes.Add(('The hop after your router ({0}) is in the carrier-grade NAT range (CGNAT).' -f $hop2)) }
    }

    Write-NtToolLine $Sync ('Mapping behaviour   : {0}' -f @{ none = 'no NAT (public address on this PC)'; cone = 'endpoint-independent ("cone") - good for games'; 'cone?' = 'probably endpoint-independent (only one STUN server answered from a different address)'; symmetric = 'SYMMETRIC - a new public port per server, peer-to-peer connections struggle'; blocked = 'UDP to STUN servers blocked (firewall?)'; unknown = 'unknown' }[$mapping])
    Write-NtToolLine $Sync ('UPnP on the router  : {0}' -f $(if ($upnp) { 'yes (consoles and games can open ports themselves)' } elseif ($IgdLocation -ne '') { 'found but not answering' } else { 'not found (off, or not scanned yet)' }))
    Write-NtToolLine $Sync ('Double NAT          : {0}' -f $(if ($double) { 'YES' } else { 'not detected' }))
    Write-NtToolLine $Sync ('Carrier-grade NAT   : {0}' -f $(if ($cgnat) { 'YES' } else { 'not detected' }))
    foreach ($n in $notes) { Write-NtToolLine $Sync ('  - ' + $n) }
    Write-NtToolLine $Sync ''

    $xbox = 'Moderate'
    $why = ''
    if ($mapping -eq 'none') { $xbox = 'Open'; $why = 'no NAT in the way' }
    elseif ($mapping -eq 'blocked') { $xbox = 'Strict (or unavailable)'; $why = 'UDP is blocked; multiplayer and party chat will fail' }
    elseif ($mapping -eq 'symmetric') { $xbox = 'Strict'; $why = 'symmetric NAT gives every server a different port' }
    elseif ($cgnat) { $xbox = 'Moderate to Strict'; $why = 'CGNAT: nobody can open ports for you; ask the ISP for a public IPv4 address' }
    elseif ($double -and $upnp) { $xbox = 'Moderate'; $why = 'double NAT: UPnP on your router cannot open the outer router' }
    elseif ($double) { $xbox = 'Strict'; $why = 'double NAT without UPnP' }
    elseif ($upnp) { $xbox = 'Open'; $why = 'cone NAT + UPnP on the router' }
    else { $xbox = 'Moderate'; $why = 'cone NAT but no UPnP: turn UPnP on in the router, or forward UDP 3074 to the console' }
    Write-NtToolLine $Sync ('LIKELY XBOX NAT TYPE: {0}   ({1})' -f $xbox.ToUpper(), $why)
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync 'Fixes, in order:'
    if ($double) { Write-NtToolLine $Sync '  1. Put the ISP modem/router in bridge mode, or put your router in its DMZ, so only one device does NAT.' }
    if ($cgnat) { Write-NtToolLine $Sync '  1. Ask the ISP for a public IPv4 address (many do it for free or a small fee; Telenor/Altibox/Telia have options).' }
    if (-not $upnp) { Write-NtToolLine $Sync '  - Enable UPnP in the router, or reserve the console''s IP and forward UDP 3074 (Xbox) / UDP 3478-3479 (PlayStation) to it.' }
    Write-NtToolLine $Sync '  - On the Xbox: Settings -> General -> Network settings -> Test NAT type shows the console''s own view.'
    Write-NtToolLine $Sync 'This PC sits behind the same router as the console, so the router-level results apply to it too; port forwards made for the console do not show up here.'
}

# ============================================================================ game server ping

$script:GameTargets = @(
    @('Xbox network (sign-in)', 'xsts.auth.xboxlive.com', 443),
    @('Xbox network (titles)', 'title.mgt.xboxlive.com', 443),
    @('PlayStation Network', 'auth.api.sonyentertainmentnetwork.com', 443),
    @('Steam', 'api.steampowered.com', 443),
    @('Epic Games', 'account-public-service-prod.ol.epicgames.com', 443),
    @('Battle.net (EU)', 'eu.battle.net', 443),
    @('Riot Games', 'auth.riotgames.com', 443),
    @('EA app', 'accounts.ea.com', 443),
    @('AWS Stockholm', 'dynamodb.eu-north-1.amazonaws.com', 443),
    @('AWS Frankfurt', 'dynamodb.eu-central-1.amazonaws.com', 443),
    @('AWS Ireland', 'dynamodb.eu-west-1.amazonaws.com', 443),
    @('AWS London', 'dynamodb.eu-west-2.amazonaws.com', 443),
    @('AWS Paris', 'dynamodb.eu-west-3.amazonaws.com', 443),
    @('AWS US East (Virginia)', 'dynamodb.us-east-1.amazonaws.com', 443),
    @('AWS US West (Oregon)', 'dynamodb.us-west-2.amazonaws.com', 443)
)

# TCP connect time (one round trip) to platform front doors and cloud regions where game servers run.
function Invoke-NtToolGamePing {
    [CmdletBinding()]
    param($Sync, [int]$Rounds = 8, [string]$Extra = '')
    $targets = New-Object System.Collections.ArrayList
    foreach ($t in $script:GameTargets) { [void]$targets.Add(@{ Label = $t[0]; Host = $t[1]; Port = [int]$t[2]; Ip = $null; Ms = (New-Object System.Collections.ArrayList); Fail = 0 }) }
    foreach ($x in @($Extra -split '[,;\s]+' | Where-Object { $_ -ne '' })) {
        $h = $x; $pt = 443
        if ($x -match '^(.+):(\d+)$') { $h = $Matches[1]; $pt = [int]$Matches[2] }
        [void]$targets.Add(@{ Label = ('custom ' + $h); Host = $h; Port = $pt; Ip = $null; Ms = (New-Object System.Collections.ArrayList); Fail = 0 })
    }
    Write-NtToolLine $Sync ('Resolving {0} targets...' -f $targets.Count)
    foreach ($t in $targets) {
        try { $t.Ip = @([System.Net.Dns]::GetHostAddresses($t.Host) | Where-Object { [string]$_.AddressFamily -eq 'InterNetwork' })[0] } catch { $t.Ip = $null }
    }
    Write-NtToolLine $Sync ('Measuring ({0} TCP handshakes each)...' -f $Rounds)
    for ($round = 0; $round -lt $Rounds -and -not $Sync.Cancel; $round++) {
        $pending = New-Object System.Collections.ArrayList
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        foreach ($t in $targets) {
            if ($null -eq $t.Ip) { continue }
            $c = New-Object System.Net.Sockets.TcpClient
            try { [void]$pending.Add(@{ T = $t; C = $c; Task = $c.ConnectAsync($t.Ip, $t.Port); Done = $false }) } catch { $t.Fail++; $c.Close() }
        }
        while ($sw.ElapsedMilliseconds -lt 2000 -and @($pending | Where-Object { -not $_.Done }).Count -gt 0) {
            foreach ($p in $pending) {
                if ($p.Done -or -not $p.Task.IsCompleted) { continue }
                $p.Done = $true
                if ([string]$p.Task.Status -eq 'RanToCompletion') { [void]$p.T.Ms.Add([int]$sw.ElapsedMilliseconds) } else { $p.T.Fail++ }
            }
            Start-Sleep -Milliseconds 2
        }
        foreach ($p in $pending) { if (-not $p.Done) { $p.T.Fail++ }; try { $p.C.Close() } catch { } }
        Start-Sleep -Milliseconds 150
    }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync ('{0,-26} {1,-46} {2,7} {3,6} {4,7} {5,5}  {6}' -f 'TARGET', 'HOST', 'MEDIAN', 'MIN', 'JITTER', 'FAIL', 'FOR GAMING')
    $rows = foreach ($t in $targets) {
        $v = @($t.Ms | Sort-Object)
        $med = -1; $min = -1; $jit = -1
        if ($v.Count -gt 0) {
            $med = [int]$v[[int][Math]::Floor($v.Count / 2)]
            $min = [int]$v[0]
            $d = 0.0
            for ($i = 1; $i -lt $t.Ms.Count; $i++) { $d += [Math]::Abs([int]$t.Ms[$i] - [int]$t.Ms[$i - 1]) }
            if ($t.Ms.Count -gt 1) { $jit = [Math]::Round($d / ($t.Ms.Count - 1), 1) }
        }
        [pscustomobject]@{ T = $t; Med = $med; Min = $min; Jit = $jit }
    }
    foreach ($r in @($rows | Sort-Object @{ Expression = { if ($_.Med -lt 0) { 99999 } else { $_.Med } } })) {
        $t = $r.T
        $verdict = 'no answer'
        if ($null -eq $t.Ip) { $verdict = 'name not found' }
        elseif ($r.Med -ge 0) {
            if ($r.Med -lt 30) { $verdict = 'excellent' } elseif ($r.Med -lt 60) { $verdict = 'good' } elseif ($r.Med -lt 100) { $verdict = 'playable' } else { $verdict = 'laggy' }
            if ($r.Jit -ge 15) { $verdict += ', unstable' }
        }
        $med = '-'; if ($r.Med -ge 0) { $med = ('{0} ms' -f $r.Med) }
        $min = '-'; if ($r.Min -ge 0) { $min = [string]$r.Min }
        $jit = '-'; if ($r.Jit -ge 0) { $jit = [string]$r.Jit }
        $hostTxt = [string]$t.Host
        if ($hostTxt.Length -gt 46) { $hostTxt = $hostTxt.Substring(0, 45) + '~' }
        Write-NtToolLine $Sync ('{0,-26} {1,-46} {2,7} {3,6} {4,7} {5,5}  {6}' -f $t.Label, $hostTxt, $med, $min, $jit, $t.Fail, $verdict)
    }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync 'Platform rows are the services'' front doors (sign-in, store); the AWS region rows show how far the data centres are where many game servers run.'
    Write-NtToolLine $Sync 'Measured as TCP handshake time (one round trip), which works even where ping is blocked. Add your own servers as host:port in the box.'
}

# ============================================================================ VPN leak test

function Get-NtHttpText {
    param([string]$Url, [int]$TimeoutMs = 6000)
    try {
        $req = [System.Net.HttpWebRequest]::Create($Url)
        $req.Timeout = $TimeoutMs
        $req.ReadWriteTimeout = $TimeoutMs
        $req.UserAgent = 'Mozilla/5.0 NetworkTool'
        $resp = $req.GetResponse()
        try { ((New-Object System.IO.StreamReader($resp.GetResponseStream())).ReadToEnd()).Trim() } finally { $resp.Close() }
    } catch { '' }
}

# Is traffic really going through the VPN? Compares the internet-facing IPv4 / IPv6 addresses and
# the DNS resolvers that answer for you with your own ISP (taken from the router over UPnP).
function Invoke-NtToolVpnLeak {
    [CmdletBinding()]
    param($Sync, [string]$IgdLocation = '')
    Write-NtToolLine $Sync 'VPN LEAK TEST'
    Write-NtToolLine $Sync ''
    # 1. VPN adapters and the default route
    $vpnRx = '(?i)tap-|wintun|wireguard|openvpn|vpn|nordlynx|pangp|anyconnect|fortinet|forticlient|tailscale|zerotier|proton|mullvad|expressvpn|surfshark|cisco|juniper|sonicwall|ppp|ikev2|l2tp|sstp'
    $vpns = @()
    try {
        foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
            if ([string]$nic.OperationalStatus -ne 'Up') { continue }
            $t = [string]$nic.NetworkInterfaceType
            if ($t -eq 'Ppp' -or ([string]$nic.Description -match $vpnRx -or [string]$nic.Name -match $vpnRx) -and $t -ne 'Loopback') { $vpns += ('{0} ({1})' -f $nic.Name, $nic.Description) }
        }
    } catch { }
    $route = ''
    try {
        $r = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop | Sort-Object { [int]$_.RouteMetric + [int]$_.InterfaceMetric })[0]
        if ($null -ne $r) { $route = [string]$r.InterfaceAlias }
    } catch { }
    if ($vpns.Count -gt 0) { foreach ($v in $vpns) { Write-NtToolLine $Sync ('VPN adapter up : {0}' -f $v) } }
    else { Write-NtToolLine $Sync 'VPN adapter up : none found (results below describe your normal connection)' }
    if ($route -ne '') { Write-NtToolLine $Sync ('Default route  : via "{0}"' -f $route) }
    Write-NtToolLine $Sync ''

    # 2. home ISP (router WAN address, always outside the VPN)
    $homeIp = ''
    if ($IgdLocation -ne '') {
        try { $ext = Invoke-NtUpnpAction -Location $IgdLocation -ServicePattern 'WAN(IP|PPP)Connection:\d' -Action 'GetExternalIPAddress'; if ($null -ne $ext) { $homeIp = [string]$ext['NewExternalIPAddress'] } } catch { }
    }
    # 3. exits and resolvers
    Write-NtToolLine $Sync 'Asking public services which addresses they see...'
    $v4 = Get-NtHttpText 'https://api.ipify.org'
    $v6 = Get-NtHttpText 'https://api6.ipify.org'
    if ($v6 -notmatch ':') { $v6 = '' }
    if ($v4 -notmatch '^\d+\.\d+\.\d+\.\d+$') { $v4 = '' }
    $resolvers = New-Object System.Collections.ArrayList
    foreach ($q in @(@('whoami.akamai.net', 'A'), @('whoami.akamai.net', 'AAAA'), @('o-o.myaddr.l.google.com', 'TXT'))) {
        try {
            foreach ($a in @(Resolve-DnsName -Name $q[0] -Type $q[1] -ErrorAction Stop)) {
                $ip = ''
                if ($q[1] -eq 'TXT' -and $null -ne $a.Strings) { $ip = (@($a.Strings) -join '').Trim() }
                elseif ($null -ne $a.PSObject.Properties['IPAddress']) { $ip = [string]$a.IPAddress }
                if ($ip -match '^[0-9a-fA-F:.]+$' -and $ip -match '[.:]' -and -not $resolvers.Contains($ip)) { [void]$resolvers.Add($ip) }
            }
        } catch { }
    }
    $all = @(@($homeIp, $v4, $v6) + @($resolvers) | Where-Object { $_ -ne '' -and -not (Test-NtPrivateAddr $_) } | Select-Object -Unique)
    $asn = Get-NtBulkAsn -IPs $all
    $who = { param($ip) if ($ip -eq '') { return '-' }; if ($asn.ContainsKey($ip)) { $a = $asn[$ip]; return ('{0}  ({1} {2}, {3})' -f $ip, $a.Asn, $a.Org, $a.Cc) }; $ip }
    $asOf = { param($ip) if ($ip -ne '' -and $asn.ContainsKey($ip)) { [string]$asn[$ip].Asn } else { '' } }
    $homeAs = & $asOf $homeIp
    $v4As = & $asOf $v4
    $v6As = & $asOf $v6
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync ('Your ISP (router WAN) : {0}' -f $(if ($homeIp -ne '') { & $who $homeIp } else { 'unknown (router UPnP not available)' }))
    Write-NtToolLine $Sync ('Internet sees IPv4    : {0}' -f $(if ($v4 -ne '') { & $who $v4 } else { 'no answer' }))
    Write-NtToolLine $Sync ('Internet sees IPv6    : {0}' -f $(if ($v6 -ne '') { & $who $v6 } else { 'none (no IPv6 route out - cannot leak)' }))
    foreach ($r in $resolvers) { Write-NtToolLine $Sync ('DNS resolver used     : {0}' -f (& $who $r)) }
    if ($resolvers.Count -eq 0) { Write-NtToolLine $Sync 'DNS resolver used     : could not be determined' }
    Write-NtToolLine $Sync ''

    $publicDns = @('AS13335', 'AS15169', 'AS19281', 'AS36692', 'AS42', 'AS16509')     # Cloudflare, Google, Quad9, OpenDNS, PCH, AWS
    $issues = New-Object System.Collections.ArrayList
    if ($vpns.Count -gt 0) {
        if ($homeAs -ne '' -and $v4As -eq $homeAs) { [void]$issues.Add('IPv4 traffic leaves through your own ISP, not the VPN (VPN not connected, or split tunnelling).') }
        if ($v6 -ne '' -and (($homeAs -ne '' -and $v6As -eq $homeAs) -or ($v4As -ne '' -and $v6As -ne '' -and $v6As -ne $v4As))) { [void]$issues.Add('IPv6 LEAK: IPv6 traffic bypasses the VPN. Turn on the VPN''s IPv6 leak protection, or disable IPv6 on the adapter.') }
        foreach ($r in $resolvers) {
            $ra = & $asOf $r
            if ($ra -eq '') { continue }
            if ($homeAs -ne '' -and $ra -eq $homeAs) { [void]$issues.Add(('DNS LEAK: lookups go to your ISP''s resolver {0}. Turn on the VPN''s DNS leak protection / "use VPN DNS".' -f $r)) }
            elseif ($homeAs -eq '' -and $v4As -ne '' -and $ra -ne $v4As -and $publicDns -notcontains $ra) { [void]$issues.Add(('Possible DNS leak: resolver {0} belongs to {1}, neither the VPN exit nor a public DNS service.' -f $r, $ra)) }
        }
        if ($issues.Count -eq 0) { Write-NtToolLine $Sync 'RESULT: NO LEAKS FOUND. Web traffic, IPv6 and DNS all leave through the VPN (or a public DNS reached through it).' }
        else {
            Write-NtToolLine $Sync ('RESULT: {0} PROBLEM(S)' -f $issues.Count)
            foreach ($i in $issues) { Write-NtToolLine $Sync ('  ! ' + $i) }
        }
    } else {
        Write-NtToolLine $Sync 'RESULT: no VPN is active, so there is nothing to leak. Connect your VPN and run the test again.'
        if ($homeAs -ne '' -and $v4As -ne '' -and $v4As -ne $homeAs) { Write-NtToolLine $Sync ('  Note: the internet sees {0}, not your ISP - a VPN or proxy outside this PC (router VPN?) may be in use.' -f $v4As) }
    }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync 'Browser-only leaks (WebRTC) are not covered: test those in the browser itself.'
}

# ============================================================================ router info

function Invoke-NtToolRouterInfo {
    [CmdletBinding()]
    param($Sync, [string]$IgdLocation = '', [string]$Gateway = '', [string]$GwMac = '', [string]$GwVendor = '')
    Write-NtToolLine $Sync 'ROUTER INFO'
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync ('Address        : {0}' -f $(if ($Gateway) { $Gateway } else { 'unknown (no gateway)' }))
    if ($GwMac) { Write-NtToolLine $Sync ('MAC / maker    : {0}  {1}' -f $GwMac, $GwVendor) }
    $admin = ''
    if ($IgdLocation -ne '' -and -not (Test-NtWebUrl $IgdLocation -LanOnly)) { Write-NtToolLine $Sync ('UPnP           : ignored an unexpected description address ({0})' -f $IgdLocation); $IgdLocation = '' }
    if ($IgdLocation -ne '') {
        try {
            $wc = New-Object System.Net.WebClient
            $xmlText = $wc.DownloadString($IgdLocation)
            $wc.Dispose()
            $x = ConvertTo-NtXml $xmlText
            if ($null -eq $x) { throw 'the description contains a DTD - not read' }
            $d = $x.root.device
            $base = New-Object System.Uri($IgdLocation)
            foreach ($f in @(@('Name', 'friendlyName'), @('Maker', 'manufacturer'), @('Model', 'modelName'), @('Model number', 'modelNumber'), @('Description', 'modelDescription'), @('Serial', 'serialNumber'))) {
                $v = [string]$d.($f[1])
                if ($v -ne '') { Write-NtToolLine $Sync ('{0,-15}: {1}' -f $f[0], $v) }
            }
            if ([string]$x.root.SelectSingleNode('//*[local-name()="softwareVersion"]').InnerText -ne '') { Write-NtToolLine $Sync ('Firmware       : {0}' -f $x.root.SelectSingleNode('//*[local-name()="softwareVersion"]').InnerText) }
            $pres = [string]$d.presentationURL
            if ($pres -ne '') { try { $admin = (New-Object System.Uri($base, $pres)).ToString() } catch { $admin = $pres } }
            # a "presentation URL" comes from the device: only a normal web page on the local network
            if ($admin -ne '' -and -not (Test-NtWebUrl $admin -LanOnly)) { Write-NtToolLine $Sync ('Admin page     : ignored an unsafe address from the device: {0}' -f $admin); $admin = '' }
            $svcs = @($x.SelectNodes('//*[local-name()="serviceType"]') | ForEach-Object { ($_.InnerText -replace '^urn:schemas-upnp-org:service:', '') })
            if ($svcs.Count -gt 0) { Write-NtToolLine $Sync ('UPnP services  : {0}' -f ($svcs -join ', ')) }
        } catch { Write-NtToolLine $Sync ('(UPnP description could not be read: {0})' -f $_.Exception.Message) }
        Write-NtToolLine $Sync ''
        $call = { param($act) try { Invoke-NtUpnpAction -Location $IgdLocation -ServicePattern 'WAN(IP|PPP)Connection:\d' -Action $act } catch { $null } }
        $ext = & $call 'GetExternalIPAddress'
        if ($null -ne $ext) { Write-NtToolLine $Sync ('Internet IP    : {0}' -f $ext['NewExternalIPAddress']) }
        $st = & $call 'GetStatusInfo'
        if ($null -ne $st) {
            $up = [long]0; [void][long]::TryParse([string]$st['NewUptime'], [ref]$up)
            $ts = [TimeSpan]::FromSeconds($up)
            Write-NtToolLine $Sync ('Connection     : {0}, up {1} d {2} h {3} min{4}' -f $st['NewConnectionStatus'], [int]$ts.TotalDays, $ts.Hours, $ts.Minutes, $(if ([string]$st['NewLastConnectionError'] -notin '', 'ERROR_NONE') { ', last error ' + $st['NewLastConnectionError'] } else { '' }))
        }
        $nat = & $call 'GetNATRSIPStatus'
        if ($null -ne $nat) { Write-NtToolLine $Sync ('NAT enabled    : {0}' -f $(if ([string]$nat['NewNATEnabled'] -eq '1') { 'yes' } else { 'no' })) }
        $ct = & $call 'GetConnectionTypeInfo'
        if ($null -ne $ct) { Write-NtToolLine $Sync ('Connection type: {0}' -f $ct['NewConnectionType']) }
        try {
            $lp = Invoke-NtUpnpAction -Location $IgdLocation -ServicePattern 'WANCommonInterfaceConfig:\d' -Action 'GetCommonLinkProperties'
            if ($null -ne $lp) {
                $dn = [double]0; $upr = [double]0
                [void][double]::TryParse([string]$lp['NewLayer1DownstreamMaxBitRate'], [ref]$dn)
                [void][double]::TryParse([string]$lp['NewLayer1UpstreamMaxBitRate'], [ref]$upr)
                Write-NtToolLine $Sync ('WAN link       : {0}, {1}, max {2:N0} / {3:N0} Mbit/s' -f $lp['NewWANAccessType'], $lp['NewPhysicalLinkStatus'], ($dn / 1e6), ($upr / 1e6))
            }
            $rx = Invoke-NtUpnpAction -Location $IgdLocation -ServicePattern 'WANCommonInterfaceConfig:\d' -Action 'GetTotalBytesReceived'
            $tx = Invoke-NtUpnpAction -Location $IgdLocation -ServicePattern 'WANCommonInterfaceConfig:\d' -Action 'GetTotalBytesSent'
            if ($null -ne $rx -and $null -ne $tx) {
                $r = [double]0; $t = [double]0
                [void][double]::TryParse([string]$rx['NewTotalBytesReceived'], [ref]$r); [void][double]::TryParse([string]$tx['NewTotalBytesSent'], [ref]$t)
                Write-NtToolLine $Sync ('WAN traffic    : {0:N1} GB down, {1:N1} GB up (since the router counter reset; 32-bit counters wrap at 4 GB on many routers)' -f ($r / 1GB), ($t / 1GB))
            }
        } catch { }
        try {
            $pm = Get-NtUpnpPortMaps -Location $IgdLocation
            if ($pm.Found) {
                Write-NtToolLine $Sync ('Port forwards  : {0} opened via UPnP' -f @($pm.Maps).Count)
                foreach ($mp in @($pm.Maps)) { Write-NtToolLine $Sync ('                 {0} {1} -> {2}:{3}  {4}' -f $mp.Protocol, $mp.External, $mp.Client, $mp.Internal, $mp.Description) }
            }
        } catch { }
    } else {
        Write-NtToolLine $Sync 'UPnP           : not found (off on the router, or the port / UPnP scan has not run yet)'
    }
    # admin page
    Write-NtToolLine $Sync ''
    if ($Gateway) {
        foreach ($u in @(('https://{0}/' -f $Gateway), ('http://{0}/' -f $Gateway))) {
            try {
                $req = [System.Net.HttpWebRequest]::Create($u)
                $req.Timeout = 3000
                $req.AllowAutoRedirect = $false
                $req.Method = 'GET'
                # routers use self-signed certificates: accepted for THIS request only (it just checks
                # that a page answers), never for the whole program
                $req.ServerCertificateValidationCallback = { $true }
                $resp = $null
                try { $resp = $req.GetResponse() } catch [System.Net.WebException] { $resp = $_.Exception.Response }
                if ($null -ne $resp) {
                    $srv = [string]$resp.Headers['Server']
                    Write-NtToolLine $Sync ('Admin page     : {0}  (HTTP {1}{2})' -f $u, [int]$resp.StatusCode, $(if ($srv) { ', server ' + $srv } else { '' }))
                    $resp.Close()
                    if ($admin -eq '') { $admin = $u }
                }
            } catch { }
        }
    }
    if ($admin -ne '') { Write-NtToolLine $Sync ('Open it with the button above: {0}' -f $admin); $Sync.AdminUrl = $admin }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync 'Tips: keep the firmware updated (check the maker''s site for your model), change the default admin password, and turn off remote administration and WPS if you do not use them.'
}

Export-ModuleMember -Function Invoke-NtToolCommand, Write-NtToolLine, New-NtToolSync, Send-NtWakeOnLan, Get-NtSubnetInfo, ConvertTo-NtPortList, Get-NtServiceBanner,
    Invoke-NtToolPortScan, Invoke-NtToolDns, Invoke-NtToolWhois, Invoke-NtToolPerfServer, Invoke-NtToolPerfClient, Invoke-NtToolWalk,
    Test-NtIsAdmin, Invoke-NtToolCapture, Get-NtBulkAsn, Test-NtPrivateAddr, Invoke-NtToolConnections, Invoke-NtToolListening, Invoke-NtToolFix, Invoke-NtStun, Invoke-NtToolNat, Invoke-NtToolGamePing, Get-NtHttpText, Invoke-NtToolVpnLeak, Invoke-NtToolRouterInfo
