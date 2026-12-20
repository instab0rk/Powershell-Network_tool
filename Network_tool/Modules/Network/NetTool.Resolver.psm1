# NetTool.Resolver
# Device name resolution. Four methods run in parallel per device and the first usable answer wins:
#   1. PTR query sent straight to the router / DNS servers (routers know DHCP host names)
#   2. system DNS
#   3. mDNS (unicast query to port 5353; Apple, printers, Chromecast, many IoT devices)
#   4. NetBIOS node status (UDP 137; Windows and Samba hosts)
# Invoke-NtResolve runs in a background runspace and writes results into the shared cache.
# ASCII only.

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Models.psm1') -DisableNameChecking

$script:ResolverModules = @(
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1'),
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Models.psm1'),
    (Join-Path $PSScriptRoot 'NetTool.Resolver.psm1')
)

# ---------------------------------------------------------------------------- packet builders

# Returns a byte[]. Call it with plain assignment ($q = New-NtDnsPtrQuery ...), not inside @( ).
function New-NtDnsPtrQuery {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$IP, [bool]$RecursionDesired = $true)
    $o = $IP.Split('.')
    $name = '{0}.{1}.{2}.{3}.in-addr.arpa' -f $o[3], $o[2], $o[1], $o[0]
    $flag = 0
    if ($RecursionDesired) { $flag = 1 }
    $b = New-Object 'System.Collections.Generic.List[byte]'
    $b.AddRange([byte[]]@(0x12, 0x34, $flag, 0, 0, 1, 0, 0, 0, 0, 0, 0))
    foreach ($label in $name.Split('.')) {
        $b.Add([byte]$label.Length)
        $b.AddRange([System.Text.Encoding]::ASCII.GetBytes($label))
    }
    $b.Add(0)
    $b.AddRange([byte[]]@(0, 12, 0, 1))
    , $b.ToArray()
}

# NetBIOS node-status request. Returns a byte[].
function New-NtNbStatQuery {
    [CmdletBinding()]
    param()
    $head = [byte[]]@(0x13, 0x37, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0x20)
    $name = [System.Text.Encoding]::ASCII.GetBytes('CK' + ('A' * 30))
    $tail = [byte[]]@(0, 0, 0x21, 0, 1)
    $all = New-Object 'System.Collections.Generic.List[byte]'
    $all.AddRange($head)
    $all.AddRange($name)
    $all.AddRange($tail)
    , $all.ToArray()
}

# ---------------------------------------------------------------------------- packet parsers

# Reads a (possibly compressed) DNS name at offset $Offset. Returns @{ Name; Next }, Next = -1 on failure.
function Read-NtDnsName {
    [CmdletBinding()]
    param([byte[]]$Bytes, [int]$Offset)
    $labels = New-Object System.Collections.ArrayList
    $next = -1
    $jumps = 0
    $o = $Offset
    while ($o -ge 0 -and $o -lt $Bytes.Length) {
        $len = [int]$Bytes[$o]
        if ($len -eq 0) {
            if ($next -lt 0) { $next = $o + 1 }
            break
        }
        if (($len -band 0xC0) -eq 0xC0) {
            if (($o + 1) -ge $Bytes.Length) { return @{ Name = ''; Next = -1 } }
            if ($next -lt 0) { $next = $o + 2 }
            $o = (($len -band 0x3F) -shl 8) -bor [int]$Bytes[$o + 1]
            $jumps++
            if ($jumps -gt 10) { return @{ Name = ''; Next = -1 } }
            continue
        }
        if (($o + 1 + $len) -gt $Bytes.Length) { return @{ Name = ''; Next = -1 } }
        [void]$labels.Add([System.Text.Encoding]::UTF8.GetString($Bytes, $o + 1, $len))
        $o += $len + 1
    }
    @{ Name = ($labels.ToArray() -join '.'); Next = $next }
}

# First PTR answer in a DNS/mDNS response, or '' when there is none.
function ConvertFrom-NtPtrResponse {
    [CmdletBinding()]
    param([byte[]]$Bytes)
    try {
        if ($null -eq $Bytes -or $Bytes.Length -lt 12) { return '' }
        $qd = ([int]$Bytes[4] -shl 8) + [int]$Bytes[5]
        $an = ([int]$Bytes[6] -shl 8) + [int]$Bytes[7]
        if ($an -eq 0) { return '' }
        $o = 12
        for ($i = 0; $i -lt $qd; $i++) {
            $r = Read-NtDnsName -Bytes $Bytes -Offset $o
            if ($r.Next -lt 0) { return '' }
            $o = $r.Next + 4
        }
        for ($i = 0; $i -lt $an; $i++) {
            $r = Read-NtDnsName -Bytes $Bytes -Offset $o
            if ($r.Next -lt 0) { return '' }
            $o = $r.Next
            if (($o + 10) -gt $Bytes.Length) { return '' }
            $type  = ([int]$Bytes[$o] -shl 8) + [int]$Bytes[$o + 1]
            $rdlen = ([int]$Bytes[$o + 8] -shl 8) + [int]$Bytes[$o + 9]
            $o += 10
            if ($type -eq 12) {
                $n = Read-NtDnsName -Bytes $Bytes -Offset $o
                return [string]$n.Name
            }
            $o += $rdlen
        }
    } catch { }
    ''
}

# Computer name from a NetBIOS node-status response, or '' when there is none.
function ConvertFrom-NtNbStatResponse {
    [CmdletBinding()]
    param([byte[]]$Bytes)
    try {
        if ($null -eq $Bytes -or $Bytes.Length -lt 60) { return '' }
        $o = 12
        if (([int]$Bytes[$o] -band 0xC0) -eq 0xC0) {
            $o += 2
        } else {
            while ($o -lt $Bytes.Length -and $Bytes[$o] -ne 0) { $o += [int]$Bytes[$o] + 1 }
            $o++
        }
        $o += 10
        if ($o -ge $Bytes.Length) { return '' }
        $count = [int]$Bytes[$o]
        $o++
        $fallback = ''
        for ($i = 0; $i -lt $count; $i++) {
            $p = $o + 18 * $i
            if (($p + 18) -gt $Bytes.Length) { break }
            $suffix = [int]$Bytes[$p + 15]
            $flags  = ([int]$Bytes[$p + 16] -shl 8) -bor [int]$Bytes[$p + 17]
            if (($flags -band 0x8000) -ne 0) { continue }   # group name
            $nm = ([System.Text.Encoding]::ASCII.GetString($Bytes, $p, 15)).Trim()
            if ($suffix -eq 0) { return $nm }
            if ($fallback -eq '' -and $suffix -eq 0x20) { $fallback = $nm }
        }
        return $fallback
    } catch { }
    ''
}

# ---------------------------------------------------------------------------- worker entry point

# Items: array of @{ IP = '...'; Key = 'ip|mac' }. Results go into $Cache[Key] as name entries.
function Invoke-NtResolve {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Items,
        [string[]]$Servers = @(),
        [Parameter(Mandatory)]$Cache,
        $Sync = $null,
        [int]$TimeoutSec = 6
    )

    $nbPkt = New-NtNbStatQuery
    $dnsServers = @($Servers | Where-Object { Test-NtIPv4 $_ } | Select-Object -Unique)
    $work = @{}

    # fire every probe for every device at once
    foreach ($it in $Items) {
        $ip  = [string](Get-NtProp $it 'IP' '')
        $key = [string](Get-NtProp $it 'Key' '')
        if (-not (Test-NtIPv4 $ip) -or $key -eq '') { continue }
        $probes = New-Object System.Collections.ArrayList

        $q = New-NtDnsPtrQuery -IP $ip -RecursionDesired $true
        foreach ($srv in $dnsServers) {
            try {
                $u = New-Object System.Net.Sockets.UdpClient
                [void]$u.Send($q, $q.Length, $srv, 53)
                [void]$probes.Add(@{ Kind = 'dns'; Client = $u; Task = $u.ReceiveAsync(); Done = $false })
            } catch { }
        }
        try {
            [void]$probes.Add(@{ Kind = 'sys'; Client = $null; Task = [System.Net.Dns]::GetHostEntryAsync($ip); Done = $false })
        } catch { }
        try {
            $qm = New-NtDnsPtrQuery -IP $ip -RecursionDesired $false
            $u = New-Object System.Net.Sockets.UdpClient
            [void]$u.Send($qm, $qm.Length, $ip, 5353)
            [void]$probes.Add(@{ Kind = 'mdns'; Client = $u; Task = $u.ReceiveAsync(); Done = $false })
        } catch { }
        try {
            $u = New-Object System.Net.Sockets.UdpClient
            [void]$u.Send($nbPkt, $nbPkt.Length, $ip, 137)
            [void]$probes.Add(@{ Kind = 'nb'; Client = $u; Task = $u.ReceiveAsync(); Done = $false })
        } catch { }

        $work[$ip] = @{ Key = $key; Probes = $probes }
    }

    function Complete-OneDevice {
        param([string]$Ip, [string]$Name, [string]$Method, [string]$Others = '')
        $w = $work[$Ip]
        $prev = $null
        if ($Cache.ContainsKey($w.Key)) { $prev = $Cache[$w.Key] }
        $tried = ConvertTo-NtInt (Get-NtProp $prev 'Tried' 0) 0
        if ($Name) {
            $Cache[$w.Key] = New-NtNameEntry -Name $Name.TrimEnd('.') -Method $Method -Tried $tried -Others $Others
        } else {
            $Cache[$w.Key] = New-NtNameEntry -Name '' -Method 'none' -Tried ($tried + 1)
        }
        foreach ($p in $w.Probes) { try { if ($null -ne $p.Client) { $p.Client.Close() } } catch { } }
        $work.Remove($Ip)
        if ($null -ne $Sync) { $Sync.CacheVer = [int]$Sync.CacheVer + 1 }
    }

    # Collect answers as they arrive. A name the device gives itself (mDNS, NetBIOS) wins at once;
    # names from DNS (router / system) can be stale - e.g. an old DHCP lease of another device that
    # had the same IP - so after the first DNS answer we wait up to 1.5 s for the device's own answer.
    $labels = @{ dns = 'Router/DNS server'; sys = 'System DNS'; mdns = 'mDNS'; nb = 'NetBIOS' }
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSec)
    while ($work.Count -gt 0 -and [DateTime]::UtcNow -lt $deadline) {
        foreach ($ip in @($work.Keys)) {
            $w = $work[$ip]
            if (-not $w.ContainsKey('Answers')) { $w.Answers = @{}; $w.First = $null }
            $open = 0
            foreach ($p in $w.Probes) {
                if ($p.Done) { continue }
                $status = [string]$p.Task.Status
                if ($status -eq 'RanToCompletion') {
                    $p.Done = $true
                    $n = ''
                    switch ($p.Kind) {
                        'dns'  { $n = ConvertFrom-NtPtrResponse -Bytes $p.Task.Result.Buffer }
                        'sys'  { $hn = [string]$p.Task.Result.HostName; if ($hn -and $hn -ne $ip) { $n = $hn } }
                        'mdns' { $n = ConvertFrom-NtPtrResponse -Bytes $p.Task.Result.Buffer }
                        'nb'   { $n = ConvertFrom-NtNbStatResponse -Bytes $p.Task.Result.Buffer }
                    }
                    if ($n) {
                        if (-not $w.Answers.ContainsKey($p.Kind)) { $w.Answers[$p.Kind] = ([string]$n).TrimEnd('.') }
                        if ($null -eq $w.First) { $w.First = [DateTime]::UtcNow }
                    }
                } elseif ($status -eq 'Faulted' -or $status -eq 'Canceled') {
                    $p.Done = $true
                } else {
                    $open++
                }
            }
            $own = ($w.Answers.ContainsKey('mdns') -or $w.Answers.ContainsKey('nb'))
            $grace = ($null -ne $w.First -and ([DateTime]::UtcNow - [DateTime]$w.First).TotalMilliseconds -ge 1500)
            if ($own -or $open -eq 0 -or $grace) {
                $pick = ''
                foreach ($k in 'mdns', 'nb', 'dns', 'sys') { if ($w.Answers.ContainsKey($k)) { $pick = $k; break } }
                if ($pick -eq '') {
                    if ($open -eq 0) { Complete-OneDevice -Ip $ip -Name '' -Method '' }
                    continue
                }
                $alsoSeen = @($w.Answers.Keys | Where-Object { $_ -ne $pick -and [string]$w.Answers[$_] -ne [string]$w.Answers[$pick] } | ForEach-Object { '{0}: {1}' -f $labels[$_], $w.Answers[$_] }) -join '; '
                Complete-OneDevice -Ip $ip -Name ([string]$w.Answers[$pick]) -Method ([string]$labels[$pick]) -Others $alsoSeen
            }
        }
        Start-Sleep -Milliseconds 60
    }
    foreach ($ip in @($work.Keys)) { Complete-OneDevice -Ip $ip -Name '' -Method '' }
    $true
}

# ---------------------------------------------------------------------------- GUI side

# Decides which devices still need a name, marks them "pending" and starts the worker.
# Returns a worker object, or $null when there is nothing to do.
function Start-NtResolveJob {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Runspace)
    if (-not $State.HasData) { return $null }
    $nowU = [DateTime]::UtcNow
    $items = New-Object System.Collections.ArrayList

    foreach ($s in @($State.Topology.Subnets)) {
        $devices = @($s.Hosts) + $s.Hub
        foreach ($d in $devices) {
            if ($d.Role -eq 'This PC') { continue }
            $key = [string]$d.Key
            $entry = $null
            if ($State.Cache.ContainsKey($key)) { $entry = $State.Cache[$key] }

            $need = $false
            $tried = 0
            if ($null -eq $entry) {
                $need = $true
            } else {
                $method = [string](Get-NtProp $entry 'Method' '')
                $tried  = ConvertTo-NtInt (Get-NtProp $entry 'Tried' 0) 0
                $last   = [DateTime](Get-NtProp $entry 'Last' $nowU)
                $wait   = 15 * [Math]::Max(1, $tried)
                if ($method -eq 'none' -and $tried -lt 8 -and (($nowU - $last).TotalSeconds -gt $wait)) { $need = $true }
            }
            if ($need) {
                $State.Cache[$key] = New-NtNameEntry -Method 'pending' -Tried $tried
                [void]$items.Add(@{ IP = [string]$d.IP; Key = $key })
            }
        }
    }
    if ($items.Count -eq 0) { return $null }

    $State.Sync.CacheVer = [int]$State.Sync.CacheVer + 1   # shows "resolving..." right away
    Start-NtWorker -Runspace $Runspace -Modules $script:ResolverModules -Command 'Invoke-NtResolve' `
        -Arguments @{ Items = $items.ToArray(); Servers = [string[]]@($State.DnsServers); Cache = $State.Cache; Sync = $State.Sync }
}

# Anything still "pending" after the worker ended (timeout, crash) becomes "none" so it can be retried.
function Complete-NtResolveJob {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Worker)
    [void](Complete-NtWorker $Worker)
    foreach ($k in @($State.Cache.Keys)) {
        $e = $State.Cache[$k]
        if ((Get-NtProp $e 'Method' '') -eq 'pending') {
            $tried = ConvertTo-NtInt (Get-NtProp $e 'Tried' 0) 0
            $State.Cache[$k] = New-NtNameEntry -Name '' -Method 'none' -Tried ($tried + 1)
        }
    }
    $State.Sync.CacheVer = [int]$State.Sync.CacheVer + 1
}

# Makes every unresolved device eligible for an immediate retry (used by "Scan now").
function Reset-NtNameRetry {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    foreach ($k in @($State.Cache.Keys)) {
        $e = $State.Cache[$k]
        if ((Get-NtProp $e 'Method' '') -eq 'none') {
            $e.Last = [DateTime]::UtcNow.AddMinutes(-10)
        }
    }
}

Export-ModuleMember -Function New-NtDnsPtrQuery, New-NtNbStatQuery, Read-NtDnsName, ConvertFrom-NtPtrResponse,
    ConvertFrom-NtNbStatResponse, Invoke-NtResolve, Start-NtResolveJob, Complete-NtResolveJob, Reset-NtNameRetry
