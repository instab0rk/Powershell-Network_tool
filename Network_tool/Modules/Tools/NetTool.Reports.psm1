# NetTool.Reports
# Text and HTML built from the saved monitoring data (GUI side): diagnostics summary, ISP report,
# overview of all networks in Data\Networks, weekly summary. ASCII only.

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Models.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Discovery.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Monitor.psm1') -DisableNameChecking

function ConvertTo-NtNum {
    param($Value)
    $d = 0.0
    $s = ([string]$Value).Replace(',', '.')
    if ([double]::TryParse($s, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$d)) { return $d }
    $null
}

# Internet outages split into "ISP side" (router fine, internet gone) and "local" (router / Wi-Fi
# gone too, or the PC was asleep). Returns @{ Isp; Local; Dns } lists of outage objects.
function Get-NtOutageSplit {
    param($State, [DateTime]$Since)
    $all = @(Get-NtOutagesSince -State $State -Since $Since)
    $gw = @($all | Where-Object { [string]$_.Scope -eq 'Gateway' })
    $isp = New-Object System.Collections.ArrayList
    $loc = New-Object System.Collections.ArrayList
    $dns = New-Object System.Collections.ArrayList
    foreach ($o in $all) {
        $st = [DateTime]$o.Start
        $en = $st.AddSeconds([int]$o.Seconds)
        if ([string]$o.Scope -eq 'Dns') { [void]$dns.Add($o); continue }
        if ([string]$o.Scope -eq 'Gateway') { [void]$loc.Add($o); continue }
        $overlap = $false
        foreach ($g in $gw) {
            $gs = [DateTime]$g.Start; $ge = $gs.AddSeconds([int]$g.Seconds)
            if ($gs -lt $en -and $ge -gt $st) { $overlap = $true; break }
        }
        if ($overlap -or (Test-NtAsleepAt $State $st)) { [void]$loc.Add($o) } else { [void]$isp.Add($o) }
    }
    @{ Isp = $isp.ToArray(); Local = $loc.ToArray(); Dns = $dns.ToArray() }
}

# ---------------------------------------------------------------------------- diagnostics summary

function Get-NtDiagSummary {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $L = New-Object System.Collections.ArrayList
    $add = { param($t) [void]$L.Add([string]$t) }
    & $add ('NETWORK DIAGNOSTICS  {0}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm'))
    & $add ('PC: {0}   Windows {1}   user {2}' -f [Environment]::MachineName, [Environment]::OSVersion.Version, [Environment]::UserName)
    $lbl = Get-NtDataNetworkLabel -State $State
    if ($lbl -ne '') { & $add ('Network: ' + $lbl) }
    & $add ''
    & $add 'CONNECTION'
    try {
        foreach ($a in @(Get-NtAdapters)) { & $add ('  {0}: {1} ({2}), router {3}, DNS {4}, MAC {5}' -f $a.Alias, $a.IP, $a.Cidr, $(if ($a.GwIP) { $a.GwIP } else { '-' }), (@($a.Dns) -join ' '), $a.Mac) }
    } catch { }
    if ($null -ne $State.Public -and $State.Public.Found) { & $add ('  Public IP {0}, {1} {2}' -f $State.Public.IP, $State.Public.Org, $State.Public.Location) }
    try {
        $w = Get-NtWifiSummary $State.Mon.Wifi.Info
        if ([string]$w.SSID -ne '') { & $add ('  Wi-Fi "{0}" signal {1} %, {2}, channel {3}, {4} / {5} Mbit/s' -f $w.SSID, $w.Signal, $w.Radio, $w.Channel, $w.Rx, $w.Tx) }
    } catch { }
    & $add ''
    & $add 'CURRENT STATE'
    & $add ('  ' + [string]$State.Summary)
    foreach ($c in @($State.Mon.Checks.Values)) { if ([string]$c.Status -ne 'ok') { & $add ('  [{0}] {1}: {2}' -f ([string]$c.Status).ToUpper(), $c.Name, $c.Value) } }
    & $add ''
    & $add 'OUTAGES, LAST 7 DAYS'
    $sp = Get-NtOutageSplit $State (Get-Date).AddDays(-7)
    $any = $false
    foreach ($o in @(@($sp.Isp) + @($sp.Local) + @($sp.Dns) | Sort-Object Start -Descending | Select-Object -First 40)) {
        $any = $true
        & $add ('  {0}  {1,-9} {2}' -f ([DateTime]$o.Start).ToString('ddd dd.MM HH:mm', [Globalization.CultureInfo]::InvariantCulture), $o.Scope, (Format-NtDuration ([int]$o.Seconds)))
    }
    if (-not $any) { & $add '  none' }
    & $add ''
    & $add 'SPEED TESTS, LAST 10'
    $tests = @(Get-NtSpeedTestsSince -State $State -Since (Get-Date).AddDays(-60) | Select-Object -Last 10)
    if ($tests.Count -eq 0) { & $add '  none' }
    foreach ($t in $tests) { & $add ('  {0}  down {1} / up {2} Mbit/s, ping {3} ms, jitter {4} ms, loss {5} %, bufferbloat {6}' -f $t.Time, $t.DownMbps, $t.UpMbps, $t.IdleMs, $t.JitterMs, $t.LossInternet, $t.Bufferbloat) }
    & $add ''
    & $add 'RECENT ALERTS'
    foreach ($a in @($State.Mon.Alerts | Select-Object -First 30)) { & $add ('  {0} [{1}] {2}' -f ([DateTime]$a.Time).ToString('dd.MM HH:mm'), $a.Level, $a.Text) }
    (($L.ToArray()) -join "`r`n")
}

# ---------------------------------------------------------------------------- ISP report (HTML)

function New-NtIspReportHtml {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [int]$Days = 30)
    $enc = { param($s) [System.Net.WebUtility]::HtmlEncode([string]$s) }
    $since = (Get-Date).Date.AddDays(-($Days - 1))
    $sp = Get-NtOutageSplit $State $since
    $isp = @($sp.Isp | Sort-Object Start)
    $tests = @(Get-NtSpeedTestsSince -State $State -Since $since)
    $pd = 0.0; $pu = 0.0
    try { $pd = [double]$State.Settings['SubscribedDown'] } catch { }
    try { $pu = [double]$State.Settings['SubscribedUp'] } catch { }
    $daySums = @(Get-NtDaySummaries -State $State -Days $Days)
    $ispTot = 0; foreach ($o in $isp) { $ispTot += [int]$o.Seconds }
    $longest = 0; foreach ($o in $isp) { if ([int]$o.Seconds -gt $longest) { $longest = [int]$o.Seconds } }
    $mon = 0; $down = 0
    foreach ($d in $daySums) { $mon += [int]$d.Minutes; $down += [int]$d.DownMin }
    $avail = ''
    if ($mon -gt 0) { $avail = ('{0:N2} %' -f (100.0 * ($mon - $down) / $mon)) }
    $dn = @($tests | ForEach-Object { ConvertTo-NtNum $_.DownMbps } | Where-Object { $null -ne $_ })
    $up = @($tests | ForEach-Object { ConvertTo-NtNum $_.UpMbps } | Where-Object { $null -ne $_ })
    $avgD = $null; if ($dn.Count -gt 0) { $avgD = ($dn | Measure-Object -Average).Average }
    $avgU = $null; if ($up.Count -gt 0) { $avgU = ($up | Measure-Object -Average).Average }
    $below = 0
    if ($pd -gt 0) { foreach ($v in $dn) { if ($v -lt 0.8 * $pd) { $below++ } } }
    $net = Get-NtDataNetworkLabel -State $State
    $pubIp = ''; $org = ''
    if ($null -ne $State.Public -and $State.Public.Found) { $pubIp = [string]$State.Public.IP; $org = [string]$State.Public.Org }

    $sb = New-Object System.Text.StringBuilder
    $w = { param($t) [void]$sb.AppendLine([string]$t) }
    & $w '<!doctype html><html><head><meta charset="utf-8"><title>Internet connection report</title>'
    & $w '<style>body{font-family:Segoe UI,Arial,sans-serif;margin:32px;color:#111;max-width:1000px}h1{font-size:22px;margin:0 0 4px}h2{font-size:16px;margin:28px 0 8px;border-bottom:1px solid #ccc;padding-bottom:4px}.sub{color:#555;font-size:13px}.grid{display:grid;grid-template-columns:repeat(4,1fr);gap:10px;margin-top:16px}.box{border:1px solid #ccc;border-radius:6px;padding:10px}.box b{display:block;font-size:20px}.box span{font-size:12px;color:#555}table{border-collapse:collapse;width:100%;font-size:13px}th,td{border:1px solid #ddd;padding:4px 6px;text-align:left}th{background:#f2f2f2}.bad{color:#b00020;font-weight:600}.note{font-size:12px;color:#555;margin-top:24px}@media print{body{margin:12mm}}</style></head><body>'
    & $w ('<h1>Internet connection report</h1><div class="sub">{0} to {1} ({2} days) &middot; network {3} &middot; ISP {4} &middot; public IP {5} &middot; made {6} on {7}</div>' -f $since.ToString('yyyy-MM-dd'), (Get-Date).ToString('yyyy-MM-dd'), $Days, (& $enc $net), (& $enc $org), (& $enc $pubIp), (Get-Date).ToString('yyyy-MM-dd HH:mm'), (& $enc ([Environment]::MachineName)))
    & $w '<div class="grid">'
    & $w ('<div class="box"><b>{0}</b><span>internet availability (while monitored)</span></div>' -f $(if ($avail) { $avail } else { 'n/a' }))
    & $w ('<div class="box"><b>{0}</b><span>internet outages with the router working ({1} in total, longest {2})</span></div>' -f $isp.Count, (Format-NtDuration $ispTot), (Format-NtDuration $longest))
    & $w ('<div class="box"><b>{0}</b><span>average download / upload, Mbit/s ({1} tests)</span></div>' -f $(if ($null -ne $avgD) { ('{0:N0} / {1:N0}' -f $avgD, $avgU) } else { 'n/a' }), $tests.Count)
    if ($pd -gt 0) { & $w ('<div class="box"><b>{0} of {1}</b><span>tests below 80 % of the plan ({2:N0} / {3:N0} Mbit/s)</span></div>' -f $below, $dn.Count, $pd, $pu) }
    else { & $w '<div class="box"><b>-</b><span>plan speed not set (Settings: subscribed download / upload)</span></div>' }
    & $w '</div>'

    & $w '<h2>Per day</h2><table><tr><th>Date</th><th>Monitored</th><th>Internet down</th><th>Availability</th><th>Packet loss</th><th>Avg ping</th><th>Speed tests (avg down / up)</th></tr>'
    for ($i = 0; $i -lt $Days; $i++) {
        $day = (Get-Date).Date.AddDays(-$i)
        $key = $day.ToString('yyyy-MM-dd')
        $d = $null; foreach ($x in $daySums) { if ([string]$x.Date -eq $key) { $d = $x } }
        $dt = @($tests | Where-Object { ([string]$_.Time).StartsWith($key) })
        $spd = ''
        if ($dt.Count -gt 0) {
            $a1 = (@($dt | ForEach-Object { ConvertTo-NtNum $_.DownMbps } | Where-Object { $null -ne $_ }) | Measure-Object -Average).Average
            $a2 = (@($dt | ForEach-Object { ConvertTo-NtNum $_.UpMbps } | Where-Object { $null -ne $_ }) | Measure-Object -Average).Average
            $spd = ('{0} &times; &nbsp; {1:N0} / {2:N0}' -f $dt.Count, $a1, $a2)
        }
        if ($null -eq $d) { & $w ('<tr><td>{0}</td><td colspan="5" class="sub">not monitored</td><td>{1}</td></tr>' -f $day.ToString('ddd yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture), $spd); continue }
        $cls = ''; if ([double]$d.Availability -ge 0 -and [double]$d.Availability -lt 99.5) { $cls = ' class="bad"' }
        & $w ('<tr><td>{0}</td><td>{1:N1} h</td><td>{2} min</td><td{3}>{4}</td><td>{5}</td><td>{6}</td><td>{7}</td></tr>' -f $day.ToString('ddd yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture), ($d.Minutes / 60.0), $d.DownMin, $cls, $(if ([double]$d.Availability -ge 0) { '{0:N2} %' -f $d.Availability } else { '-' }), $(if ([double]$d.LossPct -ge 0) { '{0:N2} %' -f $d.LossPct } else { '-' }), $(if ([double]$d.AvgMs -ge 0) { '{0:N0} ms' -f $d.AvgMs } else { '-' }), $spd)
    }
    & $w '</table>'

    & $w '<h2>Internet outages (router reachable, internet not)</h2>'
    if ($isp.Count -eq 0) { & $w '<p>None recorded.</p>' }
    else {
        & $w '<table><tr><th>Started</th><th>Ended</th><th>Duration</th></tr>'
        foreach ($o in $isp) { $st = [DateTime]$o.Start; & $w ('<tr><td>{0}</td><td>{1}</td><td>{2}</td></tr>' -f $st.ToString('yyyy-MM-dd HH:mm:ss'), $(if ($o.Open) { 'still going' } else { $st.AddSeconds([int]$o.Seconds).ToString('HH:mm:ss') }), (Format-NtDuration ([int]$o.Seconds))) }
        & $w '</table>'
    }
    $locs = @($sp.Local)
    if ($locs.Count -gt 0) { & $w ('<p class="sub">Not counted above: {0} interruption(s) where the router itself was unreachable or the PC was asleep (home network / Wi-Fi, not the ISP).</p>' -f $locs.Count) }

    & $w '<h2>Speed tests</h2>'
    if ($tests.Count -eq 0) { & $w '<p>No speed tests in this period.</p>' }
    else {
        & $w '<table><tr><th>Time</th><th>Download</th><th>Upload</th><th>% of plan (down)</th><th>Ping</th><th>Jitter</th><th>Loss</th><th>Bufferbloat</th><th>Server</th></tr>'
        foreach ($t in $tests) {
            $dv = ConvertTo-NtNum $t.DownMbps
            $pct = ''; $cls = ''
            if ($pd -gt 0 -and $null -ne $dv) { $p = 100.0 * $dv / $pd; $pct = ('{0:N0} %' -f $p); if ($p -lt 80) { $cls = ' class="bad"' } }
            & $w ('<tr><td>{0}</td><td>{1}</td><td>{2}</td><td{3}>{4}</td><td>{5}</td><td>{6}</td><td>{7}</td><td>{8}</td><td>{9}</td></tr>' -f (& $enc $t.Time), (& $enc $t.DownMbps), (& $enc $t.UpMbps), $cls, $pct, (& $enc $t.IdleMs), (& $enc $t.JitterMs), (& $enc $t.LossInternet), (& $enc $t.Bufferbloat), (& $enc $t.DownServer))
        }
        & $w '</table>'
    }
    & $w '<div class="note">Measured continuously by the Network tool on this PC: the router and an internet address are pinged every few seconds; an outage is counted when the internet stops answering while the router still answers, so problems in the home network are left out. Speed tests are in Mbit/s. Print this page or save it as PDF from the browser (Ctrl+P).</div>'
    & $w '</body></html>'
    $sb.ToString()
}

# ---------------------------------------------------------------------------- all networks

function Get-NtNetworkOverview {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $root = Join-Path ([string]$State.Mon.RootDir) 'Networks'
    $L = New-Object System.Collections.ArrayList
    [void]$L.Add('NETWORKS THIS PC HAS BEEN ON')
    [void]$L.Add(('Folder: {0}' -f $root))
    [void]$L.Add('')
    if (-not (Test-Path -LiteralPath $root)) { [void]$L.Add('No network folders yet.'); return (($L.ToArray()) -join "`r`n") }
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $since = (Get-Date).AddDays(-30)
    $rows = @()
    foreach ($d in @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue)) {
        $info = $null
        try { $info = [System.IO.File]::ReadAllText((Join-Path $d.FullName 'network.json')) | ConvertFrom-Json } catch { }
        $label = $d.Name; $last = ''; $first = ''; $kind = ''
        if ($null -ne $info) { $label = [string]$info.Label; $last = [string]$info.LastSeen; $first = [string]$info.FirstSeen; $kind = [string]$info.Kind }
        $devs = 0
        try { $j = [System.IO.File]::ReadAllText((Join-Path $d.FullName 'devices.json')) | ConvertFrom-Json; $devs = @($j | ForEach-Object { $_ }).Count } catch { }
        $tests = @()
        try { $tests = @(Import-Csv -LiteralPath (Join-Path $d.FullName 'speed-history.csv') | Select-Object -Last 10) } catch { }
        $spd = '-'
        if ($tests.Count -gt 0) {
            $a1 = (@($tests | ForEach-Object { ConvertTo-NtNum $_.DownMbps } | Where-Object { $null -ne $_ }) | Measure-Object -Average).Average
            $a2 = (@($tests | ForEach-Object { ConvertTo-NtNum $_.UpMbps } | Where-Object { $null -ne $_ }) | Measure-Object -Average).Average
            $a3 = (@($tests | ForEach-Object { ConvertTo-NtNum $_.IdleMs } | Where-Object { $null -ne $_ }) | Measure-Object -Average).Average
            $spd = ('{0:N0}/{1:N0} Mbit/s {2:N0} ms' -f $a1, $a2, $a3)
        }
        $outN = 0; $outS = 0
        try {
            foreach ($r in @(Import-Csv -LiteralPath (Join-Path $d.FullName 'outages.csv'))) {
                $t = [DateTime]::MinValue
                if (-not [DateTime]::TryParseExact([string]$r.Start, 'yyyy-MM-dd HH:mm:ss', $inv, [Globalization.DateTimeStyles]::None, [ref]$t)) { continue }
                if ($t -lt $since -or [string]$r.Scope -ne 'Internet') { continue }
                $outN++; $outS += [int]$r.Seconds
            }
        } catch { }
        $hist = 0
        try { $hist = @(Get-ChildItem -LiteralPath (Join-Path $d.FullName 'history') -Filter '*.csv' -ErrorAction Stop).Count } catch { }
        $cur = ([string]$State.Mon.DataDir -eq $d.FullName)
        $rows += [pscustomobject]@{ Label = $label; Kind = $kind; Last = $last; First = $first; Devs = $devs; Speed = $spd; Tests = $tests.Count; OutN = $outN; OutS = $outS; Hist = $hist; Cur = $cur; Folder = $d.Name }
    }
    [void]$L.Add(('{0,-2}{1,-44} {2,-17} {3,7} {4,-26} {5,-18} {6}' -f '', 'NETWORK', 'LAST SEEN', 'DEVICES', 'SPEED (last 10 tests)', 'OUTAGES (30 d)', 'DAYS'))
    foreach ($r in @($rows | Sort-Object Last -Descending)) {
        $lb = [string]$r.Label; if ($lb.Length -gt 44) { $lb = $lb.Substring(0, 43) + '~' }
        $o = '-'; if ($r.OutN -gt 0) { $o = ('{0} ({1})' -f $r.OutN, (Format-NtDuration ([int]$r.OutS))) }
        [void]$L.Add(('{0,-2}{1,-44} {2,-17} {3,7} {4,-26} {5,-18} {6}' -f $(if ($r.Cur) { '>' } else { '' }), $lb, ([string]$r.Last).Substring(0, [Math]::Min(16, ([string]$r.Last).Length)), $r.Devs, $r.Speed, $o, $r.Hist))
    }
    [void]$L.Add('')
    [void]$L.Add('> = the network in use now. DAYS = days of saved ping history. Folders can be renamed or deleted in Explorer (close the tool first when deleting the current one).')
    (($L.ToArray()) -join "`r`n")
}

# ---------------------------------------------------------------------------- weekly summary

function Get-NtWeeklySummary {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $end = (Get-Date).Date
    $start = $end.AddDays(-7)
    $m = $State.Mon
    $lines = New-Object System.Collections.ArrayList
    $short = New-Object System.Collections.ArrayList
    $lbl = Get-NtDataNetworkLabel -State $State
    if ($lbl -ne '') { [void]$lines.Add(('Network: {0}' -f $lbl)) }
    $mon = 0; $down = 0; $loss = @(); $ping = @()
    foreach ($d in @(Get-NtDaySummaries -State $State -Days 8)) {
        if ([string]$d.Date -ge $end.ToString('yyyy-MM-dd')) { continue }
        $mon += [int]$d.Minutes; $down += [int]$d.DownMin
        if ([double]$d.LossPct -ge 0) { $loss += [double]$d.LossPct }
        if ([double]$d.AvgMs -ge 0) { $ping += [double]$d.AvgMs }
    }
    if ($mon -gt 0) {
        $av = 100.0 * ($mon - $down) / $mon
        $lavg = 0.0; if ($loss.Count -gt 0) { $lavg = ($loss | Measure-Object -Average).Average }
        $pavg = 0.0; if ($ping.Count -gt 0) { $pavg = ($ping | Measure-Object -Average).Average }
        [void]$lines.Add(('Internet up {0:N2} % ({1} min down in {2:N0} h monitored), loss {3:N2} %, avg ping {4:N0} ms' -f $av, $down, ($mon / 60.0), $lavg, $pavg))
        [void]$short.Add(('up {0:N1} %' -f $av))
    } else { [void]$lines.Add('No monitoring data for the last 7 days.') }
    $sp = Get-NtOutageSplit $State $start
    $isp = @($sp.Isp | Where-Object { [DateTime]$_.Start -lt $end })
    $tot = 0; $lng = 0; foreach ($o in $isp) { $tot += [int]$o.Seconds; if ([int]$o.Seconds -gt $lng) { $lng = [int]$o.Seconds } }
    if ($isp.Count -gt 0) { [void]$lines.Add(('Internet outages: {0} ({1} in total, longest {2})' -f $isp.Count, (Format-NtDuration $tot), (Format-NtDuration $lng))); [void]$short.Add(('{0} outage(s)' -f $isp.Count)) }
    else { [void]$lines.Add('Internet outages: none') }
    $locN = @($sp.Local | Where-Object { [DateTime]$_.Start -lt $end -and [string]$_.Scope -eq 'Gateway' }).Count
    if ($locN -gt 0) { [void]$lines.Add(('Router / Wi-Fi dropouts: {0}' -f $locN)) }
    $tests = @(Get-NtSpeedTestsSince -State $State -Since $start | Where-Object { [string]$_.Time -lt $end.ToString('yyyy-MM-dd') })
    if ($tests.Count -gt 0) {
        $dn = @($tests | ForEach-Object { ConvertTo-NtNum $_.DownMbps } | Where-Object { $null -ne $_ })
        $up = @($tests | ForEach-Object { ConvertTo-NtNum $_.UpMbps } | Where-Object { $null -ne $_ })
        $mn = ($dn | Measure-Object -Average -Minimum -Maximum)
        [void]$lines.Add(('Speed: {0} test(s), avg {1:N0}/{2:N0} Mbit/s (download {3:N0}-{4:N0})' -f $tests.Count, $mn.Average, ($up | Measure-Object -Average).Average, $mn.Minimum, $mn.Maximum))
        [void]$short.Add(('{0:N0} Mbit/s' -f $mn.Average))
    }
    $new = @($m.Inventory.Values | Where-Object { [DateTime]$_.FirstSeen -ge $start -and [DateTime]$_.FirstSeen -lt $end })
    if ($new.Count -gt 0) {
        [void]$lines.Add(('New devices ({0}): {1}' -f $new.Count, ((@($new | Select-Object -First 15 | ForEach-Object { $n2 = [string]$_.Label; if ($n2 -eq '') { $n2 = [string]$_.Name }; if ($n2 -eq '') { $n2 = [string]$_.Vendor }; if ($n2 -eq '') { $n2 = [string]$_.Mac }; '{0} ({1})' -f $n2, $_.IP })) -join ', ')))
        [void]$short.Add(('{0} new device(s)' -f $new.Count))
    }
    # missing: seen in the 30 days before, but not this week
    $gone = @($m.Inventory.Values | Where-Object { [DateTime]$_.LastSeen -lt $start -and [DateTime]$_.LastSeen -ge $start.AddDays(-30) -and [DateTime]$_.FirstSeen -lt $start.AddDays(-1) })
    if ($gone.Count -gt 0) {
        [void]$lines.Add(('Not seen this week ({0}): {1}' -f $gone.Count, ((@($gone | Select-Object -First 15 | ForEach-Object { $n2 = [string]$_.Label; if ($n2 -eq '') { $n2 = [string]$_.Name }; if ($n2 -eq '') { $n2 = [string]$_.Vendor }; if ($n2 -eq '') { $n2 = [string]$_.Mac }; '{0} (last {1})' -f $n2, ([DateTime]$_.LastSeen).ToString('dd.MM') })) -join ', ')))
    }
    $alerts = @($m.Alerts | Where-Object { [DateTime]$_.Time -ge $start -and [string]$_.Level -ne 'info' })
    if ($alerts.Count -gt 0) { [void]$lines.Add(('Warnings/alerts this session: {0}' -f $alerts.Count)) }
    $checks = @($m.Checks.Values | Where-Object { [string]$_.Status -eq 'bad' -or [string]$_.Status -eq 'warn' })
    if ($checks.Count -gt 0) { [void]$lines.Add(('Open issues now: ' + ((@($checks | ForEach-Object { '{0}: {1}' -f $_.Name, $_.Value })) -join '; '))) }
    @{
        Title = ('Weekly network report {0} - {1} ({2})' -f $start.ToString('dd.MM'), $end.AddDays(-1).ToString('dd.MM.yyyy'), [Environment]::MachineName)
        Short = (($short.ToArray()) -join ', ')
        Text  = (($lines.ToArray()) -join "`n")
    }
}

Export-ModuleMember -Function ConvertTo-NtNum, Get-NtOutageSplit, Get-NtDiagSummary, New-NtIspReportHtml, Get-NtNetworkOverview, Get-NtWeeklySummary
