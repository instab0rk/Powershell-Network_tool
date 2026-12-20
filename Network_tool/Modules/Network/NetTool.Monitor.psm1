# NetTool.Monitor
# Ongoing health monitoring:
#   - outage timeline for gateway / internet / DNS (minute buckets, 24 h) and outage events
#   - DNS health (raw UDP queries to several resolvers, timed)
#   - service checks from Data\services.json (ping / tcp / http)
#   - Wi-Fi quality history, nearby networks, adapter error counters
#   - path tracing (MTR style: hop discovery with TTL, then per-hop latency/loss)
#   - device inventory (Data\devices.json) with labels and alerts (new device, MAC change, left)
#   - speed test history (Data\speed-history.csv)
# Worker functions (Invoke-NtHealthCheck, Invoke-NtWifiSample) run in background runspaces;
# everything else runs on the GUI thread and never blocks for long. ASCII only.

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Models.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Live.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Intel.psm1') -DisableNameChecking

$script:MonModules = @(
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1'),
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Models.psm1'),
    (Join-Path $PSScriptRoot 'NetTool.Live.psm1'),
    (Join-Path $PSScriptRoot 'NetTool.Intel.psm1'),
    (Join-Path $PSScriptRoot 'NetTool.Monitor.psm1')
)

# ============================================================================ state

function New-NtMonitorState {
    [CmdletBinding()]
    param([string]$DataDir = '')
    @{
        DataDir      = $DataDir       # folder of the network in use (Data\Networks\<name>)
        RootDir      = $DataDir       # Data: settings and other files shared by all networks
        NetKey       = ''
        Network      = $null
        Ver          = 0
        # outage timeline
        Buckets      = @{ Gateway = (New-Object System.Collections.ArrayList); Internet = (New-Object System.Collections.ArrayList); Dns = (New-Object System.Collections.ArrayList) }
        LastCounts   = @{}
        LastOutTick  = [DateTime]::MinValue
        Events       = (New-Object System.Collections.ArrayList)
        Open         = @{}
        # DNS + services
        Dns          = @()
        DnsTime      = [DateTime]::MinValue
        Services     = @()
        SvcResults   = @{}
        SvcHist      = @{}
        SvcTime      = [DateTime]::MinValue
        SvcFileTime  = [DateTime]::MinValue
        # alerts + inventory
        Alerts       = (New-Object System.Collections.ArrayList)
        Notify       = $null
        NotifyOn     = $true
        Inventory    = @{}
        InvBaseline  = $false
        MacByIP      = @{}
        # Wi-Fi + adapters
        Wifi         = @{ Info = @{}; Signal = (New-Object System.Collections.ArrayList); Rx = (New-Object System.Collections.ArrayList); Tx = (New-Object System.Collections.ArrayList); Networks = @(); NetTime = [DateTime]::MinValue; Present = $false }
        Nics         = @{}
        NicTick      = [DateTime]::MinValue
        # path tracing
        Path         = (New-NtPathState)
        # speed history
        SpeedHist    = @()
        # long-term history
        Days         = @{}
        Hours        = @{}
        FlushMin     = [DateTime]::MinValue
        HistoryLoaded = $false
        NextSpeed    = $null
        # network checks (NetTool.Checks)
        Checks       = [ordered]@{}
        ChecksTime   = [DateTime]::MinValue
        RouterUptime = -1
        LastDhcp     = ''
        MacHist      = @{}
        KnownAps     = @{}
        # remote alerts, change log, daily summary
        RemoteQueue  = (New-Object System.Collections.ArrayList)
        Changes      = (New-Object System.Collections.ArrayList)
        LastValues   = @{}
        ChangeTick   = [DateTime]::MinValue
        LastSummary  = ''
        DupIP        = @{}
        Links        = @()
        LinksTime    = [DateTime]::MinValue
    }
}

# Files shared by all networks stay in Data; everything else goes to the folder of the network in
# use (Data\Networks\<Wi-Fi name or wired router>).
$script:GlobalData = @('settings.json', 'sleep.csv', 'services.json', 'oui.tsv', 'daily-summaries.log', 'backups', 'captures', 'Networks', 'current-network.txt')

function Get-NtDataFile {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [string]$Name, [switch]$Shared)
    $dir = [string]$State.Mon.DataDir
    if ($Shared -or $script:GlobalData -contains $Name) { $dir = [string]$State.Mon.RootDir }
    if ($dir -eq '') { return '' }
    try { if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) } } catch { }
    Join-Path $dir $Name
}

# ============================================================================ alerts

function Add-NtAlert {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [ValidateSet('info', 'warn', 'bad')][string]$Level = 'info', [string]$Text = '')
    $m = $State.Mon
    [void]$m.Alerts.Insert(0, [pscustomobject]@{ Time = (Get-Date); Level = $Level; Text = $Text })
    while ($m.Alerts.Count -gt 200) { $m.Alerts.RemoveAt($m.Alerts.Count - 1) }
    $m.Ver = [int]$m.Ver + 1
    $logLevel = 'Info'
    if ($Level -eq 'warn') { $logLevel = 'Warn' }
    if ($Level -eq 'bad') { $logLevel = 'Error' }
    Write-NtLog -Level $logLevel -Message ('ALERT: ' + $Text)
    try {
        $alertPath = Get-NtDataFile -State $State -Name 'alerts.log'
        if ($alertPath) {
            [System.IO.File]::AppendAllText($alertPath, ('{0} [{1}] {2}{3}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Level.ToUpper(), $Text, [Environment]::NewLine))
        }
    } catch { }
    # routing: alert type switches, quiet hours, minimum levels (Settings tab)
    $set = $State.Settings
    $cat = Get-NtAlertCategory $Text
    # right after waking from sleep, reconnect noise is logged only
    if ((Test-NtWakeGrace $State) -and $cat -in 'Outages', 'Devices', 'Adapters') { return }
    $catOn = $true
    $quiet = $false
    $deskOn = $true
    $deskMin = 'warn'
    $remMin = 'warn'
    if ($null -ne $set) {
        $ck = 'Cat_' + $cat
        if ($set.Contains($ck)) { $catOn = [bool]$set[$ck] }
        $quiet = Test-NtQuietHours $set
        $deskOn = [bool]$set['DesktopNotify']
        $deskMin = [string]$set['DesktopMinLevel']
        $remMin = [string]$set['RemoteMinLevel']
    }
    $rank = @{ info = 0; warn = 1; bad = 2 }
    $lv = [int]$rank[$Level]
    $deskMinV = 1; if ($rank.ContainsKey($deskMin)) { $deskMinV = [int]$rank[$deskMin] }
    $remMinV = 1; if ($rank.ContainsKey($remMin)) { $remMinV = [int]$rank[$remMin] }
    $quietBlocks = ($quiet -and $Level -ne 'bad')
    if ($catOn -and -not $quietBlocks -and $m.NotifyOn -and $deskOn -and $null -ne $m.Notify -and $lv -ge $deskMinV) {
        try {
            $icon = [System.Windows.Forms.ToolTipIcon]::Info
            if ($Level -eq 'warn') { $icon = [System.Windows.Forms.ToolTipIcon]::Warning }
            if ($Level -eq 'bad') { $icon = [System.Windows.Forms.ToolTipIcon]::Error }
            $m.Notify.ShowBalloonTip(6000, 'Network tool', $Text, $icon)
        } catch { }
    }
    if ($catOn -and -not $quietBlocks -and $lv -ge $remMinV -and $null -ne $m.RemoteQueue) {
        [void]$m.RemoteQueue.Add(@{ Time = (Get-Date); Level = $Level; Text = $Text })
    }
}

# Which "alert type" switch in Settings an alert belongs to (by its wording).
function Get-NtAlertCategory {
    param([string]$Text)
    if ($Text -match 'unreachable|stopped answering|lookups failing|back after|WAN connection restarted|^Route to ') { return 'Outages' }
    if ($Text -match '^New device|Device left|back online| moved from |^Watched device') { return 'Devices' }
    if ($Text -match 'cable (un)?plugged|turned (off|on)|adapter disabled|disconnected \(|connected \(|^Network changed|^Wi-Fi changed from') { return 'Adapters' }
    if ($Text -match '^Service ') { return 'Services' }
    if ($Text -match '^Latency spikes') { return 'Outages' }
    if ($Text -match '^Scheduled: ') { return 'Changes' }
    if ($Text -match 'Wi-Fi|access point|Evil twin|encryption|roamed') { return 'Wifi' }
    if ($Text -match 'Link speed|^Adapter |packet errors') { return 'Adapters' }
    if ($Text -match '^Changed: ') { return 'Changes' }
    'Security'
}

function Test-NtQuietHours {
    param($Settings)
    try {
        if (-not [bool]$Settings['QuietEnabled']) { return $false }
        $from = [TimeSpan]::Parse([string]$Settings['QuietFrom'])
        $to = [TimeSpan]::Parse([string]$Settings['QuietTo'])
        $now = (Get-Date).TimeOfDay
        if ($from -le $to) { return ($now -ge $from -and $now -lt $to) }
        return ($now -ge $from -or $now -lt $to)       # over midnight, e.g. 23:00-07:00
    } catch { $false }
}

# ============================================================================ outage timeline

function Add-NtBucket {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [string]$Scope, [int]$Ok, [int]$Lost, [long]$SumMs = 0)
    $list = $State.Mon.Buckets[$Scope]
    $now = Get-Date
    $minute = New-Object DateTime($now.Year, $now.Month, $now.Day, $now.Hour, $now.Minute, 0)
    $last = $null
    if ($list.Count -gt 0) { $last = $list[$list.Count - 1] }
    if ($null -eq $last -or $last.T -ne $minute) {
        $last = @{ T = $minute; Ok = 0; Lost = 0; Sum = [long]0 }
        [void]$list.Add($last)
        while ($list.Count -gt 1440) { $list.RemoveAt(0) }
    }
    $last.Ok = [int]$last.Ok + $Ok
    $last.Lost = [int]$last.Lost + $Lost
    $last.Sum = [long]$last.Sum + $SumMs
}

function Set-NtOutageState {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [string]$Scope, [bool]$Down)
    $m = $State.Mon
    $open = $null
    if ($m.Open.ContainsKey($Scope)) { $open = $m.Open[$Scope] }
    $now = Get-Date
    if ($Down -and $null -eq $open -and (Test-NtWakeGrace $State)) { return }      # just woke up: the network is still reconnecting
    if ($Down -and $null -eq $open) {
        $ev = [pscustomobject]@{ Scope = $Scope; Start = $now; End = $null; Seconds = 0 }
        [void]$m.Events.Insert(0, $ev)
        while ($m.Events.Count -gt 100) { $m.Events.RemoveAt($m.Events.Count - 1) }
        $m.Open[$Scope] = $ev
        $what = @{ Gateway = 'Router (gateway) stopped answering'; Internet = 'Internet unreachable'; Dns = 'DNS lookups failing' }[$Scope]
        Add-NtAlert -State $State -Level 'bad' -Text $what
    } elseif (-not $Down -and $null -ne $open) {
        $open.End = $now
        $open.Seconds = [int]($now - $open.Start).TotalSeconds
        $m.Open.Remove($Scope)
        Add-NtAlert -State $State -Level 'warn' -Text ('{0} back after {1}' -f $Scope, (Format-NtDuration $open.Seconds))
        try {
            $f = Get-NtDataFile -State $State -Name 'outages.csv'
            if ($f) {
                if (-not (Test-Path -LiteralPath $f)) { [System.IO.File]::WriteAllText($f, ('Scope,Start,End,Seconds' + [Environment]::NewLine)) }
                [System.IO.File]::AppendAllText($f, ('{0},{1},{2},{3}{4}' -f $Scope, $open.Start.ToString('yyyy-MM-dd HH:mm:ss'), $now.ToString('yyyy-MM-dd HH:mm:ss'), $open.Seconds, [Environment]::NewLine))
            }
        } catch { }
    }
    $m.Ver = [int]$m.Ver + 1
}

# ============================================================================ route-change watch
# Every 15 minutes: a quick traceroute (all hops probed in parallel, 3 rounds) to the internet probe
# host and to 8.8.8.8. A changed list of hops, or packet loss that starts at one hop and continues
# to the destination, is reported. History in Data\routes.log.

# Worker side. Returns @{ Target; Hops = @(@{ Ttl; IP; Ms; Loss }); Reached; Time }
function Invoke-NtRouteTrace {
    [CmdletBinding()]
    param([string]$Target, [int]$MaxHops = 20, [int]$Rounds = 3)
    $ip = $Target
    try { $ip = @([System.Net.Dns]::GetHostAddresses($Target) | Where-Object { [string]$_.AddressFamily -eq 'InterNetwork' })[0].ToString() } catch { }
    $stat = @{}
    for ($t = 1; $t -le $MaxHops; $t++) { $stat[$t] = @{ IP = ''; Ok = 0; Sum = 0.0; Dest = $false } }
    $buf = New-Object byte[] 32
    for ($r = 0; $r -lt $Rounds; $r++) {
        $pend = New-Object System.Collections.ArrayList
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        for ($t = 1; $t -le $MaxHops; $t++) {
            $p = New-Object System.Net.NetworkInformation.Ping
            $opt = New-Object System.Net.NetworkInformation.PingOptions($t, $true)
            [void]$pend.Add(@{ T = $t; P = $p; Task = $p.SendPingAsync($ip, 2000, $buf, $opt); Done = $false })
        }
        while ($sw.ElapsedMilliseconds -lt 2300 -and @($pend | Where-Object { -not $_.Done }).Count -gt 0) {
            foreach ($x in $pend) {
                if ($x.Done -or -not $x.Task.IsCompleted) { continue }
                $x.Done = $true
                if ([string]$x.Task.Status -ne 'RanToCompletion') { continue }
                $rep = $x.Task.Result
                $st = [string]$rep.Status
                if (($st -eq 'TtlExpired' -or $st -eq 'Success') -and $null -ne $rep.Address) {
                    $h = $stat[$x.T]
                    $h.IP = $rep.Address.ToString()
                    $h.Ok++
                    $h.Sum += [double]$sw.ElapsedMilliseconds
                    if ($st -eq 'Success') { $h.Dest = $true }
                }
            }
            Start-Sleep -Milliseconds 3
        }
        foreach ($x in $pend) { try { $x.P.Dispose() } catch { } }
        Start-Sleep -Milliseconds 200
    }
    $hops = New-Object System.Collections.ArrayList
    $reached = $false
    for ($t = 1; $t -le $MaxHops; $t++) {
        $h = $stat[$t]
        $ms = -1.0
        if ($h.Ok -gt 0) { $ms = [Math]::Round($h.Sum / $h.Ok, 1) }
        [void]$hops.Add([pscustomobject]@{ Ttl = $t; IP = [string]$h.IP; Ms = $ms; Loss = [Math]::Round(100.0 * ($Rounds - $h.Ok) / $Rounds) })
        if ($h.Dest) { $reached = $true; break }
    }
    # trailing silent hops after the last answer say nothing
    if (-not $reached) { while ($hops.Count -gt 0 -and [string]$hops[$hops.Count - 1].IP -eq '') { $hops.RemoveAt($hops.Count - 1) } }
    [pscustomobject]@{ Target = $Target; Address = $ip; Hops = $hops.ToArray(); Reached = $reached; Time = (Get-Date) }
}

function Invoke-NtRouteWatch {
    [CmdletBinding()]
    param([string[]]$Targets)
    $out = New-Object System.Collections.ArrayList
    foreach ($t in $Targets) { if ([string]$t -ne '') { [void]$out.Add((Invoke-NtRouteTrace -Target $t)) } }
    , $out.ToArray()
}

function Start-NtRouteJob {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Runspace)
    $targets = @([string]$State.ProbeHost)
    if ($targets -notcontains '8.8.8.8') { $targets += '8.8.8.8' }
    Start-NtWorker -Runspace $Runspace -Modules $script:MonModules -Command 'Invoke-NtRouteWatch' -Arguments @{ Targets = [string[]]$targets }
}

function Get-NtRouteSig {
    param($Trace)
    # answering hops only: silent hops come and go between traces
    (@($Trace.Hops | Where-Object { [string]$_.IP -ne '' } | ForEach-Object { [string]$_.IP }) -join '>')
}

function Merge-NtRouteResult {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Result)
    $m = $State.Mon
    if (-not $m.ContainsKey('Routes')) { $m.Routes = @{}; $m.RouteChanges = New-Object System.Collections.ArrayList }
    foreach ($tr in @($Result | ForEach-Object { $_ })) {
        if ($null -eq $tr -or $null -eq $tr.PSObject.Properties['Hops']) { continue }
        $hops = @($tr.Hops)
        if ($hops.Count -eq 0) { continue }
        $target = [string]$tr.Target
        $sig = Get-NtRouteSig $tr
        $prev = $null
        if ($m.Routes.ContainsKey($target)) { $prev = $m.Routes[$target] }
        # where does loss start (and continue to the end)?
        $lossFrom = 0
        if ([double]$hops[$hops.Count - 1].Loss -gt 0 -or -not $tr.Reached) {
            for ($i = $hops.Count - 1; $i -ge 0; $i--) {
                if ([double]$hops[$i].Loss -gt 0 -and [string]$hops[$i].IP -ne '') { $lossFrom = [int]$hops[$i].Ttl } elseif ([string]$hops[$i].IP -ne '') { break }
            }
        }
        if ($null -ne $prev) {
            # compare answering hops only (silent hops come and go)
            $a = @(@($prev.Trace.Hops) | ForEach-Object { [string]$_.IP })
            $b = @($hops | ForEach-Object { [string]$_.IP })
            $diff = -1
            for ($i = 0; $i -lt [Math]::Max($a.Count, $b.Count); $i++) {
                $x = ''; $y = ''
                if ($i -lt $a.Count) { $x = $a[$i] }
                if ($i -lt $b.Count) { $y = $b[$i] }
                if ($x -ne '' -and $y -ne '' -and $x -ne $y) { $diff = $i; break }
            }
            # routes that alternate (load balancing at the ISP) are not news: only alert for a route
            # not seen in the last 12 checks
            $known = $false
            if ($m.ContainsKey('RouteSeen') -and $m.RouteSeen.ContainsKey($target)) { $known = ($m.RouteSeen[$target] -contains $sig) }
            if (-not $known -and ($diff -ge 0 -or ([Math]::Abs($a.Count - $b.Count) -ge 2))) {
                $hopNo = $diff + 1
                $txt = ('Route to {0} changed at hop {1}: {2} -> {3} ({4} hops now, {5} before)' -f $target, $hopNo, $(if ($diff -ge 0 -and $diff -lt $a.Count) { $a[$diff] } else { '-' }), $(if ($diff -ge 0 -and $diff -lt $b.Count) { $b[$diff] } else { '-' }), $b.Count, $a.Count)
                if ($diff -lt 0) { $txt = ('Route to {0} changed length: {1} hops now, {2} before' -f $target, $b.Count, $a.Count) }
                [void]$m.RouteChanges.Insert(0, [pscustomobject]@{ Time = (Get-Date); Target = $target; Text = $txt })
                while ($m.RouteChanges.Count -gt 50) { $m.RouteChanges.RemoveAt($m.RouteChanges.Count - 1) }
                Add-NtAlert -State $State -Level 'info' -Text $txt
            }
            if ($lossFrom -gt 0 -and [int]$prev.LossFrom -ne $lossFrom) {
                $h = $hops | Where-Object { [int]$_.Ttl -eq $lossFrom } | Select-Object -First 1
                $txt = ('Route to {0}: packet loss starts at hop {1} ({2}) and continues to the end' -f $target, $lossFrom, $h.IP)
                if ($lossFrom -le 1) { $txt += ' - your own router / Wi-Fi' } elseif ($lossFrom -le 3) { $txt += ' - probably your ISP''s first routers' }
                [void]$m.RouteChanges.Insert(0, [pscustomobject]@{ Time = (Get-Date); Target = $target; Text = $txt })
                Add-NtAlert -State $State -Level 'warn' -Text $txt
            }
        }
        $m.Routes[$target] = @{ Trace = $tr; Sig = $sig; LossFrom = $lossFrom; Time = (Get-Date) }
        if (-not $m.ContainsKey('RouteSeen')) { $m.RouteSeen = @{} }
        if (-not $m.RouteSeen.ContainsKey($target)) { $m.RouteSeen[$target] = New-Object System.Collections.ArrayList }
        if (-not $m.RouteSeen[$target].Contains($sig)) { [void]$m.RouteSeen[$target].Add($sig) }
        while ($m.RouteSeen[$target].Count -gt 12) { $m.RouteSeen[$target].RemoveAt(0) }
        try {
            $f = Get-NtDataFile -State $State -Name 'routes.log'
            if ($f) {
                $hopTxt = (@($hops | ForEach-Object { '{0}:{1}:{2}:{3}' -f $_.Ttl, $(if ($_.IP) { $_.IP } else { '*' }), $_.Ms, $_.Loss }) -join ' ')
                [System.IO.File]::AppendAllText($f, ('{0}|{1}|{2}{3}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $target, $hopTxt, [Environment]::NewLine))
            }
        } catch { }
    }
    $m.Ver = [int]$m.Ver + 1
}

# ============================================================================ sleep awareness
# When the PC sleeps (or the tool is frozen) the timer stops. A gap of more than 45 s between
# timer ticks is recorded as "PC asleep": outages open at that moment are closed at the start of
# the sleep, and for 90 s after waking (while Wi-Fi / the network reconnects) outage, device and
# adapter alerts are only logged, not raised. Sleeps are saved in Data\sleep.csv.

function Import-NtSleeps {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $m = $State.Mon
    $m.Sleeps = New-Object System.Collections.ArrayList
    try {
        $f = Get-NtDataFile -State $State -Name 'sleep.csv'
        if ($f -and (Test-Path -LiteralPath $f)) {
            $since = (Get-Date).AddDays(-31)
            $inv = [Globalization.CultureInfo]::InvariantCulture
            foreach ($line in [System.IO.File]::ReadAllLines($f)) {
                $p = $line.Split(',')
                if ($p.Count -lt 2) { continue }
                $a = [DateTime]::MinValue; $b = [DateTime]::MinValue
                if (-not [DateTime]::TryParseExact($p[0], 'yyyy-MM-dd HH:mm:ss', $inv, [Globalization.DateTimeStyles]::None, [ref]$a)) { continue }
                if (-not [DateTime]::TryParseExact($p[1], 'yyyy-MM-dd HH:mm:ss', $inv, [Globalization.DateTimeStyles]::None, [ref]$b)) { continue }
                if ($b -lt $since) { continue }
                [void]$m.Sleeps.Insert(0, [pscustomobject]@{ Start = $a; End = $b })
            }
        }
    } catch { Write-NtLog -Level Warn -Message ('sleep.csv: {0}' -f $_.Exception.Message) }
}

function Register-NtSleep {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [DateTime]$From, [DateTime]$To)
    $m = $State.Mon
    if ($null -eq $m.Sleeps) { $m.Sleeps = New-Object System.Collections.ArrayList }
    # outages still open were cut short by the sleep: end them where the sleep began, quietly
    foreach ($scope in @($m.Open.Keys)) {
        $ev = $m.Open[$scope]
        $ev.End = $From
        $ev.Seconds = [int][Math]::Max(0, ($From - [DateTime]$ev.Start).TotalSeconds)
        $m.Open.Remove($scope)
    }
    $m.LastCounts = @{}
    [void]$m.Sleeps.Insert(0, [pscustomobject]@{ Start = $From; End = $To })
    while ($m.Sleeps.Count -gt 500) { $m.Sleeps.RemoveAt($m.Sleeps.Count - 1) }
    $m.GraceUntil = (Get-Date).AddSeconds(90)
    try {
        $f = Get-NtDataFile -State $State -Name 'sleep.csv'
        if ($f) { [System.IO.File]::AppendAllText($f, ('{0},{1}{2}' -f $From.ToString('yyyy-MM-dd HH:mm:ss'), $To.ToString('yyyy-MM-dd HH:mm:ss'), [Environment]::NewLine)) }
    } catch { }
    Write-NtLog ('PC was asleep (or the tool was paused) from {0} to {1} ({2}); not counted as an outage' -f $From.ToString('HH:mm:ss'), $To.ToString('HH:mm:ss'), (Format-NtDuration ([int]($To - $From).TotalSeconds)))
    $m.Ver = [int]$m.Ver + 1
}

function Test-NtWakeGrace {
    param($State)
    $m = $State.Mon
    ($null -ne $m -and $m.ContainsKey('GraceUntil') -and (Get-Date) -lt [DateTime]$m.GraceUntil)
}

# Was the PC asleep at this moment?
function Test-NtAsleepAt {
    param($State, [DateTime]$Time)
    foreach ($s in @($State.Mon.Sleeps)) { if ($null -ne $s -and $Time -ge [DateTime]$s.Start -and $Time -lt [DateTime]$s.End) { return $true } }
    $false
}

function Format-NtDuration {
    [CmdletBinding()]
    param([int]$Seconds)
    if ($Seconds -lt 60) { return ('{0} s' -f $Seconds) }
    if ($Seconds -lt 3600) { return ('{0} min {1} s' -f [int][Math]::Floor($Seconds / 60), ($Seconds % 60)) }
    ('{0} h {1} min' -f [int][Math]::Floor($Seconds / 3600), [int][Math]::Floor(($Seconds % 3600) / 60))
}

# Every 5 s: turn the live ping counters for gateway and probe host into timeline buckets and
# open/close outage events (3 lost pings in a row = down).
function Update-NtOutages {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $m = $State.Mon
    $now = Get-Date
    if (($now - $m.LastOutTick).TotalSeconds -lt 5) { return }
    $m.LastOutTick = $now
    foreach ($scope in 'Gateway', 'Internet') {
        $ip = [string]$State.ProbeHost
        if ($scope -eq 'Gateway') { $ip = [string]$State.GwIP }
        if ($ip -eq '' -or -not $State.Stats.ContainsKey($ip)) { continue }
        $rec = $State.Stats[$ip]
        $ok = [int]$rec.Ok
        $lost = [int]$rec.Lost
        $sum = [long]$rec.Sum
        $prev = $null
        if ($m.LastCounts.ContainsKey($scope)) { $prev = $m.LastCounts[$scope] }
        $m.LastCounts[$scope] = @{ Ok = $ok; Lost = $lost; Sum = $sum; Ip = $ip }
        if ($null -eq $prev -or [string]$prev.Ip -ne $ip) { continue }
        $dOk = $ok - [int]$prev.Ok
        $dLost = $lost - [int]$prev.Lost
        $dSum = $sum - [long]$prev.Sum
        if ($dSum -lt 0) { $dSum = 0 }
        if (($dOk + $dLost) -gt 0) {
            Add-NtBucket -State $State -Scope $scope -Ok $dOk -Lost $dLost -SumMs $dSum
            Set-NtOutageState -State $State -Scope $scope -Down ([int]$rec.Consec -ge 3)
        }
    }
    Save-NtMinuteHistory -State $State
}

# ============================================================================ long-term history (30 days)
# Data\history\yyyy-MM-dd.csv, one row per minute:
#   Minute,GwOk,GwLost,GwSum,NetOk,NetLost,NetSum,DnsOk,DnsLost
# Sum = total round-trip ms of the answered pings (average = Sum / Ok).

function Find-NtBucket {
    param($List, [DateTime]$Minute)
    for ($i = $List.Count - 1; $i -ge 0 -and $i -ge $List.Count - 6; $i--) {
        if ([DateTime]$List[$i].T -eq $Minute) { return $List[$i] }
    }
    $null
}

# Adds one minute row to the in-memory day / hour-of-day aggregates.
function Add-NtHistoryRow {
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Days, [Parameter(Mandatory)][hashtable]$Hours, [string]$Date, [int]$Hour, [long[]]$V)
    # V: GwOk, GwLost, GwSum, NetOk, NetLost, NetSum, DnsOk, DnsLost
    if (-not $Days.ContainsKey($Date)) {
        $Days[$Date] = @{ Date = $Date; GwOk = [long]0; GwLost = [long]0; GwSum = [long]0; NetOk = [long]0; NetLost = [long]0; NetSum = [long]0; DnsOk = [long]0; DnsLost = [long]0; Minutes = 0; DownMin = 0 }
    }
    $d = $Days[$Date]
    $names = 'GwOk', 'GwLost', 'GwSum', 'NetOk', 'NetLost', 'NetSum', 'DnsOk', 'DnsLost'
    for ($i = 0; $i -lt 8; $i++) { $d[$names[$i]] = [long]$d[$names[$i]] + $V[$i] }
    if (($V[3] + $V[4]) -gt 0) {
        $d.Minutes = [int]$d.Minutes + 1
        if ($V[3] -eq 0) { $d.DownMin = [int]$d.DownMin + 1 }
    }
    $hk = '{0}|{1}' -f $Date, $Hour
    if (-not $Hours.ContainsKey($hk)) { $Hours[$hk] = @{ Ok = [long]0; Lost = [long]0; Sum = [long]0; DownMin = 0 } }
    $h = $Hours[$hk]
    $h.Ok = [long]$h.Ok + $V[3]
    $h.Lost = [long]$h.Lost + $V[4]
    $h.Sum = [long]$h.Sum + $V[5]
    if (($V[3] + $V[4]) -gt 0 -and $V[3] -eq 0) { $h.DownMin = [int]$h.DownMin + 1 }
}

# Called every 5 s: writes every finished minute to today's file and the aggregates.
function Save-NtMinuteHistory {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $m = $State.Mon
    $now = Get-Date
    $cur = New-Object DateTime($now.Year, $now.Month, $now.Day, $now.Hour, $now.Minute, 0)
    if ($null -eq $m.FlushMin -or $m.FlushMin -eq [DateTime]::MinValue) { $m.FlushMin = $cur; return }
    $guard = 0
    while ($m.FlushMin -lt $cur -and $guard -lt 10) {
        $min = [DateTime]$m.FlushMin
        $m.FlushMin = $min.AddMinutes(1)
        $guard++
        $v = New-Object 'long[]' 8
        $any = $false
        $i = 0
        foreach ($scope in 'Gateway', 'Internet') {
            $b = Find-NtBucket $m.Buckets[$scope] $min
            if ($null -ne $b) { $v[$i] = [long]$b.Ok; $v[$i + 1] = [long]$b.Lost; $v[$i + 2] = [long]$b.Sum; $any = $true }
            $i += 3
        }
        $b = Find-NtBucket $m.Buckets['Dns'] $min
        if ($null -ne $b) { $v[6] = [long]$b.Ok; $v[7] = [long]$b.Lost; $any = $true }
        if (-not $any) { continue }
        $date = $min.ToString('yyyy-MM-dd')
        Add-NtHistoryRow -Days $m.Days -Hours $m.Hours -Date $date -Hour $min.Hour -V $v
        try {
            $dir = Get-NtDataFile -State $State -Name 'history'
            if ($dir) {
                if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
                $f = Join-Path $dir ($date + '.csv')
                $line = '{0},{1}' -f $min.ToString('HH:mm'), ($v -join ',')
                if (-not (Test-Path -LiteralPath $f)) { $line = 'Minute,GwOk,GwLost,GwSum,NetOk,NetLost,NetSum,DnsOk,DnsLost' + [Environment]::NewLine + $line }
                [System.IO.File]::AppendAllText($f, ($line + [Environment]::NewLine))
            }
        } catch { }
        $m.Ver = [int]$m.Ver + 1
    }
    if ($m.FlushMin -lt $cur) { $m.FlushMin = $cur }
}

# Worker: reads up to $KeepDays of history files, deletes older ones, returns aggregates and the
# minute rows of the last 24 h (to refill the timeline after a restart).
function Invoke-NtLoadHistory {
    [CmdletBinding()]
    param([string]$Dir, [int]$KeepDays = 30)
    $days = @{}
    $hours = @{}
    $recent = New-Object System.Collections.ArrayList
    $cutoff = (Get-Date).Date.AddDays(-($KeepDays - 1))
    $since = (Get-Date).AddHours(-24)
    $files = 0
    if ($Dir -and (Test-Path -LiteralPath $Dir)) {
        foreach ($fi in @(Get-ChildItem -LiteralPath $Dir -Filter '*.csv' -File)) {
            $dt = [DateTime]::MinValue
            if (-not [DateTime]::TryParseExact($fi.BaseName, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$dt)) { continue }
            if ($dt -lt $cutoff) {
                try { Remove-Item -LiteralPath $fi.FullName -Force } catch { }
                continue
            }
            $files++
            $date = $fi.BaseName
            $lines = @()
            try { $lines = [System.IO.File]::ReadAllLines($fi.FullName) } catch { continue }
            foreach ($line in $lines) {
                $p = $line.Split(',')
                if ($p.Count -lt 9 -or $p[0] -notmatch '^\d\d:\d\d$') { continue }
                $v = New-Object 'long[]' 8
                for ($i = 0; $i -lt 8; $i++) {
                    $num = [long]0
                    if ([long]::TryParse($p[$i + 1], [ref]$num)) { $v[$i] = $num }
                }
                $hour = [int]$p[0].Substring(0, 2)
                Add-NtHistoryRow -Days $days -Hours $hours -Date $date -Hour $hour -V $v
                $t = $dt.AddHours($hour).AddMinutes([int]$p[0].Substring(3, 2))
                if ($t -ge $since) { [void]$recent.Add(@{ T = $t; V = $v }) }
            }
        }
    }
    [pscustomobject]@{ Days = $days; Hours = $hours; Recent = $recent.ToArray(); Files = $files }
}

function Start-NtHistoryLoad {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Runspace)
    $dir = Get-NtDataFile -State $State -Name 'history'
    Start-NtWorker -Runspace $Runspace -Modules $script:MonModules -Command 'Invoke-NtLoadHistory' -Arguments @{ Dir = $dir; KeepDays = 30 }
}

function Merge-NtHistoryLoad {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Result)
    if ($null -eq $Result -or $null -eq $Result.PSObject.Properties['Days']) { return }
    $m = $State.Mon
    # loaded aggregates first, then whatever this session already added
    $days = $Result.Days
    $hours = $Result.Hours
    foreach ($k in @($m.Days.Keys)) {
        $x = $m.Days[$k]
        $v = [long[]]@($x.GwOk, $x.GwLost, $x.GwSum, $x.NetOk, $x.NetLost, $x.NetSum, $x.DnsOk, $x.DnsLost)
        if (-not $days.ContainsKey($k)) { $days[$k] = $x } else {
            $names = 'GwOk', 'GwLost', 'GwSum', 'NetOk', 'NetLost', 'NetSum', 'DnsOk', 'DnsLost'
            for ($i = 0; $i -lt 8; $i++) { $days[$k][$names[$i]] = [long]$days[$k][$names[$i]] + $v[$i] }
            $days[$k].Minutes = [int]$days[$k].Minutes + [int]$x.Minutes
            $days[$k].DownMin = [int]$days[$k].DownMin + [int]$x.DownMin
        }
    }
    foreach ($k in @($m.Hours.Keys)) {
        $x = $m.Hours[$k]
        if (-not $hours.ContainsKey($k)) { $hours[$k] = $x } else {
            foreach ($n in 'Ok', 'Lost', 'Sum', 'DownMin') { $hours[$k][$n] = [long]$hours[$k][$n] + [long]$x[$n] }
        }
    }
    $m.Days = $days
    $m.Hours = $hours
    # refill the 24 h timeline with minutes from before this session
    $firstLive = @{}
    foreach ($scope in 'Gateway', 'Internet', 'Dns') {
        $firstLive[$scope] = [DateTime]::MaxValue
        if ($m.Buckets[$scope].Count -gt 0) { $firstLive[$scope] = [DateTime]$m.Buckets[$scope][0].T }
    }
    $map = @{ Gateway = 0; Internet = 3; Dns = 6 }
    foreach ($scope in 'Gateway', 'Internet', 'Dns') {
        $old = New-Object System.Collections.ArrayList
        foreach ($r in @($Result.Recent | Sort-Object { $_.T })) {
            if ([DateTime]$r.T -ge $firstLive[$scope]) { continue }
            $o = $map[$scope]
            $ok = [long]$r.V[$o]; $lost = [long]$r.V[$o + 1]
            if (($ok + $lost) -eq 0) { continue }
            $sum = [long]0
            if ($scope -ne 'Dns') { $sum = [long]$r.V[$o + 2] }
            [void]$old.Add(@{ T = [DateTime]$r.T; Ok = [int]$ok; Lost = [int]$lost; Sum = $sum })
        }
        if ($old.Count -gt 0) {
            $m.Buckets[$scope].InsertRange(0, $old)
            while ($m.Buckets[$scope].Count -gt 1440) { $m.Buckets[$scope].RemoveAt(0) }
        }
    }
    $m.HistoryLoaded = $true
    $m.Ver = [int]$m.Ver + 1
    Write-NtLog -Message ('History loaded: {0} day file(s), {1} days with data' -f $Result.Files, $days.Count)
}

# Per-day summary objects for the last N days (newest first).
function Get-NtDaySummaries {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [int]$Days = 30)
    $out = New-Object System.Collections.ArrayList
    for ($i = 0; $i -lt $Days; $i++) {
        $date = (Get-Date).Date.AddDays(-$i).ToString('yyyy-MM-dd')
        if (-not $State.Mon.Days.ContainsKey($date)) { continue }
        $d = $State.Mon.Days[$date]
        $netN = [long]$d.NetOk + [long]$d.NetLost
        $gwN = [long]$d.GwOk + [long]$d.GwLost
        $avail = -1.0
        if ([int]$d.Minutes -gt 0) { $avail = 100.0 * ([int]$d.Minutes - [int]$d.DownMin) / [int]$d.Minutes }
        $loss = -1.0; if ($netN -gt 0) { $loss = 100.0 * [long]$d.NetLost / $netN }
        $gwLoss = -1.0; if ($gwN -gt 0) { $gwLoss = 100.0 * [long]$d.GwLost / $gwN }
        $avg = -1.0; if ([long]$d.NetOk -gt 0) { $avg = [double]$d.NetSum / [long]$d.NetOk }
        $gwAvg = -1.0; if ([long]$d.GwOk -gt 0) { $gwAvg = [double]$d.GwSum / [long]$d.GwOk }
        $dnsN = [long]$d.DnsOk + [long]$d.DnsLost
        $dnsFail = -1.0; if ($dnsN -gt 0) { $dnsFail = 100.0 * [long]$d.DnsLost / $dnsN }
        [void]$out.Add([pscustomobject]@{
            Date = $date; Minutes = [int]$d.Minutes; DownMin = [int]$d.DownMin; Availability = $avail
            LossPct = $loss; AvgMs = $avg; GwLossPct = $gwLoss; GwAvgMs = $gwAvg; DnsFailPct = $dnsFail
        })
    }
    $out.ToArray()
}

# Hour-of-day cell for a date: @{ Ok; Lost; Sum; DownMin } or $null.
function Get-NtHourCell {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [string]$Date, [int]$Hour)
    $k = '{0}|{1}' -f $Date, $Hour
    if ($State.Mon.Hours.ContainsKey($k)) { return $State.Mon.Hours[$k] }
    $null
}

# Status of a scope right now: 'up' | 'down' | 'degraded' | 'unknown'.
function Get-NtScopeStatus {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [string]$Scope)
    $m = $State.Mon
    if ($m.Open.ContainsKey($Scope)) { return 'down' }
    $list = $m.Buckets[$Scope]
    if ($list.Count -eq 0) { return 'unknown' }
    $b = $list[$list.Count - 1]
    if (((Get-Date) - $b.T).TotalMinutes -gt 3) { return 'unknown' }
    if ([int]$b.Lost -gt 0) { return 'degraded' }
    'up'
}

# "Is it me, my router or my ISP?"
function Get-NtVerdict {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $gw = Get-NtScopeStatus -State $State -Scope 'Gateway'
    $net = Get-NtScopeStatus -State $State -Scope 'Internet'
    $dns = Get-NtScopeStatus -State $State -Scope 'Dns'
    if ($gw -eq 'down') { return 'Your router does not answer: the problem is between this PC and the router (Wi-Fi, cable, or the router itself).' }
    if ($net -eq 'down') { return 'The router answers but the internet does not: likely the modem/ISP line or an ISP outage.' }
    if ($dns -eq 'down') { return 'Internet works by IP but DNS lookups fail: switch DNS servers or restart the router.' }
    if ($gw -eq 'degraded') { return 'Packet loss to your own router: check Wi-Fi signal or cabling first.' }
    if ($net -eq 'degraded') { return 'Some packet loss on the internet side; the local network is clean. Watch the Path tab.' }
    if ($dns -eq 'degraded') { return 'Some DNS lookups fail or are slow; see the DNS table.' }
    if ($gw -eq 'unknown' -and $net -eq 'unknown') { return 'Collecting data...' }
    'All good: router, internet and DNS are answering.'
}

# ============================================================================ DNS health (worker side)

function Invoke-NtDnsQuery {
    [CmdletBinding()]
    param([string]$Server, [string]$Name, [int]$TimeoutMs = 1500)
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
        $resp = $udp.Receive([ref]$ep)
        $sw.Stop()
        $rcode = [int]$resp[3] -band 15
        $an = [int]$resp[6] * 256 + [int]$resp[7]
        $err = ''
        if ($rcode -ne 0) { $err = 'rcode ' + $rcode }
        elseif ($an -eq 0) { $err = 'no answer' }
        @{ Ok = ($err -eq ''); Ms = [int]$sw.ElapsedMilliseconds; Error = $err }
    } catch {
        @{ Ok = $false; Ms = $TimeoutMs; Error = 'timeout' }
    } finally {
        if ($null -ne $udp) { try { $udp.Close() } catch { } }
    }
}

function Invoke-NtDnsCheck {
    [CmdletBinding()]
    param([string[]]$Servers = @(), [string[]]$Labels = @(), [string[]]$Names = @('www.google.com', 'www.cloudflare.com', 'www.wikipedia.org'))
    $out = New-Object System.Collections.ArrayList
    for ($i = 0; $i -lt $Servers.Count; $i++) {
        $srv = $Servers[$i]
        $label = $srv
        if ($i -lt $Labels.Count) { $label = $Labels[$i] }
        $oks = 0; $fails = 0; $sum = 0; $lastErr = ''
        foreach ($n in $Names) {
            $r = Invoke-NtDnsQuery -Server $srv -Name $n
            if ($r.Ok) { $oks++; $sum += [int]$r.Ms } else { $fails++; $lastErr = [string]$r.Error }
        }
        $avg = -1
        if ($oks -gt 0) { $avg = [int][Math]::Round($sum / $oks) }
        [void]$out.Add([pscustomobject]@{ Server = $srv; Label = $label; Ok = $oks; Fail = $fails; AvgMs = $avg; Error = $lastErr })
    }
    # Windows resolver (includes the local cache)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $okSys = 0; $errSys = ''
    foreach ($n in $Names) {
        try { [void][System.Net.Dns]::GetHostAddresses($n); $okSys++ } catch { $errSys = $_.Exception.Message }
    }
    $sw.Stop()
    $avgSys = -1
    if ($okSys -gt 0) { $avgSys = [int][Math]::Round($sw.ElapsedMilliseconds / $Names.Count) }
    [void]$out.Add([pscustomobject]@{ Server = 'system'; Label = 'Windows resolver (cached)'; Ok = $okSys; Fail = ($Names.Count - $okSys); AvgMs = $avgSys; Error = $errSys })
    $out.ToArray()
}

# ============================================================================ service checks (worker side)

function Invoke-NtServiceCheck {
    [CmdletBinding()]
    param($Service)
    $type = ([string](Get-NtProp $Service 'Type' 'ping')).ToLower()
    $target = [string](Get-NtProp $Service 'Target' '')
    $port = ConvertTo-NtInt (Get-NtProp $Service 'Port' 0) 0
    $url = [string](Get-NtProp $Service 'Url' '')
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $ok = $false; $detail = ''
    try {
        switch ($type) {
            'tcp' {
                $c = New-Object System.Net.Sockets.TcpClient
                try {
                    $ar = $c.BeginConnect($target, $port, $null, $null)
                    if ($ar.AsyncWaitHandle.WaitOne(3000)) { $c.EndConnect($ar); $ok = $c.Connected; $detail = ('tcp {0} open' -f $port) }
                    else { $detail = ('tcp {0} timeout' -f $port) }
                } finally { $c.Close() }
            }
            'cert' {
                # TLS certificate of host:port - days left and whether Windows trusts it
                if ($port -le 0) { $port = 443 }
                $warn = ConvertTo-NtInt (Get-NtProp $Service 'WarnDays' 21) 21
                $c = New-Object System.Net.Sockets.TcpClient
                try {
                    $ar = $c.BeginConnect($target, $port, $null, $null)
                    if (-not $ar.AsyncWaitHandle.WaitOne(5000)) { throw ('tcp {0} timeout' -f $port) }
                    $c.EndConnect($ar)
                    $script:CertErrors = [System.Net.Security.SslPolicyErrors]::None
                    $cb = [System.Net.Security.RemoteCertificateValidationCallback] { param($s, $cert, $chain, $errors) $script:CertErrors = $errors; $true }
                    $ssl = New-Object System.Net.Security.SslStream($c.GetStream(), $false, $cb)
                    try {
                        $ssl.ReadTimeout = 5000
                        $ssl.AuthenticateAsClient($target)
                        $x = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($ssl.RemoteCertificate)
                        $days = [int][Math]::Floor(($x.NotAfter - (Get-Date)).TotalDays)
                        $issuer = ([regex]::Match($x.Issuer, '(?:^|,\s*)O=([^,]+)')).Groups[1].Value
                        if ($issuer -eq '') { $issuer = ([regex]::Match($x.Issuer, 'CN=([^,]+)')).Groups[1].Value }
                        $trusted = ([string]$script:CertErrors -eq 'None')
                        $ok = ($days -ge $warn -and $trusted)
                        $detail = ('certificate valid {0} more days (until {1}), {2}' -f $days, $x.NotAfter.ToString('yyyy-MM-dd'), $issuer)
                        if ($days -lt 0) { $detail = ('certificate EXPIRED {0} days ago ({1})' -f (-$days), $x.NotAfter.ToString('yyyy-MM-dd')) }
                        elseif ($days -lt $warn) { $detail = ('certificate expires in {0} days ({1}), {2}' -f $days, $x.NotAfter.ToString('yyyy-MM-dd'), $issuer) }
                        if (-not $trusted) { $detail += ('; NOT TRUSTED: {0}' -f $script:CertErrors) }
                    } finally { $ssl.Dispose() }
                } finally { $c.Close() }
            }
            'domain' {
                # domain registration expiry from the registry (RDAP)
                $warn = ConvertTo-NtInt (Get-NtProp $Service 'WarnDays' 30) 30
                $req = [System.Net.HttpWebRequest]::Create(('https://rdap.org/domain/{0}' -f $target))
                $req.Timeout = 10000
                $req.UserAgent = 'Mozilla/5.0 NetworkTool'
                $req.Accept = 'application/rdap+json, application/json'
                $resp = $req.GetResponse()
                try { $json = (New-Object System.IO.StreamReader($resp.GetResponseStream())).ReadToEnd() } finally { $resp.Close() }
                $o = $json | ConvertFrom-Json
                $exp = $null
                foreach ($ev in @($o.events)) { if ($null -ne $ev -and [string]$ev.eventAction -eq 'expiration') { $exp = [DateTime]::Parse([string]$ev.eventDate, [Globalization.CultureInfo]::InvariantCulture) } }
                if ($null -eq $exp) {
                    $ok = $true
                    $detail = 'registry does not publish an expiry date (common for .no and some other ccTLDs)'
                } else {
                    $days = [int][Math]::Floor(($exp - (Get-Date)).TotalDays)
                    $ok = ($days -ge $warn)
                    $detail = ('domain registered until {0} ({1} days)' -f $exp.ToString('yyyy-MM-dd'), $days)
                    if ($days -lt $warn) { $detail = ('domain EXPIRES in {0} days ({1}) - renew it' -f $days, $exp.ToString('yyyy-MM-dd')) }
                }
            }
            'http' {
                $req = [System.Net.HttpWebRequest]::Create($url)
                $req.Timeout = 6000
                $req.AllowAutoRedirect = $true
                $req.UserAgent = 'Mozilla/5.0 NetworkTool'
                $resp = $null
                try {
                    $resp = $req.GetResponse()
                    $code = [int]$resp.StatusCode
                    $ok = ($code -lt 400)
                    $detail = ('HTTP {0}' -f $code)
                } catch [System.Net.WebException] {
                    if ($null -ne $_.Exception.Response) {
                        $code = [int]$_.Exception.Response.StatusCode
                        $detail = ('HTTP {0}' -f $code)
                        $ok = ($code -lt 400)
                    } else { $detail = [string]$_.Exception.Status }
                } finally { if ($null -ne $resp) { $resp.Close() } }
            }
            default {
                $p = New-Object System.Net.NetworkInformation.Ping
                try {
                    $r = $p.Send($target, 2000)
                    $ok = ([string]$r.Status -eq 'Success')
                    $detail = [string]$r.Status
                } finally { $p.Dispose() }
            }
        }
    } catch {
        $ok = $false
        $detail = $_.Exception.Message
    }
    $sw.Stop()
    [pscustomobject]@{ Name = [string](Get-NtProp $Service 'Name' $target); Ok = $ok; Ms = [int]$sw.ElapsedMilliseconds; Detail = $detail; Type = $type; CheckedAt = (Get-Date) }
}

# Worker entry: DNS + services in one go.
function Invoke-NtHealthCheck {
    [CmdletBinding()]
    param([string[]]$DnsServers = @(), [string[]]$DnsLabels = @(), [object[]]$Services = @())
    $dns = @(Invoke-NtDnsCheck -Servers $DnsServers -Labels $DnsLabels)
    $svc = New-Object System.Collections.ArrayList
    foreach ($s in $Services) { [void]$svc.Add((Invoke-NtServiceCheck -Service $s)) }
    [pscustomobject]@{ Dns = $dns; Services = $svc.ToArray(); Time = (Get-Date) }
}

# ---- GUI side: service list file, job start, merge

function Get-NtDefaultServices {
    @(
        @{ Name = 'Router'; Type = 'ping'; Target = '{GATEWAY}' },
        @{ Name = 'Cloudflare DNS'; Type = 'tcp'; Target = '1.1.1.1'; Port = 53 },
        @{ Name = 'Google'; Type = 'http'; Url = 'https://www.google.com/generate_204' },
        @{ Name = 'Microsoft'; Type = 'http'; Url = 'https://www.microsoft.com/' },
        @{ Name = 'GitHub'; Type = 'http'; Url = 'https://github.com/' }
    )
}

function Import-NtServices {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $m = $State.Mon
    $f = Get-NtDataFile -State $State -Name 'services.json'
    $list = @()
    try {
        if ($f -and -not (Test-Path -LiteralPath $f)) {
            $json = (Get-NtDefaultServices | ForEach-Object { [pscustomobject]$_ }) | ConvertTo-Json -Depth 3
            [System.IO.File]::WriteAllText($f, $json)
        }
        if ($f -and (Test-Path -LiteralPath $f)) {
            $m.SvcFileTime = (Get-Item -LiteralPath $f).LastWriteTime
            $parsed = (Get-Content -Raw -LiteralPath $f) | ConvertFrom-Json
            $list = @($parsed | ForEach-Object { $_ })
        }
    } catch {
        Write-NtLog -Level Error -Message ('services.json: {0}' -f $_.Exception.Message)
    }
    if ($list.Count -eq 0) { $list = @(Get-NtDefaultServices | ForEach-Object { [pscustomobject]$_ }) }
    $m.Services = $list
    $m.Ver = [int]$m.Ver + 1
}

# Adds certificate + domain expiry watches for a website to services.json.
function Add-NtSiteWatch {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][string]$Site)
    $h = $Site.Trim().ToLower()
    if ($h -match '^https?://([^/:]+)(?::(\d+))?') { $h = $Matches[1] }
    $h = $h.TrimEnd('/').TrimEnd('.')
    if ($h -notmatch '^[a-z0-9.-]+\.[a-z]{2,}$') { return ('"{0}" does not look like a host name' -f $Site) }
    $parts = $h.Split('.')
    $reg = $h
    if ($parts.Count -gt 2) { $reg = ($parts[-2..-1]) -join '.' }
    if ($parts.Count -gt 2 -and $parts[-1].Length -eq 2 -and @('co', 'com', 'net', 'org', 'gov', 'ac', 'edu') -contains $parts[-2]) { $reg = ($parts[-3..-1]) -join '.' }
    $list = New-Object System.Collections.ArrayList
    foreach ($s in @($State.Mon.Services)) { [void]$list.Add($s) }
    $names = @($list | ForEach-Object { [string]$_.Name })
    $added = 0
    if ($names -notcontains ('Cert ' + $h)) { [void]$list.Add([pscustomobject]@{ Name = ('Cert ' + $h); Type = 'cert'; Target = $h; Port = 443 }); $added++ }
    if ($names -notcontains ('Domain ' + $reg)) { [void]$list.Add([pscustomobject]@{ Name = ('Domain ' + $reg); Type = 'domain'; Target = $reg }); $added++ }
    $f = Get-NtDataFile -State $State -Name 'services.json'
    $json = ConvertTo-Json -InputObject @($list.ToArray()) -Depth 3
    [System.IO.File]::WriteAllText($f, $json)
    Import-NtServices -State $State
    ''
}

function Start-NtHealthJob {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Runspace)
    $m = $State.Mon
    # reload services.json when it was edited
    try {
        $f = Get-NtDataFile -State $State -Name 'services.json'
        if ($f -and (Test-Path -LiteralPath $f) -and (Get-Item -LiteralPath $f).LastWriteTime -ne $m.SvcFileTime) { Import-NtServices -State $State }
    } catch { }

    $servers = New-Object System.Collections.ArrayList
    $labels = New-Object System.Collections.ArrayList
    $add = {
        param($ip, $label)
        if ($ip -and -not $servers.Contains($ip)) { [void]$servers.Add([string]$ip); [void]$labels.Add([string]$label) }
    }
    foreach ($n in @($State.IntelNets)) { foreach ($d in @($n.Dns)) { & $add $d ('Your DNS ' + $d) } }
    foreach ($d in @($State.DnsServers)) { & $add $d ('Your DNS ' + $d) }
    if ($State.GwIP) { & $add ([string]$State.GwIP) 'Router' }
    & $add '1.1.1.1' 'Cloudflare'
    & $add '8.8.8.8' 'Google'
    & $add '9.9.9.9' 'Quad9'

    $svc = New-Object System.Collections.ArrayList
    foreach ($s in @($m.Services)) {
        $h = @{}
        foreach ($p in $s.PSObject.Properties) { $h[$p.Name] = $p.Value }
        if ([string]$h['Target'] -eq '{GATEWAY}') { $h['Target'] = [string]$State.GwIP }
        if ([string]$h['Target'] -eq '' -and [string]$h['Type'] -ne 'http') { continue }
        # certificate / domain expiry change slowly: check them every 6 hours, not every minute
        $ty = ([string]$h['Type']).ToLower()
        if ($ty -eq 'cert' -or $ty -eq 'domain') {
            if (-not $h.ContainsKey('WarnDays') -and $null -ne $State.Settings) { $h['WarnDays'] = [int]$State.Settings['CertWarnDays'] }
            $nm = [string]$h['Name']; if ($nm -eq '') { $nm = [string]$h['Target'] }
            if ($m.SvcResults.ContainsKey($nm)) {
                $pr = $m.SvcResults[$nm]
                if ($null -ne $pr.PSObject.Properties['CheckedAt'] -and ((Get-Date) - [DateTime]$pr.CheckedAt).TotalHours -lt 6) { continue }
            }
        }
        [void]$svc.Add($h)
    }
    Start-NtWorker -Runspace $Runspace -Modules $script:MonModules -Command 'Invoke-NtHealthCheck' -Arguments @{
        DnsServers = [string[]]$servers.ToArray()
        DnsLabels  = [string[]]$labels.ToArray()
        Services   = $svc.ToArray()
    }
}

function Merge-NtHealthResult {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Result)
    if ($null -eq $Result -or $null -eq $Result.PSObject.Properties['Dns']) { return }
    $m = $State.Mon
    $m.Dns = @($Result.Dns)
    $m.DnsTime = Get-Date
    # DNS timeline: the system resolver plus "your DNS" servers decide up/down
    $ok = 0; $lost = 0
    foreach ($d in $m.Dns) {
        if ([string]$d.Label -like 'Your DNS*' -or [string]$d.Server -eq 'system') {
            $ok += [int]$d.Ok
            $lost += [int]$d.Fail
        }
    }
    if (($ok + $lost) -gt 0) {
        Add-NtBucket -State $State -Scope 'Dns' -Ok $ok -Lost $lost
        Set-NtOutageState -State $State -Scope 'Dns' -Down ($ok -eq 0)
    }
    foreach ($s in @($Result.Services)) {
        $name = [string]$s.Name
        $prev = $null
        if ($m.SvcResults.ContainsKey($name)) { $prev = $m.SvcResults[$name] }
        $m.SvcResults[$name] = $s
        if (-not $m.SvcHist.ContainsKey($name)) { $m.SvcHist[$name] = New-Object System.Collections.ArrayList }
        [void]$m.SvcHist[$name].Add([bool]$s.Ok)
        while ($m.SvcHist[$name].Count -gt 1440) { $m.SvcHist[$name].RemoveAt(0) }
        $isExpiry = ($null -ne $s.PSObject.Properties['Type'] -and [string]$s.Type -in 'cert', 'domain')
        if ($isExpiry) {
            # expiry warnings: once when it turns bad (also on the first check), once when fixed
            if (-not [bool]$s.Ok -and ($null -eq $prev -or [bool]$prev.Ok)) { Add-NtAlert -State $State -Level 'warn' -Text ('Service {0}: {1}' -f $name, $s.Detail) }
            elseif ([bool]$s.Ok -and $null -ne $prev -and -not [bool]$prev.Ok) { Add-NtAlert -State $State -Level 'info' -Text ('Service {0}: OK again ({1})' -f $name, $s.Detail) }
        } elseif ($null -ne $prev -and [bool]$prev.Ok -ne [bool]$s.Ok) {
            if ($s.Ok) { Add-NtAlert -State $State -Level 'warn' -Text ('Service {0} is back up' -f $name) }
            else { Add-NtAlert -State $State -Level 'bad' -Text ('Service {0} is down ({1})' -f $name, $s.Detail) }
        }
    }
    $m.SvcTime = Get-Date
    $m.Ver = [int]$m.Ver + 1
}

# ============================================================================ device inventory + alerts

function Import-NtInventory {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $m = $State.Mon
    $f = Get-NtDataFile -State $State -Name 'devices.json'
    if (-not $f -or -not (Test-Path -LiteralPath $f)) { return }
    try {
        $parsed = (Get-Content -Raw -LiteralPath $f) | ConvertFrom-Json
        $items = @($parsed | ForEach-Object { $_ })
        foreach ($it in $items) {
            $key = [string]$it.Key
            if ($key -eq '') { continue }
            $first = Get-Date; $last = Get-Date
            try { $first = [DateTime]::Parse([string]$it.FirstSeen, [Globalization.CultureInfo]::InvariantCulture) } catch { }
            try { $last = [DateTime]::Parse([string]$it.LastSeen, [Globalization.CultureInfo]::InvariantCulture) } catch { }
            $m.Inventory[$key] = @{
                Key = $key; Mac = [string]$it.Mac; IP = [string]$it.IP; Name = [string]$it.Name; Label = [string]$it.Label
                Vendor = [string]$it.Vendor; FirstSeen = $first; LastSeen = $last; Present = $null
                WatchOn = [bool]$it.WatchOn; WatchOff = [bool]$it.WatchOff
                Group = [string]$it.Group; Room = [string]$it.Room; Note = [string]$it.Note; Icon = [string]$it.Icon
            }
        }
        $m.InvBaseline = ($m.Inventory.Count -gt 0)
        Write-NtLog -Message ('Loaded {0} known devices from devices.json' -f $m.Inventory.Count)
    } catch {
        Write-NtLog -Level Error -Message ('devices.json: {0}' -f $_.Exception.Message)
    }
}

function Save-NtInventory {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $f = Get-NtDataFile -State $State -Name 'devices.json'
    if (-not $f) { return }
    try {
        $rows = foreach ($e in $State.Mon.Inventory.Values) {
            [pscustomobject]@{
                Key = $e.Key; Mac = $e.Mac; IP = $e.IP; Name = $e.Name; Label = $e.Label; Vendor = $e.Vendor
                FirstSeen = ([DateTime]$e.FirstSeen).ToString('s'); LastSeen = ([DateTime]$e.LastSeen).ToString('s')
                WatchOn = [bool]$e['WatchOn']; WatchOff = [bool]$e['WatchOff']
                Group = [string]$e['Group']; Room = [string]$e['Room']; Note = [string]$e['Note']; Icon = [string]$e['Icon']
            }
        }
        $json = @($rows) | ConvertTo-Json -Depth 3
        [System.IO.File]::WriteAllText($f, [string]$json)
    } catch {
        Write-NtLog -Level Error -Message ('Could not save devices.json: {0}' -f $_.Exception.Message)
    }
}

function Get-NtDeviceDisplayName {
    param($Entry)
    $n = [string]$Entry.Label
    if ($n -eq '') { $n = [string]$Entry.Name }
    if ($n -eq '') { $n = [string]$Entry.Vendor }
    if ($n -eq '') { $n = 'unknown device' }
    $n
}

# Call after every merged discovery scan.
function Update-NtInventory {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $m = $State.Mon
    $now = Get-Date
    $seen = @{}
    foreach ($s in @($State.Topology.Subnets)) {
        $all = @($s.Hosts) + $s.Hub
        if ($s.HasGateway) { $all += $s.Self }
        foreach ($d in $all) {
            $ip = [string]$d.IP
            if ($ip -eq '') { continue }
            $key = Get-NtInventoryKey $d
            if ($seen.ContainsKey($key)) { continue }
            $seen[$key] = $true
            $entry = Get-NtNameEntry -Cache $State.Cache -Device $d
            $name = [string](Get-NtProp $entry 'Name' '')
            $vendor = ''
            try { $vendor = [string](Get-NtHostIntel -State $State -Device $d).Vendor } catch { }
            $mac = [string]$d.Mac

            if (-not $m.Inventory.ContainsKey($key)) {
                $e = @{ Key = $key; Mac = $mac; IP = $ip; Name = $name; Label = ''; Vendor = $vendor; FirstSeen = $now; LastSeen = $now; Present = $true }
                $m.Inventory[$key] = $e
                if ($m.InvBaseline -and [string]$d.Role -ne 'This PC') {
                    Add-NtAlert -State $State -Level 'warn' -Text ('New device joined: {0} at {1} (MAC {2})' -f (Get-NtDeviceDisplayName $e), $ip, $mac)
                }
            } else {
                $e = $m.Inventory[$key]
                $mutedDev = Test-NtGroupMuted $State $e
                if ($m.InvBaseline -and -not $mutedDev -and [string]$e.IP -ne $ip -and [string]$e.IP -ne '' -and $e.Present -eq $true) {
                    Add-NtAlert -State $State -Level 'info' -Text ('{0} moved from {1} to {2}' -f (Get-NtDeviceDisplayName $e), $e.IP, $ip)
                }
                if ($m.InvBaseline -and -not $mutedDev -and $e.Present -eq $false) {
                    Add-NtAlert -State $State -Level 'info' -Text ('{0} is back online at {1}' -f (Get-NtDeviceDisplayName $e), $ip)
                }
                $e.IP = $ip
                $e.Mac = $mac
                if ($name -ne '') { $e.Name = $name }
                if ($vendor -ne '') { $e.Vendor = $vendor }
                $e.LastSeen = $now
                $e.Present = $true
            }

            # same IP, different MAC: a replaced device, or ARP spoofing when it is the router
            if ($mac -match '^([0-9A-Fa-f]{2}[-:]){5}[0-9A-Fa-f]{2}$') {
                $norm = $mac.ToUpper().Replace(':', '-')
                if ($m.MacByIP.ContainsKey($ip) -and [string]$m.MacByIP[$ip] -ne $norm) {
                    # flapping between MACs for one IP = two devices claiming the same address
                    if (-not $m.MacHist.ContainsKey($ip)) { $m.MacHist[$ip] = New-Object System.Collections.ArrayList }
                    $hist = $m.MacHist[$ip]
                    [void]$hist.Add(@{ Mac = [string]$m.MacByIP[$ip]; T = $now })
                    while ($hist.Count -gt 0 -and ($now - [DateTime]$hist[0].T).TotalMinutes -gt 60) { $hist.RemoveAt(0) }
                    $wasBefore = @($hist | Where-Object { [string]$_.Mac -eq $norm }).Count -gt 0
                    if ($wasBefore) {
                        $macs = (@(@($hist | ForEach-Object { [string]$_.Mac }) + $norm) | Select-Object -Unique) -join ', '
                        $first = -not $m.DupIP.ContainsKey($ip)
                        $m.DupIP[$ip] = @{ Macs = $macs; T = $now }
                        if ($first) { Add-NtAlert -State $State -Level 'bad' -Text ('Possible duplicate IP: {0} is answered by several devices ({1})' -f $ip, $macs) }
                    }
                    if ($ip -eq [string]$State.GwIP) {
                        Add-NtAlert -State $State -Level 'bad' -Text ('Router MAC address changed from {0} to {1}: possible ARP spoofing (or a replaced router)' -f $m.MacByIP[$ip], $norm)
                    } else {
                        Add-NtAlert -State $State -Level 'warn' -Text ('MAC address for {0} changed from {1} to {2}' -f $ip, $m.MacByIP[$ip], $norm)
                    }
                }
                $m.MacByIP[$ip] = $norm
            }
        }
    }
    # devices that left (not seen for 10 minutes)
    foreach ($e in @($m.Inventory.Values)) {
        if ($seen.ContainsKey([string]$e.Key)) { continue }
        if ($e.Present -eq $true -and ($now - [DateTime]$e.LastSeen).TotalMinutes -ge 10) {
            $e.Present = $false
            if (-not (Test-NtGroupMuted $State $e)) { Add-NtAlert -State $State -Level 'info' -Text ('Device left: {0} ({1})' -f (Get-NtDeviceDisplayName $e), $e.IP) }
        }
    }
    $m.InvBaseline = $true
    $m.Ver = [int]$m.Ver + 1
    Save-NtInventory -State $State
    try { Update-NtArpPoisonCheck -State $State } catch { Write-NtLog -Level Warn -Message ('ARP check: {0}' -f $_.Exception.Message) }
}

# After a network change: forget per-network baselines so the new network is learned quietly
# (no "new device" flood, no false "router MAC changed" / "DHCP server changed" / "uptime reset").
# Long-term history, inventory and labels are kept.
function Reset-NtNetworkContext {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $m = $State.Mon
    foreach ($e in @($m.Inventory.Values)) { $e.Present = $false }
    $m.InvBaseline = $false
    $m.MacByIP = @{}
    $m.MacHist = @{}
    $m.DupIP = @{}
    $m.RouterUptime = -1
    $m.LastDhcp = ''
    $m.LastCounts = @{}
    $m.Checks = [ordered]@{}
    $m.ChecksTime = [DateTime]::MinValue
    $m.Ver = [int]$m.Ver + 1
}


# ============================================================================ per-device watch alerts
# "Tell me when this device comes online / goes offline" (LAN details right-click). Online is
# reported at once; offline after 2 minutes away, so a phone dozing off does not spam you.

function Set-NtDeviceWatch {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Device, [ValidateSet('On', 'Off')][string]$Which, [bool]$Enabled)
    if ($null -eq $Device) { return }
    $key = Get-NtInventoryKey $Device
    $m = $State.Mon
    if (-not $m.Inventory.ContainsKey($key)) {
        $m.Inventory[$key] = @{ Key = $key; Mac = [string]$Device.Mac; IP = [string]$Device.IP; Name = ''; Label = ''; Vendor = ''; FirstSeen = (Get-Date); LastSeen = (Get-Date); Present = $true }
    }
    $m.Inventory[$key]['Watch' + $Which] = $Enabled
    Save-NtInventory -State $State
    Write-NtLog -Message ('Watch "{0}" for {1}: {2}' -f $Which, $Device.IP, $Enabled)
}

function Get-NtDeviceWatch {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Device)
    $r = @{ On = $false; Off = $false }
    if ($null -eq $Device) { return $r }
    $key = Get-NtInventoryKey $Device
    if ($State.Mon.Inventory.ContainsKey($key)) {
        $e = $State.Mon.Inventory[$key]
        $r.On = [bool]$e['WatchOn']
        $r.Off = [bool]$e['WatchOff']
    }
    $r
}

function Update-NtDeviceWatch {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $m = $State.Mon
    $now = Get-Date
    if ($m.ContainsKey('WatchTick') -and ($now - [DateTime]$m.WatchTick).TotalSeconds -lt 15) { return }
    $m.WatchTick = $now
    if (-not $m.ContainsKey('WatchState')) { $m.WatchState = @{} }
    $watched = @($m.Inventory.Values | Where-Object { [bool]$_['WatchOn'] -or [bool]$_['WatchOff'] })
    if ($watched.Count -eq 0 -or -not $State.HasData) { return }
    $here = @{}
    foreach ($s in @($State.Topology.Subnets)) {
        foreach ($d in (@($s.Hosts) + $s.Hub)) {
            if ($null -eq $d -or [string]$d.IP -eq '') { continue }
            $on = $true
            $ip = [string]$d.IP
            if ($State.Stats.ContainsKey($ip)) { $st = $State.Stats[$ip]; if ([int]$st.Ok -gt 0 -and [int]$st.Consec -ge 3) { $on = $false } }
            if ($on) { $here[(Get-NtInventoryKey $d)] = $ip }
        }
    }
    foreach ($e in $watched) {
        $k = [string]$e.Key
        $isOn = $here.ContainsKey($k)
        $name = Get-NtDeviceDisplayName $e
        if (-not $m.WatchState.ContainsKey($k)) { $m.WatchState[$k] = @{ On = $isOn; Away = $null; Told = $isOn }; continue }
        $w = $m.WatchState[$k]
        if ($isOn) {
            $w.Away = $null
            if (-not $w.On) {
                $w.On = $true
                if ([bool]$e['WatchOn'] -and -not $w.Told) { Add-NtAlert -State $State -Level 'warn' -Text ('Watched device {0} came online ({1})' -f $name, $here[$k]) }
                $w.Told = $true
            }
        } else {
            if ($null -eq $w.Away) { $w.Away = $now }
            if ($w.On -and ($now - [DateTime]$w.Away).TotalSeconds -ge 120) {
                $w.On = $false
                if ([bool]$e['WatchOff'] -and $w.Told) { Add-NtAlert -State $State -Level 'warn' -Text ('Watched device {0} went offline (last seen {1})' -f $name, ([DateTime]$w.Away).ToString('HH:mm')) }
                $w.Told = $false
            }
        }
    }
}

function Set-NtDeviceLabel {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Device, [string]$Label)
    if ($null -eq $Device) { return }
    $key = Get-NtInventoryKey $Device
    $m = $State.Mon
    if (-not $m.Inventory.ContainsKey($key)) {
        $m.Inventory[$key] = @{ Key = $key; Mac = [string]$Device.Mac; IP = [string]$Device.IP; Name = ''; Label = ''; Vendor = ''; FirstSeen = (Get-Date); LastSeen = (Get-Date); Present = $true }
    }
    $m.Inventory[$key].Label = $Label.Trim()
    $m.Ver = [int]$m.Ver + 1
    Save-NtInventory -State $State
    Write-NtLog -Message ('Label for {0} set to "{1}"' -f $Device.IP, $Label.Trim())
}

# Label, group, room and note of a device in one go (LAN details right-click "Edit details").
function Set-NtDeviceDetails {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Device, [string]$Label = '', [string]$Group = '', [string]$Room = '', [string]$Note = '', [string]$Icon = $null)
    if ($null -eq $Device) { return }
    $key = Get-NtInventoryKey $Device
    $m = $State.Mon
    if (-not $m.Inventory.ContainsKey($key)) {
        $m.Inventory[$key] = @{ Key = $key; Mac = [string]$Device.Mac; IP = [string]$Device.IP; Name = ''; Label = ''; Vendor = ''; FirstSeen = (Get-Date); LastSeen = (Get-Date); Present = $true }
    }
    $e = $m.Inventory[$key]
    $e.Label = $Label.Trim()
    $e['Group'] = $Group.Trim()
    $e['Room'] = $Room.Trim()
    $e['Note'] = ($Note -replace "`r?`n", ' / ').Trim()
    if ($null -ne $Icon) { $e['Icon'] = $Icon.Trim() }
    $m.Ver = [int]$m.Ver + 1
    Save-NtInventory -State $State
}

# Groups and rooms in use (for the edit dialog's drop-downs).
function Get-NtDeviceGroups {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [ValidateSet('Group', 'Room')][string]$Which = 'Group')
    $set = @{}
    foreach ($e in @($State.Mon.Inventory.Values)) { $v = [string]$e[$Which]; if ($v -ne '') { $set[$v] = $true } }
    $base = @('Family', 'Kids', 'Guests', 'IoT', 'Work', 'Media', 'Network gear', 'Servers')
    if ($Which -eq 'Room') { $base = @('Living room', 'Kitchen', 'Office', 'Bedroom', 'Hallway', 'Basement', 'Garage') }
    foreach ($b in $base) { $set[$b] = $true }
    @($set.Keys | Sort-Object)
}

# Device alerts are skipped for groups listed in Settings -> MutedGroups.
function Test-NtGroupMuted {
    param($State, $Entry)
    if ($null -eq $Entry -or $null -eq $State.Settings) { return $false }
    $g = [string]$Entry['Group']
    if ($g -eq '') { return $false }
    $muted = @(([string]$State.Settings['MutedGroups']) -split '\s*[,;]\s*' | Where-Object { $_ -ne '' })
    foreach ($x in $muted) { if ($x -eq $g) { return $true } }
    $false
}

function Get-NtInventoryEntry {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Device)
    if ($null -eq $Device) { return $null }
    $key = Get-NtInventoryKey $Device
    if ($State.Mon.Inventory.ContainsKey($key)) { return $State.Mon.Inventory[$key] }
    $null
}

# ============================================================================ Wi-Fi + adapters

# Worker: netsh output for the current connection (and optionally nearby networks).
function Invoke-NtWifiSample {
    [CmdletBinding()]
    param([bool]$Networks = $false)
    $info = @{}
    try { $info = Get-NtWifiInfo } catch { }
    $links = @()
    $radio = ''
    try {
        $links = Get-NtLinkStatus          # returns , array: assign directly, never inside @( )
        $links = @($links)
        foreach ($l in $links) { if ([string]$l.Kind -eq 'Wi-Fi' -and [string]$l.State -eq 'radio off') { $radio = 'off' } }
    } catch { }
    $nets = @()
    if ($Networks) {
        try { $nets = @(ConvertFrom-NtNetshNetworks -Lines @(Invoke-NtNative 'netsh.exe' 'wlan show networks mode=bssid')) } catch { }
    }
    [pscustomobject]@{ Info = $info; Networks = $nets; Scanned = $Networks; Time = (Get-Date); Links = $links; Radio = $radio }
}

# ============================================================================ physical links
# Cable / Wi-Fi state of every physical adapter. Runs in the Wi-Fi worker (every 5 s).
# State: connected | unplugged (Ethernet without link) | radio off | not connected (Wi-Fi on,
# not joined) | disabled (adapter turned off in Windows)

# Wi-Fi radio state from "netsh wlan show interfaces": 'off', 'on' or '' (unknown).
function Get-NtWifiRadio {
    [CmdletBinding()]
    param([string[]]$Lines = @())
    $text = ($Lines -join "`n")
    # English, Norwegian, German, French, Spanish, Swedish, Danish wording for "Software Off" / "Hardware Off"
    if ($text -match '(?i)(software|hardware|programvare|maskinvare|logiciel|mat\S*riel|programvara|maskinvara|programmel)\s+(off|av|aus|d\S*sactiv\S*|apagado|inaktiv\S*|fra)\b') { return 'off' }
    if ($text -match '(?i)(software|programvare|logiciel|programvara)\s+(on|p\S|ein|activ\S*|encendido)\b') { return 'on' }
    ''
}

# -Quick: .NET only (a few ms, safe on the GUI thread); the radio state then comes from -RadioState.
# Full (Wi-Fi worker): also netsh for the radio state and Get-NetAdapter for disabled adapters.
function Get-NtLinkStatus {
    [CmdletBinding()]
    param([switch]$Quick, [string]$RadioState = '')
    $out = New-Object System.Collections.ArrayList
    $radio = $RadioState
    if (-not $Quick) {
        $wlanLines = @()
        try { $wlanLines = @(Invoke-NtNative 'netsh.exe' 'wlan show interfaces') } catch { }
        $radio = Get-NtWifiRadio -Lines $wlanLines
    }

    # .NET view of the same adapters: reliable type (Wireless80211 / Ethernet / Wwan) and "Up"
    $dotnet = @{}
    try {
        foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
            $sp = ''
            try { if ($nic.Speed -gt 0) { $sp = ('{0} Mbps' -f [long]($nic.Speed / 1000000)) } } catch { }
            $dotnet[[string]$nic.Name] = @{ Type = [string]$nic.NetworkInterfaceType; Up = ([string]$nic.OperationalStatus -eq 'Up'); Desc = [string]$nic.Description; Speed = $sp }
        }
    } catch { }

    $ads = @()
    if (-not $Quick) { try { $ads = @(Get-NetAdapter -Physical -ErrorAction Stop) } catch { $ads = @() } }
    foreach ($a in $ads) {
        $desc = [string]$a.InterfaceDescription
        $name = [string]$a.Name
        $media = [string]$a.PhysicalMediaType
        if ($desc -match '(?i)bluetooth' -or $media -match '(?i)bluetooth') { continue }
        if ($desc -match '(?i)hyper-v|vmware|virtualbox|tap-|wan miniport|wi-fi direct|virtual') { continue }
        $status = [string]$a.Status
        if ($status -eq 'Not Present') { continue }
        $nt = ''
        $ntUp = $false
        if ($dotnet.ContainsKey($name)) { $nt = [string]$dotnet[$name].Type; $ntUp = [bool]$dotnet[$name].Up }
        $kind = 'Ethernet'
        if ($nt -eq 'Wireless80211' -or $media -match '802\.11|Wireless' -or $desc -match '(?i)wi-?fi|wireless|wlan|802\.11') { $kind = 'Wi-Fi' }
        elseif ($nt -match '(?i)wwan' -or $media -match '(?i)wwan|mobile' -or $desc -match '(?i)mobile broadband|\bwwan\b|\blte\b') { $kind = 'Mobile' }
        $st = 'not connected'
        if ($status -eq 'Up' -or $ntUp) { $st = 'connected' }
        elseif ($status -eq 'Disabled' -or [string]$a.AdminStatus -eq 'Down') { $st = 'disabled' }
        elseif ($kind -eq 'Ethernet') { $st = 'unplugged' }
        elseif ($kind -eq 'Wi-Fi' -and $radio -eq 'off') { $st = 'radio off' }
        [void]$out.Add([pscustomobject]@{ Kind = $kind; Name = $name; Desc = $desc; State = $st; Speed = [string]$a.LinkSpeed; Raw = ('status {0}, media {1}, .NET {2}' -f $status, $media, $nt) })
    }

    # a connected Wi-Fi / Ethernet adapter that Get-NetAdapter -Physical did not list (some USB and
    # vendor drivers) must still count, or the banner would claim the network is down
    if ($out.Count -gt 0) {
        $listed = @{}
        foreach ($o in $out) { $listed[[string]$o.Name] = $true }
        foreach ($n in @($dotnet.Keys)) {
            $e = $dotnet[$n]
            if (-not $e.Up -or $listed.ContainsKey($n)) { continue }
            $kind = ''
            if ([string]$e.Type -eq 'Wireless80211') { $kind = 'Wi-Fi' } elseif ([string]$e.Type -match 'Ethernet') { $kind = 'Ethernet' }
            if ($kind -eq '' -or [string]$e.Desc -match '(?i)hyper-v|vmware|virtualbox|tap-|bluetooth|wi-fi direct|virtual|loopback|vpn|wireguard|tailscale|zerotier') { continue }
            [void]$out.Add([pscustomobject]@{ Kind = $kind; Name = $n; Desc = [string]$e.Desc; State = 'connected'; Speed = [string]$e.Speed; Raw = ('.NET {0} Up (not in Get-NetAdapter -Physical)' -f $e.Type) })
        }
    }

    if ($out.Count -eq 0) {
        # fallback without the NetAdapter module: .NET only sees enabled adapters
        try {
            foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
                $t = [string]$nic.NetworkInterfaceType
                $kind = ''
                if ($t -eq 'Wireless80211') { $kind = 'Wi-Fi' } elseif ($t -match 'Ethernet') { $kind = 'Ethernet' } elseif ($t -match '(?i)wwan') { $kind = 'Mobile' }
                if ($kind -eq '' -or [string]$nic.Description -match '(?i)virtual|hyper-v|vmware|virtualbox|bluetooth|tap-|wi-fi direct|vpn|wireguard|tailscale|zerotier|loopback|kernel debug') { continue }
                $st = 'not connected'
                if ([string]$nic.OperationalStatus -eq 'Up') { $st = 'connected' }
                elseif ($kind -eq 'Ethernet') { $st = 'unplugged' }
                elseif ($radio -eq 'off') { $st = 'radio off' }
                $sp = ''
                if ($nic.Speed -gt 0) { $sp = ('{0} Mbps' -f [long]($nic.Speed / 1000000)) }
                [void]$out.Add([pscustomobject]@{ Kind = $kind; Name = [string]$nic.Name; Desc = [string]$nic.Description; State = $st; Speed = $sp; Raw = ('.NET {0} {1}' -f $t, $nic.OperationalStatus) })
            }
        } catch { }
    }
    , $out.ToArray()
}


# ============================================================================ access point comparison
# Per access point (SSID + BSSID) the tool keeps what it measured while connected to it: signal,
# link rate, router / internet ping and loss, and speed tests. Saved in Data\ap-stats.json.
# This answers "is the extender worse than the router?" from real use instead of one test.

function Import-NtApStats {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $m = $State.Mon
    $m.ApStats = @{}
    $m.ApLast = $null
    $m.ApSave = Get-Date
    try {
        $f = Get-NtDataFile -State $State -Name 'ap-stats.json'
        if ($f -and (Test-Path -LiteralPath $f)) {
            $o = (Get-Content -Raw -LiteralPath $f) | ConvertFrom-Json
            foreach ($e in @($o | ForEach-Object { $_ })) {
                if ($null -eq $e -or [string]$e.Key -eq '') { continue }
                $h = @{}
                foreach ($p in $e.PSObject.Properties) { $h[$p.Name] = $p.Value }
                $h.Downs = @($e.Downs | Where-Object { $null -ne $_ } | ForEach-Object { [double]$_ })
                $h.Ups = @($e.Ups | Where-Object { $null -ne $_ } | ForEach-Object { [double]$_ })
                $m.ApStats[[string]$e.Key] = $h
            }
        }
    } catch { Write-NtLog -Level Warn -Message ('ap-stats.json: {0}' -f $_.Exception.Message) }
}

function Save-NtApStats {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $m = $State.Mon
    if ($null -eq $m.ApStats) { return }
    try {
        $f = Get-NtDataFile -State $State -Name 'ap-stats.json'
        if ($f) {
            $arr = @($m.ApStats.Values | ForEach-Object { [pscustomobject]$_ })
            $json = ConvertTo-Json -InputObject $arr -Depth 4
            [System.IO.File]::WriteAllText($f, $json)
        }
    } catch { Write-NtLog -Level Warn -Message ('Could not save ap-stats.json: {0}' -f $_.Exception.Message) }
    $m.ApSave = Get-Date
}

function Get-NtApEntry {
    param($State, [string]$Ssid, [string]$Bssid)
    $m = $State.Mon
    if ($null -eq $m.ApStats) { $m.ApStats = @{} }
    $key = ('{0}|{1}' -f $Ssid, $Bssid.ToLower())
    if (-not $m.ApStats.ContainsKey($key)) {
        $m.ApStats[$key] = @{ Key = $key; Ssid = $Ssid; Bssid = $Bssid.ToLower(); Band = ''; Channel = 0; Samples = 0; Seconds = 0
            SigSum = 0.0; RxSum = 0.0; GwOk = 0; GwLost = 0; GwSum = 0.0; NetOk = 0; NetLost = 0; NetSum = 0.0
            First = (Get-Date).ToString('yyyy-MM-dd HH:mm'); Last = ''; Downs = @(); Ups = @() }
    }
    $m.ApStats[$key]
}

# Called after each Wi-Fi sample (about every 5 s).
function Update-NtApStats {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $m = $State.Mon
    if ($null -eq $m.ApStats) { $m.ApStats = @{} }
    $sum = Get-NtWifiSummary $m.Wifi.Info
    if (-not $m.Wifi.Present -or $sum.SSID -eq '' -or $sum.BSSID -eq '') { $m.ApLast = $null; return }
    $now = Get-Date
    $cnt = @{ Gw = $null; Net = $null }
    foreach ($k in 'Gw', 'Net') {
        $ip = [string]$State.ProbeHost
        if ($k -eq 'Gw') { $ip = [string]$State.GwIP }
        if ($ip -ne '' -and $State.Stats.ContainsKey($ip)) {
            $r = $State.Stats[$ip]
            $cnt[$k] = @{ Ip = $ip; Ok = [int]$r.Ok; Lost = [int]$r.Lost; Sum = [double]$r.Sum }
        }
    }
    $e = Get-NtApEntry -State $State -Ssid $sum.SSID -Bssid $sum.BSSID
    $prev = $m.ApLast
    if ($null -ne $prev -and [string]$prev.Key -eq [string]$e.Key) {
        $dt = ($now - [DateTime]$prev.T).TotalSeconds
        if ($dt -gt 0 -and $dt -lt 60) { $e.Seconds = [int]$e.Seconds + [int]$dt }
        foreach ($k in 'Gw', 'Net') {
            $a = $prev[$k]; $b = $cnt[$k]
            if ($null -eq $a -or $null -eq $b -or [string]$a.Ip -ne [string]$b.Ip) { continue }
            $dOk = $b.Ok - $a.Ok; $dLost = $b.Lost - $a.Lost; $dSum = $b.Sum - $a.Sum
            if ($dOk -lt 0 -or $dLost -lt 0 -or $dSum -lt 0) { continue }       # stats were reset (network change)
            $e[$k + 'Ok'] = [int]$e[$k + 'Ok'] + $dOk
            $e[$k + 'Lost'] = [int]$e[$k + 'Lost'] + $dLost
            $e[$k + 'Sum'] = [double]$e[$k + 'Sum'] + $dSum
        }
    }
    if ($sum.Signal -ge 0) {
        $e.Samples = [int]$e.Samples + 1
        $e.SigSum = [double]$e.SigSum + $sum.Signal
        $e.RxSum = [double]$e.RxSum + [double]$sum.Rx
    }
    $e.Band = [string]$sum.Band
    $e.Channel = [int]$sum.Channel
    $e.Last = $now.ToString('yyyy-MM-dd HH:mm')
    $m.ApLast = @{ Key = $e.Key; T = $now; Gw = $cnt.Gw; Net = $cnt.Net }
    if (($now - [DateTime]$m.ApSave).TotalMinutes -ge 5) { Save-NtApStats -State $State }
}

# A finished speed test counts for the access point the PC is connected to.
function Add-NtApSpeed {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Result)
    $sum = Get-NtWifiSummary $State.Mon.Wifi.Info
    if ($sum.SSID -eq '' -or $sum.BSSID -eq '') { return }
    $d = Get-NtResultValue $Result @('Down', 'Mbps')
    $u = Get-NtResultValue $Result @('Up', 'Mbps')
    if ($null -eq $d -or [double]$d -le 0) { return }
    $e = Get-NtApEntry -State $State -Ssid $sum.SSID -Bssid $sum.BSSID
    $e.Downs = @(@($e.Downs) + [Math]::Round([double]$d, 1) | Select-Object -Last 20)
    if ($null -ne $u) { $e.Ups = @(@($e.Ups) + [Math]::Round([double]$u, 1) | Select-Object -Last 20) }
    Save-NtApStats -State $State
}

# Rows for the Wi-Fi tab, best first. Each: @{ Ssid; Bssid; Band; Channel; Minutes; Signal; Rx; GwMs; GwLoss; NetMs; NetLoss; Down; Up; Tests; Current }
function Get-NtApComparison {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $m = $State.Mon
    $out = New-Object System.Collections.ArrayList
    if ($null -eq $m.ApStats) { return , $out.ToArray() }
    $cur = Get-NtWifiSummary $m.Wifi.Info
    foreach ($e in @($m.ApStats.Values)) {
        if ([int]$e.Samples -lt 3) { continue }
        $r = [pscustomobject]@{
            Ssid = [string]$e.Ssid; Bssid = [string]$e.Bssid; Band = [string]$e.Band; Channel = [int]$e.Channel
            Minutes = [int]([int]$e.Seconds / 60); Signal = [double]$e.SigSum / [int]$e.Samples; Rx = [double]$e.RxSum / [int]$e.Samples
            GwMs = -1.0; GwLoss = -1.0; NetMs = -1.0; NetLoss = -1.0; Down = -1.0; Up = -1.0; Tests = @($e.Downs).Count
            Current = ($cur.BSSID -ne '' -and $cur.BSSID.ToLower() -eq [string]$e.Bssid)
        }
        if ([int]$e.GwOk -gt 0) { $r.GwMs = [double]$e.GwSum / [int]$e.GwOk }
        if (([int]$e.GwOk + [int]$e.GwLost) -gt 0) { $r.GwLoss = 100.0 * [int]$e.GwLost / ([int]$e.GwOk + [int]$e.GwLost) }
        if ([int]$e.NetOk -gt 0) { $r.NetMs = [double]$e.NetSum / [int]$e.NetOk }
        if (([int]$e.NetOk + [int]$e.NetLost) -gt 0) { $r.NetLoss = 100.0 * [int]$e.NetLost / ([int]$e.NetOk + [int]$e.NetLost) }
        if (@($e.Downs).Count -gt 0) { $r.Down = (@($e.Downs) | Measure-Object -Average).Average }
        if (@($e.Ups).Count -gt 0) { $r.Up = (@($e.Ups) | Measure-Object -Average).Average }
        [void]$out.Add($r)
    }
    , @($out.ToArray() | Sort-Object @{ Expression = { $_.GwLoss } }, @{ Expression = { -$_.Signal } })
}

function Reset-NtApStats {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $State.Mon.ApStats = @{}
    $State.Mon.ApLast = $null
    Save-NtApStats -State $State
}

# GUI thread, every 2 s: quick .NET view + what the worker found (disabled adapters, radio off).
# Returns $true when the shown link state changed.
function Update-NtLinks {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $m = $State.Mon
    $now = Get-Date
    if ($m.ContainsKey('LinksTick') -and ($now - [DateTime]$m.LinksTick).TotalSeconds -lt 2) { return $false }
    $m.LinksTick = $now
    $radio = ''
    if ($m.ContainsKey('WifiRadio')) { $radio = [string]$m.WifiRadio }
    $quick = New-Object System.Collections.ArrayList
    $ql = Get-NtLinkStatus -Quick -RadioState $radio     # direct assignment (function returns , array)
    foreach ($l in @($ql)) { if ($null -ne $l) { [void]$quick.Add($l) } }
    $fresh = ($m.ContainsKey('LinksFullTime') -and ($now - [DateTime]$m.LinksFullTime).TotalSeconds -lt 60)
    if ($fresh) {
        $names = @{}
        foreach ($l in $quick) { $names[[string]$l.Name] = $l }
        foreach ($f in @($m.LinksFull)) {
            if ($null -eq $f) { continue }
            if (-not $names.ContainsKey([string]$f.Name)) {
                if ([string]$f.State -ne 'connected') { [void]$quick.Add($f) }     # disabled adapters: .NET cannot see them
            } elseif ([string]$names[[string]$f.Name].State -ne 'connected') {
                $names[[string]$f.Name].Kind = $f.Kind                             # better type / reason from Get-NetAdapter
                if ([string]$f.State -ne 'connected') { $names[[string]$f.Name].State = $f.State }
            }
        }
    }
    $before = [string]$m['LinksSig']
    Merge-NtLinkStatus -State $State -Links $quick.ToArray()
    return ([string]$m['LinksSig'] -ne $before)
}

# Alerts when a cable is pulled / plugged in or Wi-Fi is turned off / on.
function Merge-NtLinkStatus {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Links)
    $m = $State.Mon
    $new = @($Links | Where-Object { $null -ne $_ })
    $old = @()
    if ($m.ContainsKey('Links')) { $old = @($m.Links) }
    # adapter list in the Log tab whenever it changes (helps when a link is shown wrongly)
    $sig = (@($new | ForEach-Object { '{0}|{1}|{2}' -f $_.Name, $_.Kind, $_.State }) -join ';')
    if ($sig -ne [string]$m['LinksSig']) {
        $m.LinksSig = $sig
        foreach ($l in $new) { Write-NtLog -Level Info -Message ('Adapter "{0}" = {1}, {2} ({3}; {4})' -f $l.Name, $l.Kind, $l.State, $l.Desc, $l.Raw) }
    }
    if ($old.Count -gt 0) {
        foreach ($l in $new) {
            if ([string]$l.Kind -eq 'Mobile') { continue }
            $prev = @($old | Where-Object { $_.Name -eq $l.Name }) | Select-Object -First 1
            if ($null -eq $prev -or [string]$prev.State -eq [string]$l.State) { continue }
            # only connect / disconnect matters (not "not connected" -> "radio off" refinements)
            if (([string]$prev.State -eq 'connected') -eq ([string]$l.State -eq 'connected')) { continue }
            $txt = ''
            $lvl = 'info'
            switch ([string]$l.State) {
                'unplugged'     { $txt = ('Ethernet cable unplugged ({0})' -f $l.Name); $lvl = 'warn' }
                'radio off'     { $txt = ('Wi-Fi turned off ({0})' -f $l.Name); $lvl = 'warn' }
                'disabled'      { $txt = ('{0} adapter disabled ({1})' -f $l.Kind, $l.Name); $lvl = 'warn' }
                'not connected' { $txt = ('{0} disconnected ({1})' -f $l.Kind, $l.Name); $lvl = 'warn' }
                'connected'     { $txt = ('{0} connected ({1}{2})' -f $l.Kind, $l.Name, $(if ($l.Speed) { ', ' + $l.Speed } else { '' })) }
            }
            if ($txt -ne '') { Add-NtAlert -State $State -Level $lvl -Text $txt }
        }
    }
    $m.Links = $new
    $m.LinksTime = Get-Date
}

# Parses "netsh wlan show networks mode=bssid". Works with English and most localized outputs
# by matching value shapes (MAC addresses, percentages, 802.11 names).
function ConvertFrom-NtNetshNetworks {
    [CmdletBinding()]
    param([string[]]$Lines = @())
    $out = New-Object System.Collections.ArrayList
    $ssid = ''
    $auth = ''
    $cipher = ''
    $cur = $null
    foreach ($line in $Lines) {
        if ($line -match '^SSID\s+\d+\s*:\s*(.*)$') { $ssid = $Matches[1].Trim(); $auth = ''; $cipher = ''; $cur = $null; continue }
        if ($null -eq $cur -and $line -match '^\s+\S.*?:\s*(WPA\S*|WEP|Open|\u00C5pen|Offen|Abierta|Ouvert\S*|.*Personal|.*Enterprise|.*Transition\S*)\s*$') { $auth = $Matches[1].Trim() }
        if ($null -eq $cur -and $line -match '^\s+\S.*?:\s*(CCMP|GCMP\S*|TKIP|WEP|None|Ingen|Aucun\S*|Keine)\s*$') { $cipher = $Matches[1].Trim() }
        if ($line -match '^\s+BSSID\s+\d+\s*:\s*(([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2})') {
            $cur = @{ SSID = $ssid; BSSID = $Matches[1].ToLower(); Signal = 0; Channel = 0; Radio = ''; Auth = $auth; Cipher = $cipher; Band = '' }
            [void]$out.Add($cur)
            continue
        }
        if ($null -eq $cur) { continue }
        if ($line -match ':\s*(\d{1,3})%\s*$') { $cur.Signal = [int]$Matches[1]; continue }
        if ($line -match ':\s*(802\.11\S*)\s*$') { $cur.Radio = $Matches[1]; continue }
        if ($line -match '(?i)(channel|kanal|canal)\s*:\s*(\d{1,3})\s*$') { $cur.Channel = [int]$Matches[2]; continue }
        if ($line -match ':\s*([256](\.\d)?\s*GHz)\s*$') { $cur.Band = $Matches[1]; continue }
    }
    foreach ($n in $out) {
        if ($n.Band -eq '' -and $n.Channel -gt 0) {
            if ($n.Channel -le 14) { $n.Band = '2.4 GHz' } else { $n.Band = '5 GHz' }
        }
        if ($n.SSID -eq '') { $n.SSID = '(hidden)' }
    }
    $out.ToArray() | ForEach-Object { [pscustomobject]$_ }
}

# Normalises the key/value table from Get-NtWifiInfo (English or localized netsh output).
function Get-NtWifiSummary {
    [CmdletBinding()]
    param($Info)
    $r = @{ SSID = ''; BSSID = ''; Signal = -1; Channel = 0; Radio = ''; Rx = 0.0; Tx = 0.0; Auth = ''; Cipher = ''; Band = '' }
    if ($null -eq $Info) { return $r }
    foreach ($k in @($Info.Keys)) {
        $v = [string]$Info[$k]
        $kl = ([string]$k).ToLower()
        if ($kl -eq 'ssid') { $r.SSID = $v }
        elseif ($v -match '^([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}$' -and $kl -match 'bssid') { $r.BSSID = $v }
        elseif ($v -match '^(\d{1,3})%$') { $r.Signal = [int]$Matches[1] }
        elseif ($v -match '^802\.11') { $r.Radio = $v }
        elseif ($kl -match 'channel|kanal|canal') { $r.Channel = ConvertTo-NtInt $v 0 }
        elseif ($kl -match 'receive|mottak|recep|empfang') { $r.Rx = [double](ConvertTo-NtInt ($v -replace '[^\d].*$', '') 0) }
        elseif ($kl -match 'transmit|overf|sende|transm') { $r.Tx = [double](ConvertTo-NtInt ($v -replace '[^\d].*$', '') 0) }
        elseif ($kl -match 'authentication|godkjenning|autentiser|authentifi') { $r.Auth = $v }
        elseif ($v -match '^(CCMP|GCMP\S*|TKIP|WEP|None|Ingen)$' -and ($r.Cipher -eq '' -or $kl -match '^(cipher|chiffer|kryptering)$')) { $r.Cipher = $v }
        elseif ($kl -match 'cipher|chiff|kryptering|cifrado|verschl|akm') { }      # e.g. Windows 11 "AKM and cipher: [ akm = ... ]" - not needed
        elseif ($r.Auth -eq '' -and $v -match '^(WPA\S*|WEP|Open|\u00C5pen|Offen|.*Personal|.*Enterprise)$') { $r.Auth = $v }
        elseif ($v -match '^[256](\.\d)?\s*GHz$') { $r.Band = $v }
    }
    if ($r.Band -eq '' -and $r.Channel -gt 0) { if ($r.Channel -le 14) { $r.Band = '2.4 GHz' } else { $r.Band = '5 GHz' } }
    $r
}

function Merge-NtWifiSample {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Result)
    if ($null -eq $Result -or $null -eq $Result.PSObject.Properties['Info']) { return }
    $w = $State.Mon.Wifi
    if ($null -ne $Result.PSObject.Properties['Links']) {
        # full adapter list (incl. disabled adapters and radio state); Update-NtLinks merges it in
        $State.Mon.LinksFull = @($Result.Links)
        $State.Mon.WifiRadio = [string]$Result.Radio
        $State.Mon.LinksFullTime = Get-Date
    }
    $w.Info = $Result.Info
    $sum = Get-NtWifiSummary $Result.Info
    $w.Present = ($sum.SSID -ne '' -or $sum.Signal -ge 0)
    if ($w.Present) {
        foreach ($pair in @(@($w.Signal, $sum.Signal), @($w.Rx, $sum.Rx), @($w.Tx, $sum.Tx))) {
            [void]$pair[0].Add([double]$pair[1])
            while ($pair[0].Count -gt 720) { $pair[0].RemoveAt(0) }
        }
        if ($w.ContainsKey('LastBssid') -and [string]$w.LastBssid -ne '' -and $sum.BSSID -ne '' -and [string]$w.LastBssid -ne $sum.BSSID) {
            Add-NtAlert -State $State -Level 'info' -Text ('Wi-Fi roamed to another access point ({0})' -f $sum.BSSID)
        }
        $w.LastBssid = $sum.BSSID
        if ($sum.Signal -ge 0 -and $sum.Signal -lt 35 -and -not [bool]$w.WeakAlerted) {
            $w.WeakAlerted = $true
            Add-NtAlert -State $State -Level 'warn' -Text ('Weak Wi-Fi signal: {0}%' -f $sum.Signal)
        } elseif ($sum.Signal -ge 45) { $w.WeakAlerted = $false }
    }
    if ($Result.Scanned) {
        $w.Networks = @($Result.Networks)
        $w.NetTime = Get-Date
    }
    try { Update-NtWifiSecurity -State $State } catch { Write-NtLog -Level Warn -Message ('Wi-Fi security: {0}' -f $_.Exception.Message) }
    try { Update-NtApStats -State $State } catch { Write-NtLog -Level Warn -Message ('Access point stats: {0}' -f $_.Exception.Message) }
    $State.Mon.Ver = [int]$State.Mon.Ver + 1
}

function Start-NtWifiJob {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Runspace, [bool]$Networks = $false)
    Start-NtWorker -Runspace $Runspace -Modules $script:MonModules -Command 'Invoke-NtWifiSample' -Arguments @{ Networks = $Networks }
}

# Adapter error / discard counters and link speed (GUI thread, cheap .NET calls). Every 5 s.
function Update-NtNicStats {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $m = $State.Mon
    $now = Get-Date
    if (($now - $m.NicTick).TotalSeconds -lt 5) { return }
    $m.NicTick = $now
    $nics = @()
    try { $nics = @([System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) } catch { return }
    foreach ($nic in $nics) {
        try {
            if ([string]$nic.NetworkInterfaceType -in 'Loopback', 'Tunnel') { continue }
            $up = ([string]$nic.OperationalStatus -eq 'Up')
            $name = [string]$nic.Name
            if (-not $up -and -not $m.Nics.ContainsKey($name)) { continue }
            $st = $null
            try { $st = $nic.GetIPStatistics() } catch { }
            $cur = @{
                InErr = 0; InDisc = 0; OutErr = 0; OutDisc = 0; RxBytes = [long]0; TxBytes = [long]0
            }
            if ($null -ne $st) {
                try { $cur.InErr = [long]$st.IncomingPacketsWithErrors } catch { }
                try { $cur.InDisc = [long]$st.IncomingPacketsDiscarded } catch { }
                try { $cur.OutErr = [long]$st.OutgoingPacketsWithErrors } catch { }
                try { $cur.OutDisc = [long]$st.OutgoingPacketsDiscarded } catch { }
                try { $cur.RxBytes = [long]$st.BytesReceived } catch { }
                try { $cur.TxBytes = [long]$st.BytesSent } catch { }
            }
            $speed = 0
            try { $speed = [int]([long]$nic.Speed / 1000000) } catch { }
            if (-not $m.Nics.ContainsKey($name)) {
                $m.Nics[$name] = @{ Name = $name; Desc = [string]$nic.Description; Type = [string]$nic.NetworkInterfaceType; Base = $cur; Cur = $cur; Speed = $speed; Up = $up; Changes = 0 }
                continue
            }
            $rec = $m.Nics[$name]
            if ($rec.Up -ne $up) {
                $linkState = 'disconnected'
                if ($up) { $linkState = 'connected' }
                Add-NtAlert -State $State -Level 'warn' -Text ('Adapter {0} {1}' -f $name, $linkState)
                $rec.Up = $up
                $rec.Changes = [int]$rec.Changes + 1
            }
            if ($up -and $speed -gt 0 -and [int]$rec.Speed -gt 0 -and $speed -ne [int]$rec.Speed) {
                Add-NtAlert -State $State -Level 'warn' -Text ('Link speed on {0} changed from {1} to {2} Mbit/s' -f $name, $rec.Speed, $speed)
                $rec.Changes = [int]$rec.Changes + 1
            }
            if ($speed -gt 0) { $rec.Speed = $speed }
            $newErr = ([long]$cur.InErr - [long]$rec.Cur.InErr) + ([long]$cur.OutErr - [long]$rec.Cur.OutErr)
            if ($newErr -gt 50) { Add-NtAlert -State $State -Level 'warn' -Text ('{0}: {1} packet errors in the last 5 s (bad cable or interference?)' -f $name, $newErr) }
            $rec.Cur = $cur
        } catch { }
    }
    $m.Ver = [int]$m.Ver + 1
}

# ============================================================================ path tracing (MTR style)

function New-NtPathState {
    @{
        Target    = ''
        TargetIP  = ''
        Running   = $false
        Hops      = (New-Object System.Collections.ArrayList)
        DestHop   = 0
        MaxTtl    = 30
        Discovery = @()         # pending TTL probe tasks: @{ Ttl; Ping; Task }
        Direct    = @()         # pending direct ping tasks: @{ Hop; Task }
        RoundAt   = [long]-100000
        Round     = 0
        Started   = [DateTime]::MinValue
        Error     = ''
    }
}

function New-NtHopRecord {
    param([int]$Ttl)
    @{
        Ttl = $Ttl; IP = ''; Name = ''; NameTask = $null; Ping = (New-Object System.Net.NetworkInformation.Ping)
        Sent = 0; Ok = 0; Lost = 0; Last = -1; Sum = [long]0; Best = -1; Worst = 0; JitSum = 0.0; JitN = 0; Prev = -1
        Hist = (New-Object System.Collections.ArrayList)
    }
}

function Start-NtPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [string]$Target)
    Stop-NtPath -State $State
    $p = New-NtPathState
    $State.Mon.Path = $p
    $p.Target = $Target.Trim()
    try {
        $ip = $null
        $tmp = $null
        if ([System.Net.IPAddress]::TryParse($p.Target, [ref]$tmp)) { $ip = $tmp }
        else {
            foreach ($a in [System.Net.Dns]::GetHostAddresses($p.Target)) {
                if ([string]$a.AddressFamily -eq 'InterNetwork') { $ip = $a; break }
            }
        }
        if ($null -eq $ip) { throw 'no IPv4 address' }
        $p.TargetIP = $ip.ToString()
    } catch {
        $p.Error = ('Could not resolve {0}: {1}' -f $p.Target, $_.Exception.Message)
        return
    }
    $p.Running = $true
    $p.Started = Get-Date
    Write-NtLog -Message ('Path trace started to {0} ({1})' -f $p.Target, $p.TargetIP)
}

function Stop-NtPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $p = $State.Mon.Path
    if ($null -eq $p) { return }
    $p.Running = $false
}

function Send-NtPathDiscovery {
    param($Path)
    $max = $Path.MaxTtl
    if ($Path.DestHop -gt 0) { $max = [Math]::Min($Path.MaxTtl, $Path.DestHop + 1) }
    $buf = New-Object 'byte[]' 32
    $list = New-Object System.Collections.ArrayList
    for ($ttl = 1; $ttl -le $max; $ttl++) {
        $pg = New-Object System.Net.NetworkInformation.Ping
        $opt = New-Object System.Net.NetworkInformation.PingOptions($ttl, $true)
        try {
            [void]$list.Add(@{ Ttl = $ttl; Ping = $pg; Task = $pg.SendPingAsync($Path.TargetIP, 2500, $buf, $opt) })
        } catch { $pg.Dispose() }
    }
    $Path.Discovery = $list.ToArray()
}

function Receive-NtPathDiscovery {
    param($Path)
    $dest = 0
    foreach ($d in $Path.Discovery) {
        $t = $d.Task
        $addr = ''
        $st = ''
        try {
            if ([string]$t.Status -eq 'RanToCompletion') {
                $st = [string]$t.Result.Status
                if ($null -ne $t.Result.Address) { $addr = $t.Result.Address.ToString() }
            }
        } catch { }
        while ($Path.Hops.Count -lt $d.Ttl) { [void]$Path.Hops.Add((New-NtHopRecord ($Path.Hops.Count + 1))) }
        $hop = $Path.Hops[$d.Ttl - 1]
        if ($addr -ne '' -and $addr -ne '0.0.0.0' -and ($st -eq 'TtlExpired' -or $st -eq 'Success')) {
            if ($hop.IP -ne $addr) {
                $hop.IP = $addr
                $hop.Name = ''
                $hop.NameTask = $null
                try { $hop.NameTask = [System.Net.Dns]::GetHostEntryAsync($addr) } catch { }
            }
        }
        if ($st -eq 'Success' -and ($dest -eq 0 -or $d.Ttl -lt $dest)) { $dest = $d.Ttl }
        try { $d.Ping.Dispose() } catch { }
    }
    if ($dest -gt 0) {
        $Path.DestHop = $dest
        while ($Path.Hops.Count -gt $dest) { $Path.Hops.RemoveAt($Path.Hops.Count - 1) }
    }
    $Path.Discovery = @()
}

# GUI timer: one round per second (direct pings to every known hop), re-discovery every 15 rounds.
function Update-NtPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $p = $State.Mon.Path
    if ($null -eq $p) { return $false }
    $now = [long]$State.Clock.ElapsedMilliseconds
    $changed = $false

    # reverse DNS names arriving
    foreach ($h in $p.Hops) {
        if ($null -ne $h.NameTask -and $h.NameTask.IsCompleted) {
            try { if ([string]$h.NameTask.Status -eq 'RanToCompletion') { $h.Name = [string]$h.NameTask.Result.HostName } } catch { }
            $h.NameTask = $null
            $changed = $true
        }
    }

    # discovery results
    if (@($p.Discovery).Count -gt 0) {
        $done = $true
        foreach ($d in $p.Discovery) { if (-not $d.Task.IsCompleted) { $done = $false; break } }
        if ($done) { Receive-NtPathDiscovery $p; $changed = $true }
    }

    # direct ping results
    if (@($p.Direct).Count -gt 0) {
        $done = $true
        foreach ($d in $p.Direct) { if (-not $d.Task.IsCompleted) { $done = $false; break } }
        if (-not $done -and ($now - $p.RoundAt) -lt 3000) { return $changed }
        foreach ($d in $p.Direct) {
            $h = $d.Hop
            $h.Sent = [int]$h.Sent + 1
            $rtt = -1
            try {
                if ($d.Task.IsCompleted -and [string]$d.Task.Status -eq 'RanToCompletion' -and [string]$d.Task.Result.Status -eq 'Success') { $rtt = [int]$d.Task.Result.RoundtripTime }
            } catch { }
            if ($rtt -ge 0) {
                $h.Ok = [int]$h.Ok + 1
                $h.Sum = [long]$h.Sum + $rtt
                $h.Last = $rtt
                if ([int]$h.Best -lt 0 -or $rtt -lt [int]$h.Best) { $h.Best = $rtt }
                if ($rtt -gt [int]$h.Worst) { $h.Worst = $rtt }
                if ([int]$h.Prev -ge 0) { $h.JitSum = [double]$h.JitSum + [Math]::Abs($rtt - [int]$h.Prev); $h.JitN = [int]$h.JitN + 1 }
                $h.Prev = $rtt
            } else {
                $h.Lost = [int]$h.Lost + 1
                $h.Last = -1
            }
            [void]$h.Hist.Add($rtt)
            while ($h.Hist.Count -gt 60) { $h.Hist.RemoveAt(0) }
        }
        $p.Direct = @()
        $changed = $true
    }

    if (-not $p.Running) { return $changed }
    if (($now - $p.RoundAt) -lt 1000) { return $changed }

    # new round
    $p.RoundAt = $now
    $p.Round = [int]$p.Round + 1
    if (@($p.Discovery).Count -eq 0 -and ($p.Round -eq 1 -or ($p.Round % 15) -eq 0 -or $p.Hops.Count -eq 0)) {
        Send-NtPathDiscovery $p
    }
    $buf = New-Object 'byte[]' 32
    $list = New-Object System.Collections.ArrayList
    foreach ($h in $p.Hops) {
        if ($h.IP -eq '') { continue }
        try { [void]$list.Add(@{ Hop = $h; Task = $h.Ping.SendPingAsync($h.IP, 2000, $buf) }) } catch { }
    }
    $p.Direct = $list.ToArray()
    $changed
}

function Test-NtPrivateIP {
    param([string]$IP)
    $IP -match '^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.|169\.254\.)'
}

# Plain-language reading of the path.
function Get-NtPathVerdict {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $p = $State.Mon.Path
    if ($null -eq $p -or $p.Hops.Count -eq 0) { return 'Press Start to trace the path to the target.' }
    $hops = @($p.Hops | Where-Object { $_.IP -ne '' -and [int]$_.Sent -ge 5 })
    if ($hops.Count -eq 0) { return 'Collecting samples...' }
    $last = $hops[$hops.Count - 1]
    $lossOf = { param($h) if ([int]$h.Sent -gt 0) { 100.0 * [int]$h.Lost / [int]$h.Sent } else { 0.0 } }
    $finalLoss = & $lossOf $last
    $msg = ''
    if ($finalLoss -lt 2) {
        $msg = ('No real loss to the destination ({0:N1} %).' -f $finalLoss)
        $mid = @($hops | Where-Object { (& $lossOf $_) -ge 10 })
        if ($mid.Count -gt 0) { $msg += ' Loss shown on middle hops only is routers rate-limiting ping replies, which is harmless.' }
    } else {
        $start = $null
        for ($i = 0; $i -lt $hops.Count; $i++) {
            $all = $true
            for ($j = $i; $j -lt $hops.Count; $j++) { if ((& $lossOf $hops[$j]) -lt 2) { $all = $false; break } }
            if ($all) { $start = $hops[$i]; break }
        }
        if ($null -eq $start) { $start = $last }
        $where = 'your ISP or beyond'
        if ($start.IP -eq [string]$State.GwIP -or [int]$start.Ttl -eq 1) { $where = 'your own router / local network (Wi-Fi or cable)' }
        elseif (Test-NtPrivateIP $start.IP) { $where = 'the ISP access network (modem / CGNAT)' }
        $msg = ('{0:N1} % loss to the destination. It begins at hop {1} ({2}): {3}.' -f $finalLoss, $start.Ttl, $start.IP, $where)
    }
    # biggest latency jump
    $jump = 0; $jumpAt = $null; $prevAvg = 0.0
    foreach ($h in $hops) {
        if ([int]$h.Ok -eq 0) { continue }
        $avg = [double]$h.Sum / [int]$h.Ok
        if (($avg - $prevAvg) -gt $jump) { $jump = $avg - $prevAvg; $jumpAt = $h }
        $prevAvg = $avg
    }
    if ($null -ne $jumpAt -and $jump -ge 25) { $msg += (' Biggest latency step: +{0:N0} ms at hop {1}.' -f $jump, $jumpAt.Ttl) }
    $msg
}

# ============================================================================ speed history

function Get-NtResultValue {
    param($Obj, [string[]]$Path)
    $cur = $Obj
    foreach ($k in $Path) {
        if ($null -eq $cur) { return $null }
        $cur = Get-NtProp $cur $k $null
    }
    $cur
}

function Add-NtSpeedHistory {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Result, [string]$Trigger = 'Manual')
    if ($null -eq $Result) { return }
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $num = {
        param($v, $fmt)
        if ($null -eq $v) { return '' }
        try { ([double]$v).ToString($fmt, $inv) } catch { '' }
    }
    $row = [pscustomobject]@{
        Time          = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        Trigger       = $Trigger
        DownMbps      = (& $num (Get-NtResultValue $Result @('Down', 'Mbps')) 'F1')
        UpMbps        = (& $num (Get-NtResultValue $Result @('Up', 'Mbps')) 'F1')
        IdleMs        = (& $num (Get-NtResultValue $Result @('Idle', 'Avg')) 'F1')
        JitterMs      = (& $num (Get-NtResultValue $Result @('Idle', 'Jitter')) 'F1')
        LossInternet  = (& $num (Get-NtResultValue $Result @('Loss', 'Internet', 'LossPct')) 'F2')
        LossGateway   = (& $num (Get-NtResultValue $Result @('Loss', 'Gateway', 'LossPct')) 'F2')
        Bufferbloat   = [string](Get-NtResultValue $Result @('Bloat', 'Grade'))
        DownServer    = [string](Get-NtResultValue $Result @('Down', 'Server'))
        UpServer      = [string](Get-NtResultValue $Result @('Up', 'Server'))
    }
    try {
        $f = Get-NtDataFile -State $State -Name 'speed-history.csv'
        if ($f) {
            $exists = Test-Path -LiteralPath $f
            $csv = @($row | ConvertTo-Csv -NoTypeInformation)
            if ($exists) { $csv = @($csv | Select-Object -Skip 1) }
            [System.IO.File]::AppendAllText($f, (($csv -join [Environment]::NewLine) + [Environment]::NewLine))
        }
    } catch {
        Write-NtLog -Level Error -Message ('Could not save speed history: {0}' -f $_.Exception.Message)
    }
    $State.Mon.SpeedHist = @(@($State.Mon.SpeedHist) + $row | Select-Object -Last 60)
    $State.Mon.Ver = [int]$State.Mon.Ver + 1
    Write-NtLog -Message ('Speed test saved ({0}): down {1} Mbps, up {2} Mbps, loss {3} %' -f $Trigger, $row.DownMbps, $row.UpMbps, $row.LossInternet)
}

function Import-NtSpeedHistory {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    try {
        $f = Get-NtDataFile -State $State -Name 'speed-history.csv'
        if ($f -and (Test-Path -LiteralPath $f)) {
            $State.Mon.SpeedHist = @(Import-Csv -LiteralPath $f | Select-Object -Last 60)
        }
    } catch { }
}



# ============================================================================ network checks (results from NetTool.Checks)

# Stores one check result (Key, Name, Status, Value, Detail) and raises an alert when it turns
# warn/bad, or a note when it recovers.
function Set-NtCheck {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Check)
    $m = $State.Mon
    $c = $Check
    $key = [string]$c.Key
    $prev = $null
    if ($m.Checks.Contains($key)) { $prev = $m.Checks[$key] }
    $isProblem = ([string]$c.Status -eq 'warn' -or [string]$c.Status -eq 'bad')
    $wasProblem = ($null -ne $prev -and ([string]$prev.Status -eq 'warn' -or [string]$prev.Status -eq 'bad'))
    if ($isProblem -and ($null -eq $prev -or [string]$prev.Status -ne [string]$c.Status)) {
        Add-NtAlert -State $State -Level ([string]$c.Status) -Text ('{0}: {1} - {2}' -f $c.Name, $c.Value, $c.Detail)
    } elseif ($wasProblem -and -not $isProblem -and [string]$c.Status -eq 'ok') {
        Add-NtAlert -State $State -Level 'info' -Text ('{0}: back to normal' -f $c.Name)
    }
    $m.Checks[$key] = $c
    $m.Ver = [int]$m.Ver + 1
}

function New-NtCheckItem {
    param([string]$Key, [string]$Name, [string]$Status, [string]$Value, [string]$Detail)
    [pscustomobject]@{ Key = $Key; Name = $Name; Status = $Status; Value = $Value; Detail = $Detail }
}


# ============================================================================ IoT / smart-home check
# Smart plugs, cameras, TVs, speakers and similar gadgets rarely get security updates. On the same
# network as PCs and phones, a hacked one can see and attack them. This lists them with what makes
# each one risky, and recommends the guest / IoT network.

$script:IotVendorRx = '(?i)espressif|tuya|shelly|allterco|itead|sonoff|xiaomi|yeelight|lumi united|signify|philips lighting|nest labs|ring llc|wyze|hikvision|dahua|reolink|ezviz|amcrest|foscam|ubiquiti.*camera|arlo|eufy|anker|meross|broadlink|lifx|nanoleaf|ikea|tp-link.*(kasa|tapo)|roku|vizio|tcl|hisense|sonos|ecobee|tado|netatmo|withings|irobot|ecovacs|roborock|dreame|wiz connected|govee|switchbot|aqara|hue'
$script:IotTypeRx = '(?i)chromecast|google tv|android tv|fire tv|apple tv|homepod|media player|\btv\b|smart-home|smart plug|homekit|matter|esphome|camera|hue|sonos|speaker|echo|alexa|thread|light|plug|relay|vacuum|thermostat'
$script:IotRiskPorts = @{ 23 = 'Telnet open (often default passwords)'; 21 = 'FTP open'; 554 = 'camera stream (RTSP) open'; 1883 = 'unencrypted MQTT'; 8080 = 'web admin over plain HTTP'; 80 = 'web admin over plain HTTP'; 5555 = 'Android debug (ADB) open' }

function Update-NtIotCheck {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $m = $State.Mon
    $ver = '{0}|{1}' -f $State.IntelVer, $State.ScanNo
    if ([string]$m['IotVer'] -eq $ver) { return }
    $m.IotVer = $ver
    $fwd = @{}
    try { foreach ($pm in @($State.IntelPortMaps.Maps)) { if ($null -ne $pm -and [string]$pm.Client -ne '') { $fwd[[string]$pm.Client] = ('{0} {1}' -f $pm.Protocol, $pm.External) } } } catch { }
    $rows = New-Object System.Collections.ArrayList
    foreach ($s in @($State.Topology.Subnets)) {
        foreach ($d in (@($s.Hosts) + $s.Hub)) {
            if ($null -eq $d -or [string]$d.Role -in 'This PC', 'Gateway' -or [string]$d.IP -eq '') { continue }
            $intel = Get-NtHostIntel -State $State -Device $d
            $why = ''
            if ([string]$intel.Vendor -match $script:IotVendorRx) { $why = 'maker ' + $intel.Vendor }
            elseif ([string]$intel.Type -match $script:IotTypeRx -and [string]$intel.Type -notmatch '(?i)game console|router|printer') { $why = [string]$intel.Type }
            elseif ([string]$intel.MdnsServices -match '(?i)HomeKit|Matter|ESPHome|Shelly|Hue|Cast|Sonos|Fire TV|Thread') { $why = 'announces ' + $intel.MdnsServices }
            if ($why -eq '') { continue }
            $risks = New-Object System.Collections.ArrayList
            foreach ($p in @($intel.Ports)) { if ($script:IotRiskPorts.ContainsKey([int]$p)) { [void]$risks.Add([string]$script:IotRiskPorts[[int]$p]) } }
            if ($fwd.ContainsKey([string]$d.IP)) { [void]$risks.Insert(0, ('OPENED A PORT TO THE INTERNET via UPnP ({0})' -f $fwd[[string]$d.IP])) }
            $name = Get-NtDeviceLabel -State $State -Device $d
            if ($name -eq '') { $name = [string](Get-NtDisplayName -State $State -Device $d -NoLabel).Name }
            if ($name -eq '') { $name = [string]$d.IP }
            $level = 'ok'
            if ($risks.Count -gt 0) { $level = 'warn' }
            if ($fwd.ContainsKey([string]$d.IP) -or @($intel.Ports) -contains 23) { $level = 'bad' }
            [void]$rows.Add([pscustomobject]@{ Name = $name; IP = [string]$d.IP; Kind = [string]$intel.Type; Why = $why; Risks = ($risks.ToArray() -join '; '); Level = $level })
        }
    }
    $m.Iot = @($rows.ToArray() | Sort-Object @{ Expression = { @{ bad = 0; warn = 1; ok = 2 }[$_.Level] } }, IP)
    $n = $rows.Count
    $risky = @($rows | Where-Object { $_.Level -ne 'ok' }).Count
    $status = 'ok'; $value = 'none found'; $detail = 'No smart-home / IoT gadgets recognised on this network.'
    if ($n -gt 0) {
        $status = 'info'
        $value = ('{0} device(s)' -f $n)
        $detail = 'Smart-home gadgets share the network with your PCs and phones; put them on the router''s guest / IoT network if it has one.'
        if ($risky -gt 0) {
            $status = 'warn'
            if (@($rows | Where-Object { $_.Level -eq 'bad' }).Count -gt 0) { $status = 'bad' }
            $detail = ('{0} of them expose risky services (see IOT DEVICES below). Update their firmware, turn off what you do not use, and move them to a guest / IoT network.' -f $risky)
        }
    }
    Set-NtCheck -State $State -Check (New-NtCheckItem 'iot' 'IoT / smart-home devices' $status $value $detail)
}

# ============================================================================ ARP poisoning

# One MAC address answering for several IPs. When one of those IPs is the router, someone is very
# likely impersonating it (man in the middle). Runs after every scan.
function Update-NtArpPoisonCheck {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $byMac = @{}
    foreach ($s in @($State.Topology.Subnets)) {
        foreach ($d in (@($s.Hosts) + $s.Hub)) {
            if ([string]$d.Role -eq 'This PC') { continue }
            $mac = ([string]$d.Mac).ToUpper().Replace(':', '-')
            if ($mac -notmatch '^([0-9A-F]{2}-){5}[0-9A-F]{2}$') { continue }
            if ($mac -eq 'FF-FF-FF-FF-FF-FF' -or $mac -eq '00-00-00-00-00-00') { continue }
            if (([Convert]::ToInt32($mac.Substring(0, 2), 16) -band 1) -eq 1) { continue }      # multicast
            if (-not $byMac.ContainsKey($mac)) { $byMac[$mac] = New-Object System.Collections.ArrayList }
            if (-not $byMac[$mac].Contains([string]$d.IP)) { [void]$byMac[$mac].Add([string]$d.IP) }
        }
    }
    $gw = [string]$State.GwIP
    $shared = @($byMac.Keys | Where-Object { $byMac[$_].Count -gt 1 })
    if ($shared.Count -eq 0) {
        Set-NtCheck -State $State -Check (New-NtCheckItem 'arppoison' 'ARP poisoning' 'ok' 'none' 'Every MAC address answers for one IP only')
        return
    }
    $gwHit = @($shared | Where-Object { $byMac[$_].Contains($gw) })
    $parts = @($shared | ForEach-Object { '{0} -> {1}' -f $_, (@($byMac[$_]) -join ', ') })
    if ($gwHit.Count -gt 0) {
        $others = @($byMac[$gwHit[0]] | Where-Object { $_ -ne $gw })
        Set-NtCheck -State $State -Check (New-NtCheckItem 'arppoison' 'ARP poisoning' 'bad' 'ROUTER IMPERSONATED' ('The router {0} has the same MAC address as {1}: that device is probably intercepting your traffic (ARP spoofing). Unplug/identify it. {2}' -f $gw, ($others -join ', '), ($parts -join '; ')))
    } else {
        Set-NtCheck -State $State -Check (New-NtCheckItem 'arppoison' 'ARP poisoning' 'warn' ('{0} shared MAC(s)' -f $shared.Count) ('One MAC answers for several IPs: {0}. Can be ARP poisoning, but also a Wi-Fi extender in bridge mode or a VM host.' -f ($parts -join '; ')))
    }
}

# ============================================================================ Wi-Fi security

# Rank: 0 open, 1 WEP, 2 WPA/TKIP, 3 WPA2-AES, 4 WPA3/Enterprise, -1 unknown.
function Get-NtWifiSecRating {
    [CmdletBinding()]
    param([string]$Auth, [string]$Cipher = '')
    $a = [string]$Auth
    $c = [string]$Cipher
    $rank = -1; $label = 'unknown'
    if ($a -match '(?i)WPA3|SAE|OWE') { $rank = 4; $label = 'WPA3' }
    elseif ($a -match '(?i)Enterprise|802\.1X') { $rank = 4; $label = 'WPA2-Enterprise' }
    elseif ($a -match '(?i)WPA2') { $rank = 3; $label = 'WPA2' }
    elseif ($a -match '(?i)^WPA') { $rank = 2; $label = 'WPA (old)' }
    elseif ($a -match '(?i)WEP' -or $c -match '(?i)^WEP') { $rank = 1; $label = 'WEP' }
    elseif ($a -match '(?i)Open|\u00C5pen|Offen|Abierta|Ouvert') { $rank = 0; $label = 'OPEN' }
    if ($rank -ge 2 -and $c -match '(?i)TKIP') { $rank = 2; $label = $label + ' with TKIP' }
    if ($c -ne '' -and $rank -ge 3) { $label = '{0} ({1})' -f $label, $c }
    @{ Rank = $rank; Label = $label }
}

function Import-NtKnownAps {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $State.Mon.KnownAps = @{}
    try {
        $f = Get-NtDataFile -State $State -Name 'wifi-aps.json'
        if ($f -and (Test-Path -LiteralPath $f)) {
            $o = (Get-Content -Raw -LiteralPath $f) | ConvertFrom-Json
            foreach ($p in $o.PSObject.Properties) {
                $list = New-Object System.Collections.ArrayList
                foreach ($b in @($p.Value | ForEach-Object { $_ })) { [void]$list.Add(([string]$b).ToLower()) }
                $State.Mon.KnownAps[$p.Name] = $list
            }
        }
    } catch { Write-NtLog -Level Warn -Message ('wifi-aps.json: {0}' -f $_.Exception.Message) }
}

function Save-NtKnownAps {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    try {
        $f = Get-NtDataFile -State $State -Name 'wifi-aps.json'
        if (-not $f) { return }
        $h = [ordered]@{}
        foreach ($k in @($State.Mon.KnownAps.Keys | Sort-Object)) { $h[$k] = @($State.Mon.KnownAps[$k]) }
        [System.IO.File]::WriteAllText($f, ([pscustomobject]$h | ConvertTo-Json -Depth 3))
    } catch { Write-NtLog -Level Warn -Message ('Could not save wifi-aps.json: {0}' -f $_.Exception.Message) }
}

# Accept every access point currently broadcasting your network name (e.g. after adding a mesh node).
function Set-NtTrustCurrentAps {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $sum = Get-NtWifiSummary $State.Mon.Wifi.Info
    if ($sum.SSID -eq '') { return 0 }
    if (-not $State.Mon.KnownAps.ContainsKey($sum.SSID)) { $State.Mon.KnownAps[$sum.SSID] = New-Object System.Collections.ArrayList }
    $list = $State.Mon.KnownAps[$sum.SSID]
    $n = 0
    $all = @(@($State.Mon.Wifi.Networks | Where-Object { [string]$_.SSID -eq $sum.SSID } | ForEach-Object { ([string]$_.BSSID).ToLower() }) + $sum.BSSID.ToLower())
    foreach ($b in $all) { if ($b -ne '' -and -not $list.Contains($b)) { [void]$list.Add($b); $n++ } }
    Save-NtKnownAps -State $State
    Update-NtWifiSecurity -State $State
    Write-NtLog -Message ('Trusted {0} more access point(s) for "{1}"' -f $n, $sum.SSID)
    $n
}

# Encryption of your own network, evil twins (unknown access points with your network name, or
# weaker security than yours), and weak networks nearby.
function Update-NtWifiSecurity {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $m = $State.Mon
    $w = $m.Wifi
    if ($null -eq $m.KnownAps) { $m.KnownAps = @{} }
    $sum = Get-NtWifiSummary $w.Info
    if (-not $w.Present -or $sum.SSID -eq '') { return }

    $own = Get-NtWifiSecRating -Auth $sum.Auth -Cipher $sum.Cipher
    $st = 'unknown'; $detail = ('Could not read the security type of "{0}"' -f $sum.SSID)
    switch ([int]$own.Rank) {
        0 { $st = 'bad'; $detail = 'Your Wi-Fi has no password/encryption: anyone nearby can join and read unencrypted traffic. Turn on WPA2 or WPA3 in the router.' }
        1 { $st = 'bad'; $detail = 'WEP can be cracked in minutes. Switch the router to WPA2-AES or WPA3.' }
        2 { $st = 'warn'; $detail = 'WPA/TKIP is outdated and weak. Switch the router to WPA2-AES (CCMP) or WPA3.' }
        3 { $st = 'ok'; $detail = 'WPA2 with AES is fine. WPA3 is stronger if all your devices support it.' }
        4 { $st = 'ok'; $detail = 'Strong encryption.' }
    }
    Set-NtCheck -State $State -Check (New-NtCheckItem 'wifisec' 'Wi-Fi encryption' $st ('"{0}": {1}' -f $sum.SSID, $own.Label) $detail)

    if ($w.NetTime -le [DateTime]::MinValue) { return }        # no nearby scan yet
    $same = @($w.Networks | Where-Object { [string]$_.SSID -eq $sum.SSID })
    if (-not $m.KnownAps.ContainsKey($sum.SSID)) {
        # first sighting: learn the access points that are there now
        $list = New-Object System.Collections.ArrayList
        foreach ($n in $same) { [void]$list.Add(([string]$n.BSSID).ToLower()) }
        if ($sum.BSSID -ne '' -and -not $list.Contains($sum.BSSID.ToLower())) { [void]$list.Add($sum.BSSID.ToLower()) }
        $m.KnownAps[$sum.SSID] = $list
        Save-NtKnownAps -State $State
        Write-NtLog -Message ('Learned {0} access point(s) for "{1}"' -f $list.Count, $sum.SSID)
    }
    $known = $m.KnownAps[$sum.SSID]
    $unknown = @($same | Where-Object { -not $known.Contains(([string]$_.BSSID).ToLower()) })
    if ($unknown.Count -eq 0) {
        Set-NtCheck -State $State -Check (New-NtCheckItem 'eviltwin' 'Evil twin' 'ok' 'none' ('{0} access point(s) broadcast "{1}", all known' -f [Math]::Max($same.Count, 1), $sum.SSID))
    } else {
        $weaker = @($unknown | Where-Object { $r = Get-NtWifiSecRating -Auth ([string]$_.Auth) -Cipher ([string]$_.Cipher); $r.Rank -ge 0 -and $own.Rank -ge 0 -and $r.Rank -lt $own.Rank })
        $desc = @($unknown | ForEach-Object { '{0} ch {1} {2}% {3}' -f $_.BSSID, $_.Channel, $_.Signal, (Get-NtWifiSecRating -Auth ([string]$_.Auth) -Cipher ([string]$_.Cipher)).Label }) -join '; '
        if ($weaker.Count -gt 0) {
            Set-NtCheck -State $State -Check (New-NtCheckItem 'eviltwin' 'Evil twin' 'bad' 'WEAKER COPY' ('An access point uses your network name with weaker security - a classic fake hotspot to capture passwords: {0}. Do not connect to it.' -f $desc))
        } else {
            Set-NtCheck -State $State -Check (New-NtCheckItem 'eviltwin' 'Evil twin' 'warn' ('{0} unknown AP(s)' -f $unknown.Count) ('New access point(s) broadcasting "{0}": {1}. If you added a mesh node/extender, press "Trust current access points" on the Wi-Fi tab.' -f $sum.SSID, $desc))
        }
    }
    $weak = @($w.Networks | Where-Object { [string]$_.SSID -ne $sum.SSID -and (Get-NtWifiSecRating -Auth ([string]$_.Auth) -Cipher ([string]$_.Cipher)).Rank -in 0, 1 })
    if ($weak.Count -gt 0) {
        $names = @($weak | ForEach-Object { [string]$_.SSID } | Select-Object -Unique | Select-Object -First 8) -join ', '
        Set-NtCheck -State $State -Check (New-NtCheckItem 'weaknear' 'Open / WEP networks nearby' 'info' ([string]$weak.Count) ('Avoid joining these: ' + $names))
    } else {
        Set-NtCheck -State $State -Check (New-NtCheckItem 'weaknear' 'Open / WEP networks nearby' 'ok' 'none' 'All nearby networks use WPA2 or better')
    }
}

function Merge-NtChecksResult {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Result)
    if ($null -eq $Result -or $null -eq $Result.PSObject.Properties['Items']) { return }
    $m = $State.Mon
    foreach ($c in @($Result.Items)) { Set-NtCheck -State $State -Check $c }
    # router WAN restarts: uptime went backwards
    $raw = $Result.Router
    if ($null -ne $raw -and [int]$raw.Uptime -ge 0) {
        if ([int]$m.RouterUptime -ge 0 -and ([int]$raw.Uptime + 120) -lt [int]$m.RouterUptime) {
            Add-NtAlert -State $State -Level 'warn' -Text ('Router WAN connection restarted about {0} ago (uptime reset)' -f (Format-NtDuration ([int]$raw.Uptime)))
            $ev = [pscustomobject]@{ Scope = 'Router'; Start = (Get-Date).AddSeconds(-[int]$raw.Uptime); End = (Get-Date).AddSeconds(-[int]$raw.Uptime); Seconds = 0 }
            [void]$m.Events.Insert(0, $ev)
        }
        $m.RouterUptime = [int]$raw.Uptime
    }
    # the adapter's DHCP server changed
    $ds = (@($Result.DhcpServers) -join ', ')
    if ($ds -ne '') {
        if ([string]$m.LastDhcp -ne '' -and $ds -ne [string]$m.LastDhcp) {
            Add-NtAlert -State $State -Level 'warn' -Text ('DHCP server changed from {0} to {1}' -f $m.LastDhcp, $ds)
        }
        $m.LastDhcp = $ds
    }
    # rogue DHCP server / duplicate IP from the checks: alert once per finding
    if ($null -eq $m.ChecksTold) { $m.ChecksTold = @{} }
    foreach ($c in @($Result.Items)) {
        $ck = [string]$c.Key
        if ($ck -ne 'dhcp' -and $ck -ne 'dupip') { continue }
        $st = [string]$c.Status
        if ($st -ne 'bad' -and $st -ne 'warn') { $m.ChecksTold.Remove($ck); continue }
        $sig = $st + '|' + [string]$c.Value
        if ([string]$m.ChecksTold[$ck] -eq $sig) { continue }
        $m.ChecksTold[$ck] = $sig
        if ($ck -eq 'dhcp') { Add-NtAlert -State $State -Level $(if ($st -eq 'bad') { 'bad' } else { 'warn' }) -Text ('Rogue DHCP server? ' + [string]$c.Detail) }
        else { Add-NtAlert -State $State -Level 'bad' -Text ('IP address conflict reported by Windows: ' + [string]$c.Detail) }
    }
    $m.ChecksTime = Get-Date
    $m.Ver = [int]$m.Ver + 1
}

# ============================================================================ settings (Data\settings.json)

function Get-NtSettings {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $h = @{ SubscribedDown = 0.0; SubscribedUp = 0.0 }
    try {
        $f = Get-NtDataFile -State $State -Name 'settings.json'
        if ($f -and (Test-Path -LiteralPath $f)) {
            $o = (Get-Content -Raw -LiteralPath $f) | ConvertFrom-Json
            foreach ($p in $o.PSObject.Properties) { $h[$p.Name] = $p.Value }
        }
    } catch { }
    $h
}

function Save-NtSettings {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [hashtable]$Settings)
    try {
        $f = Get-NtDataFile -State $State -Name 'settings.json'
        if ($f) { [System.IO.File]::WriteAllText($f, ([pscustomobject]$Settings | ConvertTo-Json -Depth 3)) }
    } catch { Write-NtLog -Level Error -Message ('settings.json: {0}' -f $_.Exception.Message) }
}

# Outage events from Data\outages.csv (plus ones still open) since a given time.
function Get-NtOutagesSince {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [DateTime]$Since)
    $out = New-Object System.Collections.ArrayList
    $inv = [Globalization.CultureInfo]::InvariantCulture
    try {
        $f = Get-NtDataFile -State $State -Name 'outages.csv'
        if ($f -and (Test-Path -LiteralPath $f)) {
            foreach ($r in @(Import-Csv -LiteralPath $f)) {
                $st = [DateTime]::MinValue
                if (-not [DateTime]::TryParseExact([string]$r.Start, 'yyyy-MM-dd HH:mm:ss', $inv, [Globalization.DateTimeStyles]::None, [ref]$st)) { continue }
                if ($st -lt $Since) { continue }
                [void]$out.Add([pscustomobject]@{ Scope = [string]$r.Scope; Start = $st; Seconds = (ConvertTo-NtInt $r.Seconds 0); Open = $false })
            }
        }
    } catch { }
    foreach ($e in @($State.Mon.Open.Values)) {
        [void]$out.Add([pscustomobject]@{ Scope = [string]$e.Scope; Start = [DateTime]$e.Start; Seconds = [int]((Get-Date) - [DateTime]$e.Start).TotalSeconds; Open = $true })
    }
    @($out.ToArray() | Sort-Object -Property Start -Descending)
}

# Speed tests from Data\speed-history.csv since a given time.
function Get-NtSpeedTestsSince {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [DateTime]$Since)
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $rows = @()
    try {
        $f = Get-NtDataFile -State $State -Name 'speed-history.csv'
        if ($f -and (Test-Path -LiteralPath $f)) { $rows = @(Import-Csv -LiteralPath $f) }
    } catch { }
    $out = New-Object System.Collections.ArrayList
    foreach ($r in $rows) {
        $t = [DateTime]::MinValue
        if (-not [DateTime]::TryParseExact([string]$r.Time, 'yyyy-MM-dd HH:mm:ss', $inv, [Globalization.DateTimeStyles]::None, [ref]$t)) { continue }
        if ($t -ge $Since) { [void]$out.Add($r) }
    }
    $out.ToArray()
}


# ============================================================================ change log + persisted last values

function Import-NtLastState {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $m = $State.Mon
    try {
        $f = Get-NtDataFile -State $State -Name 'last-state.json'
        if ($f -and (Test-Path -LiteralPath $f)) {
            $o = (Get-Content -Raw -LiteralPath $f) | ConvertFrom-Json
            if ($null -ne $o.Values) { foreach ($p in $o.Values.PSObject.Properties) { $m.LastValues[$p.Name] = [string]$p.Value } }
            if ($null -ne $o.LastSummary) { $m.LastSummary = [string]$o.LastSummary }
        }
    } catch { }
    try {
        $f = Get-NtDataFile -State $State -Name 'changes.log'
        if ($f -and (Test-Path -LiteralPath $f)) {
            foreach ($line in @(Get-Content -LiteralPath $f -Tail 40)) {
                $p = $line.Split('|')
                if ($p.Count -lt 3) { continue }
                $t = [DateTime]::MinValue
                if (-not [DateTime]::TryParseExact($p[0].Trim(), 'yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$t)) { continue }
                $ft = ($p[2..($p.Count - 1)] -join '|').Trim()
                $from = ''; $to = $ft
                if ($ft -match '^(.*?) -> (.*)$') { $from = $Matches[1]; $to = $Matches[2] }
                [void]$m.Changes.Insert(0, [pscustomobject]@{ Time = $t; What = $p[1].Trim(); From = $from; To = $to })
            }
        }
    } catch { }
}

function Save-NtLastState {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    try {
        $f = Get-NtDataFile -State $State -Name 'last-state.json'
        if (-not $f) { return }
        $o = [pscustomobject]@{ Values = [pscustomobject]$State.Mon.LastValues; LastSummary = [string]$State.Mon.LastSummary }
        [System.IO.File]::WriteAllText($f, ($o | ConvertTo-Json -Depth 3))
    } catch { }
}

# Every 10 s: notice when public IP, gateway, DNS servers, Wi-Fi network, access point or DHCP server
# change (also across restarts: the last values are kept in Data\last-state.json).
function Update-NtChangeLog {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $m = $State.Mon
    $now = Get-Date
    if (($now - $m.ChangeTick).TotalSeconds -lt 10) { return }
    $m.ChangeTick = $now
    $wifi = Get-NtWifiSummary $m.Wifi.Info
    $dns = (@($State.IntelNets | ForEach-Object { @($_.Dns) } | Where-Object { $_ } | Sort-Object -Unique) -join ', ')
    $pub = ''
    if ($null -ne $State.Public -and $State.Public.Found) { $pub = [string]$State.Public.IP }
    $cur = [ordered]@{
        'Public IP'     = $pub
        'Gateway'       = [string]$State.GwIP
        'DNS servers'   = $dns
        'DHCP server'   = [string]$m.LastDhcp
        'Wi-Fi network' = [string]$wifi.SSID
        'Access point'  = [string]$wifi.BSSID
    }
    $levels = @{ 'Public IP' = 'info'; 'Gateway' = 'warn'; 'DNS servers' = 'warn'; 'DHCP server' = 'warn'; 'Wi-Fi network' = 'info'; 'Access point' = 'info' }
    $changed = $false
    foreach ($k in @($cur.Keys)) {
        $v = [string]$cur[$k]
        if ($v -eq '') { continue }
        $prev = ''
        if ($m.LastValues.ContainsKey($k)) { $prev = [string]$m.LastValues[$k] }
        if ($prev -ne $v) {
            $m.LastValues[$k] = $v
            $changed = $true
            if ($prev -eq '') { continue }          # first time we see it: baseline, not a change
            $entry = [pscustomobject]@{ Time = $now; What = $k; From = $prev; To = $v }
            [void]$m.Changes.Insert(0, $entry)
            while ($m.Changes.Count -gt 100) { $m.Changes.RemoveAt($m.Changes.Count - 1) }
            try {
                $f = Get-NtDataFile -State $State -Name 'changes.log'
                if ($f) { [System.IO.File]::AppendAllText($f, ('{0} | {1} | {2} -> {3}{4}' -f $now.ToString('yyyy-MM-dd HH:mm:ss'), $k, $prev, $v, [Environment]::NewLine)) }
            } catch { }
            Add-NtAlert -State $State -Level ([string]$levels[$k]) -Text ('Changed: {0} {1} -> {2}' -f $k, $prev, $v)
        }
    }
    if ($changed) { Save-NtLastState -State $State; $m.Ver = [int]$m.Ver + 1 }
}

# ============================================================================ daily summary

function Get-NtDailySummary {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [DateTime]$Day = ((Get-Date).Date.AddDays(-1)))
    $m = $State.Mon
    $date = $Day.ToString('yyyy-MM-dd')
    $lines = New-Object System.Collections.ArrayList
    $short = New-Object System.Collections.ArrayList
    $d = $null
    if ($m.Days.ContainsKey($date)) { $d = $m.Days[$date] }
    if ($null -ne $d -and [int]$d.Minutes -gt 0) {
        $avail = 100.0 * ([int]$d.Minutes - [int]$d.DownMin) / [int]$d.Minutes
        $n = [long]$d.NetOk + [long]$d.NetLost
        $loss = 0.0; if ($n -gt 0) { $loss = 100.0 * [long]$d.NetLost / $n }
        $avg = 0.0; if ([long]$d.NetOk -gt 0) { $avg = [double]$d.NetSum / [long]$d.NetOk }
        $gn = [long]$d.GwOk + [long]$d.GwLost
        $gl = 0.0; if ($gn -gt 0) { $gl = 100.0 * [long]$d.GwLost / $gn }
        [void]$lines.Add(('Internet up {0:N2} % ({1} min down, monitored {2:N1} h), loss {3:N2} %, avg ping {4:N0} ms; router loss {5:N2} %' -f $avail, $d.DownMin, ($d.Minutes / 60.0), $loss, $avg, $gl))
        [void]$short.Add(('up {0:N1} %' -f $avail))
    } else {
        [void]$lines.Add('No monitoring data for that day (the tool was not running).')
    }
    $outs = @(Get-NtOutagesSince -State $State -Since $Day | Where-Object { ([DateTime]$_.Start) -lt $Day.AddDays(1) })
    if ($outs.Count -gt 0) {
        $tot = 0; foreach ($o in $outs) { $tot += [int]$o.Seconds }
        [void]$lines.Add(('Outages: {0} ({1} in total): {2}' -f $outs.Count, (Format-NtDuration $tot), ((@($outs | Select-Object -First 5 | ForEach-Object { '{0} {1} {2}' -f ([DateTime]$_.Start).ToString('HH:mm'), $_.Scope, (Format-NtDuration ([int]$_.Seconds)) })) -join '; ')))
        [void]$short.Add(('{0} outage(s)' -f $outs.Count))
    } else { [void]$lines.Add('Outages: none') }
    $tests = @(Get-NtSpeedTestsSince -State $State -Since $Day | Where-Object { $_.Time -lt $Day.AddDays(1).ToString('yyyy-MM-dd') })
    if ($tests.Count -gt 0) {
        $dn = @($tests | ForEach-Object { [double]([string]$_.DownMbps).Replace(',', '.') }) | Measure-Object -Average
        $up = @($tests | ForEach-Object { [double]([string]$_.UpMbps).Replace(',', '.') }) | Measure-Object -Average
        [void]$lines.Add(('Speed: {0} test(s), avg {1:N0}/{2:N0} Mbit/s' -f $tests.Count, $dn.Average, $up.Average))
        [void]$short.Add(('{0:N0}/{1:N0} Mbit/s' -f $dn.Average, $up.Average))
    }
    $new = @($m.Inventory.Values | Where-Object { ([DateTime]$_.FirstSeen).Date -eq $Day.Date })
    if ($new.Count -gt 0) {
        [void]$lines.Add(('New devices: {0}' -f ((@($new | ForEach-Object { $n2 = [string]$_.Label; if ($n2 -eq '') { $n2 = [string]$_.Name }; if ($n2 -eq '') { $n2 = [string]$_.Vendor }; '{0} ({1})' -f $n2, $_.IP })) -join ', ')))
        [void]$short.Add(('{0} new device(s)' -f $new.Count))
    }
    $alerts = @($m.Alerts | Where-Object { ([DateTime]$_.Time).Date -eq $Day.Date -and [string]$_.Level -ne 'info' })
    if ($alerts.Count -gt 0) { [void]$lines.Add(('Warnings/alerts: {0} (latest: {1})' -f $alerts.Count, $alerts[0].Text)) }
    $chg = @($m.Changes | Where-Object { ([DateTime]$_.Time).Date -eq $Day.Date })
    if ($chg.Count -gt 0) { [void]$lines.Add(('Changes: ' + ((@($chg | ForEach-Object { '{0} {1} -> {2}' -f $_.What, $_.From, $_.To })) -join '; '))) }
    $checks = @($m.Checks.Values | Where-Object { [string]$_.Status -eq 'bad' -or [string]$_.Status -eq 'warn' })
    if ($checks.Count -gt 0) { [void]$lines.Add(('Open issues now: ' + ((@($checks | ForEach-Object { '{0}: {1}' -f $_.Name, $_.Value })) -join '; '))) }
    @{
        Title = ('Network summary for {0} ({1})' -f $Day.ToString('ddd yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture), [Environment]::MachineName)
        Short = (($short.ToArray()) -join ', ')
        Text  = (($lines.ToArray()) -join "`n")
    }
}

# ============================================================================ data per network
# Data\Networks\<name>\ holds devices, outages, alerts, speed tests, history, timeline etc. for one
# Wi-Fi (by SSID) or one wired connection (by the router's MAC address). Each folder has a
# network.json that says which network it is, so folders can be renamed freely.

$script:PerNetData = @('devices.json', 'outages.csv', 'alerts.log', 'changes.log', 'speed-history.csv', 'last-state.json', 'ap-stats.json', 'wifi-aps.json', 'walktest.csv', 'walkmap.json', 'routes.log', 'history', 'presence', 'floorplan.png', 'floorplan.jpg', 'floorplan.jpeg', 'floorplan.bmp', 'floorplan.gif')
$script:NetSkip = 'Virtual|Hyper-V|VMware|VirtualBox|TAP-|TAP |WireGuard|Wintun|VPN|Npcap|Loopback|Bluetooth|Teredo|ZeroTier|Tailscale|Docker|vEthernet|WSL|Fortinet|Cisco AnyConnect|Juniper'

# The router's MAC address from the ARP / neighbour table ('' when not known yet).
function Get-NtGatewayMac {
    param([string]$GwIP, [int]$IfIndex = -1)
    for ($try = 0; $try -lt 2; $try++) {
        try {
            $nb = @(Get-NetNeighbor -IPAddress $GwIP -AddressFamily IPv4 -ErrorAction SilentlyContinue)
            if ($IfIndex -ge 0) {
                $own = @($nb | Where-Object { [int]$_.InterfaceIndex -eq $IfIndex })
                if ($own.Count -gt 0) { $nb = $own }
            }
            foreach ($x in $nb) {
                $mac = ([string]$x.LinkLayerAddress).ToUpper()
                if ($mac -match '^([0-9A-F]{2}-){5}[0-9A-F]{2}$' -and $mac -ne '00-00-00-00-00-00' -and $mac -ne 'FF-FF-FF-FF-FF-FF') { return $mac }
            }
        } catch { }
        if ($try -eq 0) { try { $pg = New-Object System.Net.NetworkInformation.Ping; [void]$pg.Send($GwIP, 300); $pg.Dispose() } catch { } }
    }
    ''
}

# Which network this PC is on: the wired connection if there is one with a router, otherwise the
# Wi-Fi. $null = no network; Pending = connected but not identified yet (no SSID / router MAC).
# $Ssid: the SSID when already known (saves a netsh call).
function Get-NtNetworkIdentity {
    [CmdletBinding()]
    param([string]$Ssid = '')
    $best = $null
    foreach ($nic in @([System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces())) {
        try {
            if ([string]$nic.OperationalStatus -ne 'Up') { continue }
            $type = [string]$nic.NetworkInterfaceType
            $kind = ''
            if ($type -eq 'Wireless80211') { $kind = 'Wi-Fi' } elseif ($type -match 'Ethernet') { $kind = 'Ethernet' } else { continue }
            if (([string]$nic.Description + ' ' + [string]$nic.Name) -match $script:NetSkip) { continue }
            $props = $nic.GetIPProperties()
            $gw = ''
            foreach ($g in $props.GatewayAddresses) {
                if ([string]$g.Address.AddressFamily -eq 'InterNetwork' -and $g.Address.ToString() -ne '0.0.0.0') { $gw = $g.Address.ToString(); break }
            }
            if ($gw -eq '') { continue }
            $idx = -1
            try { $idx = [int]$props.GetIPv4Properties().Index } catch { }
            $cand = @{ Kind = $kind; Alias = [string]$nic.Name; GwIP = $gw; IfIndex = $idx }
            if ($null -eq $best -or ($best.Kind -eq 'Wi-Fi' -and $kind -eq 'Ethernet')) { $best = $cand }
        } catch { }
    }
    if ($null -eq $best) { return $null }
    if ($best.Kind -eq 'Wi-Fi') {
        if ($Ssid -eq '') { try { $Ssid = [string](Get-NtWifiInfo)['SSID'] } catch { } }
        if ($Ssid -eq '') { return @{ Pending = $true; Kind = 'Wi-Fi' } }
        return @{ Pending = $false; Kind = 'Wi-Fi'; Ssid = $Ssid; GwMac = ''; GwIP = $best.GwIP; Alias = $best.Alias; Label = ('Wi-Fi - ' + $Ssid) }
    }
    $mac = Get-NtGatewayMac -GwIP $best.GwIP -IfIndex $best.IfIndex
    if ($mac -eq '') { return @{ Pending = $true; Kind = 'Ethernet' } }
    @{ Pending = $false; Kind = 'Ethernet'; Ssid = ''; GwMac = $mac; GwIP = $best.GwIP; Alias = $best.Alias; Label = ('Ethernet - router {0} ({1})' -f $best.GwIP, $mac) }
}

function Get-NtNetworkKey {
    param($Id)
    if ($null -eq $Id) { return '' }
    if ([string]$Id.Kind -eq 'Wi-Fi') { return ('Wi-Fi|' + [string]$Id.Ssid) }
    ('Ethernet|' + [string]$Id.GwMac)
}

function ConvertTo-NtFolderName {
    param([string]$Text)
    $t = ($Text -replace '[\\/:\*\?"<>\|\x00-\x1F]', '_').Trim().TrimEnd('.')
    if ($t.Length -gt 60) { $t = $t.Substring(0, 60).Trim() }
    if ($t -eq '') { $t = 'Network' }
    $t
}

function Read-NtNetworkInfo {
    param([string]$Dir)
    $f = Join-Path $Dir 'network.json'
    if (-not (Test-Path -LiteralPath $f)) { return $null }
    try { return ([System.IO.File]::ReadAllText($f) | ConvertFrom-Json) } catch { return $null }
}

function Save-NtNetworkInfo {
    param([string]$Dir, $Id)
    try {
        $old = Read-NtNetworkInfo $Dir
        $first = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        if ($null -ne $old -and [string]$old.FirstSeen -ne '') { $first = [string]$old.FirstSeen }
        $o = [pscustomobject]@{
            Kind = [string]$Id.Kind; Ssid = [string]$Id.Ssid; GwMac = [string]$Id.GwMac; GwIP = [string]$Id.GwIP
            Label = [string]$Id.Label; Adapter = [string]$Id.Alias; FirstSeen = $first; LastSeen = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        }
        [System.IO.File]::WriteAllText((Join-Path $Dir 'network.json'), (ConvertTo-Json -InputObject $o), (New-Object System.Text.UTF8Encoding($false)))
    } catch { Write-NtLog -Level Warn -Message ('network.json: {0}' -f $_.Exception.Message) }
}

# Finds (or creates) the folder of a network.
function Resolve-NtNetworkFolder {
    param($State, $Id)
    $root = [string]$State.Mon.RootDir
    if ($root -eq '') { return '' }
    $nets = Join-Path $root 'Networks'
    try { if (-not (Test-Path -LiteralPath $nets)) { [void](New-Item -ItemType Directory -Path $nets -Force) } } catch { return '' }
    foreach ($d in @(Get-ChildItem -LiteralPath $nets -Directory -ErrorAction SilentlyContinue)) {
        $o = Read-NtNetworkInfo $d.FullName
        if ($null -eq $o -or [string]$o.Kind -ne [string]$Id.Kind) { continue }
        if ([string]$Id.Kind -eq 'Wi-Fi' -and [string]$o.Ssid -ceq [string]$Id.Ssid) { return $d.FullName }
        if ([string]$Id.Kind -eq 'Ethernet' -and [string]$o.GwMac -eq [string]$Id.GwMac) { return $d.FullName }
    }
    $name = ConvertTo-NtFolderName ([string]$Id.Label)
    $dir = Join-Path $nets $name
    $n = 2
    while (Test-Path -LiteralPath $dir) { $dir = Join-Path $nets ('{0} {1}' -f $name, $n); $n++ }
    try { [void](New-Item -ItemType Directory -Path $dir -Force) } catch { return '' }
    Write-NtLog ('New data folder for {0}: {1}' -f $Id.Label, $dir)
    $dir
}

# Moves per-network files from one folder into another (files the target already has stay put).
function Move-NtNetworkData {
    param([string]$From, [string]$To)
    $n = 0
    foreach ($name in $script:PerNetData) {
        $src = Join-Path $From $name
        $dst = Join-Path $To $name
        if (-not (Test-Path -LiteralPath $src) -or (Test-Path -LiteralPath $dst)) { continue }
        try { Move-Item -LiteralPath $src -Destination $dst -Force; $n++ } catch { Write-NtLog -Level Warn -Message ('Could not move {0}: {1}' -f $src, $_.Exception.Message) }
    }
    $n
}

function Test-NtLegacyData {
    param([string]$Root)
    foreach ($name in 'devices.json', 'outages.csv', 'alerts.log', 'speed-history.csv', 'history', 'presence') {
        if (Test-Path -LiteralPath (Join-Path $Root $name)) { return $true }
    }
    $false
}

# Re-reads everything that belongs to one network after the folder changed.
function Import-NtNetworkData {
    param($State)
    $m = $State.Mon
    $summary = [string]$m.LastSummary
    $m.Inventory = @{}
    $m.InvBaseline = $false
    $m.SpeedHist = @()
    $m.LastValues = @{}
    $m.Changes = New-Object System.Collections.ArrayList
    $m.Days = @{}
    $m.Hours = @{}
    foreach ($scope in 'Gateway', 'Internet', 'Dns') { $m.Buckets[$scope].Clear() }
    $m.HistoryLoaded = $false
    foreach ($k in 'Routes', 'RouteSeen') { if ($m.ContainsKey($k)) { $m.Remove($k) } }
    Import-NtInventory -State $State
    Import-NtSpeedHistory -State $State
    Import-NtApStats -State $State
    Import-NtKnownAps -State $State
    Import-NtLastState -State $State
    # the daily summary is sent once a day, whichever network the PC is on
    if ([string]::CompareOrdinal($summary, [string]$m.LastSummary) -gt 0) { $m.LastSummary = $summary }
    $m.Ver = [int]$m.Ver + 1
}

# Switches the data folder to the network $Id. Returns $true when it changed (the caller then
# reloads the device timeline, the saved history and the Events tab). Moves data from before
# networks had folders (or from an unidentified start) into the first network found.
function Set-NtDataNetwork {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Id, [switch]$NoReload)
    $m = $State.Mon
    if ($null -eq $Id -or $Id.Pending) { return $false }
    $key = Get-NtNetworkKey $Id
    if ($key -eq [string]$m.NetKey) { return $false }
    $dir = Resolve-NtNetworkFolder -State $State -Id $Id
    if ($dir -eq '') { return $false }
    if (-not $NoReload -and $null -ne $State.Hooks -and $null -ne $State.Hooks.FlushData) { try { & $State.Hooks.FlushData } catch { } }
    $root = [string]$m.RootDir
    $oldDir = [string]$m.DataDir
    $moved = 0
    if ($oldDir -eq $root -and (Test-NtLegacyData $root)) { $moved = Move-NtNetworkData -From $root -To $dir }
    elseif ($oldDir -ne '' -and (Split-Path -Leaf $oldDir) -eq 'Not identified') {
        $moved = Move-NtNetworkData -From $oldDir -To $dir
        try { if (@(Get-ChildItem -LiteralPath $oldDir -Force -ErrorAction SilentlyContinue).Count -eq 0) { Remove-Item -LiteralPath $oldDir -Force } } catch { }
    }
    if ($moved -gt 0) { Write-NtLog ('Moved {0} existing data file(s)/folder(s) into {1}' -f $moved, $dir) }
    $m.DataDir = $dir
    $m.NetKey = $key
    $m.Network = $Id
    Save-NtNetworkInfo -Dir $dir -Id $Id
    try { [System.IO.File]::WriteAllText((Join-Path $root 'current-network.txt'), (Split-Path -Leaf $dir)) } catch { }
    if (-not $NoReload) { Import-NtNetworkData -State $State }
    Write-NtLog ('Saving data for {0} in {1}' -f $Id.Label, $dir)
    $true
}

# Picks the data folder at startup: the network the PC is on, else the one used last time.
function Initialize-NtDataNetwork {
    param($State)
    $m = $State.Mon
    $root = [string]$m.RootDir
    if ($root -eq '') { return }
    $id = $null
    try { $id = Get-NtNetworkIdentity } catch { Write-NtLog -Level Warn -Message ('Network identity: {0}' -f $_.Exception.Message) }
    if ($null -ne $id -and -not $id.Pending) { [void](Set-NtDataNetwork -State $State -Id $id -NoReload); return }
    # not identified yet: the folder used last time (the timer switches as soon as it knows more)
    $last = ''
    try { $last = ([System.IO.File]::ReadAllText((Join-Path $root 'current-network.txt'))).Trim() } catch { }
    $lastDir = ''
    if ($last -ne '') { $lastDir = Join-Path (Join-Path $root 'Networks') $last }
    if ($lastDir -ne '' -and (Test-Path -LiteralPath $lastDir)) {
        $o = Read-NtNetworkInfo $lastDir
        if ($null -ne $o) {
            $m.DataDir = $lastDir
            $m.Network = @{ Pending = $false; Kind = [string]$o.Kind; Ssid = [string]$o.Ssid; GwMac = [string]$o.GwMac; GwIP = [string]$o.GwIP; Alias = [string]$o.Adapter; Label = [string]$o.Label }
            $m.NetKey = Get-NtNetworkKey $m.Network
            Write-NtLog ('No network identified yet - using the data of {0} for now' -f $m.Network.Label)
            return
        }
    }
    if (Test-NtLegacyData $root) { return }       # old layout: stays in Data until a network is known
    $tmp = Join-Path (Join-Path $root 'Networks') 'Not identified'
    try { if (-not (Test-Path -LiteralPath $tmp)) { [void](New-Item -ItemType Directory -Path $tmp -Force) } } catch { }
    $m.DataDir = $tmp
}

# Label of the network whose data is shown ('' when none yet).
function Get-NtDataNetworkLabel {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    if ($null -eq $State.Mon -or $null -eq $State.Mon.Network) { return '' }
    [string]$State.Mon.Network.Label
}

# ============================================================================ startup

function Initialize-NtMonitor {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [string]$DataDir)
    $State.Mon = New-NtMonitorState -DataDir $DataDir
    try { Initialize-NtDataNetwork -State $State } catch { Write-NtLog -Level Warn -Message ('Data folder per network: {0}' -f $_.Exception.Message) }
    Import-NtInventory -State $State
    Import-NtServices -State $State
    Import-NtSpeedHistory -State $State
    Import-NtApStats -State $State
    Import-NtSleeps -State $State
    Import-NtKnownAps -State $State
    Import-NtLastState -State $State
}

Export-ModuleMember -Function Invoke-NtRouteTrace, Invoke-NtRouteWatch, Start-NtRouteJob, Merge-NtRouteResult, Import-NtSleeps, Register-NtSleep, Test-NtWakeGrace, Test-NtAsleepAt, Add-NtSiteWatch, Set-NtDeviceWatch, Get-NtDeviceWatch, Update-NtDeviceWatch, Update-NtIotCheck, Import-NtApStats, Save-NtApStats, Update-NtApStats, Add-NtApSpeed, Get-NtApComparison, Reset-NtApStats, Update-NtLinks, Get-NtWifiRadio, Get-NtLinkStatus, Merge-NtLinkStatus, Reset-NtNetworkContext, Get-NtAlertCategory, Test-NtQuietHours, Import-NtLastState, Save-NtLastState, Update-NtChangeLog, Get-NtDailySummary, Set-NtCheck, Update-NtArpPoisonCheck, Get-NtWifiSecRating, Import-NtKnownAps, Save-NtKnownAps, Set-NtTrustCurrentAps, Update-NtWifiSecurity, Merge-NtChecksResult, Get-NtSettings, Save-NtSettings, Get-NtOutagesSince, Get-NtSpeedTestsSince, Add-NtHistoryRow, Save-NtMinuteHistory, Invoke-NtLoadHistory, Start-NtHistoryLoad, Merge-NtHistoryLoad, Get-NtDaySummaries, Get-NtHourCell,
    Get-NtDeviceDisplayName, Set-NtDeviceDetails, Get-NtDeviceGroups, Test-NtGroupMuted, New-NtMonitorState, Initialize-NtMonitor, Get-NtDataFile, Get-NtNetworkIdentity, Get-NtNetworkKey, Set-NtDataNetwork, Get-NtDataNetworkLabel, Add-NtAlert, Format-NtDuration,
    Update-NtOutages, Get-NtScopeStatus, Get-NtVerdict,
    Invoke-NtDnsQuery, Invoke-NtDnsCheck, Invoke-NtServiceCheck, Invoke-NtHealthCheck, Import-NtServices, Start-NtHealthJob, Merge-NtHealthResult,
    Import-NtInventory, Save-NtInventory, Update-NtInventory, Set-NtDeviceLabel, Get-NtInventoryEntry,
    Invoke-NtWifiSample, ConvertFrom-NtNetshNetworks, Get-NtWifiSummary, Merge-NtWifiSample, Start-NtWifiJob, Update-NtNicStats,
    New-NtPathState, Start-NtPath, Stop-NtPath, Update-NtPath, Get-NtPathVerdict, Test-NtPrivateIP,
    Add-NtSpeedHistory, Import-NtSpeedHistory
