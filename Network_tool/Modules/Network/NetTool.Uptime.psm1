# NetTool.Uptime
# Uptime for the device details in the topology view.
#   - "Online for" / availability: measured by the tool's own live pings (works for every device).
#   - Real device uptime where the device will tell us:
#       this PC  -> Windows boot time
#       router   -> WAN connection uptime over UPnP (from the network checks)
#       others   -> SNMP sysUpTime (read-only GET, community "public"), if the device answers SNMP.
# Everything is non-blocking: SNMP is sent on click and the answer shows up on the next refresh.
# ASCII only.

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking

$script:Snmp = @{}          # ip -> @{ Client; Task; Sent; Ticks; At; Status }
$script:BootTime = $null

# "3 d 4 h 12 min", "4 h 12 min", "12 min 5 s", "5 s"
function Format-NtSpan {
    [CmdletBinding()]
    param([double]$Seconds)
    if ($Seconds -lt 0) { return '-' }
    $s = [long][Math]::Floor($Seconds)
    $d = [long][Math]::Floor($s / 86400)
    $h = [long][Math]::Floor(($s % 86400) / 3600)
    $mi = [long][Math]::Floor(($s % 3600) / 60)
    $se = $s % 60
    if ($d -gt 0) { return ('{0} d {1} h {2} min' -f $d, $h, $mi) }
    if ($h -gt 0) { return ('{0} h {1} min' -f $h, $mi) }
    if ($mi -gt 0) { return ('{0} min {1} s' -f $mi, $se) }
    ('{0} s' -f $se)
}

# This PC's last boot, cached. $null if unknown.
function Get-NtLocalBootTime {
    [CmdletBinding()]
    param()
    if ($null -ne $script:BootTime) { return $script:BootTime }
    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $script:BootTime = [DateTime]$os.LastBootUpTime
    } catch {
        try { $script:BootTime = (Get-Date).AddMilliseconds(-[double][uint32][Environment]::TickCount) } catch { }
    }
    $script:BootTime
}

# SNMPv1 GetRequest for sysUpTime.0 (1.3.6.1.2.1.1.3.0), community "public".
function New-NtSnmpUptimeRequest {
    [CmdletBinding()]
    param([int]$RequestId)
    $id = [BitConverter]::GetBytes([int]$RequestId)
    [Array]::Reverse($id)
    $pkt = New-Object System.Collections.Generic.List[byte]
    $pkt.AddRange([byte[]](0x30, 0x29, 0x02, 0x01, 0x00, 0x04, 0x06))
    $pkt.AddRange([System.Text.Encoding]::ASCII.GetBytes('public'))
    $pkt.AddRange([byte[]](0xA0, 0x1C, 0x02, 0x04))
    $pkt.AddRange([byte[]]$id)
    $pkt.AddRange([byte[]](0x02, 0x01, 0x00, 0x02, 0x01, 0x00, 0x30, 0x0E, 0x30, 0x0C,
                           0x06, 0x08, 0x2B, 0x06, 0x01, 0x02, 0x01, 0x01, 0x03, 0x00, 0x05, 0x00))
    $pkt.ToArray()
}

# TimeTicks (hundredths of a second) from a response, or -1.
function ConvertFrom-NtSnmpUptime {
    [CmdletBinding()]
    param([byte[]]$Bytes)
    if ($null -eq $Bytes -or $Bytes.Length -lt 20) { return [long]-1 }
    $oid = [byte[]](0x06, 0x08, 0x2B, 0x06, 0x01, 0x02, 0x01, 0x01, 0x03, 0x00)
    for ($i = 0; $i -le $Bytes.Length - $oid.Length - 2; $i++) {
        $hit = $true
        for ($j = 0; $j -lt $oid.Length; $j++) { if ($Bytes[$i + $j] -ne $oid[$j]) { $hit = $false; break } }
        if (-not $hit) { continue }
        $p = $i + $oid.Length
        if ($Bytes[$p] -ne 0x43) { return [long]-1 }     # not TimeTicks (e.g. noSuchObject)
        $len = [int]$Bytes[$p + 1]
        if ($len -lt 1 -or $len -gt 5 -or ($p + 2 + $len) -gt $Bytes.Length) { return [long]-1 }
        [long]$v = 0
        for ($k = 0; $k -lt $len; $k++) { $v = ($v * 256) + [long]$Bytes[$p + 2 + $k] }
        return $v
    }
    [long]-1
}

# Non-blocking: starts a query if needed, harvests a finished one, returns the current state:
# @{ Status = 'pending' | 'ok' | 'none'; Seconds = uptime in seconds (ok only) }
function Get-NtSnmpUptime {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$IP)
    $r = @{ Status = 'none'; Seconds = -1.0 }
    if ($IP -eq '') { return $r }
    $now = Get-Date
    $e = $null
    if ($script:Snmp.ContainsKey($IP)) { $e = $script:Snmp[$IP] }

    # harvest a running query
    if ($null -ne $e -and $null -ne $e.Task) {
        $done = $false
        if ($e.Task.IsCompleted) {
            $done = $true
            $ticks = [long]-1
            if ([string]$e.Task.Status -eq 'RanToCompletion') {
                try { $ticks = ConvertFrom-NtSnmpUptime -Bytes $e.Task.Result.Buffer } catch { $ticks = [long]-1 }
            }
            if ($ticks -ge 0) { $e.Status = 'ok'; $e.Ticks = $ticks; $e.At = $now } else { $e.Status = 'none'; $e.At = $now }
        } elseif (($now - [DateTime]$e.Sent).TotalSeconds -gt 2.5) {
            $done = $true
            $e.Status = 'none'
            $e.At = $now
        }
        if ($done) {
            try { $e.Client.Close() } catch { }
            $e.Client = $null
            $e.Task = $null
        }
    }

    # (re)query: answers refresh every 5 min, a device that did not answer is retried after 10 min
    $need = ($null -eq $e)
    if (-not $need -and $null -eq $e.Task) {
        $age = ($now - [DateTime]$e.At).TotalSeconds
        if (($e.Status -eq 'ok' -and $age -gt 300) -or ($e.Status -eq 'none' -and $age -gt 600)) { $need = $true }
    }
    if ($need) {
        if ($null -eq $e) { $e = @{ Client = $null; Task = $null; Sent = $now; Ticks = [long]-1; At = $now; Status = 'pending' }; $script:Snmp[$IP] = $e }
        try {
            $u = New-Object System.Net.Sockets.UdpClient
            $u.Client.ReceiveTimeout = 2000
            $u.Connect($IP, 161)
            $pkt = New-NtSnmpUptimeRequest -RequestId (Get-Random -Minimum 1 -Maximum 2000000000)
            [void]$u.Send($pkt, $pkt.Length)
            $e.Client = $u
            $e.Task = $u.ReceiveAsync()
            $e.Sent = $now
            if ($e.Status -ne 'ok') { $e.Status = 'pending' }
        } catch {
            $e.Status = 'none'
            $e.At = $now
        }
    }

    $r.Status = [string]$e.Status
    if ($e.Status -eq 'ok') { $r.Seconds = ([double]$e.Ticks / 100.0) + ($now - [DateTime]$e.At).TotalSeconds }
    $r
}

# Detail lines for one device. $Stat is the live ping record (may be $null), $NowMs the app clock.
function Get-NtUptimeLines {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Device, $Stat)
    $lines = New-Object System.Collections.ArrayList
    [void]$lines.Add('')
    [void]$lines.Add('Uptime')
    $role = [string]$Device.Role
    $ip = [string]$Device.IP

    # real uptime reported by the device
    if ($role -eq 'This PC') {
        $boot = Get-NtLocalBootTime
        if ($null -ne $boot) {
            [void]$lines.Add(('  device:   {0}  (booted {1})' -f (Format-NtSpan ((Get-Date) - $boot).TotalSeconds), $boot.ToString('yyyy-MM-dd HH:mm')))
        }
    } else {
        $sn = Get-NtSnmpUptime -IP $ip
        switch ($sn.Status) {
            'ok' {
                $since = (Get-Date).AddSeconds(-$sn.Seconds)
                [void]$lines.Add(('  device:   {0}  (since {1}, SNMP)' -f (Format-NtSpan $sn.Seconds), $since.ToString('yyyy-MM-dd HH:mm')))
            }
            'pending' { [void]$lines.Add('  device:   asking over SNMP...') }
            default   { if ($role -ne 'Gateway') { [void]$lines.Add('  device:   not reported (no SNMP answer)') } }
        }
        if ($role -eq 'Gateway' -and $null -ne $State.Mon -and [int]$State.Mon.RouterUptime -ge 0) {
            [void]$lines.Add(('  WAN link: {0}  (UPnP, at last check)' -f (Format-NtSpan ([double]$State.Mon.RouterUptime))))
        } elseif ($role -eq 'Gateway' -and $sn.Status -eq 'none') {
            [void]$lines.Add('  device:   not reported (no SNMP / UPnP answer)')
        }
    }

    # what the tool itself has seen
    if ($null -ne $Stat -and [int]$Stat.Sent -gt 0) {
        $nowMs = [long]$State.Clock.ElapsedMilliseconds
        $watched = ($nowMs - [long]$Stat.StartMs) / 1000.0
        if ([long]$Stat.DownSinceMs -ge 0) {
            [void]$lines.Add(('  status:   DOWN for {0}' -f (Format-NtSpan (($nowMs - [long]$Stat.DownSinceMs) / 1000.0))))
        } elseif ([long]$Stat.UpSinceMs -ge 0) {
            $up = ($nowMs - [long]$Stat.UpSinceMs) / 1000.0
            $note = ''
            if ([int]$Stat.Drops -eq 0) { $note = '  (since the tool started watching)' }
            [void]$lines.Add(('  online:   {0}{1}' -f (Format-NtSpan $up), $note))
        } else {
            [void]$lines.Add('  online:   no reply yet')
        }
        $downMs = [long]$Stat.DownTotalMs
        if ([long]$Stat.DownSinceMs -ge 0) { $downMs += $nowMs - [long]$Stat.DownSinceMs }
        $avail = 100.0
        if ($watched -gt 0) { $avail = [Math]::Max(0.0, 100.0 * (1.0 - ($downMs / 1000.0) / $watched)) }
        [void]$lines.Add(('  watched:  {0},  available {1:0.0} %,  drop-outs: {2}' -f (Format-NtSpan $watched), $avail, [int]$Stat.Drops))
        if ([int]$Stat.Drops -gt 0 -and [long]$Stat.LastDropMs -ge 0) {
            $ago = ($nowMs - [long]$Stat.LastDropMs) / 1000.0
            [void]$lines.Add(('  last drop {0} ago, lasted {1}' -f (Format-NtSpan $ago), (Format-NtSpan ([long]$Stat.LastDropLenMs / 1000.0))))
        }
    }
    , $lines.ToArray()
}

function Stop-NtUptime {
    [CmdletBinding()]
    param()
    foreach ($e in @($script:Snmp.Values)) { try { if ($null -ne $e.Client) { $e.Client.Close() } } catch { } }
    $script:Snmp.Clear()
}

Export-ModuleMember -Function Format-NtSpan, Get-NtLocalBootTime, Get-NtSnmpUptime, Get-NtUptimeLines, Stop-NtUptime
