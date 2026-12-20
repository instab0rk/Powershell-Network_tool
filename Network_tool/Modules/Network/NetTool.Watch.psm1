# NetTool.Watch
# GUI-side watchers (main timer): router logs over syslog, latency spike hunter, router admin
# bookmarks per network, and the "how was the night" summary for AIKO's morning greeting.
# ASCII only.

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Models.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Monitor.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Intel.psm1') -DisableNameChecking

$script:WatchModules = @(
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1'),
    (Join-Path $PSScriptRoot 'NetTool.Intel.psm1'),
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Tools\NetTool.ToolsEngine.psm1'),
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Tools\NetTool.Extras.psm1'),
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Tools\NetTool.Extras2.psm1')
)
$script:Sev = @('emergency', 'alert', 'critical', 'error', 'warning', 'notice', 'info', 'debug')

# ============================================================================ syslog (router logs)

# Starts / stops the listener to match Settings (SyslogEnabled, SyslogPort) and moves received
# lines into Data\Networks\<network>\syslog.log. Errors and worse become alerts ("Router log: ...").
function Update-NtSyslog {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    if ($null -eq $State.Syslog) { $State.Syslog = @{ Worker = $null; Rs = $null; Sync = $null; Port = 0; Lines = (New-Object System.Collections.ArrayList); Told = @{}; Count = 0; Ver = 0 } }
    $sl = $State.Syslog
    $want = ([bool]$State.Settings['SyslogEnabled'] -and -not [bool]$State.MonPaused -and -not [bool]$State.PublicMode)     # off while paused and on public Wi-Fi
    $port = 514
    try { $port = [int]$State.Settings['SyslogPort'] } catch { }
    if ($null -ne $sl.Worker -and (-not $want -or $port -ne [int]$sl.Port)) { Stop-NtSyslog -State $State }
    if ($want -and $null -eq $sl.Worker) {
        $sl.Sync = [hashtable]::Synchronized(@{ Queue = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList)); Cancel = $false; Status = 'starting' })
        $sl.Rs = New-NtRunspace
        $sl.Worker = Start-NtWorker -Runspace $sl.Rs -Modules $script:WatchModules -Command 'Invoke-NtSyslogListener' -Arguments @{ Sync = $sl.Sync; Port = $port }
        $sl.Port = $port
        Write-NtLog ('Router log receiver started on UDP {0}' -f $port)
    }
    if ($null -eq $sl.Sync) { return }
    $q = $sl.Sync.Queue
    if ($q.Count -eq 0) { return }
    $items = @($q.ToArray()); $q.Clear()
    $f = Get-NtDataFile -State $State -Name 'syslog.log'
    $sb = New-Object System.Text.StringBuilder
    $alertMax = 3
    try { $alertMax = [int]$State.Settings['SyslogAlertLevel'] } catch { }
    foreach ($it in $items) {
        $p = ([string]$it).Split('|', 2)
        $src = $p[0]; $raw = $p[1]
        # only from the router (anyone on the network could otherwise send fake log lines and
        # alerts), plus the addresses in Settings -> ROUTER LOGS -> also accept from
        $allow = @([string]$State.GwIP) + @((([string]$State.Settings['SyslogAllowFrom']) -split '[,; ]+') | Where-Object { $_ -ne '' })
        if ($allow -notcontains $src) { $sl.Rejected = [int]$sl.Rejected + 1; $sl.LastRejected = $src; continue }
        $sev = 6; $msg = $raw.Trim()
        $m = [regex]::Match($msg, '^<(\d{1,3})>(.*)$', 'Singleline')
        if ($m.Success) { $sev = [int]$m.Groups[1].Value % 8; $msg = $m.Groups[2].Value.Trim() }
        # strip RFC 5424 / 3164 header parts that only repeat time and host
        $msg = $msg -replace '^1 \S+ \S+ ', '' -replace '^[A-Z][a-z]{2} [ \d]\d \d\d:\d\d:\d\d ', ''
        $msg = ($msg -replace '[\r\n]+', ' ').Trim()
        $now = Get-Date
        $line = '{0} [{1}] {2} {3}' -f $now.ToString('yyyy-MM-dd HH:mm:ss'), $script:Sev[$sev], $src, $msg
        [void]$sb.AppendLine($line)
        [void]$sl.Lines.Add($line)
        $sl.Count = [int]$sl.Count + 1
        if ($sev -le $alertMax) {
            $key = ($msg -replace '\d+', 'N')
            if ($key.Length -gt 80) { $key = $key.Substring(0, 80) }
            if (-not $sl.Told.ContainsKey($key) -or ($now - [DateTime]$sl.Told[$key]).TotalMinutes -ge 30) {
                $sl.Told[$key] = $now
                $short = $msg; if ($short.Length -gt 160) { $short = $short.Substring(0, 157) + '...' }
                $lv = 'warn'; if ($sev -le 2) { $lv = 'bad' }
                Add-NtAlert -State $State -Level $lv -Text ('Router log ({0}, {1}): {2}' -f $src, $script:Sev[$sev], $short)
            }
        }
    }
    while ($sl.Lines.Count -gt 1000) { $sl.Lines.RemoveAt(0) }
    $sl.Ver = [int]$sl.Ver + 1
    if ($f -and $sb.Length -gt 0) { try { [System.IO.File]::AppendAllText($f, $sb.ToString()) } catch { } }
}

function Stop-NtSyslog {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $sl = $State.Syslog
    if ($null -eq $sl -or $null -eq $sl.Worker) { return }
    try { $sl.Sync.Cancel = $true } catch { }
    try { Stop-NtWorker $sl.Worker } catch { }
    try { $sl.Rs.Dispose() } catch { }
    $sl.Worker = $null; $sl.Rs = $null
    Write-NtLog 'Router log receiver stopped'
}

function Get-NtSyslogStatus {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $sl = $State.Syslog
    if ($null -eq $sl -or $null -eq $sl.Sync) { return 'off (Settings -> ROUTER LOGS)' }
    if ($null -eq $sl.Worker) { return 'off' }
    ('{0}, {1} message(s) this session{2}' -f $sl.Sync.Status, $sl.Count, $(if ([int]$sl.Rejected -gt 0) { (', {0} ignored from other senders (last {1}; allow it in Settings -> ROUTER LOGS if it is yours)' -f [int]$sl.Rejected, $sl.LastRejected) } else { '' }))
}

# ============================================================================ latency spike hunter

# Watches the once-a-second internet ping. A spike = 3x the normal ping (and at least 60 ms more);
# for each one the likely cause is noted: Wi-Fi / LAN (router ping spiked too), own traffic
# (download / upload), roaming or weak signal, a new device, a speed test, or the internet side.
function Update-NtSpikes {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [bool]$SpeedRunning = $false)
    if ($null -eq $State.Spikes) { $State.Spikes = @{ Base = (New-Object System.Collections.ArrayList); GwBase = (New-Object System.Collections.ArrayList); Sent = -1; Open = $null; Recent = (New-Object System.Collections.ArrayList); Bssid = ''; BssidT = [DateTime]::MinValue; Alerted = [DateTime]::MinValue } }
    $sp = $State.Spikes
    $probe = [string]$State.ProbeHost
    if ($probe -eq '' -or -not $State.Stats.ContainsKey($probe)) { return }
    $rec = $State.Stats[$probe]
    if ([int]$rec.Sent -eq [int]$sp.Sent) { return }
    $sp.Sent = [int]$rec.Sent
    $rtt = [int]$rec.Last
    $now = Get-Date
    # Wi-Fi roaming tracker
    $w = $null
    try { $w = Get-NtWifiSummary $State.Mon.Wifi.Info } catch { }
    if ($null -ne $w -and [string]$w.BSSID -ne '' -and [string]$w.BSSID -ne [string]$sp.Bssid) { if ([string]$sp.Bssid -ne '') { $sp.BssidT = $now }; $sp.Bssid = [string]$w.BSSID }
    $gwRtt = -1
    if ([string]$State.GwIP -ne '' -and $State.Stats.ContainsKey([string]$State.GwIP)) { $gwRtt = [int]$State.Stats[[string]$State.GwIP].Last }
    if ($rtt -lt 0) { return }               # lost pings are counted as outages, not spikes
    $base = 0.0
    if ($sp.Base.Count -ge 20) { $sorted = @($sp.Base | Sort-Object); $base = [double]$sorted[[int]($sorted.Count / 2)] }
    $gwBase = 0.0
    if ($sp.GwBase.Count -ge 20) { $sorted = @($sp.GwBase | Sort-Object); $gwBase = [double]$sorted[[int]($sorted.Count / 2)] }
    $isSpike = ($base -gt 0 -and $rtt -ge [Math]::Max($base * 3, $base + 60) -and $rtt -ge 60)
    if (-not $isSpike) {
        [void]$sp.Base.Add($rtt); while ($sp.Base.Count -gt 300) { $sp.Base.RemoveAt(0) }
        if ($gwRtt -ge 0) { [void]$sp.GwBase.Add($gwRtt); while ($sp.GwBase.Count -gt 300) { $sp.GwBase.RemoveAt(0) } }
        if ($null -ne $sp.Open -and ($now - [DateTime]$sp.Open.Last).TotalSeconds -ge 5) { Close-NtSpike -State $State }
        return
    }
    if ($null -eq $sp.Open) {
        # what was going on?
        $causes = New-Object System.Collections.ArrayList
        if ($gwRtt -ge 0 -and $gwBase -gt 0 -and $gwRtt -ge [Math]::Max($gwBase * 3, $gwBase + 30)) { [void]$causes.Add(('Wi-Fi / LAN: the router ping jumped too ({0} ms)' -f $gwRtt)) }
        $down = 0.0; $up = 0.0
        if ($State.Down.Count -gt 0) { $down = [double]$State.Down[$State.Down.Count - 1]; $up = [double]$State.Up[$State.Up.Count - 1] }
        if ($down -ge 3MB -or $up -ge 1MB) { [void]$causes.Add(('this PC was busy: {0:N1} MB/s down, {1:N1} MB/s up (bufferbloat)' -f ($down / 1MB), ($up / 1MB))) }
        if ($SpeedRunning) { [void]$causes.Add('a speed test was running') }
        if (($now - [DateTime]$sp.BssidT).TotalSeconds -le 30) { [void]$causes.Add('Wi-Fi switched access point just before') }
        if ($null -ne $w -and [string]$w.SSID -ne '' -and [int]$w.Signal -ge 0 -and [int]$w.Signal -lt 45) { [void]$causes.Add(('weak Wi-Fi signal ({0} %)' -f $w.Signal)) }
        $newDev = @($State.Mon.Inventory.Values | Where-Object { ($now - [DateTime]$_.FirstSeen).TotalMinutes -le 3 })
        if ($newDev.Count -gt 0) { [void]$causes.Add(('a new device joined ({0})' -f (Get-NtDeviceDisplayName $newDev[0]))) }
        if ($causes.Count -eq 0) { [void]$causes.Add('internet side (router fine, PC quiet): ISP or the path beyond') }
        $sp.Open = @{ Start = $now; Last = $now; Peak = $rtt; Base = $base; Cause = ($causes -join '; ') }
    } else {
        $sp.Open.Last = $now
        if ($rtt -gt [int]$sp.Open.Peak) { $sp.Open.Peak = $rtt }
    }
}

function Close-NtSpike {
    param($State)
    $sp = $State.Spikes
    $o = $sp.Open
    $sp.Open = $null
    if ($null -eq $o) { return }
    $secs = [Math]::Max(1, [int]([DateTime]$o.Last - [DateTime]$o.Start).TotalSeconds + 1)
    $row = [pscustomobject]@{ Time = ([DateTime]$o.Start).ToString('yyyy-MM-dd HH:mm:ss'); Seconds = $secs; PeakMs = [int]$o.Peak; NormalMs = [int]$o.Base; Cause = [string]$o.Cause }
    [void]$sp.Recent.Insert(0, $row)
    while ($sp.Recent.Count -gt 200) { $sp.Recent.RemoveAt($sp.Recent.Count - 1) }
    try {
        $f = Get-NtDataFile -State $State -Name 'spikes.csv'
        if ($f) {
            if (-not (Test-Path -LiteralPath $f)) { [System.IO.File]::WriteAllText($f, ('Time,Seconds,PeakMs,NormalMs,Cause' + [Environment]::NewLine)) }
            [System.IO.File]::AppendAllText($f, ('{0},{1},{2},{3},"{4}"{5}' -f $row.Time, $row.Seconds, $row.PeakMs, $row.NormalMs, ($row.Cause -replace '"', ''''), [Environment]::NewLine))
        }
    } catch { }
    # many spikes in a short time: one alert
    $recent = @($sp.Recent | Where-Object { ((Get-Date) - [DateTime]::ParseExact($_.Time, 'yyyy-MM-dd HH:mm:ss', $null)).TotalMinutes -le 10 })
    if ($recent.Count -ge 5 -and ((Get-Date) - [DateTime]$sp.Alerted).TotalMinutes -ge 30 -and [bool]$State.Settings['SpikeAlerts']) {
        $sp.Alerted = Get-Date
        $top = @($recent | Group-Object { ([string]$_.Cause).Split(';')[0].Split(':')[0] } | Sort-Object Count -Descending)[0].Name
        Add-NtAlert -State $State -Level 'warn' -Text ('Latency spikes: {0} in the last 10 minutes (peak {1} ms). Most likely: {2}' -f $recent.Count, (@($recent | ForEach-Object { $_.PeakMs } | Measure-Object -Maximum).Maximum), $top)
    }
}

# Text for the Tools tab: recent spikes and a summary of the last 7 days.
function Get-NtSpikeReport {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $L = New-Object System.Collections.ArrayList
    [void]$L.Add('LATENCY SPIKE HUNTER')
    [void]$L.Add('A spike = the internet ping jumps to 3x its normal value (at least +60 ms). Each one is saved with what else was going on.')
    $base = 0
    if ($null -ne $State.Spikes -and $State.Spikes.Base.Count -ge 20) { $s = @($State.Spikes.Base | Sort-Object); $base = [int]$s[[int]($s.Count / 2)] }
    [void]$L.Add(('Normal ping now: {0}' -f $(if ($base -gt 0) { "$base ms" } else { 'still learning (first ~20 s)' })))
    [void]$L.Add('')
    $rows = @()
    try {
        $f = Get-NtDataFile -State $State -Name 'spikes.csv'
        if ($f -and (Test-Path -LiteralPath $f)) { $rows = @(Import-Csv -LiteralPath $f) }
    } catch { }
    $since = (Get-Date).AddDays(-7)
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $rows = @($rows | Where-Object { $t = [DateTime]::MinValue; [DateTime]::TryParseExact([string]$_.Time, 'yyyy-MM-dd HH:mm:ss', $inv, [Globalization.DateTimeStyles]::None, [ref]$t) -and $t -ge $since })
    [void]$L.Add(('LAST 7 DAYS: {0} spike(s)' -f $rows.Count))
    if ($rows.Count -gt 0) {
        [void]$L.Add('')
        [void]$L.Add('LIKELY CAUSES')
        foreach ($g in @($rows | Group-Object { ([string]$_.Cause).Split(';')[0].Split('(')[0].Trim() } | Sort-Object Count -Descending)) { [void]$L.Add(('  {0,4}x  {1}' -f $g.Count, $g.Name)) }
        [void]$L.Add('')
        [void]$L.Add('BY HOUR OF DAY')
        for ($h = 0; $h -lt 24; $h++) {
            $n = @($rows | Where-Object { ([string]$_.Time).Substring(11, 2) -eq ('{0:00}' -f $h) }).Count
            if ($n -gt 0) { [void]$L.Add(('  {0:00}:00  {1,4} {2}' -f $h, $n, ('#' * [Math]::Min(60, $n)))) }
        }
        [void]$L.Add('')
        [void]$L.Add('LATEST')
        foreach ($r in ($rows | Select-Object -Last 40 | Sort-Object Time -Descending)) { [void]$L.Add(('  {0}  {1,4} ms (normal {2}) {3,3} s  {4}' -f $r.Time, $r.PeakMs, $r.NormalMs, $r.Seconds, $r.Cause)) }
    }
    [void]$L.Add('')
    [void]$L.Add('Tips: "Wi-Fi / LAN" spikes -> signal, channel or a busy access point; "this PC was busy" -> bufferbloat, enable SQM / QoS on the router; "internet side" at the same hours every day -> ISP congestion (send them the ISP report).')
    (($L.ToArray()) -join "`r`n")
}

# ============================================================================ router admin bookmark

function Get-NtRouterBookmark {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $r = @{ Url = ''; Model = ''; Note = '' }
    try {
        $f = Get-NtDataFile -State $State -Name 'router.json'
        if ($f -and (Test-Path -LiteralPath $f)) {
            $o = [System.IO.File]::ReadAllText($f) | ConvertFrom-Json
            $r.Url = [string]$o.Url; $r.Model = [string]$o.Model; $r.Note = [string]$o.Note
        }
    } catch { }
    $r
}

# Saves what is known (empty values keep the old ones).
function Set-NtRouterBookmark {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [string]$Url = '', [string]$Model = '', [string]$Note = $null)
    $r = Get-NtRouterBookmark -State $State
    $changed = $false
    if ($Url -ne '' -and -not (Test-NtWebUrl $Url)) { $Url = '' }          # http(s) only
    if ($Url -ne '' -and $Url -ne $r.Url) { $r.Url = $Url; $changed = $true }
    if ($Model -ne '' -and $Model -ne $r.Model) { $r.Model = $Model; $changed = $true }
    if ($null -ne $Note -and $Note -ne $r.Note) { $r.Note = $Note; $changed = $true }
    if (-not $changed) { return }
    try {
        $f = Get-NtDataFile -State $State -Name 'router.json'
        if ($f) { [System.IO.File]::WriteAllText($f, ([pscustomobject]@{ Url = $r.Url; Model = $r.Model; Note = $r.Note; Updated = (Get-Date).ToString('yyyy-MM-dd HH:mm') } | ConvertTo-Json)) }
    } catch { }
}

# The admin page to open: the bookmark, else http://<router>/.
function Get-NtRouterAdminUrl {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $b = Get-NtRouterBookmark -State $State
    if ($b.Url -ne '' -and (Test-NtWebUrl $b.Url)) { return $b.Url }
    if ([string]$State.GwIP -ne '') { return ('http://{0}/' -f $State.GwIP) }
    ''
}

# Learns the router model from UPnP (once a scan found it).
function Update-NtRouterBookmark {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $gw = [string]$State.GwIP
    if ($gw -eq '' -or $null -eq $State.Intel -or -not $State.Intel.ContainsKey($gw)) { return }
    $u = $State.Intel[$gw].Upnp
    if ($null -eq $u) { return }
    $model = ('{0} {1}' -f [string]$u.Maker, [string]$u.Model).Trim()
    if ($model -eq '') { $model = [string]$u.Name }
    if ($model -ne '') { Set-NtRouterBookmark -State $State -Model $model }
}

# ============================================================================ night summary (AIKO's morning greeting)

function Get-NtNightSummary {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $from = (Get-Date).Date
    $to = $from.AddHours(6)
    $outs = @(Get-NtOutagesSince -State $State -Since $from | Where-Object { [DateTime]$_.Start -lt $to -and [string]$_.Scope -ne 'Dns' })
    $new = @($State.Mon.Inventory.Values | Where-Object { [DateTime]$_.FirstSeen -ge $from -and [DateTime]$_.FirstSeen -lt $to })
    $sp = 0
    if ($null -ne $State.Spikes) { $sp = @($State.Spikes.Recent | Where-Object { [string]$_.Time -lt $to.ToString('yyyy-MM-dd HH:mm:ss') -and [string]$_.Time -ge $from.ToString('yyyy-MM-dd HH:mm:ss') }).Count }
    $asleep = $false
    try { $asleep = Test-NtAsleepAt $State $from.AddHours(3) } catch { }
    if ($asleep) { return @{ Text = 'Good morning {HOST}! We both slept through the night, so I have no gossip.'; Mood = 'happy' } }
    if ($outs.Count -eq 0 -and $new.Count -eq 0) { return @{ Text = (Get-Random -InputObject @('Good morning {HOST}! Quiet night: no outages, no strangers. I kept watch.', 'Morning! The network behaved all night. Suspicious, but nice.')); Mood = 'happy' } }
    $bits = @()
    if ($outs.Count -gt 0) { $tot = 0; foreach ($o in $outs) { $tot += [int]$o.Seconds }; $bits += ('{0} outage(s), {1} in total' -f $outs.Count, (Format-NtDuration $tot)) }
    if ($new.Count -gt 0) { $bits += ('{0} new device(s) showed up' -f $new.Count) }
    if ($sp -gt 0) { $bits += ('{0} lag spike(s)' -f $sp) }
    @{ Text = ('Good morning {{HOST}}. Night report: {0}. Coffee first, then the Events tab?' -f ($bits -join ', ')); Mood = $(if ($outs.Count -gt 0) { 'dizzy' } else { 'star' }) }
}

# ============================================================================ PoE watch (GUI side)

function Start-NtPoeWatchJob {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Runspace)
    $mods = @((Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1'), (Join-Path (Split-Path $PSScriptRoot -Parent) 'Tools\NetTool.Extras.psm1'), (Join-Path (Split-Path $PSScriptRoot -Parent) 'Tools\NetTool.Extras2.psm1'))
    $comm = [string]$State.Settings['PoeCommunity']; if ($comm -eq '') { $comm = 'public' }
    Start-NtWorker -Runspace $Runspace -Modules $mods -Command 'Get-NtPoeData' -Arguments @{ Target = [string]$State.Settings['PoeHost']; Community = $comm }
}

# Compares a PoE reading with the last one: a port that was powering a device and stopped -> warn,
# a port in fault -> bad, power back -> info. The switch not answering is told once.
function Merge-NtPoeWatch {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Data)
    if ($null -eq $Data) { return }
    if ($null -eq $State.PoeWatch) { $State.PoeWatch = @{ Last = @{}; Down = $false; Host = '' } }
    $pw = $State.PoeWatch
    if ([string]$pw.Host -ne [string]$Data.Target) { $pw.Last = @{}; $pw.Down = $false; $pw.Host = [string]$Data.Target }
    if (-not [bool]$Data.Ok) {
        if (-not $pw.Down) { $pw.Down = $true; Add-NtAlert -State $State -Level 'warn' -Text ('PoE watch: switch {0} does not answer ({1})' -f $Data.Target, $Data.Error) }
        return
    }
    if ($pw.Down) { $pw.Down = $false; Add-NtAlert -State $State -Level 'info' -Text ('PoE watch: switch {0} answers again' -f $Data.Target) }
    $first = ($pw.Last.Count -eq 0)
    $now = @{}
    foreach ($p in @($Data.Ports)) {
        $k = [string]$p.Port
        $now[$k] = [string]$p.Status
        $nm = [string]$p.Alias
        if ($nm -eq '') { $nm = [string]$p.Name }
        if ($nm -eq '') { $nm = 'port ' + $k } else { $nm = ('port {0} ({1})' -f $k, $nm) }
        if ($first) { continue }
        $was = [string]$pw.Last[$k]
        $is = [string]$p.Status
        if ($was -eq $is) { continue }
        if ($is -like 'FAULT*') { Add-NtAlert -State $State -Level 'bad' -Text ('PoE: {0} on {1} reports a power FAULT (overload, broken cable or device)' -f $nm, $Data.Name) }
        elseif ($was -eq 'delivering') { Add-NtAlert -State $State -Level 'warn' -Text ('PoE: {0} on {1} stopped delivering power - the camera / access point there is off' -f $nm, $Data.Name) }
        elseif ($is -eq 'delivering' -and $was -ne '') { Add-NtAlert -State $State -Level 'info' -Text ('PoE: {0} on {1} powers a device again' -f $nm, $Data.Name) }
    }
    if ([int]$Data.BudgetW -gt 0 -and [int]$Data.UsedW -ge 0.9 * [int]$Data.BudgetW -and -not [bool]$pw.Budget) { $pw.Budget = $true; Add-NtAlert -State $State -Level 'warn' -Text ('PoE: {0} uses {1} of {2} W - close to its power budget' -f $Data.Name, $Data.UsedW, $Data.BudgetW) }
    elseif ([int]$Data.BudgetW -gt 0 -and [int]$Data.UsedW -lt 0.8 * [int]$Data.BudgetW) { $pw.Budget = $false }
    $pw.Last = $now
}

# ============================================================================ new open ports

# Learns which ports each known device offers (from the port probe). A device that later opens a
# port it did not have before raises an alert ("camera now offers Telnet"). The first time a
# device is seen its ports are learned quietly. Kept per network in ports-known.json.
function Update-NtPortWatch {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $dir = [string]$State.Mon.DataDir
    if ($dir -eq '' -or $null -eq $State.Topology) { return }
    if ($null -eq $State.PortWatch -or [string]$State.PortWatch.Dir -ne $dir) {
        $known = @{}
        $f = Join-Path $dir 'ports-known.json'
        try { if (Test-Path -LiteralPath $f) { $o = [System.IO.File]::ReadAllText($f) | ConvertFrom-Json; foreach ($p in $o.PSObject.Properties) { $known[$p.Name] = [int[]]@($p.Value) } } } catch { }
        $State.PortWatch = @{ Dir = $dir; File = $f; Known = $known }
    }
    $pw = $State.PortWatch
    $changed = $false
    foreach ($sn in @($State.Topology.Subnets)) {
        foreach ($d in (@($sn.Hosts) + $sn.Hub)) {
            if ($null -eq $d -or [string]$d.Role -eq 'This PC' -or [string]$d.IP -eq '' -or [string]$d.Mac -eq '') { continue }
            $ip = [string]$d.IP
            if (-not $State.Intel.ContainsKey($ip)) { continue }
            $rec = $State.Intel[$ip]
            if ($null -eq $rec -or $null -eq $rec.Ports) { continue }
            $ports = [int[]]@($rec.Ports)
            $key = Get-NtInventoryKey $d
            if ($key -eq '') { continue }
            if (-not $pw.Known.ContainsKey($key)) { $pw.Known[$key] = $ports; $changed = $true; continue }
            $new = @($ports | Where-Object { $pw.Known[$key] -notcontains $_ })
            if ($new.Count -eq 0) { continue }
            $pw.Known[$key] = [int[]]@(@($pw.Known[$key]) + $new | Sort-Object -Unique)
            $changed = $true
            if ([bool]$State.Settings['PortWatchAlerts']) {
                $nm = ''
                try { $nm = [string](Get-NtDeviceLabel -State $State -Device $d) } catch { }
                if ($nm -eq '') { try { $nm = [string](Get-NtDisplayName -State $State -Device $d -NoLabel).Name } catch { } }
                if ($nm -eq '') { $nm = $ip }
                $txt = (@($new | ForEach-Object { $n = ''; try { $n = [string](Get-NtPortName $_) } catch { }; if ($n -ne '' -and $n -ne [string]$_) { '{0} ({1})' -f $_, $n } else { [string]$_ } }) -join ', ')
                $risky = @($new | Where-Object { $_ -in 21, 23, 445, 3389, 5900, 1883, 2323, 8291 }).Count -gt 0
                Add-NtAlert -State $State -Level $(if ($risky) { 'bad' } else { 'warn' }) -Text ('New open port on {0} ({1}): {2}' -f $nm, $ip, $txt)
            }
        }
    }
    if ($changed) {
        try {
            $o = [ordered]@{}
            foreach ($k in @($pw.Known.Keys | Sort-Object)) { $o[$k] = @($pw.Known[$k]) }
            [System.IO.File]::WriteAllText($pw.File, (ConvertTo-Json -InputObject $o -Depth 3 -Compress))
        } catch { }
    }
}

# ============================================================================ IP conflicts / ARP spoofing

# Watches which MAC answers for each IP. The router's address suddenly answering with the MAC of
# another device on the LAN is the classic sign of ARP spoofing (someone in the middle); an IP that
# keeps flipping between two MACs is an IP conflict. Listens only (uses the scan results).
function Update-NtArpGuard {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    if ($null -eq $State.Topology) { return }
    if ($null -eq $State.ArpGuard -or [string]$State.ArpGuard.Dir -ne [string]$State.Mon.DataDir) { $State.ArpGuard = @{ Dir = [string]$State.Mon.DataDir; Hist = @{}; Told = @{} } }
    $ag = $State.ArpGuard
    $now = Get-Date
    $byMac = @{}
    $cur = @{}
    foreach ($sn in @($State.Topology.Subnets)) {
        foreach ($d in (@($sn.Hosts) + $sn.Hub)) {
            if ($null -eq $d -or [string]$d.IP -eq '' -or [string]$d.Mac -eq '' -or [string]$d.Role -eq 'This PC') { continue }
            $mac = ([string]$d.Mac).ToUpper()
            $cur[[string]$d.IP] = $mac
            if (-not $byMac.ContainsKey($mac)) { $byMac[$mac] = New-Object System.Collections.ArrayList }
            [void]$byMac[$mac].Add([string]$d.IP)
        }
    }
    foreach ($ip in @($cur.Keys)) {
        $mac = $cur[$ip]
        if (-not $ag.Hist.ContainsKey($ip)) { $ag.Hist[$ip] = New-Object System.Collections.ArrayList }
        $h = $ag.Hist[$ip]
        if ($h.Count -eq 0 -or [string]$h[$h.Count - 1].Mac -ne $mac) { [void]$h.Add(@{ Mac = $mac; T = $now }) }
        while ($h.Count -gt 0 -and ($now - [DateTime]$h[0].T).TotalMinutes -gt 30) { $h.RemoveAt(0) }
        $macs = @($h | ForEach-Object { [string]$_.Mac } | Select-Object -Unique)
        $isGw = ($ip -eq [string]$State.GwIP)
        # the router's IP answered by a MAC that is also another device's MAC: spoofing
        if ($isGw -and $byMac.ContainsKey($mac) -and @($byMac[$mac] | Where-Object { $_ -ne $ip }).Count -gt 0) {
            $k = 'spoof|' + $mac
            if (-not $ag.Told.ContainsKey($k) -or ($now - [DateTime]$ag.Told[$k]).TotalHours -ge 6) {
                $ag.Told[$k] = $now
                Add-NtAlert -State $State -Level 'bad' -Text ('POSSIBLE ARP SPOOFING: the router address {0} is answered by {1}, which is also {2}. Someone may be listening in on the network.' -f $ip, $mac, ((@($byMac[$mac] | Where-Object { $_ -ne $ip })) -join ', '))
            }
            continue
        }
        # an IP flipping between MACs (A -> B -> A) within 30 minutes: conflict
        if ($macs.Count -ge 2 -and $h.Count -ge 3) {
            $k = 'conflict|' + $ip
            if (-not $ag.Told.ContainsKey($k) -or ($now - [DateTime]$ag.Told[$k]).TotalHours -ge 6) {
                $ag.Told[$k] = $now
                Add-NtAlert -State $State -Level $(if ($isGw) { 'bad' } else { 'warn' }) -Text ('IP conflict: {0} is used by more than one device ({1}). Give one of them another address or a DHCP reservation.' -f $ip, ($macs -join ', '))
            }
        }
    }
}

# ============================================================================ VPN watch

$script:VpnRx = '(?i)tap-|wintun|wireguard|openvpn|vpn|nordlynx|pangp|anyconnect|fortinet|forticlient|tailscale|zerotier|proton|mullvad|expressvpn|surfshark|juniper|sonicwall|ikev2|l2tp|sstp'

# VPN adapters that are up right now (names), sorted.
function Get-NtVpnAdapters {
    [CmdletBinding()]
    param()
    $out = @()
    try {
        foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
            if ([string]$nic.OperationalStatus -ne 'Up') { continue }
            $t = [string]$nic.NetworkInterfaceType
            if ($t -eq 'Loopback') { continue }
            if ($t -eq 'Ppp' -or [string]$nic.Description -match $script:VpnRx -or [string]$nic.Name -match $script:VpnRx) { $out += [string]$nic.Name }
        }
    } catch { }
    @($out | Sort-Object)
}

Export-ModuleMember -Function Update-NtPortWatch, Update-NtArpGuard, Get-NtVpnAdapters, Start-NtPoeWatchJob, Merge-NtPoeWatch, Update-NtSyslog, Stop-NtSyslog, Get-NtSyslogStatus, Update-NtSpikes, Get-NtSpikeReport, Get-NtRouterBookmark, Set-NtRouterBookmark, Get-NtRouterAdminUrl, Update-NtRouterBookmark, Get-NtNightSummary
