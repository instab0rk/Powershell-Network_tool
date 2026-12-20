# Network_tool.ps1, part 13 - The main timer: everything that runs four times a second.
# Dot-sourced in order by Network_tool.ps1: it runs in the script's own scope, so its variables
# and functions are shared with every other part. Not meant to be run on its own. ASCII only.

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 250
$script:LastTickWall = [DateTime]::MinValue
$script:AppUseTick = [System.Diagnostics.Stopwatch]::StartNew()
$timer.Add_Tick({
    $script:TickSw.Restart(); $script:TickLast = 0.0
    # hidden in the tray / minimized: everything that only draws is skipped, and the timer slows
    # down to once a second (monitoring keeps its own clock)
    $script:UiOn = ($form.Visible -and $form.WindowState -ne [System.Windows.Forms.FormWindowState]::Minimized)
    $want = $(if ($script:UiOn) { 250 } else { 1000 })
    if ($timer.Interval -ne $want) { $timer.Interval = $want }
    $script:TickNo++
    try {
        # another start of the tool asked for this window
        if ($null -ne $script:ShowEvent -and $script:ShowEvent.WaitOne(0)) {
            try { Show-FromTray; $form.TopMost = $true; $form.TopMost = $false; $form.Activate() } catch { }
        }
        if ($script:AppUseTick.ElapsedMilliseconds -ge 1000 -and $form.WindowState -ne [System.Windows.Forms.FormWindowState]::Minimized -and $form.Visible) {
            $script:AppUseTick.Restart()
            $pcD = 0.0; $pcU = 0.0
            try { if ($State.Down.Count -gt 0) { $pcD = [double]$State.Down[$State.Down.Count - 1]; $pcU = [double]$State.Up[$State.Up.Count - 1] } } catch { }
            try { [void](Update-NtAppUsage -PcDown $pcD -PcUp $pcU); $appUsage.Invalidate() } catch { }
        }
        # sleep awareness: a long gap between ticks means the PC slept (or the tool was frozen)
        $nowWall = Get-Date
        if ($script:LastTickWall -ne [DateTime]::MinValue -and ($nowWall - $script:LastTickWall).TotalSeconds -gt 45) {
            try { Register-NtSleep -State $State -From $script:LastTickWall -To $nowWall } catch { Write-GuiError 'Sleep' $_ }
        }
        $script:LastTickWall = $nowWall
        # live resize: catch up the layout and the drawn page even when the mouse pauses
        if ($script:InSizeMove) { try { Set-StageBounds } catch { } }
        Enter-NtLocalIo
        try {
            try { Test-NetworkChange } catch { Write-GuiError 'Network change' $_ }
            try { Update-DataNetwork } catch { Write-GuiError 'Data folder per network' $_ }
        } finally { Exit-NtLocalIo }
        try {
            Enter-NtLocalIo
            try { $lk = Update-NtLinks -State $State } finally { Exit-NtLocalIo }
            if ($lk) { $canvas.Invalidate() }
        } catch {
            if (-not $script:LinkErrShown) { $script:LinkErrShown = $true; Write-GuiError 'Link status' $_ }
        }
        # discovery job and auto-scan
        if ($null -ne $script:ScanJob -and ((Get-Date) - [DateTime]$script:ScanJob.Started).TotalSeconds -gt 120) {
            # watchdog: a scan should take seconds; give up on a hung one and try again
            Write-NtLog -Level Warn -Message ('Scan did not finish in 120 s (last step: {0}); restarting it' -f $State.Sync.Status)
            Stop-NtWorker $script:ScanJob
            $script:ScanJob = $null
            $btnScan.Enabled = $true
            $State.Summary = 'Previous scan hung; retrying'
            $State.NextScan = (Get-Date).AddSeconds(5)
        }
        if ($null -ne $script:ScanJob) {
            if (Test-NtWorkerDone $script:ScanJob) { Complete-Scan }
            else { $status.Text = 'Scanning... ' + [string]$State.Sync.Status }
        } elseif ($script:UserPaused) {
            $status.Text = $State.Summary + ('   |   MONITORING PAUSED since {0} - press the button in APP USAGE (top right) to resume' -f $script:UserPausedAt.ToString('HH:mm'))
        } elseif ($State.Paused) {
            $status.Text = $State.Summary + '   |   scanning paused while a test is running or a web test tab is open'
        } elseif ($chkAuto.Checked) {
            $left = [int][Math]::Ceiling(($State.NextScan - (Get-Date)).TotalSeconds)
            if ($State.NextScan -eq [DateTime]::MaxValue) {
                $status.Text = $State.Summary
            } elseif ($left -le 0) {
                Start-Scan $false
            } else {
                $busy = ''
                if ($null -ne $script:ResJob) { $busy = '   |   resolving names...' }
                $status.Text = '{0}{1}   |   next scan in {2}s' -f $State.Summary, $busy, $left
            }
        } else {
            $status.Text = $State.Summary
        }

        if (-not $State.HasData -and $tabs.SelectedTab -eq $pageTopo) { $canvas.Invalidate() }

        if ($script:PublicMode) { $status.Text = ([string]$status.Text) + ('   |   PUBLIC WI-FI MODE ({0}) - no device scans' -f $script:PublicWhy) }
        if ($script:VpnTag -ne '') { $status.Text = ([string]$status.Text) + '   |   ' + $script:VpnTag }
        # blinking terminal cursor on the status line
        if ((([Environment]::TickCount -shr 9) -band 1) -eq 1) { $status.Text = ([string]$status.Text).TrimEnd('_', ' ') + ' _' }
        else { $status.Text = ([string]$status.Text).TrimEnd('_', ' ') }

    } catch { Write-GuiError ('Timer ({0})' -f 'resolver') $_ }
    Add-TickTime 'scan + status'
    try {
        # name resolver job (also picks up retries and devices found by later scans)
        if ($null -ne $script:ResJob) {
            if (Test-NtWorkerDone $script:ResJob) {
                $w = $script:ResJob
                $script:ResJob = $null
                Complete-NtResolveJob -State $State -Worker $w
            }
        } elseif ($State.HasData -and -not $State.Paused -and (($State.Clock.ElapsedMilliseconds - [long]$State.LastResCheck) -gt 5000)) {
            $State.LastResCheck = [long]$State.Clock.ElapsedMilliseconds
            Start-Resolve
        }

    } catch { Write-GuiError ('Timer ({0})' -f 'intel') $_ }
    Add-TickTime 'name resolver'
    try {
        # port / UPnP probe worker (starts after scans, at most every 150 s)
        if ($null -ne $script:IntelJob) {
            if (Test-NtWorkerDone $script:IntelJob) {
                $w = $script:IntelJob
                $script:IntelJob = $null
                Merge-NtIntelResult -State $State -Result (Complete-NtWorker $w)
                try { Update-NtPortWatch -State $State } catch { Write-GuiError 'Port watch' $_ }
                if ($State.HasData) { Update-Canvas }
            }
        } elseif ($State.HasData -and -not $State.Paused -and $null -eq $script:ScanJob) {
            Start-Intel $false
        }
        $State.Info.Rescan.Enabled = ($null -eq $script:IntelJob)

        # full vendor list: download in the background when missing or older than 60 days
        if ($null -ne $script:OuiJob) {
            if (Test-NtWorkerDone $script:OuiJob) {
                $n = ConvertTo-NtInt (Complete-NtWorker $script:OuiJob) 0
                $script:OuiJob = $null
                try { $script:OuiRs.Dispose() } catch { }
                if ($n -gt 0) {
                    Import-NtOuiFile -Path $ouiTsv
                    $State.IntelVer = [int]$State.IntelVer + 1
                    Write-NtLog ('Vendor database updated: {0} manufacturers' -f $n)
                    if ($State.HasData) { Update-Canvas }
                } else { Write-NtLog -Level Warn -Message 'Vendor database download failed; using the built-in list (will retry next start)' }
            }
        } elseif (-not $script:UserPaused -and -not $script:OuiTried -and $State.HasData -and $script:FirstDataAt -ne [DateTime]::MinValue -and ((Get-Date) - $script:FirstDataAt).TotalSeconds -ge 30) {
            $script:OuiTried = $true
            $stale = $true
            if (Test-Path -LiteralPath $ouiTsv) { $stale = (((Get-Date) - (Get-Item -LiteralPath $ouiTsv).LastWriteTime).TotalDays -gt 60) }
            if ($stale) {
                $script:OuiRs = New-NtRunspace
                $script:OuiJob = Start-NtWorker -Runspace $script:OuiRs -Modules @((Get-NtCoreModulePath), (Get-AppModuleFile 'Intel')) -Command 'Update-NtOuiDatabase' -Arguments @{ OutPath = $ouiTsv }
            }
        }

        # service discovery (mDNS): 15 s after the first scan, then every 5 minutes
        if ($State.HasData -and $script:FirstDataAt -eq [DateTime]::MinValue) { $script:FirstDataAt = Get-Date }
        if ($null -ne $script:MdnsJob) {
            if (Test-NtWorkerDone $script:MdnsJob) {
                $w = $script:MdnsJob
                $script:MdnsJob = $null
                Merge-NtMdnsResult -State $State -Result (Complete-NtWorker $w)
                if ($State.HasData) { Update-Canvas }
            }
        } elseif ($State.HasData -and -not $State.Paused -and ((Get-Date) - $script:FirstDataAt).TotalSeconds -ge 15 -and ((Get-Date) - $script:LastMdns).TotalSeconds -ge 300) {
            $script:LastMdns = Get-Date
            $script:MdnsJob = Start-NtMdnsJob -Runspace $State.Runspaces.Mdns
        }

        # names streamed in -> rebuild the layout
        $ver = [int]$State.Sync.CacheVer
        if ($ver -ne [int]$State.RenderedVer) {
            $State.RenderedVer = $ver
            if ($State.HasData) { Update-Canvas }
        }

    } catch { Write-GuiError ('Timer ({0})' -f 'live') $_ }
    Add-TickTime 'ports, vendors, mDNS'
    try {
        # live pings and throughput
        $changed = $false
        if (-not $script:UserPaused) { $changed = @(Update-NtLive -State $State) -contains $true }
        if ($changed -and $tabs.SelectedTab -eq $pageTopo) {
            $canvas.Invalidate()
            $statsPanel.Invalidate()
            if ($null -ne $State.Selected) {
                $txt = Get-NtNodeDetail -State $State -Node $State.Selected
                if ($txt -ne $State.LastDetail) { $State.LastDetail = $txt; Set-NtTextKeepScroll $details $txt }
            }
        }

        # header fit and tab buttons: four times a second is plenty, and not at all when hidden
        if ($script:UiOn -and ($script:TickNo % 2) -eq 0) { Update-NtTabStrip -Strip $strip; Update-FormFit }
        if ($script:UiOn) { try {
            $greet = ''
            if ([bool]$State.Settings['AikoGreeting'] -and (Get-Date).Hour -ge 6 -and [string]$State.Settings['LastGreet'] -ne (Get-Date).ToString('yyyy-MM-dd') -and $State.HasData -and [bool]$State.Mon.HistoryLoaded) {
                $State.Settings['LastGreet'] = (Get-Date).ToString('yyyy-MM-dd')
                try { Save-NtAppSettings -State $State } catch { }
                try { $ng = Get-NtNightSummary -State $State; $greet = ('{0}|{1}' -f $ng.Mood, $ng.Text) } catch { }
            }
            if (($script:TickNo % 8) -eq 0 -or $null -eq $script:AikoHealth) {
                $health = 'good'
                if ($State.Mon.Open.Count -gt 0) { $health = 'bad' }
                elseif (@($State.Mon.Checks.Values | Where-Object { [string]$_.Status -eq 'bad' }).Count -gt 0) { $health = 'warn' }
                elseif ($null -ne $State.Spikes -and @($State.Spikes.Recent | Select-Object -First 3 | Where-Object { ((Get-Date) - [DateTime]::ParseExact([string]$_.Time, 'yyyy-MM-dd HH:mm:ss', $null)).TotalMinutes -le 15 }).Count -ge 3) { $health = 'warn' }
                $script:AikoHealth = $health
            }
            $health = $script:AikoHealth
            Update-NtAssistant -State $State -Context @{
                Scanning = ($null -ne $script:ScanJob)
                Testing  = (Test-NtSpeedRunning $State)
                Tab      = [string]$tabs.SelectedTab.Text
                Quiet    = [bool]$State.Settings['AikoQuiet']
                Health   = $health
                Greeting = $greet
            }
        } catch { Write-GuiError 'Assistant' $_ } }

        Update-NtInfoTab -State $State -Visible ($tabs.SelectedTab -eq $pageInfo)
        try { Update-NtConnsTab -State $State -Visible ($tabs.SelectedTab -eq $pageConns) } catch { Write-GuiError 'App connections' $_ }
        try { Update-NtSecurity -Visible ($tabs.SelectedTab -eq $pageSec) } catch { Write-GuiError 'Security' $_ }
        Update-NtToolsTab -State $State
        if ($script:UiOn) { try { Update-NavBar } catch { } }
        try { Update-ViewHistory } catch { }
        try { Update-NtSyslog -State $State } catch { Write-GuiError 'Router logs' $_ }
        try { Invoke-PauseSweep } catch { }
        if (-not $script:LocTold) {
            try {
                $wi = $State.Mon.Wifi.Info
                if ($null -ne $wi -and $wi -is [hashtable] -and [string]$wi['LocationBlocked'] -eq 'yes') {
                    $script:LocTold = $true
                    Add-NtAlert -State $State -Level 'warn' -Text ('Windows hides Wi-Fi details from apps without Location permission. The tool uses the signal from the WLAN API and the Wi-Fi name from the network profile ("{0}"); access point (BSSID), roaming, nearby networks and the evil-twin check need Location. Ctrl+L -> "location settings" to allow it.' -f [string]$wi['SSID'])
                    try { Set-NtAssistantSay -State $State -Text 'Windows is hiding the Wi-Fi details from me. Turn on Location (Settings -> Privacy & security -> Location, also for desktop apps) and I can see the access points again.' -Mood 'normal' -HoldMs 15000 } catch { }
                }
            } catch { }
        }
        if ($script:UiOn) { try { Update-FormTitle } catch { } }
        try { Update-PublicMode } catch { Write-GuiError 'Public Wi-Fi mode' $_ }
        try { Update-VpnWatch } catch { Write-GuiError 'VPN watch' $_ }
        try { Test-RebuildNeeded } catch { }
        try { Update-UpdateCheck } catch { Write-GuiError 'Update check' $_ }
        if (-not $script:UserPaused -and $State.HasData -and ((Get-Date) - $script:LastArpGuard).TotalSeconds -ge 15) { $script:LastArpGuard = Get-Date; try { Update-NtArpGuard -State $State } catch { Write-GuiError 'IP conflict watch' $_ } }
        if (-not $script:UserPaused) {
            try { Update-NtSpikes -State $State -SpeedRunning (Test-NtSpeedRunning $State) } catch { Write-GuiError 'Spike hunter' $_ }
            try { Invoke-NtSchedules -State $State } catch { Write-GuiError 'Scheduled tasks' $_ }
        }
        if (((Get-Date) - $script:LastBookmark).TotalSeconds -ge 60) { $script:LastBookmark = Get-Date; try { Update-NtRouterBookmark -State $State } catch { } }

    } catch { Write-GuiError ('Timer ({0})' -f 'graph/alerts') $_ }
    Add-TickTime 'live pings + UI'
    try {
        # ---- ping graph, change log, phone alerts, daily summary
        $pgChanged = $false
        if (-not $script:UserPaused) { $pgChanged = Update-NtPingGraph -State $State }
        if ($pgChanged -and $tabs.SelectedTab -eq $pagePing) { $State.PGUi.Canvas.Invalidate() }
        Update-NtChangeLog -State $State
        Update-NtRemote -State $State
        if ([bool]$State.Settings.DailySummary -and [bool]$State.Mon.HistoryLoaded) {
            $today = (Get-Date).ToString('yyyy-MM-dd')
            $at = [TimeSpan]::Zero
            if ([TimeSpan]::TryParse([string]$State.Settings.DailySummaryTime, [ref]$at) -and (Get-Date).TimeOfDay -ge $at -and [string]$State.Mon.LastSummary -ne $today) {
                $State.Mon.LastSummary = $today
                Save-NtLastState -State $State
                $yesterday = (Get-Date).Date.AddDays(-1).ToString('yyyy-MM-dd')
                if ($State.Mon.Days.ContainsKey($yesterday)) { & $State.Hooks.SendSummary }
                else { Write-NtLog 'Daily summary skipped: no data for yesterday' }
            }
        }
        if ([bool]$State.Settings.WeeklyReport -and [bool]$State.Mon.HistoryLoaded) {
            $now = Get-Date
            $today = $now.ToString('yyyy-MM-dd')
            $at = [TimeSpan]::Zero
            if ($now.DayOfWeek.ToString() -eq [string]$State.Settings.WeeklyDay -and [TimeSpan]::TryParse([string]$State.Settings.WeeklyTime, [ref]$at) -and $now.TimeOfDay -ge $at -and [string]$State.Settings.LastWeekly -ne $today) {
                $State.Settings.LastWeekly = $today
                try { Save-NtAppSettings -State $State } catch { }
                & $State.Hooks.SendWeekly
            }
        }

    } catch { Write-GuiError ('Timer ({0})' -f 'history') $_ }
    Add-TickTime 'ping graph, alerts'
    try {
        # ---- saved 30-day history (loaded once in the background at startup)
        if ($null -ne $script:HistJob -and (Test-NtWorkerDone $script:HistJob)) {
            $w = $script:HistJob
            $script:HistJob = $null
            $hres = Complete-NtWorker $w
            if ($script:HistStale) {
                # loaded for the network used before: load the current one's instead
                $script:HistStale = $false
                $script:HistJob = Start-NtHistoryLoad -State $State -Runspace $State.Runspaces.History
            } else { Merge-NtHistoryLoad -State $State -Result $hres }
        }

    } catch { Write-GuiError ('Timer ({0})' -f 'monitoring') $_ }
    Add-TickTime 'history load'
    try {
        # ---- monitoring: outage timeline, adapters, DNS/services, Wi-Fi, path
        if (-not $script:UserPaused) {
            if (Update-NtPresence -State $State) { if ($tabs.SelectedTab -eq $pagePres) { $State.PresUi.Canvas.Invalidate() } }
            if ($State.HasData) { try { Update-NtIotCheck -State $State } catch { Write-GuiError 'IoT check' $_ } }
            try { Update-NtDeviceWatch -State $State } catch { Write-GuiError 'Device watch' $_ }
        }
        try { Update-NtEventsTab -State $State -Visible ($tabs.SelectedTab -eq $pageEvents) } catch { Write-GuiError 'Events' $_ }
        try { Update-NtDashboard -State $State } catch { Write-GuiError 'Phone dashboard' $_ }
        if (-not $script:UserPaused) { try { Update-NtMqtt -State $State } catch { Write-GuiError 'MQTT' $_ } }
        if (-not $script:UserPaused) { Update-NtOutages -State $State }
        Enter-NtLocalIo
        try { Update-NtNicStats -State $State } finally { Exit-NtLocalIo }
        if ($null -ne $script:HealthJob) {
            if (Test-NtWorkerDone $script:HealthJob) {
                $w = $script:HealthJob
                $script:HealthJob = $null
                Merge-NtHealthResult -State $State -Result (Complete-NtWorker $w)
            }
        } else { Start-Health $false }
        if ($null -ne $script:ChecksJob) {
            if (Test-NtWorkerDone $script:ChecksJob) {
                $w = $script:ChecksJob
                $script:ChecksJob = $null
                Merge-NtChecksResult -State $State -Result (Complete-NtWorker $w)
            }
        } elseif ($State.HasData) { Start-Checks $false }
        $mon.Health.RunChecks.Enabled = ($null -eq $script:ChecksJob)
        if ($null -ne $script:RouteJob) {
            if (Test-NtWorkerDone $script:RouteJob) {
                $w = $script:RouteJob
                $script:RouteJob = $null
                Merge-NtRouteResult -State $State -Result (Complete-NtWorker $w)
                if ($tabs.SelectedTab -eq $pagePath) { $mon.Path.Canvas.Invalidate() }
            }
        } elseif ($State.HasData -and -not $State.Paused -and (Get-Date) -ge $script:NextRoute) {
            $script:NextRoute = (Get-Date).AddMinutes(15)
            $script:RouteJob = Start-NtRouteJob -State $State -Runspace $State.Runspaces.Route
        }
        if ($null -ne $script:BtJob) {
            if (Test-NtWorkerDone $script:BtJob) {
                $w = $script:BtJob
                $script:BtJob = $null
                $btRes = $null
                try { $btRes = Complete-NtWorker $w } catch { }
                try { Merge-NtBtWatch -State $State -Scan $btRes -Alert { param($lv, $tx) Add-NtAlert -State $State -Level $lv -Text $tx } } catch { Write-NtLog -Level Warn -Message ('Bluetooth watch: ' + $_.Exception.Message) }
            }
        } elseif ([bool]$State.Settings['BtWatch'] -and -not $State.Paused -and (Get-Date) -ge $script:NextBt) {
            $btMin = 10
            try { $btMin = [Math]::Max(2, [int]$State.Settings['BtWatchMinutes']) } catch { }
            $script:NextBt = (Get-Date).AddMinutes($btMin)
            $script:BtJob = Start-NtBtWatchJob -Runspace $State.Runspaces.Bt -Seconds 15
        }
        if ($null -ne $script:PoeJob) {
            if (Test-NtWorkerDone $script:PoeJob) {
                $w = $script:PoeJob
                $script:PoeJob = $null
                $poeRes = $null
                try { $poeRes = Complete-NtWorker $w } catch { }
                if ($poeRes -is [array]) { $poeRes = @($poeRes | Where-Object { $_ -is [hashtable] })[-1] }
                try { Merge-NtPoeWatch -State $State -Data $poeRes } catch { Write-NtLog -Level Warn -Message ('PoE watch: ' + $_.Exception.Message) }
            }
        } elseif ([bool]$State.Settings['PoeWatch'] -and [string]$State.Settings['PoeHost'] -ne '' -and -not $State.Paused -and (Get-Date) -ge $script:NextPoe) {
            $poeMin = 5
            try { $poeMin = [Math]::Max(1, [int]$State.Settings['PoeMinutes']) } catch { }
            $script:NextPoe = (Get-Date).AddMinutes($poeMin)
            $script:PoeJob = Start-NtPoeWatchJob -State $State -Runspace $State.Runspaces.Poe
        }
        if ($null -ne $script:WifiJob) {
            if (Test-NtWorkerDone $script:WifiJob) {
                $w = $script:WifiJob
                $script:WifiJob = $null
                Merge-NtWifiSample -State $State -Result (Complete-NtWorker $w)
                if ($tabs.SelectedTab -eq $pageTopo) { $canvas.Invalidate() }
            }
        } else { Start-Wifi $false }
        $pathChanged = $false
        if (-not $script:UserPaused) { $pathChanged = Update-NtPath -State $State }
        $pathRunning = ($null -ne $State.Mon.Path -and [bool]$State.Mon.Path.Running)
        # Start stays clickable: with a trace running it restarts with whatever target is in the box
        $mon.Path.Start.Enabled = $true
        if ($pathRunning) { if ($mon.Path.Start.Text -ne 'Restart') { $mon.Path.Start.Text = 'Restart' } }
        elseif ($mon.Path.Start.Text -ne 'Start') { $mon.Path.Start.Text = 'Start' }
        $mon.Path.Stop.Enabled = $pathRunning
        $mon.Health.Check.Enabled = ($null -eq $script:HealthJob)
        $mon.Wifi.ScanNets.Enabled = ($null -eq $script:WifiJob)
        $sel = $tabs.SelectedTab
        $everySecond = ((([Environment]::TickCount -shr 10) -band 1) -ne [int]$script:LastSecondBit)
        $script:LastSecondBit = (([Environment]::TickCount -shr 10) -band 1)
        if ($sel -eq $pagePath -and ($pathChanged -or $everySecond)) { $mon.Path.Canvas.Invalidate() }
        if ($sel -eq $pageHealth -and $everySecond) { $mon.Health.Canvas.Invalidate() }
        if ($sel -eq $pageWifi -and $everySecond) { $mon.Wifi.Canvas.Invalidate() }

    } catch { Write-GuiError ('Timer ({0})' -f 'schedule') $_ }
    Add-TickTime 'monitoring'
    try {
        # ---- scheduled speed + loss test (first run SpeedTestHours after launch, then every SpeedTestHours)
        $State.Mon.NextSpeed = $State.Sched.NextAutoSpeed
        if ($script:UserPaused -and (Get-Date) -ge $State.Sched.NextAutoSpeed) { $State.Sched.NextAutoSpeed = (Get-Date).AddMinutes(5) }
        if ((Get-Date) -ge $State.Sched.NextAutoSpeed -and -not (Test-NtSpeedRunning $State)) {
            $script:SpeedTrigger = 'Scheduled'
            Start-NtSpeedRun -State $State
            if (Test-NtSpeedRunning $State) {
                $State.Sched.NextAutoSpeed = (Get-Date).AddHours([double]$State.Settings.SpeedTestHours)
                Add-NtAlert -State $State -Level 'info' -Text 'Scheduled speed + loss test started'
            } else {
                $script:SpeedTrigger = 'Manual'
                $State.Sched.NextAutoSpeed = (Get-Date).AddMinutes(1)     # a scan was busy: try again shortly
            }
        }
        $lblNextSpeed.Text = ('Next automatic test: {0} (every {1} h)' -f $State.Sched.NextAutoSpeed.ToString('yyyy-MM-dd HH:mm'), $State.Settings.SpeedTestHours)

    } catch { Write-GuiError ('Timer ({0})' -f 'speed tab') $_ }
    Add-TickTime 'schedules'
    try {
        # speed + loss test tab, then re-evaluate whether scanning must stay paused
        Update-NtSpeedTab -State $State
        $speedRunning = Test-NtSpeedRunning $State
        if ($script:SpeedWasRunning -and -not $speedRunning) {
            if ([string]$State.Speed.Sync.Stage -eq 'done') {
                Add-NtSpeedHistory -State $State -Result $State.Speed.Sync.Result -Trigger $script:SpeedTrigger
                try { Add-NtApSpeed -State $State -Result $State.Speed.Sync.Result } catch { }
            }
            $script:SpeedTrigger = 'Manual'
        }
        $script:SpeedWasRunning = $speedRunning
        Sync-Paused

    } catch { Write-GuiError ('Timer ({0})' -f 'web tabs') $_ }
    Add-TickTime 'speed tab'
    try {
        # Edge tabs: finish the component download
        Update-NtWebTabs -State $State
        try { Update-NtBrowser } catch { }

    } catch { Write-GuiError ('Timer ({0})' -f 'log tab') $_ }
    Add-TickTime 'web, browser'
    try {
        # log tab
        if ($tabs.SelectedTab -eq $pageLog) {
            $lv = Get-NtLogVersion
            if ($lv -ne $script:LogShown) {
                $script:LogShown = $lv
                # follows new lines only while you are at the bottom; scrolled up, it stays put
                Set-NtTextKeepScroll $logBox ((@(Get-NtLog)) -join "`r`n") $true
            }
        }
    } catch {
        Write-GuiError 'Timer' $_
    }
    Add-TickTime 'log tab'
    Complete-TickTime
})
