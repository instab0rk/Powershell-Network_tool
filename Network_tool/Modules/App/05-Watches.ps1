# Network_tool.ps1, part 05 - Public Wi-Fi mode, VPN watch, updates from GitHub, rebuild reminder.
# Dot-sourced in order by Network_tool.ps1: it runs in the script's own scope, so its variables
# and functions are shared with every other part. Not meant to be run on its own. ASCII only.

# ---- public Wi-Fi mode: on open Wi-Fi or behind a captive portal (hotel, cafe, airport) the tool
# keeps watching its own connection but stops scanning, probing and name lookups of other
# people's devices. Checked every minute in the background.
$script:PublicMode = $false
$script:PublicWhy = ''
$script:PublicJob = $null
$script:PublicForce = $false
$script:NextPublic = (Get-Date).AddSeconds(20)
function Test-PublicIgnored {
    $lbl = ''
    try { $lbl = [string](Get-NtDataNetworkLabel -State $State) } catch { }
    if ($lbl -eq '') { return $false }
    foreach ($x in (([string]$State.Settings['PublicModeIgnore']) -split ',')) { if ($x.Trim() -ne '' -and $x.Trim() -eq $lbl) { return $true } }
    $false
}
function Set-PublicMode {
    param([bool]$On, [string]$Why = '')
    if ($On -eq $script:PublicMode -and $Why -eq $script:PublicWhy) { return }
    $was = $script:PublicMode
    $script:PublicMode = $On
    $State.PublicMode = $On
    $script:PublicWhy = $Why
    Sync-Paused
    try { Sync-NtDashboard -State $State } catch { }
    if ($On -and -not $was) {
        Add-NtAlert -State $State -Level 'info' -Text ('Public Wi-Fi mode on ({0}): no scanning of other devices here. Ctrl+L -> "public" switches it off for this network.' -f $Why)
        try { Set-NtAssistantSay -State $State -Text ('Public Wi-Fi ({0})! I will keep my scanners to myself here and only watch our own connection.' -f $Why) -Mood 'normal' } catch { }
    } elseif (-not $On -and $was) {
        Add-NtAlert -State $State -Level 'info' -Text 'Public Wi-Fi mode off: normal monitoring again'
        if ($State.HasData) { $State.NextScan = (Get-Date).AddSeconds(2) }
    }
}
function Update-PublicMode {
    if ($null -ne $script:PublicJob) {
        if (-not (Test-NtWorkerDone $script:PublicJob)) { return }
        $w = $script:PublicJob; $script:PublicJob = $null
        $r = $null
        try { $r = Complete-NtWorker $w } catch { }
        if ($null -eq $r) { return }
        $why = ''
        $wifi = $null
        try { $wifi = Get-NtWifiSummary $State.Mon.Wifi.Info } catch { }
        if ([bool]$r.Captive) { $why = 'login page / captive portal' }
        elseif ($null -ne $wifi -and [string]$wifi.SSID -ne '' -and [string]$wifi.Auth -match '(?i)^open') { $why = ('open Wi-Fi "{0}" without password' -f $wifi.SSID) }
        elseif ([bool]$State.Settings['PublicModeWinPublic'] -and [string]$r.Category -eq 'Public') { $why = 'Windows calls this network Public' }
        $on = ($why -ne '' -and [bool]$State.Settings['PublicModeAuto'] -and -not (Test-PublicIgnored))
        if ($script:PublicForce) { $on = $true; if ($why -eq '') { $why = 'switched on by you' } }
        Set-PublicMode -On $on -Why $(if ($on) { $why } else { '' })
        return
    }
    if ($script:UserPaused -or (Get-Date) -lt $script:NextPublic) { return }
    $script:NextPublic = (Get-Date).AddSeconds(60)
    $script:PublicJob = Start-NtWorker -Runspace $State.Runspaces.Guard -Modules @((Get-NtCoreModulePath), (Get-AppModuleFile 'Extras2')) -Command 'Get-NtPublicNetInfo'
}
function Switch-PublicModeHere {
    $lbl = ''
    try { $lbl = [string](Get-NtDataNetworkLabel -State $State) } catch { }
    $list = @((([string]$State.Settings['PublicModeIgnore']) -split ',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
    if ($script:PublicMode) {
        # off for this network from now on
        $script:PublicForce = $false
        if ($lbl -ne '' -and $list -notcontains $lbl) { $list += $lbl }
        $State.Settings['PublicModeIgnore'] = ($list -join ', ')
        try { Save-NtAppSettings -State $State; Update-NtSettingsUi } catch { }
        Set-PublicMode -On $false
    } else {
        $State.Settings['PublicModeIgnore'] = ((@($list | Where-Object { $_ -ne $lbl })) -join ', ')
        try { Save-NtAppSettings -State $State; Update-NtSettingsUi } catch { }
        $script:PublicForce = $true
        Set-PublicMode -On $true -Why 'switched on by you'
    }
}

# ---- VPN watch: VPN adapters (local, every 10 s); on a change, and every 15 minutes, the public
# IP and its country are looked up in the background
$script:VpnNames = $null
$script:VpnTag = ''
$script:VpnJob = $null
$script:NextVpn = [DateTime]::MinValue
$script:NextVpnGeo = [DateTime]::MinValue
$script:VpnGeoWanted = $true
function Update-VpnWatch {
    if (-not [bool]$State.Settings['VpnWatch']) { $script:VpnTag = ''; return }
    if ($null -ne $script:VpnJob) {
        if (-not (Test-NtWorkerDone $script:VpnJob)) { return }
        $w = $script:VpnJob; $script:VpnJob = $null
        $g = $null
        try { $g = Complete-NtWorker $w } catch { }
        $on = (@($script:VpnNames).Count -gt 0)
        $where = ''
        if ($null -ne $g -and [bool]$g.Ok) {
            $where = [string]$g.Country
            if ([string]$g.City -ne '') { $where += ', ' + [string]$g.City }
            if ([string]$g.Org -ne '') { $where += ' - ' + [string]$g.Org }
        }
        $script:VpnTag = $(if ($on) { 'VPN on' } else { 'no VPN' }) + $(if ($where -ne '') { ': internet sees you in ' + $where } else { '' })
        return
    }
    if ((Get-Date) -lt $script:NextVpn) { return }
    $script:NextVpn = (Get-Date).AddSeconds(10)
    $now = @()
    Enter-NtLocalIo
    try { $now = @(Get-NtVpnAdapters) } finally { Exit-NtLocalIo }
    $sig = ($now -join ', ')
    if ($null -ne $script:VpnNames) {
        $old = ((@($script:VpnNames)) -join ', ')
        if ($sig -ne $old) {
            if ($now.Count -gt 0 -and $old -eq '') { Add-NtAlert -State $State -Level 'info' -Text ('VPN connected ({0})' -f $sig) }
            elseif ($now.Count -eq 0) { Add-NtAlert -State $State -Level 'warn' -Text ('VPN disconnected ({0}) - traffic goes through your own internet connection again' -f $old) }
            else { Add-NtAlert -State $State -Level 'info' -Text ('VPN changed: {0}' -f $sig) }
            $script:VpnGeoWanted = $true
            $script:VpnTag = $(if ($now.Count -gt 0) { 'VPN on' } else { 'no VPN' })
        }
    }
    $script:VpnNames = $now
    if (-not $script:VpnGeoWanted -and (Get-Date) -lt $script:NextVpnGeo) { return }
    if ($script:UserPaused) { return }
    $script:VpnGeoWanted = $false
    $script:NextVpnGeo = (Get-Date).AddMinutes(15)
    $script:VpnJob = Start-NtWorker -Runspace $State.Runspaces.Guard -Modules @((Get-NtCoreModulePath), (Get-AppModuleFile 'Extras2')) -Command 'Get-NtPublicGeo'
}

# ---- updates from GitHub: checked in the background about 20 s after every start (also when
# monitoring is paused - it is one small HTTPS request to GitHub) and then once a day while the
# tool runs (the daily repeat not while paused or on public Wi-Fi). If there is one you are asked; "Yes" updates (git pull,
# or the latest release), and the tool restarts - as the exe it rebuilds NETWORK_TOOL.exe first.
$script:UpdJob = $null
$script:UpdApplyJob = $null
$script:UpdInfo = $null
$script:NextUpdCheck = (Get-Date).AddSeconds(20)
$script:UpdStartDone = $false
$script:UpdManual = $false
function Get-UpdModules { @((Get-NtCoreModulePath), (Get-AppModuleFile 'Update')) }
function Start-UpdateCheck {
    param([bool]$Manual = $false)
    if ($null -ne $script:UpdJob -or $null -ne $script:UpdApplyJob) { return }
    $script:UpdManual = $Manual
    $script:UpdJob = Start-NtWorker -Runspace $State.Runspaces.Guard -Modules (Get-UpdModules) -Command 'Get-NtUpdateInfo' -Arguments @{ Root = [string]$root; Repo = $(if ([string]$State.Settings['UpdateRepo'] -ne '') { [string]$State.Settings['UpdateRepo'] } else { [string]$script:UpdateRepoDefault }); Current = [string]$script:AppVersion }
}
function Update-UpdateCheck {
    if ($null -ne $script:UpdApplyJob) {
        if (-not (Test-NtWorkerDone $script:UpdApplyJob)) { $State.Summary = 'Updating the Network tool...'; return }
        $w = $script:UpdApplyJob; $script:UpdApplyJob = $null
        $r = $null; try { $r = Complete-NtWorker $w } catch { }
        if ($null -eq $r -or -not [bool]$r.Ok) {
            $msg = $(if ($null -ne $r) { [string]$r.Message } else { 'no answer' })
            Add-NtAlert -State $State -Level 'warn' -Text ('Update failed: ' + $msg)
            [void][System.Windows.Forms.MessageBox]::Show(('The update did not work:' + [Environment]::NewLine + [Environment]::NewLine + $msg + [Environment]::NewLine + [Environment]::NewLine + 'Nothing was changed if git refused; a release update keeps the old files in Data\backups.'), 'Network tool update', 'OK', 'Warning')
            return
        }
        Write-NtLog ('Update applied: {0}' -f $r.Message)
        Restart-AfterUpdate
        return
    }
    if ($null -ne $script:UpdJob) {
        if (-not (Test-NtWorkerDone $script:UpdJob)) { return }
        $w = $script:UpdJob; $script:UpdJob = $null
        $i = $null; try { $i = Complete-NtWorker $w } catch { }
        $State.Settings['LastUpdateCheck'] = (Get-Date).ToString('yyyy-MM-dd HH:mm'); try { Save-NtAppSettings -State $State } catch { }
        if ($null -eq $i) { return }
        if ([string]$i.Error -ne '') {
            Write-NtLog -Level Warn -Message ('Update check: ' + $i.Error)
            if (-not $script:UpdManual) { Add-NtAlert -State $State -Level 'info' -Text ('Could not check for updates: {0}' -f $i.Error) }
        }
        if ([string]$i.Error -ne '') { if ($script:UpdManual) { [void][System.Windows.Forms.MessageBox]::Show(('Could not check for updates: ' + $i.Error), 'Network tool update') }; return }
        if (-not [bool]$i.Available) { Write-NtLog ('Update check: up to date ({0}; newest release {1})' -f $i.Current, $i.Latest); if ($script:UpdManual) { [void][System.Windows.Forms.MessageBox]::Show(('The Network tool is up to date.{0}{0}This copy: {1}{0}Newest on GitHub: {2}{0}Checked: {3}' -f [Environment]::NewLine, $i.Current, $(if ([string]$i.Latest -ne '') { [string]$i.Latest } else { '-' }), $(if ([string]$i.Mode -eq 'git') { 'git (this folder is a git copy)' } else { 'releases of ' + [string]$i.Repo })), 'Network tool update') }; return }
        if (-not $script:UpdManual -and [string]$State.Settings['UpdateSkip'] -ne '' -and [string]$State.Settings['UpdateSkip'] -eq [string]$i.Latest) { return }
        Show-UpdatePrompt $i
        return
    }
    if (-not [bool]$State.Settings['UpdateCheck'] -or (Get-Date) -lt $script:NextUpdCheck) { return }
    if ($script:UpdStartDone -and ($script:UserPaused -or $script:PublicMode)) { return }
    $script:UpdStartDone = $true
    $script:NextUpdCheck = (Get-Date).AddHours(24)
    Start-UpdateCheck $false
}
function Show-UpdatePrompt {
    param($I)
    $nl = [Environment]::NewLine
    if ([string]$I.Mode -eq 'git') {
        $what = ('{0} new commit(s) on GitHub (you have {1}, GitHub has {2}):' -f $I.Behind, $I.Current, $I.Latest) + $nl + ((@($I.Log) | Select-Object -First 12 | ForEach-Object { '  ' + $_ }) -join $nl)
        if ([bool]$I.Dirty) {
            Add-NtAlert -State $State -Level 'info' -Text ('Update available ({0} commits), but this folder has uncommitted changes - commit or stash them, then Ctrl+L -> "check for updates"' -f $I.Behind)
            [void][System.Windows.Forms.MessageBox]::Show(($what + $nl + $nl + 'Your folder has uncommitted changes, so the tool will not pull. Commit or stash them first, then check again (Ctrl+L -> "check for updates").'), 'Network tool update', 'OK', 'Information')
            return
        }
    } else {
        $notes = [string]$I.Notes; if ($notes.Length -gt 900) { $notes = $notes.Substring(0, 900) + ' ...' }
        $what = ('Version {0} is available (you have {1}).' -f $I.Latest, $I.Current) + $(if ($notes -ne '') { $nl + $nl + $notes } else { '' })
    }
    $q = $what + $nl + $nl + 'Update now and restart the tool?' + $nl + 'Yes = update now     No = ask again next time     Cancel = skip this version'
    $ans = [System.Windows.Forms.MessageBox]::Show($q, 'Network tool - update available', [System.Windows.Forms.MessageBoxButtons]::YesNoCancel, [System.Windows.Forms.MessageBoxIcon]::Question)
    if ($ans -eq [System.Windows.Forms.DialogResult]::Cancel) { $State.Settings['UpdateSkip'] = [string]$I.Latest; try { Save-NtAppSettings -State $State } catch { }; return }
    if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { return }
    $script:UpdInfo = $I
    Add-NtAlert -State $State -Level 'info' -Text ('Updating to {0}...' -f $I.Latest)
    $bk = ''; try { $bk = Get-NtDataFile -State $State -Name 'backups' } catch { }
    if ([string]$bk -eq '') { $bk = Join-Path $root 'Data\backups' }
    $script:UpdApplyJob = Start-NtWorker -Runspace $State.Runspaces.Guard -Modules (Get-UpdModules) -Command 'Invoke-NtUpdateApply' -Arguments @{ Root = [string]$root; Mode = [string]$I.Mode; ZipUrl = [string]$I.ZipUrl; BackupDir = [string]$bk; Current = [string]$I.Current }
}
# Restart on the new code. As the exe: a small helper waits for this copy to close, rebuilds
# NETWORK_TOOL.exe from the updated files (Build-Exe.ps1) and starts it again.
function Restart-AfterUpdate {
    try { if (-not $State.SkipSave) { Save-NtPresence -State $State; Save-NtApStats -State $State } } catch { }
    if ($script:ExePath -ne '') {
        $build = Join-Path $root 'Build-Exe.ps1'
        $helper = Join-Path ([System.IO.Path]::GetTempPath()) ('nettool-update-{0}.ps1' -f [Guid]::NewGuid().ToString('N').Substring(0, 8))
        $body = @(
            ('$p = {0}' -f $PID),
            'try { Wait-Process -Id $p -Timeout 60 -ErrorAction SilentlyContinue } catch { }',
            ('$exe = ''{0}''' -f $script:ExePath.Replace("'", "''")),
            ('$build = ''{0}''' -f $build.Replace("'", "''")),
            'if (Test-Path -LiteralPath $build) { & (Join-Path $env:SystemRoot ''System32\WindowsPowerShell\v1.0\powershell.exe'') -NoProfile -ExecutionPolicy Bypass -File $build -NoStartMenu -NoPrompt *> (Join-Path $env:TEMP ''nettool-update-build.log'') }',
            # the build writes NETWORK_TOOL.exe next to Build-Exe.ps1 (older versions were called NetworkTool.exe)
            ('$new = ''{0}''' -f (Join-Path $root 'NETWORK_TOOL.exe').Replace("'", "''")),
            'if (Test-Path -LiteralPath $new) { $exe = $new }',
            'Start-Process -FilePath $exe',
            'Remove-Item -LiteralPath $MyInvocation.MyCommand.Path -Force -ErrorAction SilentlyContinue'
        )
        [System.IO.File]::WriteAllLines($helper, [string[]]$body)
        Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -WindowStyle Hidden -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $helper)
    } else {
        Start-NtSelfCopy -Admin $false
    }
    $script:ReallyExit = $true
    $form.Close()
}

# ---- rebuild reminder: the code next to NETWORK_TOOL.exe is newer than the exe
$script:NextRebuildCheck = (Get-Date).AddSeconds(45)
$script:RebuildTold = $false
function Test-RebuildNeeded {
    if ($script:RebuildTold -or -not [bool]$State.Settings['RebuildReminder'] -or (Get-Date) -lt $script:NextRebuildCheck) { return }
    $script:NextRebuildCheck = (Get-Date).AddMinutes(30)
    $exe = $script:ExePath
    if ($exe -eq '') { $exe = Join-Path $root 'NETWORK_TOOL.exe' }
    if (-not (Test-Path -LiteralPath $exe)) { return }
    $codeDir = Split-Path -Parent $exe
    if (-not (Test-Path -LiteralPath (Join-Path $codeDir 'Network_tool.ps1'))) { return }
    $files = @(Get-Item -LiteralPath (Join-Path $codeDir 'Network_tool.ps1')) + @(Get-ChildItem -LiteralPath (Join-Path $codeDir 'Modules') -Recurse -File -ErrorAction SilentlyContinue)
    foreach ($x in 'speed-servers.json', 'Launcher\NetworkTool.cs') { $f = Join-Path $codeDir $x; if (Test-Path -LiteralPath $f) { $files += @(Get-Item -LiteralPath $f) } }
    $newest = @($files | Sort-Object LastWriteTime -Descending)[0]
    $built = (Get-Item -LiteralPath $exe).LastWriteTime
    if ($null -eq $newest -or $newest.LastWriteTime -le $built.AddMinutes(1)) { return }
    $script:RebuildTold = $true
    $msg = ('The code has changed since NETWORK_TOOL.exe was built ({0} is from {1}, the exe from {2}). Run Build-Exe.ps1 to update the exe.' -f $newest.Name, $newest.LastWriteTime.ToString('yyyy-MM-dd HH:mm'), $built.ToString('yyyy-MM-dd HH:mm'))
    Add-NtAlert -State $State -Level 'info' -Text $msg
    try { Set-NtAssistantSay -State $State -Text ('Psst! My code is newer than NETWORK_TOOL.exe. Run Build-Exe.ps1 so the exe gets the new stuff{0}' -f $(if ($script:ExePath -ne '') { ', then restart me.' } else { '.' })) -Mood 'happy' } catch { }
}


# Stop / resume all monitoring (button in the APP USAGE box): no pings, scans, name lookups, port
# probes, health / Wi-Fi checks, watches, scheduled tests or tasks while paused. Tools you start
# yourself still work. The paused time is treated like sleep, so it is not counted as an outage
# or as devices being offline.
$script:UserPaused = $false
$script:UserPausedAt = [DateTime]::MinValue

# Pause = quiet: stops every background job and tool that talks to the network, the path trace and
# a running speed test, closes kept-alive web connections and the phone dashboard (via
# Sync-NtDashboard), and lets Windows clean up the sockets of the stopped jobs. Returns how many
# of the tool's own connections / sockets went away.
function Close-AppConnections {
    $before = 0
    try { $before = @(Get-NtAppSockets | Where-Object { [int]$_[6] -eq $PID -and [string]$_[5] -ne 'TIME_WAIT' }).Count } catch { }
    # background jobs of the main timer
    foreach ($n in 'ScanJob', 'ResJob', 'IntelJob', 'HealthJob', 'ChecksJob', 'WifiJob', 'MdnsJob', 'RouteJob', 'BtJob', 'PoeJob', 'OuiJob', 'PublicJob', 'VpnJob') {
        $w = Get-Variable -Scope Script -Name $n -ValueOnly -ErrorAction SilentlyContinue
        if ($null -ne $w) { try { Stop-NtWorker $w } catch { }; Set-Variable -Scope Script -Name $n -Value $null }
    }
    try { $btnScan.Enabled = $true } catch { }
    try { if ($null -ne $State.Mqtt -and $null -ne $State.Mqtt.Job) { Stop-NtWorker $State.Mqtt.Job; $State.Mqtt.Job = $null } } catch { }
    # tools you started, the path trace, a speed test
    try { Stop-NtAllToolJobs } catch { }
    try { if ($null -ne $State.Mon.Path -and [bool]$State.Mon.Path.Running) { Stop-NtPath -State $State } } catch { }
    try { if (Test-NtSpeedRunning $State) { Stop-NtSpeedRun -State $State } } catch { }
    # kept-alive web connections, then the sockets left behind by the stopped jobs
    [void](Close-NtHttpPool -Paused $true)
    try { [GC]::Collect(); [GC]::WaitForPendingFinalizers(); [GC]::Collect() } catch { }
    [void](Close-NtHttpPool -Paused $true)
    if ($script:TcpResetAllowed) { if ((Reset-NtOwnTcp) -lt 0) { $script:TcpResetAllowed = $false } }
    $after = 0
    try { $after = @(Get-NtAppSockets | Where-Object { [int]$_[6] -eq $PID -and [string]$_[5] -ne 'TIME_WAIT' }).Count } catch { }
    # stopped jobs finish a moment later: clean up once more after 3 seconds
    try {
        $t = New-Object System.Windows.Forms.Timer
        $t.Interval = 3000
        $t.Add_Tick({ param($sender, $e) try { $sender.Stop(); $sender.Dispose() } catch { }; if ($script:UserPaused) { [void](Close-NtHttpPool -Paused $true); try { [GC]::Collect(); [GC]::WaitForPendingFinalizers() } catch { }; [void](Close-NtHttpPool -Paused $true) } })
        $t.Start()
    } catch { }
    [Math]::Max(0, $before - $after)
}
function Set-MonitoringPaused {
    param([bool]$Paused, [string]$Reason = '', [bool]$ByUser = $true, [bool]$Quiet = $false)
    # pressed by you: remembered for this network (paused here / monitored here), also next session
    if ($ByUser) { if ($Paused) { Set-NetworkPauseMemory -Paused $true } else { Set-NetworkPauseMemory -Paused $false } }
    if ($Paused -eq $script:UserPaused) { return }
    $script:UserPaused = $Paused
    $State.MonPaused = $Paused
    if ($Paused) {
        $script:UserPausedAt = Get-Date
        $script:PauseSweepAt = (Get-Date).AddSeconds(5)
        $script:PauseKidsDone = $false
        $closed = 0
        try { $closed = Close-AppConnections } catch { Write-GuiError 'Close connections' $_ }
        $why = $(if ($Reason -ne '') { $Reason } else { 'Monitoring paused (press the button in APP USAGE to resume)' })
        if (-not $Quiet) { Add-NtAlert -State $State -Level 'info' -Text ('{0}{1}' -f $why, $(if ($closed -gt 0) { ('; closed {0} open connection(s)' -f $closed) } else { '' })) }
    } else {
        $from = $script:UserPausedAt
        $to = Get-Date
        try { if (($to - $from).TotalSeconds -ge 60) { Register-NtSleep -State $State -From $from -To $to } } catch { }
        [void](Close-NtHttpPool -Paused $false)            # normal keep-alive again
        if ($State.HasData) { $State.NextScan = (Get-Date).AddSeconds(2) } else { try { Start-Scan $true } catch { } }
        Add-NtAlert -State $State -Level 'info' -Text $(if ($Reason -ne '') { $Reason } else { ('Monitoring {0}' -f $(if (($to - $from).TotalSeconds -ge 60) { 'resumed after ' + (Format-NtDuration ([int]($to - $from).TotalSeconds)) } else { 'started' })) })
    }
    # web test tabs keep loading (ads, live widgets): closed while paused
    try { if ($Paused) { Suspend-NtWebTabs -State $State -Keep $null } else { Resume-NtWebTabs -State $State } } catch { Write-GuiError 'Pause web tabs' $_ }
    Sync-Paused
    Set-NtAppUsageToggle -Paused $Paused
    try { $miPauseMon.Checked = $Paused } catch { }
    try { Sync-NtDashboard -State $State } catch { }
    try { $appUsage.Invalidate() } catch { }
}

# While paused: every 10 seconds close kept-alive web connections again and let Windows clean up
# sockets of stopped jobs; as administrator also reset any TCP connection the tool still has; and
# end the speed-test web view processes once their tabs are closed.
$script:PauseSweepAt = [DateTime]::MinValue
$script:PauseKidsDone = $true
$script:TcpResetAllowed = $true
function Invoke-PauseSweep {
    if (-not $script:UserPaused -or (Get-Date) -lt $script:PauseSweepAt) { return }
    # an update check or download in progress keeps its connection (it ends by itself), and so
    # does a command you run in the Terminal tab (it runs inside this process)
    if ($null -ne $script:UpdJob -or $null -ne $script:UpdApplyJob) { return }
    try { if (Test-NtTerminalBusy) { return } } catch { }
    try { if (Test-NtSecBusy) { return } } catch { }
    $script:PauseSweepAt = (Get-Date).AddSeconds(10)
    [void](Close-NtHttpPool -Paused $true)
    try { [GC]::Collect(); [GC]::WaitForPendingFinalizers() } catch { }
    if ($script:TcpResetAllowed) { $n = Reset-NtOwnTcp; if ($n -lt 0) { $script:TcpResetAllowed = $false } elseif ($n -gt 0) { Write-NtLog ('Paused: reset {0} remaining TCP connection(s)' -f $n) } }
    if (-not $script:PauseKidsDone) {
        $script:PauseKidsDone = $true
        try {
            # the Browser tab is yours (like the terminal): its Edge processes stay
            $keep = @(); try { $keep = @(Get-NtBrowserPids) } catch { }
            foreach ($k in @(Get-CimInstance -ClassName Win32_Process -Filter ('ParentProcessId={0}' -f $PID) -ErrorAction Stop | Where-Object { [string]$_.Name -match '(?i)webview' -and $keep -notcontains [int]$_.ProcessId })) {
                try { Stop-Process -Id ([int]$k.ProcessId) -Force -ErrorAction Stop; Write-NtLog ('Paused: closed web view process {0}' -f $k.ProcessId) } catch { }
            }
        } catch { }
    }
}
