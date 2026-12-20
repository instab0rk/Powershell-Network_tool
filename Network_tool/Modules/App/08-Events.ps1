# Network_tool.ps1, part 08 - Events, ISP report, tray menu, start with Windows, settings hooks.
# Dot-sourced in order by Network_tool.ps1: it runs in the script's own scope, so its variables
# and functions are shared with every other part. Not meant to be run on its own. ASCII only.

# ------------------------------------------------------------------ events
$canvas.Add_Paint({
    param($sender, $e)
    try {
        [void](Invoke-NtCachedPaint $sender $e {
            param($g)
            $s = Get-NtUiScale
            $g.ScaleTransform([single]$s, [single]$s)
            Invoke-NtDrawTopology -State (Get-TopoState) -Graphics $g
        })
    } catch { Write-GuiError 'Paint (topology)' $_ }
})

$statsPanel.Add_Paint({
    param($sender, $e)
    try {
        [void](Invoke-NtCachedPaint $sender $e {
            param($g)
            $s = Get-NtUiScale
            $g.ScaleTransform([single]$s, [single]$s)
            Invoke-NtDrawStats -State $State -Graphics $g -Width ([int]($statsPanel.Width / $s))
        })
    } catch { Write-GuiError 'Paint (stats)' $_ }
})

$canvas.Add_MouseMove({
    param($sender, $e)
    try {
        $s = Get-NtUiScale
        $ts = Get-TopoState
        $n = Find-NtNode -State $ts -Point (New-Object System.Drawing.Point([int]($e.X / $s), [int]($e.Y / $s)))
        if (-not [object]::ReferenceEquals($n, $ts.Hover)) {
            $ts.Hover = $n
            if ($null -ne $n) {
                $canvas.Cursor = [System.Windows.Forms.Cursors]::Hand
                $tooltip.SetToolTip($canvas, [string]$n.Tip)
            } else {
                $canvas.Cursor = [System.Windows.Forms.Cursors]::Default
                $tooltip.SetToolTip($canvas, '')
            }
        }
    } catch { Write-GuiError 'MouseMove' $_ }
})

# right-click a device on the map: the same menu as in LAN details
function Show-TopoDeviceMenu {
    param($Node, [System.Drawing.Point]$At)
    $script:MenuRow = $null
    if ($null -eq $Node -or $null -eq $Node.Device -or [string]$Node.Key -eq '') { return }
    $ip = [string]$Node.Key
    $row = $null
    foreach ($r in @(Get-NtInfoRows -State $State)) { if ([string]$r.IP -eq $ip) { $row = $r; break } }
    if ($null -eq $row) { return }
    $script:MenuRow = $row
    $infoMenu.Show($canvas, $At)
}
$infoMenu.Add_Closed({
    param($sender, $e)
    # the click handler of a menu item runs after Closed: clear the map's device a moment later
    try {
        if ($null -ne $script:MenuRow) {
            $t = New-Object System.Windows.Forms.Timer
            $t.Interval = 300
            $t.Add_Tick({ param($ts2, $te) try { $ts2.Stop(); $ts2.Dispose() } catch { }; if (-not $infoMenu.Visible) { $script:MenuRow = $null } })
            $t.Start()
        }
    } catch { }
})

$canvas.Add_MouseClick({
    param($sender, $e)
    try {
        $s = Get-NtUiScale
        $ts = Get-TopoState
        $ts.Selected = Find-NtNode -State $ts -Point (New-Object System.Drawing.Point([int]($e.X / $s), [int]($e.Y / $s)))
        $ts.SelKey = ''
        if ($null -ne $ts.Selected) { $ts.SelKey = [string]$ts.Selected.Key }
        $ts.LastDetail = Get-NtNodeDetail -State $ts -Node $ts.Selected
        $details.Text = $ts.LastDetail
        $canvas.Invalidate()
        $statsPanel.Invalidate()
        if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Right -and $null -ne $ts.Selected) { Show-TopoDeviceMenu $ts.Selected $e.Location }
    } catch { Write-GuiError 'MouseClick' $_ }
})

$script:CanvasTick = [System.Diagnostics.Stopwatch]::StartNew()
$scroll.Add_Resize({
    try {
        if (-not $State.HasData) { return }
        if (Test-NtUiBusy) { $script:CanvasPending = $true; return }
        $script:CanvasTick.Restart()
        $script:CanvasPending = $false
        Update-Canvas
    } catch { Write-GuiError 'Resize' $_ }
})

# ---- ISP report
function New-IspReportFile {
    $days = [Microsoft.VisualBasic.Interaction]::InputBox('How many days should the report cover? (1-30)', 'ISP report', '7')
    if ([string]::IsNullOrWhiteSpace($days)) { return }
    $n = 7
    if (-not [int]::TryParse($days.Trim(), [ref]$n)) { $n = 7 }
    $n = [Math]::Max(1, [Math]::Min(30, $n))

    $set = $State.Settings
    if ([double]$set.SubscribedDown -le 0) {
        $ans = [Microsoft.VisualBasic.Interaction]::InputBox('Your subscribed speed in Mbit/s as download/upload, e.g. 500/500. Leave empty to skip. (Saved in Data\settings.json)', 'ISP report', '')
        if ($ans -match '^\s*(\d+(?:[.,]\d+)?)\s*/\s*(\d+(?:[.,]\d+)?)\s*$') {
            $set.SubscribedDown = ConvertTo-NtDouble $Matches[1]
            $set.SubscribedUp = ConvertTo-NtDouble $Matches[2]
            Save-NtAppSettings -State $State
            Update-NtSettingsUi
        }
    }
    $dlg = New-Object System.Windows.Forms.SaveFileDialog
    $dlg.Filter = 'PNG image|*.png'
    $dlg.FileName = ('isp-report_{0}d_{1}.png' -f $n, (Get-Date).ToString('yyyy-MM-dd'))
    if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $rep = New-NtIspReport -State $State -Days $n -SubDown ([double]$set.SubscribedDown) -SubUp ([double]$set.SubscribedUp)
    try {
        $rep.Bitmap.Save($dlg.FileName, [System.Drawing.Imaging.ImageFormat]::Png)
    } finally { $rep.Bitmap.Dispose() }
    $txt = [System.IO.Path]::ChangeExtension($dlg.FileName, '.txt')
    [System.IO.File]::WriteAllText($txt, [string]$rep.Text, (New-Object System.Text.UTF8Encoding($false)))
    $State.Summary = 'Saved ' + $dlg.FileName + ' and ' + [System.IO.Path]::GetFileName($txt)
    Write-NtLog ('ISP report saved: {0}' -f $dlg.FileName)
    try { Start-Process -FilePath $dlg.FileName } catch { }
}

# ---- tray mode and start with Windows
$startupLink = Join-Path ([Environment]::GetFolderPath('Startup')) 'Network tool.lnk'

function Test-StartWithWindows { Test-Path -LiteralPath $startupLink }

function Set-StartWithWindows {
    param([bool]$Enable)
    if (-not $Enable) {
        if (Test-Path -LiteralPath $startupLink) { Remove-Item -LiteralPath $startupLink -Force }
        Write-NtLog 'Start with Windows: off'
        return
    }
    $scriptPath = $script:MainScriptPath
    if (-not $scriptPath) { $scriptPath = Join-Path $appDir 'Network_tool.ps1' }
    $shell = New-Object -ComObject WScript.Shell
    $lnk = $shell.CreateShortcut($startupLink)
    $launcher = $script:ExePath
    if ($launcher -eq '') { $launcher = Join-Path $root 'NETWORK_TOOL.exe' }
    if (Test-Path -LiteralPath $launcher) {
        $lnk.TargetPath = $launcher
        $lnk.Arguments = '-StartMinimized'
        $lnk.IconLocation = ('{0},0' -f $launcher)
    } else {
        $lnk.TargetPath = (Join-Path $PSHOME 'powershell.exe')
        $lnk.Arguments = ('-STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Detached -StartMinimized' -f $scriptPath)
        if ([string]$script:AppIconPath -ne '' -and (Test-Path -LiteralPath $script:AppIconPath)) { $lnk.IconLocation = ('{0},0' -f $script:AppIconPath) }
    }
    $lnk.WorkingDirectory = $root
    $lnk.Description = 'Network tool (starts minimized in the system tray)'
    $lnk.Save()
    [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
    Write-NtLog ('Start with Windows: on ({0})' -f $startupLink)
}

function Hide-ToTray {
    if ($form.Visible -and -not $State.SkipSave) { Save-WindowPlacement }
    $form.Hide()
    if (-not $script:TrayHintShown) {
        $script:TrayHintShown = $true
        try { $notify.ShowBalloonTip(4000, 'Network tool', 'Still monitoring in the background. Double-click the tray icon to open; right-click it and choose Exit to quit.', [System.Windows.Forms.ToolTipIcon]::Info) } catch { }
    }
}

function Show-FromTray {
    $form.Show()
    if ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Minimized) { $form.WindowState = [System.Windows.Forms.FormWindowState]::Normal }
    $form.Activate()
}

$trayMenu = New-Object System.Windows.Forms.ContextMenuStrip
$miOpen = $trayMenu.Items.Add('Open Network tool')
$miOpen.Font = New-Object System.Drawing.Font($miOpen.Font, [System.Drawing.FontStyle]::Bold)
$miSpeed = $trayMenu.Items.Add('Run speed + loss test now')
$miReport = $trayMenu.Items.Add('ISP report...')
$miRouter = $trayMenu.Items.Add('Router admin page')
$miPinned = New-Object System.Windows.Forms.ToolStripMenuItem('Pinned')
[void]$trayMenu.Items.Add($miPinned)
[void]$trayMenu.Items.Add('-')
$miRouter.Add_Click({ try { $u = Get-NtRouterAdminUrl -State $State; if ($u -ne '') { [void](Open-NtWebUrl $u) } } catch { Write-GuiError 'Router admin page' $_ } })
$trayMenu.Add_Opening({
    try {
        $miPinned.DropDownItems.Clear()
        $any = $false
        foreach ($p in @(Get-Pins)) {
            if ($p.StartsWith('dev:')) {
                $k = $p.Substring(4)
                $d = Get-PinDevice $k
                if ($null -eq $d) { continue }
                $any = $true
                $mi = New-Object System.Windows.Forms.ToolStripMenuItem(('{0}  ({1}){2}' -f $d.Name, $d.IP, $(if ($d.Online) { '' } else { ' - offline' })))
                foreach ($a in @(@('Show in LAN details', 'show'), @('Wake up (Wake-on-LAN)', 'wake'), @('Ping until stopped', 'ping'), @('Open web page', 'web'), @('Remote Desktop', 'rdp'))) {
                    if ([string]$a[1] -eq 'wake' -and [string]$d.Mac -eq '') { continue }
                    $sub = New-Object System.Windows.Forms.ToolStripMenuItem([string]$a[0])
                    $sub.Tag = ('{0}|{1}' -f $k, $a[1])
                    $sub.Add_Click({ param($sender, $e) try { $t = ([string]$sender.Tag).Split('|'); Invoke-PinAction $t[0] $t[1] } catch { Write-GuiError 'Pinned' $_ } })
                    [void]$mi.DropDownItems.Add($sub)
                }
                [void]$miPinned.DropDownItems.Add($mi)
            } elseif ($p.StartsWith('tool:')) {
                $k = $p.Substring(5)
                $nm = $k
                foreach ($t in @(Get-NtToolCatalog)) { if ([string]$t.Key -eq $k) { $nm = [string]$t.Name } }
                $any = $true
                $mi = New-Object System.Windows.Forms.ToolStripMenuItem(('Tool: {0}' -f $nm))
                $mi.Tag = $k
                $mi.Add_Click({ param($sender, $e) try { Show-FromTray; $tabs.SelectedTab = $pageTools; Show-NtTool -State $State -Key ([string]$sender.Tag) } catch { Write-GuiError 'Pinned' $_ } })
                [void]$miPinned.DropDownItems.Add($mi)
            }
        }
        if (-not $any) {
            $mi = New-Object System.Windows.Forms.ToolStripMenuItem('Right-click a device (LAN details) or a tool to pin it')
            $mi.Enabled = $false
            [void]$miPinned.DropDownItems.Add($mi)
        }
    } catch { }
})
$miPauseMon = New-Object System.Windows.Forms.ToolStripMenuItem('Pause all monitoring')
$miKnownNets = New-Object System.Windows.Forms.ToolStripMenuItem('Known networks...')
$miKnownNets.Add_Click({ try { Show-FromTray; Show-KnownNetworks } catch { Write-GuiError 'Known networks' $_ } })
$miPauseMon.Add_Click({ try { Set-MonitoringPaused (-not $script:UserPaused) } catch { Write-GuiError 'Pause monitoring' $_ } })
$miStartup = New-Object System.Windows.Forms.ToolStripMenuItem('Start with Windows (minimized)')
$miStartup.CheckOnClick = $true
$miStartup.Checked = (Test-StartWithWindows)
# keep the startup shortcut's icon in step with the theme
if ($miStartup.Checked) { try { Set-StartWithWindows $true } catch { } }
[void]$trayMenu.Items.Add($miPauseMon)
[void]$trayMenu.Items.Add($miKnownNets)
[void]$trayMenu.Items.Add($miStartup)
$miMinTray = New-Object System.Windows.Forms.ToolStripMenuItem('Minimize to tray')
$miMinTray.CheckOnClick = $true
$miMinTray.Checked = [bool]$State.Settings.TrayOnMinimize
[void]$trayMenu.Items.Add($miMinTray)
$miCloseTray = New-Object System.Windows.Forms.ToolStripMenuItem('Close button keeps it running in the tray')
$miCloseTray.CheckOnClick = $true
$miCloseTray.Checked = [bool]$State.Settings.CloseToTray
[void]$trayMenu.Items.Add($miCloseTray)
$miCloseTray.Add_CheckedChanged({ try { $State.Settings.CloseToTray = [bool]$miCloseTray.Checked; Save-NtAppSettings -State $State; Update-NtSettingsUi } catch { } })
$miDash = New-Object System.Windows.Forms.ToolStripMenuItem('Phone dashboard')
$miDashCopy = New-Object System.Windows.Forms.ToolStripMenuItem('Copy link')
$miDashOpen = New-Object System.Windows.Forms.ToolStripMenuItem('Open in browser')
$miDashOn = New-Object System.Windows.Forms.ToolStripMenuItem('Enabled')
[void]$miDash.DropDownItems.AddRange(@($miDashOn, $miDashCopy, $miDashOpen))
$miDash.Add_DropDownOpening({ try { $miDashOn.Checked = [bool]$State.Settings['DashboardEnabled']; $miDashCopy.Enabled = $miDashOn.Checked; $miDashOpen.Enabled = $miDashOn.Checked } catch { } })
$miDashOn.Add_Click({
    try {
        $State.Settings['DashboardEnabled'] = -not [bool]$State.Settings['DashboardEnabled']
        & $State.Hooks.SaveSettings
        Sync-NtDashboard -State $State
    } catch { Write-GuiError 'Phone dashboard' $_ }
})
$miDashCopy.Add_Click({ try { [System.Windows.Forms.Clipboard]::SetText((Get-NtDashUrl -State $State)); $State.Summary = 'Dashboard link copied: ' + (Get-NtDashUrl -State $State) } catch { } })
$miDashOpen.Add_Click({ try { Start-Process (Get-NtDashUrl -State $State) } catch { } })
[void]$trayMenu.Items.Add($miDash)
$miTheme = New-Object System.Windows.Forms.ToolStripMenuItem('Colour theme')
foreach ($tn in (Get-NtThemeNames)) {
    $mi = New-Object System.Windows.Forms.ToolStripMenuItem($tn)
    $mi.Tag = $tn
    $mi.Checked = ($tn -eq (Get-NtThemeName))
    $mi.Add_Click({
        param($sender, $e)
        try {
            $State.Settings['Theme'] = [string]$sender.Tag
            & $State.Hooks.SaveSettings
            & $State.Hooks.ApplySettings
        } catch { Write-GuiError 'Theme' $_ }
    })
    [void]$miTheme.DropDownItems.Add($mi)
}
[void]$trayMenu.Items.Add($miTheme)
[void]$trayMenu.Items.Add('-')
$miExit = $trayMenu.Items.Add('Exit')
$notify.ContextMenuStrip = $trayMenu

$miOpen.Add_Click({ try { Show-FromTray } catch { Write-GuiError 'Tray open' $_ } })
$miSpeed.Add_Click({
    try {
        $script:SpeedTrigger = 'Manual'
        Start-NtSpeedRun -State $State
        $notify.ShowBalloonTip(3000, 'Network tool', 'Speed + loss test started.', [System.Windows.Forms.ToolTipIcon]::Info)
    } catch { Write-GuiError 'Tray speed test' $_ }
})
$miReport.Add_Click({ try { Show-FromTray; New-IspReportFile } catch { Write-GuiError 'ISP report' $_ } })
$State.Settings.StartWithWindows = [bool]$miStartup.Checked
$miStartup.Add_CheckedChanged({
    try {
        if ((Test-StartWithWindows) -ne [bool]$miStartup.Checked) { Set-StartWithWindows ([bool]$miStartup.Checked) }
        $State.Settings.StartWithWindows = [bool]$miStartup.Checked
        Save-NtAppSettings -State $State; Update-NtSettingsUi
    } catch { Write-GuiError 'Start with Windows' $_ }
})
$miMinTray.Add_CheckedChanged({ try { $State.Settings.TrayOnMinimize = [bool]$miMinTray.Checked; Save-NtAppSettings -State $State; Update-NtSettingsUi } catch { } })
$miExit.Add_Click({ try { $script:ReallyExit = $true; $form.Close() } catch { } })

$form.Add_Resize({
    try {
        if ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Minimized -and $miMinTray.Checked) { Hide-ToTray }
    } catch { Write-GuiError 'Minimize' $_ }
})

# ---- settings hooks (called from the Settings tab)
$State.Hooks.SaveSettings = { Save-NtAppSettings -State $State; Update-NtSettingsUi }
$State.Hooks.ApplySettings = {
    $set = $State.Settings
    $uiKey = ('{0}|{1}' -f $set['UiZoom'], $set['UiDensity'])
    if ($uiKey -ne $script:UiKey) { $script:UiKey = $uiKey; try { Update-UiScale -Force } catch { } }
    $State.ProbeHost = [string]$set.ProbeHost
    $chkAuto.Text = ('Auto-scan ({0} s)' -f $set.ScanInterval)
    if ([double]$set.SpeedTestHours -ne [double]$State.Sched.AppliedHours) {
        $State.Sched.AppliedHours = [double]$set.SpeedTestHours
        $State.Sched.NextAutoSpeed = (Get-Date).AddHours([double]$set.SpeedTestHours)
    }
    $miMinTray.Checked = [bool]$set.TrayOnMinimize
    $miCloseTray.Checked = [bool]$set.CloseToTray
    if ($miStartup.Checked -ne [bool]$set.StartWithWindows) { $miStartup.Checked = [bool]$set.StartWithWindows }
    $State.Mon.NotifyOn = [bool]$set.DesktopNotify
    $mon.Health.Notify.Checked = [bool]$set.DesktopNotify
    $State.PGUi.Box.Text = [string]$set.PingTargets
    Set-NtPingTargets -State $State -Spec ([string]$set.PingTargets)
    try { Sync-NtDashboard -State $State } catch { Write-GuiError 'Phone dashboard' $_ }
    Write-NtLog 'Settings applied'
    # a new colour theme switches at once
    $want = ([string]$set.Theme).ToLower()
    if ($want -ne '' -and $want -ne (Get-NtThemeName)) { try { Set-LiveTheme $want } catch { Write-GuiError 'Colour theme' $_ } }
}
$State.Hooks.FlushData = {
    try { Save-NtAppSettings -State $State } catch { }
    try { Save-NtInventory -State $State } catch { }
    try { Save-NtPresence -State $State } catch { }
    try { Save-NtApStats -State $State } catch { }
}
$State.Hooks.PauseAll = { try { $timer.Stop() } catch { } }
$State.Hooks.ResumeAll = { try { $timer.Start() } catch { } }
$State.Hooks.Restart = {
    try {
        if (-not $State.SkipSave) {
            try { Save-NtPresence -State $State } catch { }
            try { Save-NtApStats -State $State } catch { }
        }
        # hidden: no console window for the new copy (the GUI is the only window); it waits for this one to close
        Start-NtSelfCopy -Admin $false
        # ReallyExit makes FormClosing skip the hide-to-tray step; the "close to tray" setting itself
        # must stay untouched, or the new copy would start with it switched off
        $script:ReallyExit = $true
        $form.Close()
    } catch { Write-GuiError 'Restart' $_ }
}
$State.Hooks.TestRemote = {
    param([string]$Which)
    Send-NtRemoteNow -State $State -Only $Which -Level 'warn' -Title ('Network tool test from {0}' -f [Environment]::MachineName) -Text ('Test message sent {0}. Alerts from the network tool will arrive here.' -f (Get-Date).ToString('yyyy-MM-dd HH:mm'))
    Write-NtLog ('Test message sent to {0}' -f $Which)
}
$State.Hooks.SendSummary = {
    $sum = Get-NtDailySummary -State $State
    Send-NtRemoteNow -State $State -Title $sum.Title -Text $sum.Text -Level 'info'
    try { $notify.ShowBalloonTip(8000, $sum.Title, ([string]$sum.Short), [System.Windows.Forms.ToolTipIcon]::Info) } catch { }
    try {
        $f = Join-Path $dataDir 'daily-summaries.log'
        [System.IO.File]::AppendAllText($f, ('== {0}{1}{2}{1}{1}' -f $sum.Title, [Environment]::NewLine, $sum.Text.Replace("`n", [Environment]::NewLine)))
    } catch { }
    Write-NtLog ('Daily summary: ' + $sum.Short)
}
try { Sync-NtDashboard -State $State } catch { Write-GuiError 'Phone dashboard' $_ }
$State.Hooks.SendWeekly = {
    $sum = Get-NtWeeklySummary -State $State
    Send-NtRemoteNow -State $State -Title $sum.Title -Text $sum.Text -Level 'info'
    try { $notify.ShowBalloonTip(8000, $sum.Title, ([string]$sum.Short), [System.Windows.Forms.ToolTipIcon]::Info) } catch { }
    try {
        $f = Get-NtDataFile -State $State -Name 'weekly-reports.log'
        if ($f) { [System.IO.File]::AppendAllText($f, ('== {0}{1}{2}{1}{1}' -f $sum.Title, [Environment]::NewLine, $sum.Text.Replace("`n", [Environment]::NewLine))) }
    } catch { }
    Write-NtLog ('Weekly report: ' + $sum.Short)
}
$mon.Health.Notify.Checked = [bool]$State.Settings.DesktopNotify
$State.Mon.NotifyOn = [bool]$State.Settings.DesktopNotify

$mon.Health.WatchSite.Add_Click({
    try {
        $site = [Microsoft.VisualBasic.Interaction]::InputBox('Website to watch (e.g. example.com). The tool warns before its HTTPS certificate or domain registration expires.', 'Watch a website', '')
        if ([string]$site -eq '') { return }
        $err = Add-NtSiteWatch -State $State -Site $site
        if ($err -ne '') { [void][System.Windows.Forms.MessageBox]::Show($err, 'Watch a website'); return }
        $script:LastHealth = [DateTime]::MinValue
        $mon.Health.Canvas.Invalidate()
    } catch { Write-GuiError 'Watch website' $_ }
})
$mon.Health.Report.Add_Click({ try { New-IspReportFile } catch { Write-GuiError 'ISP report' $_ } })
