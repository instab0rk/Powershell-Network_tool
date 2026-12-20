# Network_tool.ps1, part 07 - Full screen, window placement, window buttons, Esc menu, first-run question.
# Dot-sourced in order by Network_tool.ps1: it runs in the script's own scope, so its variables
# and functions are shared with every other part. Not meant to be run on its own. ASCII only.

# ---- Alt+Enter: full screen (no frame, covers the whole screen incl. the taskbar) <-> window
function Set-FullScreen {
    param([bool]$On)
    if ($On -eq $script:FullScreen) { return }
    if ($On) {
        $script:PreFull = @{ State = $form.WindowState; Bounds = $(if ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Normal) { $form.Bounds } else { $form.RestoreBounds }) }
        $scr = [System.Windows.Forms.Screen]::FromControl($form)
        $script:FullScreen = $true
        $form.SuspendLayout()
        if ($form.WindowState -ne [System.Windows.Forms.FormWindowState]::Normal) { $form.WindowState = [System.Windows.Forms.FormWindowState]::Normal }
        $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
        $form.Bounds = $scr.Bounds
        $form.ResumeLayout()
        Update-FrameEdge; Set-StageBounds
        try { $navFull.Visible = $true } catch { }
        $State.Summary = 'Full screen - Alt+Enter goes back to the window'
    } else {
        $script:FullScreen = $false
        try { $navFull.Visible = $false } catch { }
        $form.SuspendLayout()
        $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::Sizable
        if ($null -ne $script:PreFull) {
            $form.Bounds = $script:PreFull.Bounds
            if ($script:PreFull.State -eq [System.Windows.Forms.FormWindowState]::Maximized) { $form.WindowState = [System.Windows.Forms.FormWindowState]::Maximized }
        }
        $form.ResumeLayout()
        try { if ($null -ne $script:Frame) { $script:Frame.Refresh() } } catch { }
        Update-FrameEdge; Set-StageBounds
    }
}
# remembered for the next start: the normal (not maximized / full screen) bounds and the mode
function Save-WindowPlacement {
    try {
        $b = $form.Bounds
        if ($script:FullScreen -and $null -ne $script:PreFull) { $b = $script:PreFull.Bounds }
        elseif ($form.WindowState -ne [System.Windows.Forms.FormWindowState]::Normal) { $b = $form.RestoreBounds }
        if ($b.Width -lt 100 -or $b.Height -lt 100) { return }
        $mode = 'Normal'
        if ($script:FullScreen) { $mode = 'Full' }
        elseif ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Maximized) { $mode = 'Maximized' }
        elseif ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Minimized -and $null -ne $script:LastShownMode) { $mode = $script:LastShownMode }
        $State.Settings['WindowBounds'] = ('{0},{1},{2},{3}' -f $b.X, $b.Y, $b.Width, $b.Height)
        $State.Settings['WindowMode'] = $mode
        Save-NtAppSettings -State $State
    } catch { }
}
$script:LastShownMode = $null
$form.Add_Resize({
    try {
        if ($script:FullScreen) { $script:LastShownMode = 'Full' }
        elseif ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Maximized) { $script:LastShownMode = 'Maximized' }
        elseif ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Normal) { $script:LastShownMode = 'Normal' }
    } catch { }
})

function Invoke-DataNetworkChanged {
    try { Initialize-NtPresence -State $State } catch { Write-GuiError 'Device timeline reload' $_ }
    if ($null -ne $script:HistJob) { $script:HistStale = $true }
    else { try { $script:HistJob = Start-NtHistoryLoad -State $State -Runspace $State.Runspaces.History } catch { Write-GuiError 'History reload' $_ } }
    try { if ($null -ne $State.EvTl) { $State.EvTl.Loaded = [DateTime]::MinValue } } catch { }
    try { Update-NtToolsNetwork } catch { }
    try { if ($null -ne $script:TopoView -and [string]$script:TopoView.ViewDir -eq [string]$State.Mon.DataDir) { Set-TopoView '' } else { Update-TopoNetList } } catch { }
    Update-FormTitle
}

# Cheap most of the time; asks Windows (netsh / neighbour table) only after a network change,
# while the network is not identified yet, when the Wi-Fi name changed, and once a minute.
function Update-DataNetwork {
    param([bool]$Force = $false)
    $now = Get-Date
    $m = $State.Mon
    $ssid = ''
    try { $ssid = [string](Get-NtWifiSummary $m.Wifi.Info).SSID } catch { }
    $cur = $m.Network
    if ($ssid -ne '' -and $null -ne $cur -and [string]$cur.Kind -eq 'Wi-Fi' -and $ssid -cne [string]$cur.Ssid) { $Force = $true }
    $fresh = ($Force -or $script:NetIdForce -or $script:NetIdPending)
    if (-not $fresh -and $now -lt $script:NetIdNext) { return }
    if (-not $Force -and $script:NetIdPending -and $now -lt $script:NetIdNext) { return }
    $script:NetIdForce = $false
    $id = $null
    try { if ($fresh) { $id = Get-NtNetworkIdentity } else { $id = Get-NtNetworkIdentity -Ssid $ssid } } catch { }
    if ($null -eq $id) { $script:NetIdPending = $false; $script:NetIdNext = $now.AddSeconds(60); return }     # no network: keep the folder
    if ($id.Pending) { $script:NetIdPending = $true; $script:NetIdNext = $now.AddSeconds(5); return }
    $script:NetIdPending = $false
    $script:NetIdNext = $now.AddSeconds(60)
    if (Set-NtDataNetwork -State $State -Id $id) { Invoke-DataNetworkChanged }
    try { Update-MonitorGate $id } catch { Write-GuiError 'New network check' $_ }
}

function Start-Intel {
    param([bool]$Force)
    if ($null -ne $script:IntelJob -or -not $State.HasData) { return }
    if ($script:UserPaused -and -not $Force) { return }
    if (-not $Force -and (((Get-Date) - $script:LastIntel).TotalSeconds -lt 150)) { return }
    $script:LastIntel = Get-Date
    $script:IntelJob = Start-NtIntelJob -State $State -Runspace $State.Runspaces.Intel
}

function Start-Health {
    param([bool]$Force)
    if ($null -ne $script:HealthJob) { return }
    if ($script:UserPaused -and -not $Force) { return }
    if (-not $Force -and (((Get-Date) - $script:LastHealth).TotalSeconds -lt 60)) { return }
    if (Test-NtSpeedRunning $State) { return }
    $script:LastHealth = Get-Date
    $script:HealthJob = Start-NtHealthJob -State $State -Runspace $State.Runspaces.Health
}

function Start-Checks {
    param([bool]$Force)
    if ($null -ne $script:ChecksJob) { return }
    if ($script:UserPaused -and -not $Force) { return }
    if (-not $Force -and (((Get-Date) - $script:LastChecks).TotalSeconds -lt 300)) { return }
    if (Test-NtSpeedRunning $State) { return }
    $doMtu = $Force -or (((Get-Date) - $script:LastMtu).TotalHours -ge 6)
    if ($doMtu) { $script:LastMtu = Get-Date }
    $script:LastChecks = Get-Date
    $script:ChecksJob = Start-NtChecksJob -State $State -Runspace $State.Runspaces.Checks -DoMtu ([bool]$doMtu)
}

function Start-Wifi {
    param([bool]$ForceNets)
    if ($null -ne $script:WifiJob) { return }
    if ($script:UserPaused -and -not $ForceNets) { return }
    if (-not $ForceNets -and (((Get-Date) - $script:LastWifi).TotalSeconds -lt 5)) { return }
    # nearby networks: every 60 s while the Wi-Fi tab is open, every 5 min in the background (evil-twin watch)
    $since = ((Get-Date) - $script:LastNets).TotalSeconds
    $nets = $ForceNets -or (($tabs.SelectedTab -eq $pageWifi) -and $since -ge 60) -or ($since -ge 300)
    if ($nets) { $script:LastNets = Get-Date }
    $script:LastWifi = Get-Date
    $script:WifiJob = Start-NtWifiJob -State $State -Runspace $State.Runspaces.Wifi -Networks ([bool]$nets)
}

function Start-Resolve {
    if ($null -ne $script:ResJob -or $script:UserPaused) { return }
    $script:ResJob = Start-NtResolveJob -State $State -Runspace $State.Runspaces.Resolve
}
