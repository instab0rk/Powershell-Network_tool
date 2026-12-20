# Network_tool.ps1, part 09 - Monitoring tabs, LAN details, pins, device labels.
# Dot-sourced in order by Network_tool.ps1: it runs in the script's own scope, so its variables
# and functions are shared with every other part. Not meant to be run on its own. ASCII only.

# ---- monitoring tabs
$mon.Path.Canvas.Add_Paint({
    param($sender, $e)
    try { [void](Invoke-NtCachedPaint $sender $e { param($g) Invoke-NtPaintMonitorCanvas -State $State -Ui $mon.Path -Which 'Path' -Graphics $g }) } catch { Write-GuiError 'Paint (path)' $_ }
})
$mon.Health.Canvas.Add_Paint({
    param($sender, $e)
    try { [void](Invoke-NtCachedPaint $sender $e { param($g) Invoke-NtPaintMonitorCanvas -State (Get-TopoState) -Ui $mon.Health -Which 'Health' -Graphics $g }) } catch { Write-GuiError 'Paint (health)' $_ }
})
$mon.Wifi.Canvas.Add_Paint({
    param($sender, $e)
    try { [void](Invoke-NtCachedPaint $sender $e { param($g) Invoke-NtPaintMonitorCanvas -State $State -Ui $mon.Wifi -Which 'Wifi' -Graphics $g }) } catch { Write-GuiError 'Paint (wifi)' $_ }
})
foreach ($ui in @($mon.Path, $mon.Health, $mon.Wifi)) {
    $ui.Scroll.Add_Resize({ param($sender, $e) try { $sender.Controls[0].Invalidate() } catch { } })
}
$mon.Path.Start.Add_Click({
    try {
        $t = ([string]$mon.Path.Target.Text).Trim()
        if ($t -eq '') { $t = [string]$State.ProbeHost; $mon.Path.Target.Text = $t }
        # most recent target first in the drop-down
        if ($mon.Path.Target.Items.Contains($t)) { $mon.Path.Target.Items.Remove($t) }
        $mon.Path.Target.Items.Insert(0, $t)
        $mon.Path.Target.Text = $t
        if ([string]$State.GwIP -ne '' -and -not $mon.Path.Target.Items.Contains([string]$State.GwIP)) { [void]$mon.Path.Target.Items.Add([string]$State.GwIP) }
        Start-NtPath -State $State -Target $t
        $mon.Path.Canvas.Invalidate()
    } catch { Write-GuiError 'Path start' $_ }
})
$mon.Path.Target.Add_SelectionChangeCommitted({
    try {
        $pick = [string]$mon.Path.Target.SelectedItem
        if ($pick -ne '') { $mon.Path.Target.Text = $pick; $mon.Path.Start.Enabled = $true; $mon.Path.Start.PerformClick() }
    } catch { Write-GuiError 'Path target' $_ }
})
$mon.Path.Stop.Add_Click({
    try { Stop-NtPath -State $State; $mon.Path.Canvas.Invalidate() } catch { Write-GuiError 'Path stop' $_ }
})
$mon.Path.Target.Add_KeyDown({
    param($sender, $e)
    try {
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter) {
            $e.SuppressKeyPress = $true
            $mon.Path.Start.PerformClick()
        }
    } catch { }
})
$mon.Health.RunChecks.Add_Click({
    try { Start-Checks $true } catch { Write-GuiError 'Run checks' $_ }
})
$mon.Health.Check.Add_Click({
    try { Start-Health $true } catch { Write-GuiError 'Check now' $_ }
})
$mon.Health.Edit.Add_Click({
    try {
        $f = Join-Path $dataDir 'services.json'
        if (-not (Test-Path -LiteralPath $f)) { Import-NtServices -State $State }
        Start-Process -FilePath 'notepad.exe' -ArgumentList ('"{0}"' -f $f)
    } catch { Write-GuiError 'Edit services' $_ }
})
$mon.Health.Folder.Add_Click({
    try {
        $openDir = [string]$State.Mon.DataDir
        if ($openDir -eq '') { $openDir = $dataDir }
        if (-not (Test-Path -LiteralPath $openDir)) { [void](New-Item -ItemType Directory -Path $openDir -Force) }
        Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f $openDir)
    } catch { Write-GuiError 'Open data folder' $_ }
})
$mon.Health.Notify.Add_CheckedChanged({
    try {
        $State.Mon.NotifyOn = [bool]$mon.Health.Notify.Checked
        if ([bool]$State.Settings.DesktopNotify -ne [bool]$mon.Health.Notify.Checked) {
            $State.Settings.DesktopNotify = [bool]$mon.Health.Notify.Checked
            Save-NtAppSettings -State $State; Update-NtSettingsUi
        }
    } catch { }
})
$mon.Wifi.ApReset.Add_Click({
    try {
        $ans = [System.Windows.Forms.MessageBox]::Show('Forget the measured access point statistics and start over?', 'Network tool', [System.Windows.Forms.MessageBoxButtons]::YesNo)
        if ($ans -eq [System.Windows.Forms.DialogResult]::Yes) { Reset-NtApStats -State $State; $mon.Wifi.Canvas.Invalidate() }
    } catch { Write-GuiError 'Reset AP stats' $_ }
})

$mon.Wifi.Trust.Add_Click({
    try {
        $n = Set-NtTrustCurrentAps -State $State
        $State.Summary = ('Trusted {0} more access point(s) for your network' -f $n)
        $mon.Wifi.Canvas.Invalidate()
    } catch { Write-GuiError 'Trust access points' $_ }
})
$mon.Wifi.ScanNets.Add_Click({
    try { Start-Wifi $true } catch { Write-GuiError 'Scan networks' $_ }
})

# ---- LAN details: double-click a row to give the device your own name
Add-Type -AssemblyName Microsoft.VisualBasic
$script:MenuRow = $null          # set while the device menu is opened from the topology map
function Get-SelectedInfoRow {
    if ($null -ne $script:MenuRow) { return $script:MenuRow }
    $item = $null
    if ($State.Info.List.SelectedItems.Count -gt 0) { $item = $State.Info.List.SelectedItems[0] }
    if ($null -eq $item) { return $null }
    $ip = [string]$item.Tag
    foreach ($r in @(Get-NtInfoRows -State $State)) { if ([string]$r.IP -eq $ip) { return $r } }
    $null
}

function Edit-DeviceLabel {
    $row = Get-SelectedInfoRow
    if ($null -eq $row) { return }
    $ip = [string]$row.IP
    $current = Get-NtDeviceLabel -State $State -Device $row.Device
    $prompt = ('Name for {0} ({1}). Leave empty to remove the label.' -f $ip, $row.Mac)
    $new = [Microsoft.VisualBasic.Interaction]::InputBox($prompt, 'Device label', $current)
    if ($new -ne $current) {
        Set-NtDeviceLabel -State (Get-TopoState) -Device $row.Device -Label $new
        $State.Info.Force = [int]$State.Info.Force + 1
        $State.Info.LastTick = [long]-5000
        Update-Canvas
    }
}

# right-click menu on the device table
$infoMenu = New-Object System.Windows.Forms.ContextMenuStrip
$miRename = $infoMenu.Items.Add('Rename...')
$miDetails = $infoMenu.Items.Add('Edit details (group, room, note)...')
$miPinDev = New-Object System.Windows.Forms.ToolStripMenuItem('Pin to the tray menu')
[void]$infoMenu.Items.Add($miPinDev)
$miWake = $infoMenu.Items.Add('Wake-on-LAN')
$miPorts = $infoMenu.Items.Add('Port scan')
$miTrace = $infoMenu.Items.Add('Trace path (Path tab)')
$miPerf = $infoMenu.Items.Add('LAN speed test against this device')
$miCap = $infoMenu.Items.Add('Capture this device''s traffic')
$miCopyIp = $infoMenu.Items.Add('Copy IP address')
$miApprove = $infoMenu.Items.Add('Approve device (Security: known on this network)')
# "Connect to" submenu: the usual ways into a device, and quick checks with the IP filled in
$miConnect = New-Object System.Windows.Forms.ToolStripMenuItem('Connect to')
$script:ConnectItems = @(
    @('Web page (http)', 'http'), @('Web page (https)', 'https'), @('Remote Desktop (RDP)', 'rdp'), @('SSH (terminal)...', 'ssh'),
    @('Shared folders (\\IP in Explorer)', 'smb'), @('-', ''), @('Ping until stopped', 'ping'), @('Traceroute', 'tracert'),
    @('Is a TCP port open?...', 'port'), @('NetBIOS name (nbtstat)', 'nbt'), @('Reverse DNS (nslookup)', 'rdns'), @('HTTP headers (curl -I)', 'curl'), @('SNMP: read device', 'snmp')
)
foreach ($ci in $script:ConnectItems) {
    if ([string]$ci[0] -eq '-') { [void]$miConnect.DropDownItems.Add('-'); continue }
    $it = New-Object System.Windows.Forms.ToolStripMenuItem([string]$ci[0])
    $it.Tag = [string]$ci[1]
    $it.Add_Click({ param($sender, $e) try { Invoke-ConnectTo ([string]$sender.Tag) } catch { Write-GuiError 'Connect to' $_ } })
    [void]$miConnect.DropDownItems.Add($it)
}
[void]$infoMenu.Items.Add($miConnect)
[void]$infoMenu.Items.Add('-')
$miWatchOn = New-Object System.Windows.Forms.ToolStripMenuItem('Alert me when it comes online')
$miWatchOff = New-Object System.Windows.Forms.ToolStripMenuItem('Alert me when it goes offline')
[void]$infoMenu.Items.Add($miWatchOn)
[void]$infoMenu.Items.Add($miWatchOff)
$State.Info.List.ContextMenuStrip = $infoMenu
$infoMenu.Add_Opening({
    try {
        if ($infoMenu.SourceControl -eq $State.Info.List) { $script:MenuRow = $null }
        $r = Get-SelectedInfoRow
        $wst = Get-NtDeviceWatch -State $State -Device $(if ($null -ne $r) { $r.Device } else { $null })
        $miWatchOn.Checked = [bool]$wst.On
        $miWatchOff.Checked = [bool]$wst.Off
        $miWatchOn.Enabled = ($null -ne $r); $miWatchOff.Enabled = ($null -ne $r)
        $miPinDev.Checked = ($null -ne $r -and (Test-Pinned ('dev:' + (Get-NtInventoryKey $r.Device))))
        $miApprove.Checked = ($null -ne $r -and [string]$r.Mac -ne '' -and @(Get-NtApprovedMacs) -contains ([string]$r.Mac).ToUpperInvariant())
        $miApprove.Enabled = ($null -ne $r -and [string]$r.Mac -ne '' -and $null -eq $script:TopoView)
    } catch { }
})
$miWatchOn.Add_Click({ try { $r = Get-SelectedInfoRow; if ($r) { Set-NtDeviceWatch -State (Get-TopoState) -Device $r.Device -Which 'On' -Enabled (-not $miWatchOn.Checked) } } catch { Write-GuiError 'Watch device' $_ } })
$miWatchOff.Add_Click({ try { $r = Get-SelectedInfoRow; if ($r) { Set-NtDeviceWatch -State (Get-TopoState) -Device $r.Device -Which 'Off' -Enabled (-not $miWatchOff.Checked) } } catch { Write-GuiError 'Watch device' $_ } })
$State.Info.List.Add_MouseDown({
    param($sender, $e)
    try {
        $script:MenuRow = $null
        if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Right) {
            $hit = $sender.HitTest($e.Location)
            if ($null -ne $hit.Item) { $sender.SelectedItems.Clear(); $hit.Item.Selected = $true }
        }
    } catch { }
})
$script:LastSshUser = ''
function Invoke-ConnectTo {
    param([string]$What)
    $r = Get-SelectedInfoRow
    if ($null -eq $r) { return }
    $ip = [string]$r.IP
    switch ($What) {
        'http'    { Start-Process ('http://{0}/' -f $ip) }
        'https'   { Start-Process ('https://{0}/' -f $ip) }
        'rdp'     { Start-Process (Join-Path $env:SystemRoot 'System32\mstsc.exe') -ArgumentList ('/v:{0}' -f $ip) }
        'smb'     { Start-Process 'explorer.exe' -ArgumentList ('\\{0}' -f $ip) }
        'ssh'     {
            $u = [Microsoft.VisualBasic.Interaction]::InputBox(('User name for SSH to {0} (empty = your Windows user name).' -f $ip), 'SSH', $script:LastSshUser)
            if ($u -match '[^A-Za-z0-9._\-@]') { return }
            $script:LastSshUser = $u
            $dest = $ip
            if ($u -ne '') { $dest = '{0}@{1}' -f $u, $ip }
            $wt = Get-Command 'wt.exe' -ErrorAction SilentlyContinue
            if ($null -ne $wt) { Start-Process $wt.Source -ArgumentList ('ssh {0}' -f $dest) }
            else { Start-Process (Join-Path $env:SystemRoot 'System32\cmd.exe') -ArgumentList ('/k ssh {0}' -f $dest) }
        }
        'ping'    { $tabs.SelectedTab = $pageTools; Invoke-NtQuickCommand -State $State -Match 'ping -t' -Target $ip -Run $true }
        'tracert' { $tabs.SelectedTab = $pageTools; Invoke-NtQuickCommand -State $State -Match 'tracert' -Target $ip -Run $true }
        'nbt'     { $tabs.SelectedTab = $pageTools; Invoke-NtQuickCommand -State $State -Match 'nbtstat' -Target $ip -Run $true }
        'rdns'    { $tabs.SelectedTab = $pageTools; Invoke-NtQuickCommand -State $State -Match 'nslookup' -Target $ip -Run $true }
        'curl'    { $tabs.SelectedTab = $pageTools; Invoke-NtQuickCommand -State $State -Match 'curl' -Target ('http://{0}/' -f $ip) -Run $true }
        'port'    {
            $p = [Microsoft.VisualBasic.Interaction]::InputBox(('TCP port to test on {0} (e.g. 80, 443, 22, 3389, 445, 9100).' -f $ip), 'Test port', '443')
            if ($p -notmatch '^\d{1,5}$') { return }
            $tabs.SelectedTab = $pageTools
            Invoke-NtQuickCommand -State $State -Match 'Test-NetConnection' -Target $ip -Extra $p -Run $true
        }
        'snmp'    { Open-ToolFor 'snmp' $ip $true }
    }
}

function Open-ToolFor {
    param([string]$Key, [string]$Value, [bool]$Run)
    $tabs.SelectedTab = $pageTools
    Show-NtTool -State $State -Key $Key -Value $Value
    if ($Run) { Invoke-NtTool -Key $Key }
}
$miRename.Add_Click({ try { Edit-DeviceLabel } catch { Write-GuiError 'Rename' $_ } })
$miWake.Add_Click({ try { $r = Get-SelectedInfoRow; if ($r) { Open-ToolFor 'wol' ([string]$r.Mac) $true } } catch { Write-GuiError 'Wake-on-LAN' $_ } })
$miPorts.Add_Click({ try { $r = Get-SelectedInfoRow; if ($r) { Open-ToolFor 'ports' ([string]$r.IP) $true } } catch { Write-GuiError 'Port scan' $_ } })
$miPerf.Add_Click({ try { $r = Get-SelectedInfoRow; if ($r) { Open-ToolFor 'perf' ([string]$r.IP) $false } } catch { Write-GuiError 'LAN speed test' $_ } })
$miCap.Add_Click({ try { $r = Get-SelectedInfoRow; if ($r) { Open-ToolFor 'capture' ([string]$r.IP) $false } } catch { Write-GuiError 'Capture' $_ } })
$miCopyIp.Add_Click({ try { $r = Get-SelectedInfoRow; if ($r) { [System.Windows.Forms.Clipboard]::SetText([string]$r.IP) } } catch { } })
$miApprove.Add_Click({ try { $r = Get-SelectedInfoRow; if ($r) { Approve-NtSecDevice -Mac ([string]$r.Mac) -Label ([string]$r.IP) } } catch { Write-GuiError 'Approve device' $_ } })
$miTrace.Add_Click({
    try {
        $r = Get-SelectedInfoRow
        if ($null -eq $r) { return }
        $tabs.SelectedTab = $pagePath
        $mon.Path.Target.Text = [string]$r.IP
        $mon.Path.Start.PerformClick()
    } catch { Write-GuiError 'Trace path' $_ }
})

# packet capture needs admin: restart this script elevated
$State.Tools.OnRestartAdmin = {
    try {
        Start-NtSelfCopy -Admin $true
        $script:ReallyExit = $true           # this copy really exits (FormClosing skips hide-to-tray); the setting stays as it is
        $form.Close()
    } catch { Write-GuiError 'Restart as administrator' $_ }
}

# a dragged tool list keeps its width when the UI scale changes
$State.Tools.Split.Add_SplitterMoved({
    try {
        $l = $State.Tools.List
        if ($script:UiBase.ContainsKey($l)) { $script:UiBase[$l].W = [int]($l.Width / [Math]::Max(0.1, (Get-NtUiScale))) }
    } catch { }
})

$State.Info.List.Add_DoubleClick({
    try { Edit-DeviceDetails } catch { Write-GuiError 'Edit device' $_ }
})
$miDetails.Add_Click({ try { Edit-DeviceDetails } catch { Write-GuiError 'Edit device' $_ } })
$miPinDev.Add_Click({ try { $r = Get-SelectedInfoRow; if ($r) { Switch-Pin ('dev:' + (Get-NtInventoryKey $r.Device)) } } catch { Write-GuiError 'Pin' $_ } })

# tool list: right-click to pin a tool
$toolMenu = New-Object System.Windows.Forms.ContextMenuStrip
$miPinTool = New-Object System.Windows.Forms.ToolStripMenuItem('Pin to the tray menu')
[void]$toolMenu.Items.Add($miPinTool)
$State.Tools.List.ContextMenuStrip = $toolMenu
$State.Tools.List.Add_MouseDown({
    param($sender, $e)
    try { if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Right) { $i = $sender.IndexFromPoint($e.Location); if ($i -ge 0) { $sender.SelectedIndex = $i } } } catch { }
})
$toolMenu.Add_Opening({ try { $k = Get-SelectedToolKey; $miPinTool.Checked = ($k -ne '' -and (Test-Pinned ('tool:' + $k))) } catch { } })
$miPinTool.Add_Click({ try { $k = Get-SelectedToolKey; if ($k -ne '') { Switch-Pin ('tool:' + $k) } } catch { Write-GuiError 'Pin' $_ } })

function Get-SelectedToolKey { [string](Get-NtToolsCurrentKey) }

# ---- pins ("dev:<inventory key>" / "tool:<key>", in Settings -> Pins)
function Get-Pins { @(([string]$State.Settings['Pins']).Split(';') | Where-Object { $_ -ne '' }) }
function Test-Pinned { param([string]$Id) (Get-Pins) -contains $Id }
function Switch-Pin {
    param([string]$Id)
    $p = @(Get-Pins)
    if ($p -contains $Id) { $p = @($p | Where-Object { $_ -ne $Id }) } else { $p += $Id }
    $State.Settings['Pins'] = ($p -join ';')
    Save-NtAppSettings -State $State
}

# name and IP of a pinned device ('' when unknown on this network)
function Get-PinDevice {
    param([string]$Key)
    if (-not $State.Mon.Inventory.ContainsKey($Key)) { return $null }
    $e = $State.Mon.Inventory[$Key]
    @{ Name = (Get-NtDeviceDisplayName $e); IP = [string]$e.IP; Mac = [string]$e.Mac; Online = ($e.Present -eq $true) }
}

function Invoke-PinAction {
    param([string]$Key, [string]$What)
    $d = Get-PinDevice $Key
    if ($null -eq $d) { return }
    $ip = $d.IP
    switch ($What) {
        'wake' { Show-FromTray; Open-ToolFor 'wol' $d.Mac $true }
        'ping' { Show-FromTray; $tabs.SelectedTab = $pageTools; Invoke-NtQuickCommand -State $State -Match 'ping -t' -Target $ip -Run $true }
        'web'  { Start-Process ('http://{0}/' -f $ip) }
        'rdp'  { Start-Process (Join-Path $env:SystemRoot 'System32\mstsc.exe') -ArgumentList ('/v:{0}' -f $ip) }
        'show' { Show-FromTray; Select-InfoDevice $ip }
    }
}

# ---- edit label, group, room and note of a device
function Edit-DeviceDetails {
    $row = Get-SelectedInfoRow
    if ($null -eq $row) { return }
    $vst = Get-TopoState                         # a saved network's devices are edited in its own folder
    $e = Get-NtInventoryEntry -State $vst -Device $row.Device
    $s = Get-NtUiScale
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = ('Device details - {0} {1}' -f $row.IP, $row.Mac)
    $dlg.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $dlg.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterParent
    $dlg.MaximizeBox = $false; $dlg.MinimizeBox = $false; $dlg.ShowInTaskbar = $false
    $dlg.ClientSize = New-Object System.Drawing.Size([int](520 * $s), [int](340 * $s))
    $dlg.BackColor = Get-NtColor 'Back'
    $fnt = New-Object System.Drawing.Font('Consolas', [single](10 * $s))
    $dlg.Font = $fnt
    $mk = {
        param([string]$Text, [int]$Line, $Ctl, [int]$H = 26)
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $Text; $l.AutoSize = $false
        $l.SetBounds([int](12 * $s), [int]((16 + $Line * 40) * $s), [int](110 * $s), [int](26 * $s))
        $l.ForeColor = Get-NtColor 'Sub'
        $l.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
        $Ctl.SetBounds([int](126 * $s), [int]((16 + $Line * 40) * $s), [int](380 * $s), [int]($H * $s))
        $Ctl.BackColor = Get-NtColor 'Input'; $Ctl.ForeColor = Get-NtColor 'Text'
        $dlg.Controls.AddRange(@($l, $Ctl))
    }
    $tLabel = New-Object System.Windows.Forms.TextBox
    $tLabel.Text = [string](Get-NtDeviceLabel -State $vst -Device $row.Device)
    $cGroup = New-Object System.Windows.Forms.ComboBox
    $cGroup.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDown
    foreach ($g in (Get-NtDeviceGroups -State $vst -Which 'Group')) { [void]$cGroup.Items.Add($g) }
    $cRoom = New-Object System.Windows.Forms.ComboBox
    $cRoom.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDown
    foreach ($g in (Get-NtDeviceGroups -State $vst -Which 'Room')) { [void]$cRoom.Items.Add($g) }
    # icon: automatic (the guess) or one of the list, each shown with its picture
    $autoIcon = ''
    try {
        $tmpInv = $null
        $ik = Get-NtInventoryKey $row.Device
        if ($vst.Mon.Inventory.ContainsKey($ik)) { $tmpInv = [string]$vst.Mon.Inventory[$ik]['Icon']; $vst.Mon.Inventory[$ik]['Icon'] = '' }
        $autoIcon = Get-NtDeviceIcon -State $vst -Device $row.Device
        if ($null -ne $tmpInv) { $vst.Mon.Inventory[$ik]['Icon'] = $tmpInv }
    } catch { }
    $iconKeys = @('') + @(Get-NtDeviceIconList | ForEach-Object { [string]$_[0] })
    $cIcon = New-Object System.Windows.Forms.ComboBox
    $cIcon.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $cIcon.DrawMode = [System.Windows.Forms.DrawMode]::OwnerDrawFixed
    $cIcon.ItemHeight = [int]($fnt.GetHeight() + 8)
    $cIcon.MaxDropDownItems = 12
    [void]$cIcon.Items.Add($(if ($autoIcon -ne '') { 'Automatic (' + $autoIcon + ')' } else { 'Automatic (none)' }))
    foreach ($ic in @(Get-NtDeviceIconList)) { [void]$cIcon.Items.Add([string]$ic[1]) }
    $cIcon.Tag = @{ Keys = $iconKeys; Auto = $autoIcon }
    $cIcon.Add_DrawItem({
        param($sender, $e)
        try {
            if ($e.Index -lt 0) { return }
            $sel = (($e.State -band [System.Windows.Forms.DrawItemState]::Selected) -ne 0)
            $bg = Get-NtColor 'Input'; $fg = Get-NtColor 'Text'
            if ($sel) { $bg = Get-NtColor 'Text'; $fg = Get-NtColor 'Back' }
            $b = New-Object System.Drawing.SolidBrush($bg)
            try { $e.Graphics.FillRectangle($b, $e.Bounds) } finally { $b.Dispose() }
            $k = [string]$sender.Tag.Keys[$e.Index]
            if ($k -eq '') { $k = [string]$sender.Tag.Auto }
            $isz = [single]([Math]::Max(10, $e.Bounds.Height - 6))
            if ($k -ne '') { [NtGlyphV1]::Draw($e.Graphics, $k, [single]($e.Bounds.X + 4), [single]($e.Bounds.Y + 3), $isz, $fg) }
            $r2 = [System.Drawing.Rectangle]::new([int]($e.Bounds.X + 10 + $isz), $e.Bounds.Y, [int]($e.Bounds.Width - 12 - $isz), $e.Bounds.Height)
            [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, [string]$sender.Items[$e.Index], $sender.Font, $r2, $fg, ([System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::Left))
        } catch { }
    })
    $curIcon = ''
    if ($null -ne $e) { $curIcon = [string]$e['Icon'] }
    $cIcon.SelectedIndex = [Math]::Max(0, [array]::IndexOf([string[]]$iconKeys, $curIcon))
    $tNote = New-Object System.Windows.Forms.TextBox
    $tNote.Multiline = $true
    $tNote.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
    if ($null -ne $e) { $cGroup.Text = [string]$e['Group']; $cRoom.Text = [string]$e['Room']; $tNote.Text = [string]$e['Note'] }
    & $mk 'Label' 0 $tLabel
    & $mk 'Icon' 1 $cIcon
    & $mk 'Group' 2 $cGroup
    & $mk 'Room' 3 $cRoom
    & $mk 'Note' 4 $tNote 80
    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = 'Save'; $ok.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $ok.SetBounds([int](316 * $s), [int](292 * $s), [int](90 * $s), [int](32 * $s))
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = 'Cancel'; $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $cancel.SetBounds([int](416 * $s), [int](292 * $s), [int](90 * $s), [int](32 * $s))
    $dlg.Controls.AddRange(@($ok, $cancel))
    $dlg.AcceptButton = $ok; $dlg.CancelButton = $cancel
    try { Set-NtThemeControl -Control $ok; Set-NtThemeControl -Control $cancel } catch { }
    $ok.Font = $fnt; $cancel.Font = $fnt
    if ($dlg.ShowDialog($form) -eq [System.Windows.Forms.DialogResult]::OK) {
        $iconPick = [string]$iconKeys[[Math]::Max(0, $cIcon.SelectedIndex)]
        Set-NtDeviceDetails -State $vst -Device $row.Device -Label $tLabel.Text -Group $cGroup.Text -Room $cRoom.Text -Note $tNote.Text -Icon $iconPick
        $State.Info.Force = [int]$State.Info.Force + 1
        $State.Info.LastTick = [long]-5000
        Update-Canvas
    }
    $dlg.Dispose()
}
