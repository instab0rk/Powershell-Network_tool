# Network_tool.ps1, part 14 - Start-up steps, closing, and the message loop.
# Dot-sourced in order by Network_tool.ps1: it runs in the script's own scope, so its variables
# and functions are shared with every other part. Not meant to be run on its own. ASCII only.

$form.Add_Shown({
    $script:StartMarks['window shown'] = $script:StartClock.ElapsedMilliseconds
    Close-Splash
    try { Update-FormTitle } catch { }
    # opens as a window (the size and place it had); full screen at start only when switched on
    try { if ([string]$State.Settings['StartWindowMode'] -eq 'Full screen' -and -not $StartMinimized) { Set-FullScreen $true } } catch { }
    try { Enable-SmoothDrawing $form } catch { }
    try { $form.Activate() } catch { }
    # The timer drives everything (it also collects the scan result), so it starts first and every
    # other startup step runs on its own: one failing step can no longer freeze the tool.
    try { $timer.Start() } catch { Write-GuiError 'Startup: timer' $_ }
    $steps = @(
        @{ Name = 'network check';   Run = { Initialize-MonitorGate } },
        @{ Name = 'first run';       Run = { if (-not $StartMinimized) { [void]$form.BeginInvoke([Action]{ try { Show-FirstRunNotify } catch { Write-GuiError 'First run' $_ } }) } } },
        @{ Name = 'first scan';      Run = { if (-not $script:UserPaused) { Start-Scan $true } } },
        @{ Name = 'export button';   Run = { Update-ExportButton } },
        @{ Name = 'schedule';        Run = { Write-NtLog ('Automatic speed + loss test scheduled for {0}' -f $State.Sched.NextAutoSpeed.ToString('yyyy-MM-dd HH:mm')) } },
        @{ Name = 'history';         Run = { $script:HistJob = Start-NtHistoryLoad -State $State -Runspace $State.Runspaces.History } },
        @{ Name = 'canvas';          Run = { Update-Canvas } },
        @{ Name = 'start minimized'; Run = { if ($StartMinimized) { $form.WindowState = [System.Windows.Forms.FormWindowState]::Minimized; Hide-ToTray } } }
    )
    foreach ($step in $steps) {
        try { & $step.Run } catch { Write-GuiError ('Startup: ' + $step.Name) $_ }
    }
    $script:StartMarks['startup steps done'] = $script:StartClock.ElapsedMilliseconds
    try {
        $slow = @($script:ModTimes.Keys | Sort-Object { - [long]$script:ModTimes[$_] } | Select-Object -First 6 | ForEach-Object { '{0} {1} ms' -f $_, $script:ModTimes[$_] })
        Write-NtLog ('Startup: modules {0:N1} s (slowest: {1}), window shown after {2:N1} s, ready after {3:N1} s' -f (([long]$script:StartMarks['after modules'] - [long]$script:StartMarks['before modules']) / 1000.0), ($slow -join ', '), ([long]$script:StartMarks['window shown'] / 1000.0), ([long]$script:StartMarks['startup steps done'] / 1000.0))
    } catch { }
})

$form.Add_FormClosing({
    param($sender, $e)
    # X button: hide to the tray instead of exiting (tray menu -> Exit really quits;
    # Windows shutdown / logoff always lets it close)
    try {
        if (-not $script:ReallyExit -and $miCloseTray.Checked -and $e.CloseReason -eq [System.Windows.Forms.CloseReason]::UserClosing) {
            $e.Cancel = $true
            Hide-ToTray
            return
        }
    } catch { }
    try {
        $timer.Stop()
        Stop-NtWorker $script:ScanJob
        Stop-NtWorker $script:ResJob
        Stop-NtWorker $script:IntelJob
        Stop-NtWorker $script:HealthJob
        Stop-NtWorker $script:WifiJob
        Stop-NtWorker $script:HistJob
        Stop-NtWorker $script:ChecksJob
        try { Stop-NtAllToolJobs } catch { }
        try { Stop-NtSyslog -State $State } catch { }
        try { Stop-NtPingGraph -State $State } catch { }
        try { Stop-NtTerminals } catch { }
        try { Stop-NtBrowser } catch { }
        try { Stop-NtSecurity } catch { }
        if (-not $State.SkipSave) {
            if ($form.Visible) { Save-WindowPlacement }
            try { Save-NtPresence -State $State } catch { }
            try { Save-NtApStats -State $State } catch { }
        }
        try { Stop-NtDashboard -State $State } catch { }
        try { Stop-NtPath -State $State } catch { }
        if (-not $State.SkipSave) { try { Save-NtInventory -State $State } catch { } }
        try { $notify.Visible = $false; $notify.Dispose() } catch { }
        Remove-NtWebTabs -State $State
        Remove-NtSpeedTab -State $State
        Remove-NtAssistant -State $State
        Stop-NtLive -State $State
        try { Stop-NtUptime } catch { }
        foreach ($rs in @($State.Runspaces.Values)) { try { $rs.CloseAsync() } catch { } }
    } catch { }
})

# Application.Run (not ShowDialog) so the window can hide to the tray without ending the program
[System.Windows.Forms.Application]::Run($form)
