# Network_tool.ps1, part 04 - Actions (scan, resolve, intel, health ...) and the view of saved networks.
# Dot-sourced in order by Network_tool.ps1: it runs in the script's own scope, so its variables
# and functions are shared with every other part. Not meant to be run on its own. ASCII only.

# ------------------------------------------------------------------ actions
function Write-GuiError {
    param([string]$Where, $ErrorRecord)
    Write-NtLog -Level Error -Message ('{0}: {1}' -f $Where, $ErrorRecord.Exception.Message)
}

# ---- saved-network view of the topology
function Get-TopoState { if ($null -ne $script:TopoView) { return $script:TopoView } $State }

# A small, read-only state with the map of a saved network: its known devices (devices.json),
# router, labels, groups and icons. Nothing is pinged or scanned.
function New-TopoViewState {
    param([string]$Dir)
    $info = $null
    try { $info = [System.IO.File]::ReadAllText((Join-Path $Dir 'network.json')) | ConvertFrom-Json } catch { }
    $label = Split-Path -Leaf $Dir
    $gwIp = ''; $gwMac = ''; $last = ''
    if ($null -ne $info) { $label = [string]$info.Label; $gwIp = [string]$info.GwIP; $gwMac = [string]$info.GwMac; $last = [string]$info.LastSeen }
    # a shallow copy keeps the UI parts (LAN details, Events, timeline controls, hooks, settings);
    # all data parts are replaced by the saved network's
    $vs = $State.Clone()
    foreach ($k in 'Nodes', 'Lines', 'Captions') { $vs[$k] = New-Object System.Collections.ArrayList }
    $vs.Cache = [hashtable]::Synchronized(@{})
    $vs.Intel = @{}; $vs.Mdns = @{}; $vs.Stats = @{}; $vs.Known = @{}
    $vs.Selected = $null; $vs.SelKey = ''; $vs.Hover = $null; $vs.LastDetail = ''
    $vs.Down = New-Object System.Collections.ArrayList; $vs.Up = New-Object System.Collections.ArrayList
    $vs.DnsServers = [string[]]@(); $vs.GwIP = ''; $vs.ScanNo = 0; $vs.Spikes = $null; $vs.Syslog = $null
    $vs.Mon = New-NtMonitorState -DataDir $Dir
    $vs.Mon.RootDir = [string]$State.Mon.RootDir
    foreach ($imp in 'Import-NtInventory', 'Import-NtSpeedHistory', 'Import-NtApStats', 'Import-NtKnownAps', 'Import-NtLastState', 'Import-NtSleeps') { try { & $imp -State $vs } catch { } }
    try { Initialize-NtPresence -State $vs } catch { }
    $model = ''
    try { $rj = [System.IO.File]::ReadAllText((Join-Path $Dir 'router.json')) | ConvertFrom-Json; $model = [string]$rj.Model } catch { }
    # devices: the router from network.json, the rest from the inventory
    $gw = $null
    $hosts = New-Object System.Collections.ArrayList
    foreach ($e in @($vs.Mon.Inventory.Values | Sort-Object { try { ConvertTo-NtIPLong ([string]$_.IP) } catch { 0 } })) {
        if ([string]$e.IP -eq '') { continue }
        $isGw = (([string]$e.IP -eq $gwIp -and $gwIp -ne '') -or ([string]$e.Mac -ne '' -and ([string]$e.Mac).Replace(':', '-').ToUpper() -eq $gwMac))
        $d = New-NtDevice -Role $(if ($isGw -and $null -eq $gw) { 'Gateway' } else { 'Host' }) -IP ([string]$e.IP) -Mac ([string]$e.Mac) -Name ([string]$e.Name) -ArpState 'saved' -Alive $true
        $vs.Cache[$d.Key] = New-NtNameEntry -Name ([string]$e.Name) -Method $(if ([string]$e.Name -ne '') { 'saved' } else { 'none' })
        if ($d.Role -eq 'Gateway') { $gw = $d } else { [void]$hosts.Add($d) }
    }
    if ($null -eq $gw -and $gwIp -ne '') { $gw = New-NtDevice -Role 'Gateway' -IP $gwIp -Mac $gwMac.Replace('-', ':') -Name 'Router' -ArpState 'saved' -Alive $true }
    $self = New-NtDevice -Role 'This PC' -IP '' -Name ([string]$env:COMPUTERNAME) -ArpState 'local' -Alive $true
    $cidr = ''
    if ($gwIp -match '^(\d+\.\d+\.\d+)\.\d+$') { $cidr = $Matches[1] + '.0/24' }
    $sub = New-NtSubnet -Interface ('saved: ' + $label) -Cidr $cidr -Gateway $gw -Self $self -Hosts @($hosts.ToArray())
    $lastTxt = 'last visit unknown'
    if ($last -ne '') { $lastTxt = 'last connected ' + $last.Substring(0, [Math]::Min(16, $last.Length)) }
    $pub = [pscustomobject]@{ IP = 'not connected'; Org = $(if ($model -ne '') { 'router: ' + $model } else { '' }); Location = $lastTxt; Found = $true }
    $vs.Topology = New-NtTopology -Subnets @($sub) -Public $pub
    $vs.Public = $pub
    $vs.HasData = $true
    $vs.ViewLabel = $label
    $vs.ViewNote = $lastTxt
    $vs.ViewDir = $Dir
    $vs
}

# Fills the drop-down with the folders in Data\Networks; the connected one is marked.
function Update-TopoNetList {
    $root = Join-Path ([string]$State.Mon.RootDir) 'Networks'
    $items = @()
    $dirs = @()
    if (Test-Path -LiteralPath $root) {
        foreach ($d in @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue)) {
            $lbl = $d.Name; $last = ''
            try { $o = [System.IO.File]::ReadAllText((Join-Path $d.FullName 'network.json')) | ConvertFrom-Json; if ([string]$o.Label -ne '') { $lbl = [string]$o.Label }; $last = [string]$o.LastSeen } catch { }
            $dirs += [pscustomobject]@{ Dir = $d.FullName; Label = $lbl; Last = $last; Live = ($d.FullName -eq [string]$State.Mon.DataDir) }
        }
    }
    $dirs = @($dirs | Sort-Object @{ Expression = { -not $_.Live } }, @{ Expression = 'Last'; Descending = $true })
    $script:TopoComboBusy = $true
    try {
        $topoNets.BeginUpdate()
        $topoNets.Items.Clear()
        $script:TopoNetDirs = @()
        $sel = -1
        foreach ($d in $dirs) {
            $t = [string]$d.Label
            if ($d.Live) { $t = '* ' + $t + '   (connected)' } else { $t = '  ' + $t }
            [void]$topoNets.Items.Add($t)
            $script:TopoNetDirs += [string]$d.Dir
            $cur = $(if ($null -ne $script:TopoView) { [string]$script:TopoView.ViewDir } else { [string]$State.Mon.DataDir })
            if ($d.Dir -eq $cur) { $sel = $topoNets.Items.Count - 1 }
        }
        if ($topoNets.Items.Count -eq 0) { [void]$topoNets.Items.Add('  (no saved networks yet)'); $script:TopoNetDirs = @(''); $sel = 0 }
        $topoNets.SelectedIndex = [Math]::Max(0, $sel)
    } finally { $topoNets.EndUpdate(); $script:TopoComboBusy = $false }
}

function Set-TopoView {
    param([string]$Dir)
    if ($Dir -eq '' -or $Dir -eq [string]$State.Mon.DataDir) { $script:TopoView = $null }
    else {
        try { $script:TopoView = New-TopoViewState $Dir } catch { Write-GuiError 'Saved network' $_; $script:TopoView = $null }
    }
    $topoLive.Enabled = ($null -ne $script:TopoView)
    $topoLive.Invalidate()
    # saved history (Health graphs) loads in the background
    if ($null -ne $script:TopoView) {
        if ($null -eq $State.Runspaces['ViewHist']) { $State.Runspaces['ViewHist'] = New-NtRunspace }
        if ($null -eq $script:ViewHistJob) { try { $script:ViewHistJob = @{ Worker = (Start-NtHistoryLoad -State $script:TopoView -Runspace $State.Runspaces['ViewHist']); For = $script:TopoView } } catch { } }
        else { $script:ViewHistAgain = $true }
    }
    Update-TopoNetList
    Update-Canvas
    # make the other saved-network pages redraw from the new source
    try { $State.EvTl.Loaded = [DateTime]::MinValue } catch { }
    try { $State.Info.Force = [int]$State.Info.Force + 1; $State.Info.LastTick = [long]-5000; Update-NtInfoTab -State $State -Visible ($tabs.SelectedTab -eq $pageInfo) } catch { }
    try { Update-NtEventsTab -State $State -Visible ($tabs.SelectedTab -eq $pageEvents) } catch { }
    try { $State.PresUi.Canvas.Invalidate() } catch { }
    try { $mon.Health.Canvas.Invalidate() } catch { }
    $script:NavText = ''
}

# Main timer: finish loading a saved network's history.
$script:ViewHistJob = $null
$script:ViewHistAgain = $false
function Update-ViewHistory {
    $j = $script:ViewHistJob
    if ($null -eq $j -or -not (Test-NtWorkerDone $j.Worker)) { return }
    $script:ViewHistJob = $null
    $res = $null
    try { $res = Complete-NtWorker $j.Worker } catch { }
    if ($null -ne $script:TopoView -and [object]::ReferenceEquals($j.For, $script:TopoView)) {
        try { Merge-NtHistoryLoad -State $script:TopoView -Result $res } catch { }
        try { $mon.Health.Canvas.Invalidate() } catch { }
    }
    if ($script:ViewHistAgain -and $null -ne $script:TopoView) {
        $script:ViewHistAgain = $false
        try { $script:ViewHistJob = @{ Worker = (Start-NtHistoryLoad -State $script:TopoView -Runspace $State.Runspaces['ViewHist']); For = $script:TopoView } } catch { }
    }
}

$topoNets.Add_DropDown({ try { Update-TopoNetList } catch { } })
$topoNets.Add_SelectionChangeCommitted({
    try {
        $i = $topoNets.SelectedIndex
        if ($i -ge 0 -and $i -lt $script:TopoNetDirs.Count) { Set-TopoView ([string]$script:TopoNetDirs[$i]) }
    } catch { Write-GuiError 'Saved network' $_ }
})
$topoLive.Add_Click({ try { Set-TopoView '' } catch { Write-GuiError 'Saved network' $_ } })
try { Update-TopoNetList } catch { }

function Update-Canvas {
    $s = Get-NtUiScale
    $wPx = [Math]::Max(300, $scroll.ClientSize.Width - [System.Windows.Forms.SystemInformation]::VerticalScrollBarWidth)
    $w = [int][Math]::Max(400, $wPx / $s)              # logical width for the layout
    $ts = Get-TopoState
    $res = @(Update-NtLayout -State $ts -Width $w)
    $h = 120
    if ($res.Count -gt 0) { $h = ConvertTo-NtInt $res[$res.Count - 1] 120 }
    $canvas.Size = New-Object System.Drawing.Size([int]($w * $s), ([Math]::Max([int]($h * $s), $scroll.ClientSize.Height)))

    # keep the selection across refreshes
    $ts.Selected = $null
    if ($ts.SelKey) {
        foreach ($n in $ts.Nodes) {
            if ($n.Key -eq $ts.SelKey) { $ts.Selected = $n; break }
        }
    }
    $ts.LastDetail = Get-NtNodeDetail -State $ts -Node $ts.Selected
    if ($null -ne $script:TopoView -and $null -eq $ts.Selected) {
        $ts.LastDetail = ('SAVED NETWORK (not connected): {0}{1}{2}{1}{3} known devices. This is the map from the last visit - nothing is pinged.{1}LAN details, Device timeline, Health and Events show this network too; Ping graph, Path, Wi-Fi, speed tests and tools stay on the connected one.{1}Click a device for its saved details; the connected-network button left of the drop-down returns to the live view.' -f $ts.ViewLabel, "`r`n", $ts.ViewNote, $ts.Mon.Inventory.Count)
    }
    Set-NtTextKeepScroll $details $ts.LastDetail
    $canvas.Invalidate()
    $statsPanel.Invalidate()
}

function Sync-Paused {
    $onWebTab = ([bool]$chkPause.Checked -and (Test-NtWebTabPage $tabs.SelectedTab))
    $State.Paused = ($onWebTab -or (Test-NtSpeedRunning $State) -or $script:UserPaused -or $script:PublicMode)
}
