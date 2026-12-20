# NetTool.Discovery
# Finds what is on the network: adapters, ping sweep, ARP table, public IP.
# Invoke-NtDiscovery runs inside a background runspace; Merge-NtDiscoveryResult runs in the GUI.
# ASCII only.

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Models.psm1') -DisableNameChecking

$script:DiscoveryModules = @(
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1'),
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Models.psm1'),
    (Join-Path $PSScriptRoot 'NetTool.Discovery.psm1')
)

# ---------------------------------------------------------------------------- adapters

# One object per active IPv4 adapter. Emits items (wrap the call in @( ) ).
function Get-NtAdapters {
    [CmdletBinding()]
    param()
    $list = New-Object System.Collections.ArrayList
    $nics = @()
    try {
        $nics = @([System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces())
    } catch {
        Write-NtLog -Level Error -Message ('Cannot enumerate adapters: {0}' -f $_.Exception.Message)
    }

    foreach ($nic in $nics) {
        try {
            if ([string]$nic.OperationalStatus -ne 'Up') { continue }
            if ([string]$nic.NetworkInterfaceType -in 'Loopback', 'Tunnel') { continue }

            $props = $nic.GetIPProperties()
            $uni = $null
            foreach ($u in $props.UnicastAddresses) {
                if ([string]$u.Address.AddressFamily -eq 'InterNetwork') {
                    $text = $u.Address.ToString()
                    if ($text -notmatch '^(127\.|169\.254\.)') { $uni = $u; break }
                }
            }
            if ($null -eq $uni) { continue }

            $ip = $uni.Address.ToString()
            $prefix = ConvertTo-NtInt $uni.PrefixLength 24
            if ($prefix -lt 22) { $prefix = 24 }     # keep sweeps sane
            if ($prefix -gt 32) { $prefix = 32 }

            $gw = ''
            foreach ($g in $props.GatewayAddresses) {
                if ([string]$g.Address.AddressFamily -eq 'InterNetwork') {
                    $text = $g.Address.ToString()
                    if ($text -ne '0.0.0.0') { $gw = $text; break }
                }
            }

            $dns = New-Object System.Collections.ArrayList
            foreach ($d in $props.DnsAddresses) {
                if ([string]$d.AddressFamily -eq 'InterNetwork') { [void]$dns.Add($d.ToString()) }
            }

            $ifIndex = -1
            try { $ifIndex = [int]$props.GetIPv4Properties().Index } catch { }

            $mac = ''
            try {
                $raw = $nic.GetPhysicalAddress().ToString()
                if ($raw.Length -eq 12) { $mac = ($raw -replace '(..)(?!$)', '$1-') }
            } catch { }

            $full = [long]4294967295
            $mask = ($full -shl (32 - $prefix)) -band $full
            $net  = (ConvertTo-NtIPLong $ip) -band $mask
            $bc   = $net -bor ($full -bxor $mask)

            [void]$list.Add([pscustomobject]@{
                Alias     = [string]$nic.Name
                IP        = $ip
                MyLong    = (ConvertTo-NtIPLong $ip)
                Network   = $net
                Broadcast = $bc
                Cidr      = ('{0}/{1}' -f (ConvertFrom-NtIPLong $net), $prefix)
                GwIP      = $gw
                IfIndex   = $ifIndex
                Mac       = $mac.ToUpper()
                Dns       = $dns.ToArray()
            })
        } catch {
            Write-NtLog -Level Warn -Message ('Skipping adapter {0}: {1}' -f $nic.Name, $_.Exception.Message)
        }
    }
    $list.ToArray()
}

# ---------------------------------------------------------------------------- ping sweep

# Returns a hashtable: IP -> TTL for every address that answered.
function Invoke-NtPingSweep {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Adapters,
        [int]$TimeoutMs = 250,
        [int]$WaitMs = 3000
    )
    $alive = @{}
    $pings = New-Object System.Collections.ArrayList
    $tasks = New-Object System.Collections.ArrayList
    $seen = @{}

    try {
        foreach ($a in $Adapters) {
            if ($seen.ContainsKey($a.Cidr)) { continue }
            $seen[$a.Cidr] = $true
            for ($n = $a.Network + 1; $n -lt $a.Broadcast; $n++) {
                if ($n -eq $a.MyLong) { continue }
                $p = New-Object System.Net.NetworkInformation.Ping
                [void]$pings.Add($p)
                [void]$tasks.Add($p.SendPingAsync((ConvertFrom-NtIPLong $n), $TimeoutMs))
            }
        }
        if ($tasks.Count -gt 0) {
            try { [void][System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]$tasks.ToArray(), $WaitMs) } catch { }
        }
        foreach ($t in $tasks) {
            if ($t.Status -eq 'RanToCompletion' -and $t.Result.Status -eq 'Success') {
                $ttl = 0
                try { if ($null -ne $t.Result.Options) { $ttl = [int]$t.Result.Options.Ttl } } catch { }
                $alive[$t.Result.Address.ToString()] = $ttl
            }
        }
    } catch {
        Write-NtLog -Level Warn -Message ('Ping sweep error: {0}' -f $_.Exception.Message)
    } finally {
        foreach ($p in $pings) { try { $p.Dispose() } catch { } }
    }
    $alive
}

# ---------------------------------------------------------------------------- ARP

# One object per usable ARP entry: IP, Mac, State, IfIndex. Emits items (wrap in @( ) ).
function Get-NtArpEntries {
    [CmdletBinding()]
    param()
    $list = New-Object System.Collections.ArrayList
    $viaCmdlet = $false

    try {
        $rows = @(Get-NetNeighbor -AddressFamily IPv4 -ErrorAction Stop)
        $viaCmdlet = $true
        foreach ($n in $rows) {
            $ip  = ConvertTo-NtString $n.IPAddress
            $mac = (ConvertTo-NtString $n.LinkLayerAddress).ToUpper()
            $state = ConvertTo-NtString $n.State
            if (-not (Test-NtIPv4 $ip)) { continue }
            if ($state -notin 'Reachable', 'Stale', 'Delay', 'Probe', 'Permanent') { continue }
            if ($mac -eq '' -or $mac -in '00-00-00-00-00-00', 'FF-FF-FF-FF-FF-FF') { continue }
            [void]$list.Add([pscustomobject]@{
                IP = $ip; Mac = $mac; State = $state; IfIndex = (ConvertTo-NtInt $n.InterfaceIndex -1)
            })
        }
    } catch {
        Write-NtLog -Level Warn -Message ('Get-NetNeighbor failed, using arp -a instead: {0}' -f $_.Exception.Message)
    }

    if (-not $viaCmdlet) {
        $ifIdx = -1
        $lines = @()
        try { $lines = @(& arp.exe -a 2>$null) } catch { }
        foreach ($line in $lines) {
            $text = [string]$line
            if ($text -match '^Interface:\s+\d+\.\d+\.\d+\.\d+\s+---\s+0x([0-9a-fA-F]+)') {
                $ifIdx = [Convert]::ToInt32($Matches[1], 16)
                continue
            }
            if ($text -match '^\s+(\d+\.\d+\.\d+\.\d+)\s+([0-9a-fA-F]{2}(?:-[0-9a-fA-F]{2}){5})\s+(\w+)') {
                $ip = $Matches[1]
                $mac = $Matches[2].ToUpper()
                $type = $Matches[3]
                if ($mac -in '00-00-00-00-00-00', 'FF-FF-FF-FF-FF-FF') { continue }
                $state = if ($type -eq 'static') { 'Permanent' } else { 'Stale' }
                [void]$list.Add([pscustomobject]@{ IP = $ip; Mac = $mac; State = $state; IfIndex = $ifIdx })
            }
        }
    }
    $list.ToArray()
}

# ---------------------------------------------------------------------------- public IP

# Always returns a public-info object; Found is $false when every service failed.
function Get-NtPublicInfo {
    [CmdletBinding()]
    param([int]$TimeoutSec = 4)
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
    foreach ($url in 'https://api.ipify.org', 'https://icanhazip.com') {
        try {
            $reply = Invoke-RestMethod -Uri $url -TimeoutSec $TimeoutSec -ErrorAction Stop
            $ip = (ConvertTo-NtString $reply).Trim()
            if (-not (Test-NtIPv4 $ip)) { continue }
            $org = ''
            $loc = ''
            try {
                $g = Invoke-RestMethod -Uri ('https://ipinfo.io/{0}/json' -f $ip) -TimeoutSec $TimeoutSec -ErrorAction Stop
                $org = ConvertTo-NtString (Get-NtProp $g 'org' '')
                $loc = (@((Get-NtProp $g 'city' ''), (Get-NtProp $g 'region' ''), (Get-NtProp $g 'country' '')) | Where-Object { $_ }) -join ', '
            } catch {
                Write-NtLog -Level Warn -Message ('ipinfo.io lookup failed: {0}' -f $_.Exception.Message)
            }
            return (New-NtPublicInfo -IP $ip -Org $org -Location $loc)
        } catch {
            Write-NtLog -Level Warn -Message ('Public IP via {0} failed: {1}' -f $url, $_.Exception.Message)
        }
    }
    New-NtPublicInfo
}

# ---------------------------------------------------------------------------- worker entry point

# Runs in a background runspace. Always returns a topology object, or $null if it failed badly.
function Invoke-NtDiscovery {
    [CmdletBinding()]
    param([bool]$Sweep = $true, [bool]$Public = $false, $Sync = $null, [string]$Extra = '')

    Set-NtSyncStatus $Sync 'Reading adapters...'
    $adapters = @(Get-NtAdapters)

    $alive = @{}
    if ($Sweep -and $adapters.Count -gt 0) {
        Set-NtSyncStatus $Sync 'Ping sweep...'
        $alive = Invoke-NtPingSweep -Adapters $adapters
        if ($null -eq $alive) { $alive = @{} }
    }

    Set-NtSyncStatus $Sync 'Reading ARP table...'
    $arp = @(Get-NtArpEntries)

    $dnsServers = New-Object System.Collections.ArrayList
    foreach ($a in $adapters) {
        foreach ($d in @($a.Dns)) { if ($d) { [void]$dnsServers.Add([string]$d) } }
        if ($a.GwIP) { [void]$dnsServers.Add([string]$a.GwIP) }
    }

    $subnets = New-Object System.Collections.ArrayList
    foreach ($a in $adapters) {
        $hosts = New-Object System.Collections.ArrayList
        $seenIp = @{}
        foreach ($e in $arp) {
            if ($seenIp.ContainsKey($e.IP)) { continue }
            $l = ConvertTo-NtIPLong $e.IP
            if ($l -le $a.Network -or $l -ge $a.Broadcast -or $l -eq $a.MyLong) { continue }
            if ($a.IfIndex -ge 0 -and $e.IfIndex -ge 0 -and $e.IfIndex -ne $a.IfIndex) { continue }
            $seenIp[$e.IP] = $true
            $isAlive = $alive.ContainsKey($e.IP) -or ($e.State -in 'Reachable', 'Permanent')
            $ttl = 0
            if ($alive.ContainsKey($e.IP)) { $ttl = ConvertTo-NtInt $alive[$e.IP] 0 }
            [void]$hosts.Add((New-NtDevice -Role 'Host' -IP $e.IP -Mac $e.Mac -ArpState $e.State -Alive $isAlive -Ttl $ttl))
        }

        $gateway = $null
        if ($a.GwIP) {
            $found = $null
            foreach ($h in $hosts) { if ($h.IP -eq $a.GwIP) { $found = $h; break } }
            if ($null -ne $found) {
                [void]$hosts.Remove($found)
                $found.Role = 'Gateway'
                $found.Alive = $true
                $gateway = $found
            } else {
                $ttl = 0
                if ($alive.ContainsKey($a.GwIP)) { $ttl = ConvertTo-NtInt $alive[$a.GwIP] 0 }
                $gateway = New-NtDevice -Role 'Gateway' -IP $a.GwIP -ArpState 'n/a' -Alive $true -Ttl $ttl
            }
        }

        $selfName = ConvertTo-NtString $env:COMPUTERNAME 'This PC'
        $self = New-NtDevice -Role 'This PC' -IP $a.IP -Mac $a.Mac -Name $selfName -ArpState 'local' -Alive $true
        if ($null -ne $gateway) { [void]$hosts.Add($self) }

        $sorted = @($hosts | Sort-Object { ConvertTo-NtIPLong $_.IP })
        [void]$subnets.Add((New-NtSubnet -Interface $a.Alias -Cidr $a.Cidr -Gateway $gateway -Self $self -Hosts $sorted))
    }

    # other subnets / VLANs from Settings: pinged through the router (no ARP, so no MAC addresses)
    if ($Sweep -and $Extra.Trim() -ne '' -and $adapters.Count -gt 0) {
        $selfIp = [string]$adapters[0].IP
        foreach ($a in $adapters) { if ($a.GwIP) { $selfIp = [string]$a.IP; break } }
        $local = @{}
        foreach ($a in $adapters) { $local[[string]$a.Cidr] = $true }
        $ranges = @()
        foreach ($part in ($Extra -split '[,; ]+')) {
            $t = $part.Trim()
            if ($t -notmatch '^(\d{1,3}(?:\.\d{1,3}){3})/(\d{1,2})$') { if ($t -ne '') { Write-NtLog -Level Warn -Message ('Extra subnet "{0}" ignored (use e.g. 192.168.20.0/24)' -f $t) }; continue }
            $prefix = [int]$Matches[2]
            if ($prefix -lt 22 -or $prefix -gt 30) { Write-NtLog -Level Warn -Message ('Extra subnet "{0}" ignored (allowed: /22 to /30)' -f $t); continue }
            $full = [long]4294967295
            $mask = ($full -shl (32 - $prefix)) -band $full
            $netL = (ConvertTo-NtIPLong $Matches[1]) -band $mask
            $cidr = ('{0}/{1}' -f (ConvertFrom-NtIPLong $netL), $prefix)
            if ($local.ContainsKey($cidr)) { continue }
            $local[$cidr] = $true
            $ranges += [pscustomobject]@{ Cidr = $cidr; Network = $netL; Broadcast = ($netL -bor ($full -bxor $mask)); MyLong = [long]-1 }
        }
        if ($ranges.Count -gt 0) {
            Set-NtSyncStatus $Sync ('Pinging {0} extra subnet(s)...' -f $ranges.Count)
            $alive2 = Invoke-NtPingSweep -Adapters $ranges -TimeoutMs 600 -WaitMs 4000
            if ($null -eq $alive2) { $alive2 = @{} }
            foreach ($r in $ranges) {
                $hosts = New-Object System.Collections.ArrayList
                for ($n = $r.Network + 1; $n -lt $r.Broadcast; $n++) {
                    $ip = ConvertFrom-NtIPLong $n
                    if ($alive2.ContainsKey($ip)) { [void]$hosts.Add((New-NtDevice -Role 'Host' -IP $ip -ArpState 'routed' -Alive $true -Ttl (ConvertTo-NtInt $alive2[$ip] 0))) }
                }
                if ($hosts.Count -eq 0) { continue }
                # the hub: the VLAN's router address (.1 or .254) when it answers, else a label
                $gw = $null
                foreach ($cand in @(($r.Network + 1), ($r.Broadcast - 1))) {
                    $cip = ConvertFrom-NtIPLong $cand
                    foreach ($h in $hosts) { if ($h.IP -eq $cip) { $gw = $h; break } }
                    if ($null -ne $gw) { break }
                }
                if ($null -ne $gw) { [void]$hosts.Remove($gw); $gw.Role = 'Gateway' }
                else { $gw = New-NtDevice -Role 'Gateway' -IP (ConvertFrom-NtIPLong ($r.Network + 1)) -ArpState 'n/a' -Alive $false }
                $gw.Name = ('VLAN {0}' -f $r.Cidr)
                $self = New-NtDevice -Role 'This PC' -IP $selfIp -Name (ConvertTo-NtString $env:COMPUTERNAME 'This PC') -ArpState 'local' -Alive $true
                $sorted = @($hosts | Sort-Object { ConvertTo-NtIPLong $_.IP })
                [void]$subnets.Add((New-NtSubnet -Interface ('Routed ' + $r.Cidr) -Cidr $r.Cidr -Gateway $gw -Self $self -Hosts $sorted))
            }
        }
    }

    $pub = $null
    if ($Public) {
        Set-NtSyncStatus $Sync 'Looking up public IP...'
        $pub = Get-NtPublicInfo
    }

    New-NtTopology -Subnets $subnets.ToArray() -Public $pub -PublicLooked $Public -DnsServers @($dnsServers | Select-Object -Unique)
}

# ---------------------------------------------------------------------------- GUI side

function Start-NtDiscoveryJob {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$State,
        [Parameter(Mandatory)]$Runspace,
        [bool]$Sweep = $true,
        [bool]$Public = $false
    )
    $State.Sync.Status = 'Starting...'
    $State.ScanStart = Get-Date
    Start-NtWorker -Runspace $Runspace -Modules $script:DiscoveryModules -Command 'Invoke-NtDiscovery' `
        -Arguments @{ Sweep = $Sweep; Public = $Public; Sync = $State.Sync; Extra = $(if ($null -ne $State.Settings) { [string]$State.Settings['ExtraSubnets'] } else { '' }) }
}

# Folds a finished scan into the GUI state: live-stat targets, new/gone tracking, summary line.
function Merge-NtDiscoveryResult {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Result)

    $State.ScanNo = [int]$State.ScanNo + 1
    $scanNo = [int]$State.ScanNo
    $now = Get-Date
    $subnets = @($Result.Subnets)

    $State.Topology = $Result
    $State.HasData = $true
    $State.DnsServers = [string[]]@($Result.DnsServers)
    if ($Result.PublicLooked) {
        $State.PubTime = $now
        if ($Result.Public.Found) { $State.Public = $Result.Public }
    }

    # live-stat targets and the adapter used for the throughput graph
    $ips = New-Object System.Collections.ArrayList
    $primary = $null
    foreach ($s in $subnets) {
        foreach ($h in @($s.Hosts)) {
            if ($h.Role -ne 'This PC' -and $h.IP) { [void]$ips.Add([string]$h.IP) }
        }
        if ($s.HasGateway) {
            [void]$ips.Add([string]$s.Gateway.IP)
            if ($null -eq $primary) { $primary = $s }
        }
    }
    if ($null -eq $primary -and $subnets.Count -gt 0) { $primary = $subnets[0] }

    $State.TargetIPs = [string[]]@($ips | Select-Object -Unique)
    $State.GwIP = ''
    if ($null -ne $primary -and $primary.HasGateway) { $State.GwIP = [string]$primary.Gateway.IP }

    if ($null -ne $primary -and $primary.Interface -ne $State.LiveAlias) {
        $State.LiveAlias = [string]$primary.Interface
        $State.LiveNic = $null
        try {
            foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
                if ($nic.Name -eq $State.LiveAlias) { $State.LiveNic = $nic; break }
            }
        } catch {
            Write-NtLog -Level Warn -Message ('Cannot select adapter for throughput: {0}' -f $_.Exception.Message)
        }
        $State.LastRx = [long]-1
        $State.Down.Clear()
        $State.Up.Clear()
    }

    # new / gone device tracking
    $newList = New-Object System.Collections.ArrayList
    $total = 0
    foreach ($s in $subnets) {
        $recs = @($s.Hosts) + $s.Hub
        foreach ($rec in $recs) {
            $total++
            $key = [string]$rec.Key
            $entry = Get-NtNameEntry -Cache $State.Cache -Device $rec
            $name = [string](Get-NtProp $entry 'Name' '')
            $label = if ($name) { $name } else { [string]$rec.IP }
            if (-not $State.Known.ContainsKey($key)) {
                $State.Known[$key] = @{
                    First = $now; FirstScan = $scanNo; Baseline = ($scanNo -eq 1); LastScan = 0; Label = $label
                }
                if ($scanNo -gt 1) { [void]$newList.Add($label) }
            }
            $k = $State.Known[$key]
            $k.LastScan = $scanNo
            $k.Label = $label
            $rec.IsNew = (-not $k.Baseline) -and (($scanNo - $k.FirstScan) -lt 2)
            $rec.FirstSeen = $k.First.ToString('HH:mm:ss')
        }
    }
    $gone = New-Object System.Collections.ArrayList
    foreach ($key in @($State.Known.Keys)) {
        if ($State.Known[$key].LastScan -eq ($scanNo - 1)) { [void]$gone.Add([string]$State.Known[$key].Label) }
    }

    $took = ((Get-Date) - $State.ScanStart).TotalSeconds
    $text = 'Scan #{0} at {1} | {2} devices | {3}s' -f $scanNo, $now.ToString('HH:mm:ss'), $total, [Math]::Round($took, 1)
    if ($newList.Count -gt 0) { $text += ' | +{0} new: {1}' -f $newList.Count, ((@($newList) | Select-Object -First 3) -join ', ') }
    if ($gone.Count -gt 0)    { $text += ' | -{0} gone: {1}' -f $gone.Count, ((@($gone) | Select-Object -First 3) -join ', ') }
    $State.Summary = $text
}

Export-ModuleMember -Function Get-NtAdapters, Invoke-NtPingSweep, Get-NtArpEntries, Get-NtPublicInfo,
    Invoke-NtDiscovery, Start-NtDiscoveryJob, Merge-NtDiscoveryResult
