# Network_tool.ps1, part 06 - Which networks are monitored, the Known networks window, network changes, data folder per network.
# Dot-sourced in order by Network_tool.ps1: it runs in the script's own scope, so its variables
# and functions are shared with every other part. Not meant to be run on its own. ASCII only.

# ---- networks where monitoring runs: on a network the tool has not monitored before it starts
# paused (nothing is scanned or pinged) until you press start; that network is then remembered
# (Settings: MonitoredNetworks, kept between sessions). Networks that already had data from
# earlier versions count as started.
$script:GateKey = $null
$script:PendingIntent = ''
function Get-NetKeyList {
    param([string]$Name)
    $raw = [string]$State.Settings[$Name]
    if ($raw -eq '') { return @() }
    # (Windows PowerShell 5.1 returns a JSON array as one object: unroll it)
    try { return @(($raw | ConvertFrom-Json) | ForEach-Object { [string]$_ } | Where-Object { $_ -ne '' }) } catch { return @() }
}
function Set-NetKeyList {
    param([string]$Name, [string[]]$Keys)
    $State.Settings[$Name] = (ConvertTo-Json -InputObject @($Keys | Where-Object { $_ -ne '' } | Select-Object -Unique) -Compress)
    try { Save-NtAppSettings -State $State } catch { }
}
function Get-KnownMonitorNetworks {
    if ([string]$State.Settings['MonitoredNetworks'] -eq '') {
        # first run of this version: every network that already has a device list was monitored
        $keys = @()
        try {
            foreach ($d in @(Get-ChildItem -LiteralPath (Join-Path ([string]$State.Mon.RootDir) 'Networks') -Directory -ErrorAction SilentlyContinue)) {
                if (-not (Test-Path -LiteralPath (Join-Path $d.FullName 'devices.json'))) { continue }      # never scanned there
                try { $o = [System.IO.File]::ReadAllText((Join-Path $d.FullName 'network.json')) | ConvertFrom-Json; $k = Get-NtNetworkKey @{ Kind = [string]$o.Kind; Ssid = [string]$o.Ssid; GwMac = [string]$o.GwMac }; if ($k -ne '' -and $k -ne 'Wi-Fi|' -and $k -ne 'Ethernet|') { $keys += $k } } catch { }
            }
        } catch { }
        Set-NetKeyList 'MonitoredNetworks' $keys
        return @($keys)
    }
    @(Get-NetKeyList 'MonitoredNetworks')
}
function Get-CurrentNetKey {
    $k = [string]$script:GateKey
    if ($k -eq '') { try { $k = [string](Get-NtNetworkKey $State.Mon.Network) } catch { } }
    if ($k -eq 'Wi-Fi|' -or $k -eq 'Ethernet|') { $k = '' }
    $k
}
# Remembers your start / pause for the current network: start -> monitored here (and not paused);
# pause -> paused here (stays paused whenever you come back, until you press start here).
function Set-NetworkPauseMemory {
    param([bool]$Paused)
    $k = Get-CurrentNetKey
    if ($k -eq '') {
        # network not identified yet: remember what you chose and apply it as soon as it is
        $script:PendingIntent = $(if ($Paused) { 'pause' } else { 'start' })
        return
    }
    $pausedList = @(Get-NetKeyList 'PausedNetworks')
    if ($Paused) {
        if ($pausedList -notcontains $k) { Set-NetKeyList 'PausedNetworks' (@($pausedList) + $k); Write-NtLog ('Monitoring paused for {0} (remembered)' -f $k) }
    } else {
        if ($pausedList -contains $k) { Set-NetKeyList 'PausedNetworks' @($pausedList | Where-Object { $_ -ne $k }) }
        $known = @(Get-KnownMonitorNetworks)
        if ($known -notcontains $k) { Set-NetKeyList 'MonitoredNetworks' (@($known) + $k); Write-NtLog ('Monitoring remembered for {0}' -f $k) }
    }
}
function Remove-KnownMonitorNetwork {
    $k = Get-CurrentNetKey
    if ($k -eq '') { return }
    Set-NetKeyList 'MonitoredNetworks' @(Get-KnownMonitorNetworks | Where-Object { $_ -ne $k })
    Set-NetKeyList 'PausedNetworks' @(Get-NetKeyList 'PausedNetworks' | Where-Object { $_ -ne $k })
    Add-NtAlert -State $State -Level 'info' -Text ('This network is forgotten: next time on it, monitoring starts paused as on a new network ({0})' -f $k)
}
function Get-GateNetName {
    param($Id)
    if ($null -eq $Id) { return 'this network' }
    if ([string]$Id.Kind -eq 'Wi-Fi') { return ('Wi-Fi "{0}"' -f $Id.Ssid) }
    ('the wired network (router {0})' -f $Id.GwIP)
}
# At start: what did you choose on this network last time? If the network cannot be told yet
# (Wi-Fi name not known), the tool waits paused and decides as soon as it knows.
function Initialize-MonitorGate {
    $id = $null
    try { $id = Get-NtNetworkIdentity } catch { }
    if ($null -ne $id -and -not [bool]$id.Pending) { Update-MonitorGate $id; return }
    if ($null -eq $id) { return }
    $script:UserPaused = $true; $State.MonPaused = $true; $script:UserPausedAt = Get-Date
    Sync-Paused; Set-NtAppUsageToggle -Paused $true
    $script:NetIdForce = $true
    Write-NtLog 'Start: network not identified yet - monitoring waits until it is'
}

# Called whenever the current network is identified ($Id from Get-NtNetworkIdentity). Monitoring
# follows the network: paused where you paused it, running where you started it, and paused on
# networks you never started it on (Settings -> NEW NETWORKS).
function Update-MonitorGate {
    param($Id)
    if ($null -eq $Id -or [bool]$Id.Pending) { return }
    $k = Get-NtNetworkKey $Id
    if ($k -eq '' -or $k -eq 'Wi-Fi|' -or $k -eq 'Ethernet|' -or $k -eq [string]$script:GateKey) { return }
    $script:GateKey = $k
    $nm = Get-GateNetName $Id
    if ($script:PendingIntent -ne '') {
        # you pressed start / pause before the network was identified: that choice counts
        $want = $script:PendingIntent
        $script:PendingIntent = ''
        Set-NetworkPauseMemory -Paused ($want -eq 'pause')
        if (($want -eq 'pause') -ne [bool]$script:UserPaused) { Set-MonitoringPaused ($want -eq 'pause') -ByUser $false }
        Write-NtLog ('{0}: your {1} from before the network was identified is remembered' -f $nm, $want)
        return
    }
    if (@(Get-NetKeyList 'PausedNetworks') -contains $k) {
        if (-not $script:UserPaused) { Set-MonitoringPaused $true -Reason ('{0}: monitoring stays paused here, as you left it. Press start in APP USAGE to monitor this network.' -f $nm) -ByUser $false }
        else { Add-NtAlert -State $State -Level 'info' -Text ('{0}: monitoring is paused here, as you left it' -f $nm) }
        return
    }
    if ((@(Get-KnownMonitorNetworks) -contains $k) -or -not [bool]$State.Settings['AskOnNewNetwork']) {
        if ($script:UserPaused) { Set-MonitoringPaused $false -Reason ('{0}: monitoring continues (you started it on this network)' -f $nm) -ByUser $false }
        return
    }
    if (-not $script:UserPaused) {
        Set-MonitoringPaused $true -Reason ('New network ({0}): monitoring is not started here yet. Press the start button in APP USAGE (top right) to monitor it - the tool then remembers this network.' -f $nm) -ByUser $false
    } else {
        Add-NtAlert -State $State -Level 'info' -Text ('New network ({0}): monitoring is not started here. Press start in APP USAGE to monitor it.' -f $nm)
    }
    try { Set-NtAssistantSay -State $State -Text ('New network: {0}! I am not scanning anything here until you press start (top right). After that I will remember it.' -f $nm) -Mood 'normal' -HoldMs 15000 } catch { }
}

# ---- Known networks window: every network the tool knows, whether monitoring runs or is paused
# there, and buttons to start / pause / forget. For the network you are on now the change happens
# at once; for the others it applies the next time you connect to them.
function Get-KnownNetworkRows {
    $mon = @(Get-KnownMonitorNetworks)
    $pau = @(Get-NetKeyList 'PausedNetworks')
    $cur = Get-CurrentNetKey
    $rows = New-Object System.Collections.ArrayList
    $seen = @{}
    try {
        foreach ($d in @(Get-ChildItem -LiteralPath (Join-Path ([string]$State.Mon.RootDir) 'Networks') -Directory -ErrorAction SilentlyContinue)) {
            $o = $null
            try { $o = [System.IO.File]::ReadAllText((Join-Path $d.FullName 'network.json')) | ConvertFrom-Json } catch { }
            if ($null -eq $o) { continue }
            $k = Get-NtNetworkKey @{ Kind = [string]$o.Kind; Ssid = [string]$o.Ssid; GwMac = [string]$o.GwMac }
            if ($k -eq '' -or $k -eq 'Wi-Fi|' -or $k -eq 'Ethernet|' -or $seen.ContainsKey($k)) { continue }
            $seen[$k] = $true
            $nDev = 0
            try { $nDev = @(([System.IO.File]::ReadAllText((Join-Path $d.FullName 'devices.json')) | ConvertFrom-Json) | ForEach-Object { $_ }).Count } catch { }
            $lbl = [string]$o.Label; if ($lbl -eq '') { $lbl = $d.Name }
            [void]$rows.Add([pscustomobject]@{ Key = $k; Name = $lbl; Kind = [string]$o.Kind; LastSeen = [string]$o.LastSeen; Devices = $nDev; Dir = $d.FullName })
        }
    } catch { }
    foreach ($k in @($mon + $pau)) {
        if ($seen.ContainsKey($k)) { continue }
        $seen[$k] = $true
        $kind = ($k -split '\|')[0]
        [void]$rows.Add([pscustomobject]@{ Key = $k; Name = $(if ($kind -eq 'Wi-Fi') { 'Wi-Fi - ' + ($k -split '\|', 2)[1] } else { 'Ethernet - router ' + ($k -split '\|', 2)[1] }); Kind = $kind; LastSeen = ''; Devices = 0; Dir = '' })
    }
    foreach ($r in $rows) {
        $st = 'Not started (new)'
        if ($pau -contains $r.Key) { $st = 'PAUSED' } elseif ($mon -contains $r.Key) { $st = 'Monitored' }
        elseif (-not [bool]$State.Settings['AskOnNewNetwork']) { $st = 'Monitored (new networks start automatically)' }
        $r | Add-Member -NotePropertyName State -NotePropertyValue $st
        $r | Add-Member -NotePropertyName Current -NotePropertyValue ($r.Key -eq $cur)
    }
    @($rows | Sort-Object @{ Expression = { -not $_.Current } }, @{ Expression = { $_.LastSeen }; Descending = $true })
}

function Set-KnownNetworkState {
    param([string]$Key, [string]$What)
    $cur = Get-CurrentNetKey
    if ($Key -ne '' -and $Key -eq $cur) {
        # the network you are on: act now (this also remembers it)
        if ($What -eq 'start') { Set-MonitoringPaused $false }
        elseif ($What -eq 'pause') { Set-MonitoringPaused $true }
        elseif ($What -eq 'forget') { Remove-KnownMonitorNetwork }
        return
    }
    $mon = @(Get-KnownMonitorNetworks)
    $pau = @(Get-NetKeyList 'PausedNetworks')
    switch ($What) {
        'start'  { Set-NetKeyList 'PausedNetworks' @($pau | Where-Object { $_ -ne $Key }); if ($mon -notcontains $Key) { Set-NetKeyList 'MonitoredNetworks' (@($mon) + $Key) } }
        'pause'  { if ($pau -notcontains $Key) { Set-NetKeyList 'PausedNetworks' (@($pau) + $Key) } }
        'forget' { Set-NetKeyList 'PausedNetworks' @($pau | Where-Object { $_ -ne $Key }); Set-NetKeyList 'MonitoredNetworks' @($mon | Where-Object { $_ -ne $Key }) }
    }
    Write-NtLog ('Known networks: {0} -> {1}' -f $Key, $What)
}

function Show-KnownNetworks {
    $s = Get-NtUiScale
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = 'Known networks'
    $dlg.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterParent
    $dlg.ClientSize = New-Object System.Drawing.Size([int](900 * $s), [int](440 * $s))
    $dlg.MinimizeBox = $false
    $dlg.ShowInTaskbar = $false
    $dlg.BackColor = $cBack
    if ($script:AppIconPath -ne '') { try { $dlg.Icon = New-Object System.Drawing.Icon($script:AppIconPath) } catch { } }
    $info = New-Object System.Windows.Forms.Label
    $info.Dock = [System.Windows.Forms.DockStyle]::Top
    $info.Height = [int](44 * $s)
    $info.Padding = New-Object System.Windows.Forms.Padding(8, 6, 8, 0)
    $info.ForeColor = $cSub
    $info.BackColor = $cBack
    $info.Text = 'Monitoring follows the network: it runs on "Monitored" networks, stays off on "PAUSED" ones and on new networks until you start it. Changes to the network you are on apply at once; the others apply the next time you connect.'
    $lv = New-Object System.Windows.Forms.ListView
    $lv.Dock = [System.Windows.Forms.DockStyle]::Fill
    $lv.View = [System.Windows.Forms.View]::Details
    $lv.FullRowSelect = $true
    $lv.MultiSelect = $true
    $lv.HideSelection = $false
    $lv.GridLines = $true
    $lv.BorderStyle = [System.Windows.Forms.BorderStyle]::None
    $lv.Font = New-NtThemeFont 9.5
    foreach ($c in @(@('Network', 330), @('Monitoring', 170), @('Now', 110), @('Devices', 70), @('Last seen', 150))) { [void]$lv.Columns.Add([string]$c[0], [int]([int]$c[1] * $s)) }
    Enable-NtThemeList -List $lv
    $bar = New-Object System.Windows.Forms.FlowLayoutPanel
    $bar.Dock = [System.Windows.Forms.DockStyle]::Bottom
    $bar.Height = [int](42 * $s)
    $bar.Padding = New-Object System.Windows.Forms.Padding(6, 6, 6, 0)
    $bar.BackColor = $cNode
    $mk = { param($t) $b = New-Object System.Windows.Forms.Button; $b.Text = $t; $b.AutoSize = $true; Set-NtThemeControl -Control $b; $b }
    $bStart = & $mk 'Start monitoring'
    $bPause = & $mk 'Pause monitoring'
    $bForget = & $mk 'Forget (count as new)'
    $bFolder = & $mk 'Open data folder'
    $bClose = & $mk 'Close'
    $bar.Controls.AddRange(@($bStart, $bPause, $bForget, $bFolder, $bClose))
    $dlg.Controls.AddRange(@($lv, $info, $bar))
    $fill = {
        $sel = @{}
        foreach ($it in $lv.SelectedItems) { $sel[[string]$it.Tag.Key] = $true }
        $lv.BeginUpdate()
        try {
            $lv.Items.Clear()
            foreach ($r in @(Get-KnownNetworkRows)) {
                $it = New-Object System.Windows.Forms.ListViewItem([string]$r.Name)
                [void]$it.SubItems.Add([string]$r.State)
                [void]$it.SubItems.Add($(if ($r.Current) { 'connected now' } else { '' }))
                [void]$it.SubItems.Add($(if ([int]$r.Devices -gt 0) { [string]$r.Devices } else { '' }))
                [void]$it.SubItems.Add([string]$r.LastSeen)
                $it.Tag = $r
                [void]$lv.Items.Add($it)
                if ($sel.ContainsKey([string]$r.Key)) { $it.Selected = $true }
            }
        } finally { $lv.EndUpdate() }
    }
    $act = {
        param($what)
        $keys = @($lv.SelectedItems | ForEach-Object { [string]$_.Tag.Key })
        if ($keys.Count -eq 0) { [void][System.Windows.Forms.MessageBox]::Show('Select one or more networks first.', 'Known networks'); return }
        foreach ($k in $keys) { Set-KnownNetworkState -Key $k -What $what }
        & $fill
    }
    $bStart.Add_Click({ try { & $act 'start' } catch { Write-GuiError 'Known networks' $_ } })
    $bPause.Add_Click({ try { & $act 'pause' } catch { Write-GuiError 'Known networks' $_ } })
    $bForget.Add_Click({ try { & $act 'forget' } catch { Write-GuiError 'Known networks' $_ } })
    $bFolder.Add_Click({ try { $it = @($lv.SelectedItems)[0]; $d = $(if ($null -ne $it -and [string]$it.Tag.Dir -ne '') { [string]$it.Tag.Dir } else { Join-Path ([string]$State.Mon.RootDir) 'Networks' }); Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f $d) } catch { } })
    $bClose.Add_Click({ $dlg.Close() })
    $lv.Add_DoubleClick({ try { $it = @($lv.SelectedItems)[0]; if ($null -ne $it) { & $act $(if ([string]$it.Tag.State -eq 'Monitored') { 'pause' } else { 'start' }) } } catch { } })
    & $fill
    [void]$dlg.ShowDialog($form)
    $dlg.Dispose()
}

Set-NtAppUsageToggle -Action { try { Set-MonitoringPaused (-not $script:UserPaused) } catch { Write-GuiError 'Pause monitoring' $_ } } -Paused $false

function Start-Scan {
    param([bool]$Manual)
    if ($null -ne $script:ScanJob) { return }
    $btnScan.Enabled = $false
    $needPub = [bool]$chkPub.Checked -and ($Manual -or (((Get-Date) - $State.PubTime).TotalMinutes -gt 10))
    $script:ScanJob = Start-NtDiscoveryJob -State $State -Runspace $State.Runspaces.Scan -Sweep ([bool]$chkSweep.Checked) -Public ([bool]$needPub)
    if ($null -eq $script:ScanJob) {
        $btnScan.Enabled = $true
        $State.Summary = 'Could not start a scan (see Log tab)'
        $State.NextScan = (Get-Date).AddSeconds([int]$State.Settings.ScanInterval)
    }
}

function Complete-Scan {
    $worker = $script:ScanJob
    $script:ScanJob = $null
    try {
        $result = Complete-NtWorker $worker
        if ($null -ne $result -and $null -ne $result.PSObject.Properties['Subnets']) {
            Merge-NtDiscoveryResult -State $State -Result $result
            try { Update-NtInventory -State $State } catch { Write-GuiError 'Inventory' $_ }
            Update-Canvas
            Start-Resolve
            Start-Intel $false
        } else {
            $State.Summary = 'Scan returned no data (see Log tab)'
        }
    } catch {
        Write-GuiError 'Complete-Scan' $_
        $State.Summary = 'Scan failed (see Log tab)'
    } finally {
        $btnScan.Enabled = $true
        $State.NextScan = (Get-Date).AddSeconds([int]$State.Settings.ScanInterval)
        if ($script:RescanNow) { $script:RescanNow = $false; $State.NextScan = Get-Date }
    }
}

# ---- network change detection (new Wi-Fi, cable plugged in, VPN up/down, new DHCP lease)
function Get-NetSignature {
    $parts = @()
    foreach ($a in @(Get-NtAdapters)) { $parts += ('{0}={1} {2} gw {3}' -f $a.Alias, $a.IP, $a.Cidr, $a.GwIP) }
    (@($parts | Sort-Object) -join '; ')
}

function Get-NetShortText {
    param([string]$Sig)
    if ($Sig -eq '') { return 'no network' }
    $out = @()
    foreach ($p in ($Sig -split '; ')) { if ($p -match '^(.*?)=\S+ (\S+) gw (\S*)$') { $out += ('{0} {1} via {2}' -f $Matches[1], $Matches[2], $(if ($Matches[3]) { $Matches[3] } else { 'no gateway' })) } }
    ($out -join ', ')
}

function Invoke-NetworkChanged {
    param([string]$Old, [string]$New, [bool]$Full)
    $script:NextPublic = (Get-Date).AddSeconds(5)      # public Wi-Fi / VPN: look again on the new network
    $script:VpnGeoWanted = $true
    # was monitoring started on the new network before? Decide BEFORE anything is scanned there
    try { Enter-NetworkGate } catch { Write-GuiError 'New network check' $_ }
    $txt = ('Network changed: {0}  ->  {1}' -f (Get-NetShortText $Old), (Get-NetShortText $New))
    if (-not $Full) { $txt = $New }
    try { Add-NtAlert -State $State -Level 'info' -Text $txt } catch { Write-NtLog -Level Info -Message $txt }
    if ($Full) {
        # forget everything that belonged to the old network
        try { Stop-NtLive -State $State } catch { }
        try { Stop-NtUptime } catch { }
        $State.Intel = @{}
        $State.IntelPortMaps = @{ Found = $false; Maps = @(); Error = 'not scanned yet'; Router = '' }
        $State.IntelVer = [int]$State.IntelVer + 1
        $State.TargetIPs = [string[]]@()
        $State.GwIP = ''
        $State.LiveAlias = ''
        $State.LiveNic = $null
        $State.LastRx = [long]-1
        $State.Down.Clear()
        $State.Up.Clear()
        $State.Selected = $null
        $State.SelKey = ''
        $State.LastDetail = ''
        $details.Text = ''
        $State.Known = @{}
        $State.ScanNo = 0
        $State.Public = New-NtPublicInfo
        $State.PubTime = [DateTime]::MinValue
        try { Reset-NtNetworkContext -State $State } catch { Write-GuiError 'Network reset' $_ }
        $script:LastIntel = [DateTime]::MinValue
        $script:LastHealth = [DateTime]::MinValue
    }
    $script:LastNets = [DateTime]::MinValue
    $script:LastWifi = [DateTime]::MinValue
    $script:LastChecks = (Get-Date).AddSeconds(-270)     # network checks again in about 30 s
    if ($script:UserPaused) {
        $State.Summary = 'Network changed - monitoring paused here (press start in APP USAGE to monitor this network)'
        return
    }
    $State.Summary = 'Network changed - rescanning...'
    if ($null -eq $script:ScanJob) { Start-Scan $true } else { $script:RescanNow = $true }
}

# On a network change: identify the new network at once. Known (monitored before) -> carry on;
# new -> pause before the first scan; not identifiable yet (Wi-Fi name still unknown) -> pause
# quietly and let Update-DataNetwork decide as soon as it knows.
function Enter-NetworkGate {
    $script:GateKey = $null
    $id = $null
    try { $id = Get-NtNetworkIdentity } catch { }
    if ($null -eq $id) { return }                        # no network at all (cable out, Wi-Fi off): nothing to scan anyway
    if (-not [bool]$id.Pending) { Update-MonitorGate $id; return }
    $script:NetIdForce = $true
    if (-not $script:UserPaused) { Set-MonitoringPaused $true -Reason 'Network changed - checking which network this is' -ByUser $false -Quiet $true }
}

# Called from the timer; cheap (reads adapter info, no network traffic). Waits 3 s for the
# change to settle (DHCP often hands out the address a moment after the link comes up).
function Test-NetworkChange {
    if (((Get-Date) - $script:NetSigTick).TotalSeconds -lt 2) { return }
    $script:NetSigTick = Get-Date
    $sig = Get-NetSignature
    if (-not $script:NetSigInit) { $script:NetSigInit = $true; $script:NetSig = $sig; return }
    # '' = no network at all: that is a change too (cable pulled, Wi-Fi off), and so is coming back
    if ($sig -ne $script:NetSig) {
        if ($sig -ne $script:NetSigPending) { $script:NetSigPending = $sig; $script:NetSigSince = Get-Date; return }
        if (((Get-Date) - $script:NetSigSince).TotalSeconds -lt 3) { return }
        $old = $script:NetSig
        $script:NetSig = $sig
        $script:NetSigPending = '<none>'
        $script:LastSsid = ''
        try { Update-DataNetwork -Force $true } catch { Write-GuiError 'Data folder per network' $_ }
        Invoke-NetworkChanged -Old $old -New $sig -Full $true
        return
    }
    $script:NetSigPending = '<none>'
    # same addresses, other Wi-Fi (e.g. router <-> extender on the same LAN): refresh, keep history
    $ssid = ''
    try { $ssid = [string](Get-NtWifiSummary $State.Mon.Wifi.Info).SSID } catch { }
    if ($ssid -ne '') {
        if ($script:LastSsid -ne '' -and $ssid -ne $script:LastSsid) {
            Invoke-NetworkChanged -Old '' -New ('Wi-Fi changed from "{0}" to "{1}" (same network addresses)' -f $script:LastSsid, $ssid) -Full $false
        }
        $script:LastSsid = $ssid
    }
}

# ---- data folder per network (Data\Networks\<Wi-Fi name or wired router>)
# Title: NETWORK_TOOL // root@lan // v<version> // <connection type and SSID>, the same in the
# script and the exe; kept up to date by the timer (only written when it changes).
function Get-TitleConnection {
    $n = $null
    try { $n = $State.Mon.Network } catch { }
    if ($null -eq $n) { return 'no network' }
    $kind = [string]$n['Kind']
    if ([bool]$n['Pending'] -or $kind -eq '') { return $(if ($kind -ne '') { $kind + ' (identifying...)' } else { 'no network' }) }
    if ($kind -eq 'Wi-Fi') { return ('Wi-Fi: {0}' -f [string]$n['Ssid']) }
    if ([string]$n['GwIP'] -ne '') { return ('{0}: router {1}' -f $kind, [string]$n['GwIP']) }
    $kind
}
function Update-FormTitle {
    $t = $script:TitleBase
    try { $t = $script:TitleBase + ' // ' + (Get-TitleConnection) } catch { }
    if ($form.Text -ne $t) { $form.Text = $t; try { $winTitle.Text = $t } catch { } }
}
