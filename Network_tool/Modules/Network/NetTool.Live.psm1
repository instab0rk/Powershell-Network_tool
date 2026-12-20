# NetTool.Live
# Real-time stats: per-device ping latency and loss, this PC's throughput.
# Runs on the GUI thread from a timer tick; every ping is asynchronous so it never blocks.
# ASCII only.

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Models.psm1') -DisableNameChecking

# Returns the stat record for an IP/host, creating it on first use. Never $null.
function Get-NtPingStat {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][string]$IP)
    if (-not $State.Stats.ContainsKey($IP)) {
        $State.Stats[$IP] = @{
            Ping     = (New-Object System.Net.NetworkInformation.Ping)
            Task     = $null
            Hist     = (New-Object System.Collections.ArrayList)
            Sent     = 0
            Ok       = 0
            Lost     = 0
            Sum      = [long]0
            Min      = -1
            Max      = 0
            Last     = -2        # -2 = nothing yet, -1 = last ping lost, >= 0 = round-trip ms
            LastSent = [long]-100000
            Ttl      = 0
            Consec   = 0         # consecutive lost pings
            # availability (app clock ms; -1 = not set). 3 lost pings in a row = down.
            StartMs     = [long]$State.Clock.ElapsedMilliseconds
            UpSinceMs   = [long]-1
            DownSinceMs = [long]-1
            FirstLossMs = [long]-1
            DownTotalMs = [long]0
            Drops       = 0
            LastDropMs  = [long]-1
            LastDropLenMs = [long]0
        }
    }
    $State.Stats[$IP]
}

# Plain numbers for a stat record; safe to call with $null.
function Get-NtStatSummary {
    [CmdletBinding()]
    param($Stat)
    $sent = ConvertTo-NtInt (Get-NtProp $Stat 'Sent' 0) 0
    $ok   = ConvertTo-NtInt (Get-NtProp $Stat 'Ok' 0) 0
    $lost = ConvertTo-NtInt (Get-NtProp $Stat 'Lost' 0) 0
    $sum  = [double](Get-NtProp $Stat 'Sum' 0)
    $avg  = 0.0
    if ($ok -gt 0) { $avg = [Math]::Round($sum / $ok, 1) }
    $loss = 0
    if ($sent -gt 0) { $loss = [int][Math]::Round(100.0 * $lost / $sent, 0) }
    [pscustomobject]@{
        Sent    = $sent
        Ok      = $ok
        Lost    = $lost
        Last    = (ConvertTo-NtInt (Get-NtProp $Stat 'Last' -2) -2)
        Avg     = $avg
        Min     = (ConvertTo-NtInt (Get-NtProp $Stat 'Min' -1) -1)
        Max     = (ConvertTo-NtInt (Get-NtProp $Stat 'Max' 0) 0)
        LossPct = $loss
        Ttl     = (ConvertTo-NtInt (Get-NtProp $Stat 'Ttl' 0) 0)
        Consec  = (ConvertTo-NtInt (Get-NtProp $Stat 'Consec' 0) 0)
    }
}

# Text and a level (good | warn | bad | none) for the latency shown on a device card.
function Get-NtRttLabel {
    [CmdletBinding()]
    param($Stat)
    $s = Get-NtStatSummary $Stat
    if ($s.Sent -eq 0 -and $s.Last -eq -2) { return [pscustomobject]@{ Text = ''; Level = 'none' } }
    if ($s.Last -ge 0) {
        $level = 'bad'
        if ($s.Last -lt 30) { $level = 'good' } elseif ($s.Last -lt 100) { $level = 'warn' }
        $text = '{0} ms' -f $s.Last
        if ($s.Last -eq 0) { $text = '<1 ms' }
        return [pscustomobject]@{ Text = $text; Level = $level }
    }
    if ($s.Ok -gt 0) {
        $text = 'no reply'
        if ($s.Consec -ge 3) { $text = 'DOWN' }
        return [pscustomobject]@{ Text = $text; Level = 'bad' }
    }
    [pscustomobject]@{ Text = '--'; Level = 'none' }   # never answers ping (ICMP blocked)
}

# A node counts as online while it answers ping; devices that never answer ping fall back to
# what discovery saw (ARP state / sweep).
function Test-NtNodeAlive {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Node)
    if ($null -eq $Node) { return $false }
    if ((Get-NtProp $Node 'Kind' '') -eq 'Internet') { return $true }
    $key = [string](Get-NtProp $Node 'Key' '')
    if ($key -ne '' -and $State.Stats.ContainsKey($key)) {
        $st = $State.Stats[$key]
        if ($st.Ok -gt 0) { return ($st.Consec -lt 3) }
    }
    [bool](Get-NtProp $Node 'Alive' $false)
}

# Harvests finished pings, sends new ones, samples throughput. Returns $true when anything changed.
# While paused (a speed test is running) nothing new is sent, so tests are not disturbed.
function Update-NtLive {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)

    $now = [long]$State.Clock.ElapsedMilliseconds

    # 1. harvest finished pings
    foreach ($rec in @($State.Stats.Values)) {
        $t = $rec.Task
        if ($null -eq $t -or -not $t.IsCompleted) { continue }
        $rec.Task = $null
        $rec.Sent = [int]$rec.Sent + 1
        $ok = $false
        $rtt = 0
        try {
            if ([string]$t.Status -eq 'RanToCompletion' -and [string]$t.Result.Status -eq 'Success') {
                $ok = $true
                $rtt = [int]$t.Result.RoundtripTime
                if ($null -ne $t.Result.Options) { $rec.Ttl = [int]$t.Result.Options.Ttl }
            }
        } catch { $ok = $false }

        if ($ok) {
            $rec.Ok = [int]$rec.Ok + 1
            $rec.Sum = [long]$rec.Sum + $rtt
            $rec.Last = $rtt
            $rec.Consec = 0
            $rec.FirstLossMs = [long]-1
            if ([long]$rec.DownSinceMs -ge 0) {
                $len = $now - [long]$rec.DownSinceMs
                $rec.DownTotalMs = [long]$rec.DownTotalMs + $len
                $rec.LastDropLenMs = $len
                $rec.DownSinceMs = [long]-1
                $rec.UpSinceMs = $now
            }
            if ([long]$rec.UpSinceMs -lt 0) { $rec.UpSinceMs = $now }
            if ([int]$rec.Min -lt 0 -or $rtt -lt [int]$rec.Min) { $rec.Min = $rtt }
            if ($rtt -gt [int]$rec.Max) { $rec.Max = $rtt }
            [void]$rec.Hist.Add($rtt)
        } else {
            $rec.Lost = [int]$rec.Lost + 1
            $rec.Last = -1
            $rec.Consec = [int]$rec.Consec + 1
            if ([int]$rec.Consec -eq 1) { $rec.FirstLossMs = $now }
            if ([int]$rec.Consec -eq 3 -and [long]$rec.DownSinceMs -lt 0) {
                $start = [long]$rec.FirstLossMs
                if ($start -lt 0) { $start = $now }
                if ([long]$rec.UpSinceMs -ge 0) { $rec.Drops = [int]$rec.Drops + 1; $rec.LastDropMs = $start }
                $rec.DownSinceMs = $start
                $rec.UpSinceMs = [long]-1
            }
            [void]$rec.Hist.Add(-1)
        }
        if ($rec.Hist.Count -gt 60) { $rec.Hist.RemoveAt(0) }
        $State.Dirty = $true
    }

    # 2. send new pings: 1 s for gateway / probe host / selected device, 3 s for the rest
    if (-not $State.Paused) {
        $priority = @([string]$State.GwIP, [string]$State.ProbeHost, [string]$State.SelKey)
        $targets = @(@($State.TargetIPs) + [string]$State.ProbeHost | Where-Object { $_ } | Select-Object -Unique)
        foreach ($ip in $targets) {
            $rec = Get-NtPingStat -State $State -IP $ip
            $every = 3000
            if ($ip -in $priority) { $every = 1000 }
            if ($null -eq $rec.Task -and ($now - [long]$rec.LastSent) -ge $every) {
                $rec.LastSent = $now
                try { $rec.Task = $rec.Ping.SendPingAsync($ip, 1000) } catch { $rec.Task = $null }
            }
        }
    }

    # 3. this PC's throughput, once per second
    if ($null -ne $State.LiveNic -and ($now - [long]$State.LastThru) -ge 1000) {
        try {
            $mute = ('NtSelfStatsV4' -as [type])
            if ($null -ne $mute) { [NtSelfStatsV4]::MuteBegin() }
            try { $s = $State.LiveNic.GetIPv4Statistics() } finally { if ($null -ne $mute) { [NtSelfStatsV4]::MuteEnd() } }
            $rx = [long]$s.BytesReceived
            $tx = [long]$s.BytesSent
            if ([long]$State.LastRx -ge 0) {
                $dt = ($now - [long]$State.LastThru) / 1000.0
                $down = [Math]::Max(0.0, ($rx - [long]$State.LastRx) / $dt)
                $up   = [Math]::Max(0.0, ($tx - [long]$State.LastTx) / $dt)
                [void]$State.Down.Add($down)
                [void]$State.Up.Add($up)
                if ($State.Down.Count -gt 60) { $State.Down.RemoveAt(0); $State.Up.RemoveAt(0) }
                $State.Dirty = $true
            }
            $State.LastRx = $rx
            $State.LastTx = $tx
            $State.LastThru = $now
        } catch {
            $State.LiveNic = $null
            Write-NtLog -Level Warn -Message ('Throughput sampling stopped: {0}' -f $_.Exception.Message)
        }
    }

    $changed = [bool]$State.Dirty
    $State.Dirty = $false
    $changed
}

# Releases the ping objects (call when the window closes).
function Stop-NtLive {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    foreach ($rec in @($State.Stats.Values)) {
        try { $rec.Ping.Dispose() } catch { }
    }
    $State.Stats.Clear()
}

Export-ModuleMember -Function Get-NtPingStat, Get-NtStatSummary, Get-NtRttLabel, Test-NtNodeAlive, Update-NtLive, Stop-NtLive
