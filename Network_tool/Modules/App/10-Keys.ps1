# Network_tool.ps1, part 10 - Keyboard shortcuts and the Ctrl+L palette.
# Dot-sourced in order by Network_tool.ps1: it runs in the script's own scope, so its variables
# and functions are shared with every other part. Not meant to be run on its own. ASCII only.

# ---- keyboard shortcuts (F1 lists them)
$script:HotkeyHelp = @(
    'F1            this list',
    'F5            scan now',
    'Ctrl+E        export the current tab (PNG / TXT) - works anywhere, also in text boxes',
    'Ctrl+T        run the speed + loss test',
    'Ctrl+Left / Right  previous / next tab (wraps around)',
    'Ctrl+1 .. 9   switch to tab 1-9 (Ctrl+0 = tab 10)',
    'Ctrl+Tab      next tab (Windows default)',
    'Ctrl+L        address bar: search tabs, tools, settings, quick commands, devices, actions',
    'Alt+Left / Right   back / forward (also the mouse side buttons and < > in the address bar)',
    'Esc           back; on the first page: settings, minimize or exit',
    'Alt+Enter     full screen on / off',
    'Ctrl+Plus / Ctrl+Minus   bigger / smaller UI (saved; Settings -> WINDOW)',
    'Ctrl+Enter    Terminal tab (PowerShell) and back to where you were',
    '   in the terminal: Ctrl+N new tab, Ctrl+W close tab, Ctrl+Tab / Ctrl+Shift+Tab next / previous,',
    '   Tab complete, Up/Down history, Ctrl+C stop, Esc clear the line, cls clear, exit close',
    'Browser tab:  Ctrl+N new tab, Ctrl+W close, Ctrl+Tab / Ctrl+Shift+Tab next / previous,',
    '   Alt+D or F6 address bar (an address opens it, anything else is searched)',
    'Ctrl+G        Log tab',
    'Ctrl+H        Health tab',
    'Ctrl+D        LAN details tab',
    'Ctrl+F        search devices (LAN details; Esc clears)',
    'Ctrl+M        minimize to the tray',
    'Ctrl+R        rename the selected device (LAN details)'
) -join "`r`n"
# ---- Ctrl+L: type to jump to a tab, tool, quick command, device or action
function Get-PaletteEntries {
    $list = New-Object System.Collections.ArrayList
    foreach ($p in @(Get-Pins)) {
        if ($p.StartsWith('dev:')) { $d = Get-PinDevice $p.Substring(4); if ($null -ne $d) { [void]$list.Add([pscustomobject]@{ Kind = 'Pinned'; Text = ('{0}   {1}' -f $d.Name, $d.IP); Arg = ('dev:' + $d.IP); Extra = 'pin favourite device' }) } }
        elseif ($p.StartsWith('tool:')) { $k = $p.Substring(5); foreach ($t in @(Get-NtToolCatalog)) { if ([string]$t.Key -eq $k) { [void]$list.Add([pscustomobject]@{ Kind = 'Pinned'; Text = ('Tool: ' + [string]$t.Name); Arg = ('tool:' + $k); Extra = 'pin favourite tool' }) } } }
    }
    $i = 0
    foreach ($pg in @($tabs.TabPages)) { [void]$list.Add([pscustomobject]@{ Kind = 'Tab'; Text = [string]$pg.Text; Arg = $i }); $i++ }
    foreach ($a in @(@('scan', 'Scan now (F5)'), @('speed', 'Speed + loss test (Ctrl+T)'), @('export', 'Export the current tab (Ctrl+E)'), @('keys', 'Keyboard shortcuts (F1)'),
                     @('find', 'Search devices (Ctrl+F)'), @('folder', 'Open the data folder of this network'), @('tray', 'Minimize to the tray (Ctrl+M)'), @('admin', 'Restart as administrator'), @('router', 'Open the router admin page'), @('pausemon', 'Pause / resume all monitoring'), @('public', 'Public Wi-Fi mode on / off for this network'), @('forgetnet', 'Forget this network (start paused here next time)'), @('knownnets', 'Known networks (monitored / paused)'), @('location', 'Location settings (Windows needs it for Wi-Fi details)'), @('update', ('Check for updates now (version {0})' -f $script:AppVersion)), @('terminal', 'PowerShell terminal (Ctrl+Enter)'), @('browser', 'Web browser tab'), @('secaudit', 'Run security audit (Security tab)'), @('perf', 'Performance report (timer, CPU, memory)'))) {
        [void]$list.Add([pscustomobject]@{ Kind = 'Action'; Text = [string]$a[1]; Arg = [string]$a[0] })
    }
    foreach ($t in @(Get-NtToolCatalog)) { [void]$list.Add([pscustomobject]@{ Kind = 'Tool'; Text = [string]$t.Name; Arg = [string]$t.Key }) }
    foreach ($c in @(Get-NtSettingsCatalog)) { [void]$list.Add([pscustomobject]@{ Kind = 'Setting'; Text = ('{0}   [{1}]' -f $c.Label, $c.Section); Arg = [string]$c.Key; Extra = [string]$c.Search }) }
    foreach ($a in @(Get-NtSettingsActions)) { if ([string]$a.Action -ne 'reload') { [void]$list.Add([pscustomobject]@{ Kind = 'Action'; Text = ('Settings: ' + [string]$a.Text); Arg = ('set:' + [string]$a.Action); Extra = 'settings' }) } }
    foreach ($q in @(Get-NtQuickCommandList)) { [void]$list.Add([pscustomobject]@{ Kind = 'Command'; Text = [string]$q.Name; Arg = @([int]$q.Index, (-not [bool]$q.NeedsTarget)) }) }
    foreach ($r in @(Get-NtInfoRows -State $State)) {
        $nm = [string]$r.Label
        if ($nm -eq '' -or $nm -eq '-') { $nm = [string]$r.Name }
        [void]$list.Add([pscustomobject]@{ Kind = 'Device'; Text = ('{0}   {1}   {2}  {3}' -f $nm, $r.IP, $r.Mac, $r.Vendor); Arg = [string]$r.IP })
    }
    foreach ($e in $list) {
        $x = ''
        if ($null -ne $e.PSObject.Properties['Extra']) { $x = ' ' + [string]$e.Extra }
        $e | Add-Member -NotePropertyName Search -NotePropertyValue (([string]$e.Kind + ' ' + [string]$e.Text + $x).ToLower()) -Force
    }
    $list.ToArray()
}

function Invoke-PaletteEntry {
    param($Entry)
    switch ([string]$Entry.Kind) {
        'Tab'     { $tabs.SelectedIndex = [int]$Entry.Arg }
        'Tool'    { $tabs.SelectedTab = $pageTools; Show-NtTool -State $State -Key ([string]$Entry.Arg) }
        'Command' { $tabs.SelectedTab = $pageTools; Invoke-NtQuickCommand -State $State -Index ([int]$Entry.Arg[0]) -Run ([bool]$Entry.Arg[1]) }
        'Device'  { Select-InfoDevice ([string]$Entry.Arg) }
        'Pinned'  {
            $a = [string]$Entry.Arg
            if ($a.StartsWith('dev:')) { Select-InfoDevice $a.Substring(4) } else { $tabs.SelectedTab = $pageTools; Show-NtTool -State $State -Key $a.Substring(5) }
        }
        'Setting' {
            $tabs.SelectedTab = $pageSettings
            [System.Windows.Forms.Application]::DoEvents()
            Show-NtSetting -Key ([string]$Entry.Arg)
        }
        'Action'  {
            if (([string]$Entry.Arg).StartsWith('set:')) { $tabs.SelectedTab = $pageSettings; Invoke-NtSettingsButton -Action ([string]$Entry.Arg).Substring(4); return }
            switch ([string]$Entry.Arg) {
                'scan'   { Reset-NtNameRetry -State $State; Start-Scan $true }
                'speed'  { $script:SpeedTrigger = 'Manual'; $tabs.SelectedTab = $pageSuite; Start-NtSpeedRun -State $State }
                'export' { if ($btnExport.Enabled) { $btnExport.PerformClick() } }
                'keys'   { Show-Hotkeys }
                'find'   { $tabs.SelectedTab = $pageInfo; $State.Info.Find.Focus(); $State.Info.Find.SelectAll() }
                'folder' { $mon.Health.Folder.PerformClick() }
                'tray'   { Hide-ToTray }
                'admin'  { & $State.Tools.OnRestartAdmin }
                'router' { $u = Get-NtRouterAdminUrl -State $State; if ($u -ne '') { [void](Open-NtWebUrl $u) } }
                'pausemon' { Set-MonitoringPaused (-not $script:UserPaused) }
                'public' { Switch-PublicModeHere }
                'forgetnet' { Remove-KnownMonitorNetwork }
                'knownnets' { Show-KnownNetworks }
                'location' { Start-Process 'ms-settings:privacy-location' }
                'update' { Start-UpdateCheck $true }
                'terminal' { $tabs.SelectedTab = $pageTerm }
                'browser' { $tabs.SelectedTab = $pageBrowser }
                'secaudit' { $tabs.SelectedTab = $pageSec; Start-NtSecAudit }
                'perf' { Show-PerfReport }
            }
        }
    }
}

function Select-InfoDevice {
    param([string]$IP)
    $tabs.SelectedTab = $pageInfo
    $State.Info.Find.Text = ''
    $State.Info.Force = [int]$State.Info.Force + 1
    $State.Info.LastTick = [long]-5000
    try { Update-NtInfoTab -State $State -Visible $true } catch { }
    $lv = $State.Info.List
    foreach ($it in $lv.Items) {
        if ([string]$it.Tag -eq $IP) { $lv.SelectedItems.Clear(); $it.Selected = $true; $it.Focused = $true; $it.EnsureVisible(); [void]$lv.Focus(); break }
    }
}

function Update-PaletteList {
    $P = $script:Pal
    $q = ([string]$P.Box.Text).Trim().ToLower()
    $words = @($q -split '\s+' | Where-Object { $_ -ne '' })
    $P.Shown.Clear()
    $P.List.BeginUpdate()
    try {
        $P.List.Items.Clear()
        $hits = @()
        foreach ($e in $P.Entries) {
            $ok = $true
            foreach ($w in $words) { if ($e.Search.IndexOf($w) -lt 0) { $ok = $false; break } }
            if ($ok) { $hits += $e }
        }
        if ($words.Count -gt 0) {
            # names that start with what was typed come first
            $first = [string]$words[0]
            $rank = @{ Pinned = 0; Tab = 1; Setting = 2; Tool = 3; Action = 4; Command = 5; Device = 6 }
            $hits = @($hits | Sort-Object @{ Expression = { if (([string]$_.Text).ToLower().StartsWith($first)) { 0 } else { 1 } } }, @{ Expression = { $rank[[string]$_.Kind] } })
        }
        foreach ($e in ($hits | Select-Object -First 200)) {
            [void]$P.Shown.Add($e)
            [void]$P.List.Items.Add(('{0,-8} {1}' -f $e.Kind, $e.Text))
        }
        if ($P.List.Items.Count -gt 0) { $P.List.SelectedIndex = 0 }
    } finally { $P.List.EndUpdate() }
}

function Select-PaletteItem {
    $P = $script:Pal
    if ($null -eq $P) { return }
    $i = $P.List.SelectedIndex
    if ($i -lt 0 -or $i -ge $P.Shown.Count) { return }
    $pick = $P.Shown[$i]
    Exit-Omni
    try { Invoke-PaletteEntry $pick } catch { Write-GuiError ('Go to: ' + $pick.Text) $_ }
}

# Ctrl+L / click in the address bar: the bar turns into the search box, results drop down below it.
function Show-Palette {
    if ($script:OmniEditing) { $omni.SelectAll(); [void]$omni.Focus(); return }
    $script:OmniEditing = $true
    $script:Pal = @{ Box = $omni; List = $omniList; Shown = (New-Object System.Collections.ArrayList); Entries = @(Get-PaletteEntries); Pick = $null }
    $omni.Text = ''
    $omni.ForeColor = Get-NtColor 'Hi'
    $omniHost.BackColor = Get-NtColor 'Line'
    $omni.BackColor = Get-NtColor 'Line'
    # same text size as the address bar (it follows the UI scale)
    if ($omniList.Font -ne $omni.Font) { $omniList.Font = $omni.Font }
    $ih = [Math]::Min(255, [int]([Math]::Ceiling($omni.Font.GetHeight()) + [Math]::Max(6, $omni.Font.GetHeight() * 0.45)))
    if ($omniList.ItemHeight -ne $ih) { $omniList.ItemHeight = $ih }
    Update-PaletteList
    Set-OmniListBounds
    $omniList.Visible = $true
    $omniList.BringToFront()
    [void]$omni.Focus()
}

function Set-OmniListBounds {
    $pt = $form.PointToClient($omniHost.PointToScreen((New-Object System.Drawing.Point(0, $omniHost.Height))))
    # as many rows as there are results, down to the bottom of the window (then it scrolls)
    $rows = [Math]::Max(1, $omniList.Items.Count)
    $h = [int]($omniList.ItemHeight * $rows + 4)
    $maxH = [int]($form.ClientSize.Height - $pt.Y - 10)
    $omniList.SetBounds($pt.X, $pt.Y, [int]$omniHost.Width, [Math]::Max([int]$omniList.ItemHeight + 4, [Math]::Min($h, $maxH)))
}

function Exit-Omni {
    if (-not $script:OmniEditing) { return }
    $script:OmniEditing = $false
    $omniList.Visible = $false
    $script:Pal = $null
    $omni.ForeColor = $cText
    $omniHost.BackColor = (Get-NtPalette)['Input']
    $omni.BackColor = (Get-NtPalette)['Input']
    $script:NavText = ''
    Update-NavBar
    try { [void]$tabs.SelectedTab.Focus() } catch { }
}

# Text of the address bar: network > tab > what is open inside it.
function Get-NavPath {
    $parts = New-Object System.Collections.ArrayList
    $net = Get-NtDataNetworkLabel -State $State
    if ($net -eq '') { $net = 'no network' }
    if ($null -ne $script:TopoView -and $tabs.SelectedTab -in @($pageTopo, $pageInfo, $pagePres, $pageHealth, $pageEvents)) { $net = ('{0} (saved, not connected)' -f $script:TopoView.ViewLabel) }
    [void]$parts.Add($net)
    $sel = $tabs.SelectedTab
    if ($null -eq $sel) { return ($parts -join '  >  ') }
    [void]$parts.Add([string]$sel.Text)
    $sub = ''
    try {
        if ($sel -eq $pageTools) { $sub = Get-NtToolsNavText -Which 'tools' }
        elseif ($sel -eq $pageCmds) { $sub = Get-NtToolsNavText -Which 'cmds' }
        elseif ($sel -eq $pageSettings) { $sub = Get-NtSettingsNavText }
        elseif ($sel -eq $pageInfo) {
            # straight from the selected row (cells: IP, Label, Group, Room, Name, ...)
            if ($State.Info.List.SelectedItems.Count -gt 0) {
                $it = $State.Info.List.SelectedItems[0]
                $n = [string]$it.SubItems[1].Text
                if ($n -eq '' -or $n -eq '-') { $n = [string]$it.SubItems[4].Text }
                $sub = ('{0} ({1})' -f $n, $it.SubItems[0].Text)
            }
        }
        elseif ($sel -eq $pageTopo -and $null -ne $script:TopoView) {
            $sub = 'saved: ' + [string]$script:TopoView.ViewLabel
            $tsel = $script:TopoView.Selected
            if ($null -ne $tsel -and $null -ne (Get-NtProp $tsel 'Device' $null)) { $sub += '  >  ' + [string]$tsel.Title }
        }
        elseif ($sel -eq $pageTopo) { if ($null -ne $State.Selected) { $d = Get-NtProp $State.Selected 'Device' $null; if ($null -ne $d) { $n = Get-NtDeviceLabel -State $State -Device $d; if ($n -eq '') { $n = [string](Get-NtDisplayName -State $State -Device $d -NoLabel).Name }; $sub = ('{0} ({1})' -f $n, $d.IP) } else { $sub = 'Internet' } } }
        elseif ($null -ne $sel.Tag -and $null -ne $sel.Tag.PSObject -and $sel.Tag -is [hashtable] -and $sel.Tag.ContainsKey('UrlLabel')) { $sub = [string]$sel.Tag.UrlLabel.Text }
    } catch { }
    if ($sub -ne '') { [void]$parts.Add($sub) }
    ($parts.ToArray() -join '  >  ')
}

# Main timer: refresh the path and remember where we have been (for back / forward).
$script:NavText = ''
function Update-NavBar {
    if ($script:OmniEditing) {
        if ($omniList.Visible) { Set-OmniListBounds }
        return
    }
    $t = Get-NavPath
    if ($t -ne $script:NavText) { $script:NavText = $t; $omni.Text = $t; $omni.SelectionStart = 0 }
    $key = ('{0}|{1}' -f $tabs.SelectedIndex, $(if ($tabs.SelectedTab -eq $pageTools) { Get-NtToolsCurrentKey } else { '' }))
    if ($script:NavJump) { $script:NavJump = $false }
    elseif ($script:NavPos -lt 0 -or [string]$script:NavHist[$script:NavPos] -ne $key) {
        while ($script:NavHist.Count -gt $script:NavPos + 1) { $script:NavHist.RemoveAt($script:NavHist.Count - 1) }
        [void]$script:NavHist.Add($key)
        while ($script:NavHist.Count -gt 50) { $script:NavHist.RemoveAt(0) }
        $script:NavPos = $script:NavHist.Count - 1
    }
    $navBack.Enabled = ($script:NavPos -gt 0)
    $navFwd.Enabled = ($script:NavPos -lt $script:NavHist.Count - 1)
}

# Esc goes back like the browser's back button - unless you are typing (a text box, the address
# bar, the terminal) or a list is open; there Esc keeps its own meaning.
function Test-EscForNav {
    if ($script:OmniEditing) { return $false }
    $c = $form.ActiveControl
    while ($c -is [System.Windows.Forms.ContainerControl] -and $null -ne $c.ActiveControl) { $c = $c.ActiveControl }
    if ($c -is [System.Windows.Forms.TextBoxBase]) { return $false }
    if ($c -is [System.Windows.Forms.ComboBox] -and $c.DroppedDown) { return $false }
    if ($tabs.SelectedTab -eq $pageTerm) { return $false }
    $true
}

# A small dialog in the theme colours: text and buttons; returns the index of the button pressed
# (-1 = closed / Esc).
function Show-ThemedChoice {
    param([string]$Title, [string]$Text, [string[]]$Buttons, [int]$Default = 0, [switch]$Vertical)
    $d = New-Object System.Windows.Forms.Form
    $d.Text = $Title
    $d.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $d.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterParent
    $d.MinimizeBox = $false; $d.MaximizeBox = $false; $d.ShowInTaskbar = $false
    $d.BackColor = Get-NtColor 'Back'
    $d.ForeColor = Get-NtColor 'Text'
    $d.KeyPreview = $true
    $d.AutoSize = $true
    $d.AutoSizeMode = [System.Windows.Forms.AutoSizeMode]::GrowAndShrink
    $d.Padding = New-Object System.Windows.Forms.Padding(18)
    if ($null -ne $script:AppIconPath) { try { $d.Icon = New-Object System.Drawing.Icon($script:AppIconPath) } catch { } }
    $lay = New-Object System.Windows.Forms.FlowLayoutPanel
    $lay.FlowDirection = [System.Windows.Forms.FlowDirection]::TopDown
    $lay.AutoSize = $true
    $lay.WrapContents = $false
    $lay.BackColor = Get-NtColor 'Back'
    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = $Text
    $lbl.AutoSize = $true
    $lbl.MaximumSize = New-Object System.Drawing.Size([int](460 * (Get-NtUiScale)), 0)
    $lbl.Font = New-NtThemeFont ([single](10 * (Get-NtUiScale) / [Math]::Max(0.5, $script:DpiScale)))
    $lbl.ForeColor = Get-NtColor 'Text'
    $lbl.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 16)
    $row = New-Object System.Windows.Forms.FlowLayoutPanel
    $row.AutoSize = $true
    $row.WrapContents = $false
    if ($Vertical) { $row.FlowDirection = [System.Windows.Forms.FlowDirection]::TopDown }
    $row.BackColor = Get-NtColor 'Back'
    $d.Tag = -1
    for ($i = 0; $i -lt $Buttons.Count; $i++) {
        $b = New-Object System.Windows.Forms.Button
        $b.Text = $Buttons[$i]
        $b.AutoSize = $true
        $b.Tag = $i
        $b.Margin = $(if ($Vertical) { New-Object System.Windows.Forms.Padding(0, 0, 0, 8) } else { New-Object System.Windows.Forms.Padding(0, 0, 8, 0) })
        $b.Padding = New-Object System.Windows.Forms.Padding(8, 2, 8, 2)
        Set-NtThemeControl -Control $b
        $b.Font = New-NtThemeFont ([single](9.5 * (Get-NtUiScale) / [Math]::Max(0.5, $script:DpiScale))) $true
        $b.Add_Click({ param($s2, $e2) $f = $s2.FindForm(); $f.Tag = [int]$s2.Tag; $f.Close() })
        [void]$row.Controls.Add($b)
        if ($i -eq $Default) { $d.AcceptButton = $b }
    }
    $d.Add_KeyDown({ param($s2, $e2) if ($e2.KeyCode -eq [System.Windows.Forms.Keys]::Escape) { $s2.Tag = -1; $s2.Close() } })
    [void]$lay.Controls.Add($lbl)
    [void]$lay.Controls.Add($row)
    # one above the other: all buttons as wide as the widest one
    if ($Vertical) {
        $wmax = 0
        foreach ($b in $row.Controls) { $wmax = [Math]::Max($wmax, [int]$b.GetPreferredSize([System.Drawing.Size]::Empty).Width) }
        $wmax = [Math]::Max($wmax, [int](220 * (Get-NtUiScale) / [Math]::Max(0.5, $script:DpiScale)))
        foreach ($b in $row.Controls) { $b.AutoSize = $false; $b.Width = $wmax; $b.Height = [int]$b.GetPreferredSize([System.Drawing.Size]::Empty).Height + 6; $b.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft }
    }
    [void]$d.Controls.Add($lay)
    try { [void]$d.ShowDialog($form) } finally { $d.Dispose() }
    [int]$d.Tag
}

# Esc on the first page: what now?
# With a tray setting on (minimize or close to the tray), "Exit" keeps the tool running in the
# tray like the window's X would; "Exit completely" is then offered as well.
function Show-RootMenu {
    $tray = ([bool]$State.Settings['CloseToTray'] -or [bool]$State.Settings['TrayOnMinimize'])
    if ($tray) {
        $r = Show-ThemedChoice -Title 'Network tool' -Text ('You are at the start. What do you want to do?' + "`r`n`r`n" + '"Close to tray" keeps monitoring in the background (your tray setting); "Exit completely" stops the tool.') -Buttons @('Settings', 'Minimize', 'Close to tray', 'Exit completely', 'Cancel') -Default 4 -Vertical
        switch ($r) {
            0 { $tabs.SelectedTab = $pageSettings }
            1 { $form.WindowState = [System.Windows.Forms.FormWindowState]::Minimized }
            2 { Hide-ToTray }
            3 { $script:ReallyExit = $true; $form.Close() }
        }
        return
    }
    $r = Show-ThemedChoice -Title 'Network tool' -Text 'You are at the start. What do you want to do?' -Buttons @('Settings', 'Minimize', 'Exit', 'Cancel') -Default 3 -Vertical
    switch ($r) {
        0 { $tabs.SelectedTab = $pageSettings }
        1 { $form.WindowState = [System.Windows.Forms.FormWindowState]::Minimized }
        2 { $script:ReallyExit = $true; $form.Close() }
    }
}

# First start: Windows notifications for alerts, yes or no (remembered; Settings -> NOTIFICATIONS).
function Show-FirstRunNotify {
    if ([bool]$State.Settings['NotifyAsked']) { return }
    $r = Show-ThemedChoice -Title 'Network tool - notifications' -Text ('Show Windows notifications (pop-ups) when something needs attention - an outage, an unknown device, a security finding?' + "`r`n`r`n" + 'You can change this any time, and choose which alerts you get, the quiet hours and phone notifications (ntfy / Discord), in Settings -> NOTIFICATIONS.') -Buttons @('Yes, notify me', 'No thanks') -Default 0
    if ($r -lt 0) { return }   # closed without an answer: ask again next start
    $State.Settings['DesktopNotify'] = ($r -eq 0)
    $State.Settings['NotifyAsked'] = $true
    try { Save-NtAppSettings -State $State } catch { }
    try { & $State.Hooks.ApplySettings } catch { }
    $State.Summary = $(if ($r -eq 0) { 'Notifications on - adjust them in Settings -> NOTIFICATIONS' } else { 'Notifications off - you can turn them on in Settings -> NOTIFICATIONS' })
}

function Invoke-NavStep {
    param([int]$Step)
    $to = $script:NavPos + $Step
    if ($to -lt 0 -or $to -ge $script:NavHist.Count) { return }
    $script:NavPos = $to
    $script:NavJump = $true
    $p = ([string]$script:NavHist[$to]).Split('|')
    $i = [int]$p[0]
    if ($i -ge 0 -and $i -lt $tabs.TabPages.Count) { $tabs.SelectedIndex = $i }
    if ($p.Count -gt 1 -and $p[1] -ne '' -and $tabs.SelectedTab -eq $pageTools) { Show-NtTool -State $State -Key $p[1] }
    $script:NavText = ''
    Update-NavBar
}

$omni.Add_Enter({ try { if (-not $script:OmniEditing) { Show-Palette } } catch { Write-GuiError 'Address bar' $_ } })
$omni.Add_MouseDown({ try { if (-not $script:OmniEditing) { Show-Palette } } catch { } })
$omni.Add_TextChanged({ try { if ($script:OmniEditing) { Update-PaletteList; Set-OmniListBounds } } catch { } })
$omni.Add_KeyDown({
    param($sender, $e)
    try {
        if (-not $script:OmniEditing) { return }
        $P = $script:Pal
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Escape) { $e.Handled = $true; $e.SuppressKeyPress = $true; Exit-Omni }
        elseif ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter) { $e.Handled = $true; $e.SuppressKeyPress = $true; Select-PaletteItem }
        elseif ($e.KeyCode -eq [System.Windows.Forms.Keys]::Down) { $e.Handled = $true; if ($P.List.SelectedIndex -lt $P.List.Items.Count - 1) { $P.List.SelectedIndex = $P.List.SelectedIndex + 1 } }
        elseif ($e.KeyCode -eq [System.Windows.Forms.Keys]::Up) { $e.Handled = $true; if ($P.List.SelectedIndex -gt 0) { $P.List.SelectedIndex = $P.List.SelectedIndex - 1 } }
        elseif ($e.KeyCode -eq [System.Windows.Forms.Keys]::PageDown) { $e.Handled = $true; $P.List.SelectedIndex = [Math]::Min($P.List.Items.Count - 1, $P.List.SelectedIndex + 10) }
        elseif ($e.KeyCode -eq [System.Windows.Forms.Keys]::PageUp) { $e.Handled = $true; $P.List.SelectedIndex = [Math]::Max(0, $P.List.SelectedIndex - 10) }
    } catch { }
})
# leaving the bar closes the list, unless the click went into the list itself
$omni.Add_Leave({
    try { $null = $form.BeginInvoke([Action]{ try { if ($script:OmniEditing -and -not $omniList.Focused -and -not $omni.Focused) { Exit-Omni } } catch { } }) } catch { }
})
$omniList.Add_MouseClick({ try { Select-PaletteItem } catch { } })
$omniList.Add_Leave({ try { if ($script:OmniEditing -and -not $omni.Focused) { Exit-Omni } } catch { } })
$navBack.Add_Click({ try { Invoke-NavStep -1 } catch { } })
$navFwd.Add_Click({ try { Invoke-NavStep 1 } catch { } })
$form.Add_Deactivate({ try { Exit-Omni } catch { } })
$form.Add_Resize({ try { if ($script:OmniEditing) { Set-OmniListBounds } } catch { } })

# Ctrl+L works from anywhere in the window, also inside text boxes that would otherwise take the
# key for themselves: an application-wide message filter catches it before any control does.
if (-not ('NtKeyFilterV4' -as [type])) {
    Add-NtType -References @('System.Windows.Forms') -Source @'
using System;
using System.Runtime.InteropServices;
using System.Windows.Forms;
public class NtKeyFilterV4 : IMessageFilter {
    [DllImport("user32.dll")] static extern short GetKeyState(int key);
    public Form Target;
    public bool TermActive;
    public event EventHandler Palette;
    public event EventHandler Term;
    public event EventHandler TermNew;
    public event EventHandler TermClose;
    public event EventHandler TermNext;
    public event EventHandler TermPrev;
    public event EventHandler Export;
    public event EventHandler Back;
    public event EventHandler Forward;
    public bool PreFilterMessage(ref Message m) {
        // mouse back / forward buttons (WM_XBUTTONDOWN) anywhere in the window
        if (m.Msg == 0x20B && Target != null && Form.ActiveForm == Target) {
            int b = (int)(((long)m.WParam >> 16) & 0xFFFF);
            EventHandler x = b == 1 ? Back : (b == 2 ? Forward : null);
            if (x != null) { Target.BeginInvoke(x, new object[] { this, EventArgs.Empty }); return true; }
            return false;
        }
        // WM_KEYDOWN, Ctrl+L (address bar) or Ctrl+E (export), Alt and Shift up, in our main window
        if (m.Msg != 0x100) return false;
        int key = (int)m.WParam;
        // terminal: Ctrl+Enter (to / from the terminal) everywhere; Ctrl+N, Ctrl+W, Ctrl+(Shift+)Tab
        // only while the Terminal tab is open
        if (key == 0x0D || ((key == 0x4E || key == 0x57 || key == 0x09) && TermActive)) {
            if (GetKeyState(0x11) >= 0 || GetKeyState(0x12) < 0) return false;
            if (Target == null || Form.ActiveForm != Target) return false;
            bool shift = GetKeyState(0x10) < 0;
            if (key != 0x09 && shift) return false;
            EventHandler t = key == 0x0D ? Term : (key == 0x4E ? TermNew : (key == 0x57 ? TermClose : (shift ? TermPrev : TermNext)));
            if (t != null) Target.BeginInvoke(t, new object[] { this, EventArgs.Empty });
            return true;
        }
        if (key != 0x4C && key != 0x45) return false;
        if (GetKeyState(0x11) >= 0 || GetKeyState(0x12) < 0 || GetKeyState(0x10) < 0) return false;
        if (Target == null || Form.ActiveForm != Target) return false;
        EventHandler h = key == 0x4C ? Palette : Export;
        if (h != null) Target.BeginInvoke(h, new object[] { this, EventArgs.Empty });
        return true;
    }
}
'@
}
$script:KeyFilter = New-Object NtKeyFilterV4
$script:KeyFilter.Target = $form
$script:KeyFilter.add_Palette({ try { Show-Palette } catch { Write-GuiError 'Go to (Ctrl+L)' $_ } })
$script:KeyFilter.add_Export({ try { if ($btnExport.Enabled) { $btnExport.PerformClick() } } catch { Write-GuiError 'Export (Ctrl+E)' $_ } })
$script:KeyFilter.add_Back({ try { Invoke-NavStep -1 } catch { } })
$script:KeyFilter.add_Term({ try { Switch-TerminalTab } catch { Write-GuiError 'Terminal (Ctrl+Enter)' $_ } })
# Ctrl+N / Ctrl+W / Ctrl+(Shift+)Tab: tabs of the Terminal or the Browser, whichever is open
$script:KeyFilter.add_TermNew({ try { if ($tabs.SelectedTab -eq $pageBrowser) { [void](New-NtBrowserSession '') } else { [void](New-NtTerminalSession) } } catch { Write-GuiError 'New tab (Ctrl+N)' $_ } })
$script:KeyFilter.add_TermClose({ try { if ($tabs.SelectedTab -eq $pageBrowser) { Close-NtBrowserSession } else { Close-NtTerminalSession } } catch { Write-GuiError 'Close tab (Ctrl+W)' $_ } })
$script:KeyFilter.add_TermNext({ try { if ($tabs.SelectedTab -eq $pageBrowser) { Switch-NtBrowserSession 1 } else { Switch-NtTerminalSession 1 } } catch { } })
$script:KeyFilter.add_TermPrev({ try { if ($tabs.SelectedTab -eq $pageBrowser) { Switch-NtBrowserSession -1 } else { Switch-NtTerminalSession -1 } } catch { } })
$State.Hooks.Terminal = { try { Switch-TerminalTab } catch { } }
$State.Hooks.NetKey = { Get-CurrentNetKey }
$State.Hooks.FullScreen = { try { Set-FullScreen (-not $script:FullScreen) } catch { } }
$script:KeyFilter.add_Forward({ try { Invoke-NavStep 1 } catch { } })
[System.Windows.Forms.Application]::AddMessageFilter($script:KeyFilter)
$State.Hooks.ViewState = { $script:TopoView }
$State.Hooks.Export = { try { if ($btnExport.Enabled) { $btnExport.PerformClick() } } catch { } }
$State.Hooks.ShowCmdsTab = { $tabs.SelectedTab = $pageCmds }
$State.Hooks.Palette = { try { Show-Palette } catch { Write-GuiError 'Go to (Ctrl+L)' $_ } }

function Show-Hotkeys {
    [void][System.Windows.Forms.MessageBox]::Show($form, $script:HotkeyHelp, 'Keyboard shortcuts', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information)
}
$form.KeyPreview = $true
$form.Add_KeyDown({
    param($sender, $e)
    try {
        $handled = $true
        if ($e.Alt -and -not $e.Control -and $e.KeyCode -eq [System.Windows.Forms.Keys]::Return) {
            Set-FullScreen (-not $script:FullScreen)
        } elseif ($tabs.SelectedTab -eq $pageBrowser -and (($e.Alt -and -not $e.Control -and $e.KeyCode -eq [System.Windows.Forms.Keys]::D) -or ($e.KeyCode -eq [System.Windows.Forms.Keys]::F6 -and -not $e.Alt -and -not $e.Control))) {
            Set-NtBrowserFocus 'addr'
        } elseif ($tabs.SelectedTab -eq $pageBrowser -and $e.KeyCode -eq [System.Windows.Forms.Keys]::F5 -and -not $e.Alt -and -not $e.Control) {
            Set-NtBrowserFocus 'reload'
        } elseif ($e.KeyCode -eq [System.Windows.Forms.Keys]::Escape -and -not $e.Alt -and -not $e.Control -and -not $e.Shift -and (Test-EscForNav)) {
            if ($script:NavPos -gt 0) { Invoke-NavStep -1 } else { Show-RootMenu }
        } elseif ($e.KeyCode -eq [System.Windows.Forms.Keys]::F1) {
            Show-Hotkeys
        } elseif ($e.KeyCode -eq [System.Windows.Forms.Keys]::F5) {
            Reset-NtNameRetry -State $State
            Start-Scan $true
        } elseif ($e.Alt -and -not $e.Control -and ($e.KeyCode -eq [System.Windows.Forms.Keys]::Left -or $e.KeyCode -eq [System.Windows.Forms.Keys]::Right)) {
            if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Left) { Invoke-NavStep -1 } else { Invoke-NavStep 1 }
        } elseif ($e.Control -and -not $e.Alt) {
            $k = [int]$e.KeyCode
            $isArrow = ($e.KeyCode -eq [System.Windows.Forms.Keys]::Left -or $e.KeyCode -eq [System.Windows.Forms.Keys]::Right)
            # in text fields Ctrl+arrow keeps moving by word
            $typing = $false
            $fc = $form.ActiveControl
            while ($fc -is [System.Windows.Forms.ContainerControl] -and $null -ne $fc.ActiveControl) { $fc = $fc.ActiveControl }
            if ($fc -is [System.Windows.Forms.TextBoxBase] -and -not $fc.ReadOnly) { $typing = $true }
            if ($fc -is [System.Windows.Forms.ComboBox] -and [string]$fc.DropDownStyle -eq 'DropDown') { $typing = $true }
            if ($fc -is [System.Windows.Forms.UpDownBase]) { $typing = $true }
            if ($isArrow -and $typing) {
                $handled = $false
            } elseif ($isArrow) {
                $n = $tabs.TabPages.Count
                $step = 1; if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Left) { $step = -1 }
                $tabs.SelectedIndex = (($tabs.SelectedIndex + $step) % $n + $n) % $n
            } elseif ($k -ge [int][System.Windows.Forms.Keys]::D0 -and $k -le [int][System.Windows.Forms.Keys]::D9) {
                $n = $k - [int][System.Windows.Forms.Keys]::D0
                $idx = $n - 1
                if ($n -eq 0) { $idx = 9 }
                if ($idx -lt $tabs.TabPages.Count) { $tabs.SelectedIndex = $idx }
            } else {
                switch ($e.KeyCode) {
                    ([System.Windows.Forms.Keys]::E) { }      # handled by the message filter (works in text boxes too)
                    ([System.Windows.Forms.Keys]::T) { $script:SpeedTrigger = 'Manual'; $tabs.SelectedTab = $pageSuite; Start-NtSpeedRun -State $State }
                    ([System.Windows.Forms.Keys]::L) { }      # handled by the message filter (works in text boxes too)
                    ([System.Windows.Forms.Keys]::G) { $tabs.SelectedTab = $pageLog }
                    ([System.Windows.Forms.Keys]::H) { $tabs.SelectedTab = $pageHealth }
                    ([System.Windows.Forms.Keys]::D) { $tabs.SelectedTab = $pageInfo }
                    ([System.Windows.Forms.Keys]::F) { $tabs.SelectedTab = $pageInfo; $State.Info.Find.Focus(); $State.Info.Find.SelectAll() }
                    ([System.Windows.Forms.Keys]::M) { Hide-ToTray }
                    ([System.Windows.Forms.Keys]::Oemplus) { Set-UiZoom 10 }
                    ([System.Windows.Forms.Keys]::Add) { Set-UiZoom 10 }
                    ([System.Windows.Forms.Keys]::OemMinus) { Set-UiZoom -10 }
                    ([System.Windows.Forms.Keys]::Subtract) { Set-UiZoom -10 }
                    ([System.Windows.Forms.Keys]::R) { if ($tabs.SelectedTab -eq $pageInfo) { Edit-DeviceLabel } else { $handled = $false } }
                    default { $handled = $false }
                }
            }
        } else { $handled = $false }
        if ($handled) { $e.Handled = $true; $e.SuppressKeyPress = $true }
    } catch { Write-GuiError 'Shortcut' $_ }
})

$btnScan.Add_Click({
    try {
        Reset-NtNameRetry -State $State
        Start-Scan $true
    } catch { Write-GuiError 'Scan now' $_ }
})

$chkPause.Add_CheckedChanged({
    try { Sync-Paused } catch { Write-GuiError 'Pause option' $_ }
})
