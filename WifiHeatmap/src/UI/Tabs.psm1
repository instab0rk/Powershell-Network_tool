# The Networks tab (live list and busy channels) and the Settings tab.

$script:T = @{ Grid = $null; Chan = $null; Seen = $null }

function New-WmNetworksTab {
    $page = New-Object System.Windows.Forms.Panel
    $page.Dock = [System.Windows.Forms.DockStyle]::Fill
    $g = New-Object System.Windows.Forms.DataGridView
    $g.Dock = [System.Windows.Forms.DockStyle]::Fill
    $g.ReadOnly = $true; $g.AllowUserToAddRows = $false; $g.AllowUserToResizeRows = $false; $g.AllowUserToDeleteRows = $false; $g.RowHeadersVisible = $false
    $g.EnableHeadersVisualStyles = $false; $g.BorderStyle = [System.Windows.Forms.BorderStyle]::None
    $g.SelectionMode = [System.Windows.Forms.DataGridViewSelectionMode]::FullRowSelect
    $g.CellBorderStyle = [System.Windows.Forms.DataGridViewCellBorderStyle]::SingleHorizontal
    $g.ColumnHeadersBorderStyle = [System.Windows.Forms.DataGridViewHeaderBorderStyle]::None
    $g.ColumnHeadersHeightSizeMode = [System.Windows.Forms.DataGridViewColumnHeadersHeightSizeMode]::DisableResizing
    $g.ColumnHeadersHeight = Get-WmPx 28; $g.RowTemplate.Height = Get-WmPx 24
    $g.Font = Get-WmFont 9.5
    foreach ($c in @(@('Network', 230), @('Signal', 80), @('Quality', 80), @('Channel', 80), @('Band', 70), @('Width', 80), @('Security', 120), @('Access point', 170))) {
        $i = $g.Columns.Add($c[0], $c[0]); $g.Columns[$i].Width = Get-WmPx $c[1]
        $g.Columns[$i].SortMode = [System.Windows.Forms.DataGridViewColumnSortMode]::NotSortable
    }
    $g.Columns[$g.Columns.Count - 1].AutoSizeMode = [System.Windows.Forms.DataGridViewAutoSizeColumnMode]::Fill
    $g.GetType().GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance,NonPublic').SetValue($g, $true, $null)
    $ch = New-WmLabel '' '' 9.5
    $ch.AutoSize = $false; $ch.Dock = [System.Windows.Forms.DockStyle]::Bottom; $ch.Height = Get-WmPx 190
    $ch.Padding = New-Object System.Windows.Forms.Padding((Get-WmPx 12))
    $top = New-WmLabel '  Everything this PC hears right now, strongest first. The Survey tab records these while you walk.' 'sub'
    $top.AutoSize = $false; $top.Dock = [System.Windows.Forms.DockStyle]::Top; $top.Height = Get-WmPx 26; $top.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $page.Controls.AddRange(@($g, $ch, $top))
    $script:T.Grid = $g; $script:T.Chan = $ch
    $page
}

function Update-WmNetworksTab {
    $l = Get-WmLastScan
    if ($null -eq $l) { $script:T.Chan.Text = (Get-WmWifiState).Text; return }
    if ($script:T.Seen -eq $l.End) { return }
    $script:T.Seen = $l.End
    $g = $script:T.Grid; $top = $g.FirstDisplayedScrollingRowIndex
    $rows = @($l.Readings | Sort-Object Rssi -Descending)
    $sc = Get-WmScale
    while ($g.Rows.Count -gt $rows.Count) { $g.Rows.RemoveAt($g.Rows.Count - 1) }
    if ($rows.Count -gt $g.Rows.Count) { [void]$g.Rows.Add($rows.Count - $g.Rows.Count) }
    for ($i = 0; $i -lt $rows.Count; $i++) {
        $r = $rows[$i]; $c = $g.Rows[$i]
        [void]$c.SetValues(@($(if ($r.Ssid -eq '') { '(hidden)' } else { $r.Ssid }), ('{0} dBm' -f $r.Rssi), (Get-WmSignalWord $r.Rssi), $r.Channel, ($r.Band + ' GHz'), ('{0} MHz' -f $r.WidthMHz), $r.Security, $r.Bssid))
        # colours as on the map; on the light theme plain text is easier to read
        if (Test-WmDarkTheme) { $k = [WifiMap.HeatEngine]::Ramp([Math]::Max(-80, $r.Rssi), $sc.Stops, $sc.Rgb) } else { $k = Get-WmColor 'Text' }
        $c.Cells[1].Style.ForeColor = $k; $c.Cells[2].Style.ForeColor = $k
    }
    if (-not $g.Focused) { $g.ClearSelection() }
    if ($top -ge 0 -and $top -lt $g.Rows.Count) { $g.FirstDisplayedScrollingRowIndex = $top }
    $t = "BUSY CHANNELS      (lowest noise is marked <)`n`n"
    foreach ($b in '2.4', '5', '6') {
        $load = @(Get-WmChannelLoad $b $l.Readings)
        $best = @($load | Sort-Object Power)[0]
        foreach ($x in $load) {
            if ($b -eq '6' -and $x.Count -eq 0) { continue }
            $bar = '#' * [Math]::Min(30, $x.Count * 2)
            $t += "{0,4} GHz  ch {1,-4} {2,2} heard  {3,-12} {4}{5}`n" -f $b, $x.Channel, $x.Count, $(if ($x.Count -gt 0) { 'top {0} dBm' -f $x.Strongest } else { 'free' }), $bar, $(if ($x.Channel -eq $best.Channel) { ' <' } else { '' })
        }
    }
    if ($script:T.Chan.Text -ne $t) { $script:T.Chan.Text = $t }
}

function Get-WmSetting { param([string]$Key) $global:WmApp.Settings[$Key] }

function New-WmSettingsTab {
    $page = New-Object System.Windows.Forms.FlowLayoutPanel
    $page.Dock = [System.Windows.Forms.DockStyle]::Fill; $page.AutoScroll = $true
    $page.FlowDirection = [System.Windows.Forms.FlowDirection]::LeftToRight
    $page.Padding = New-Object System.Windows.Forms.Padding((Get-WmPx 12))
    $cols = @(0, 1 | ForEach-Object { $s = New-WmSide; $s.Dock = [System.Windows.Forms.DockStyle]::None; $s.AutoScroll = $false; $s.AutoSize = $true; $s.Padding = New-Object System.Windows.Forms.Padding((Get-WmPx 12), 0, (Get-WmPx 16), (Get-WmPx 24)); $s })
    $refresh = { Update-WmMap -Now; Update-WmPanels }
    $script:T.Theme = New-WmDrop { foreach ($n in (Get-WmThemeNames)) { @{ Text = $n; Value = $n } } } { Get-WmThemeName } { param($v) & $global:WmApp.ApplyTheme $v }
    Update-WmDrop $script:T.Theme
    $col = New-WmDrop { @{ Text = 'Red to green'; Value = 'classic' }; @{ Text = 'Colour-blind safe'; Value = 'viridis' } } { Get-WmSetting 'Colours' } { param($v) $global:WmApp.Settings.Colours = $v; Update-WmMap -Now }
    Update-WmDrop $col
    Add-WmSection $cols[0] 'LOOK' @((New-WmLabel 'Theme' 'sub'), $script:T.Theme, (New-WmLabel 'Heat map colours' 'sub'), $col,
        (New-WmStepper 'Heat map strength' { Get-WmSetting 'Opacity' } { param($v) $global:WmApp.Settings.Opacity = [int]$v; Update-WmMap } 10 10 100 '%' 160),
        (New-WmCheck 'floor plan in theme colours' { Get-WmSetting 'TintPlan' } { param($v) $global:WmApp.Settings.TintPlan = $v; Update-WmMap }),
        (New-WmCheck 'start in full screen' { Get-WmSetting 'FullScreen' } { param($v) $global:WmApp.Settings.FullScreen = $v }))
    $ad = New-WmDrop { @{ Text = 'Automatic'; Value = '' }; foreach ($a in (Get-WmAdapters)) { @{ Text = $a.Name; Value = [string]$a.Id } } } { Get-WmSetting 'Adapter' } { param($v) $global:WmApp.Settings.Adapter = $v; Stop-WmScanner; Start-WmScanner }
    Update-WmDrop $ad
    Add-WmSection $cols[0] 'MEASURING' @((New-WmLabel 'Wi-Fi adapter' 'sub'), $ad,
        (New-WmStepper 'Reach of a reading' { Get-WmSetting 'RadiusM' } { param($v) $global:WmApp.Settings.RadiusM = [double]$v; Update-WmMap -Now } 1 2 20 'm' 160 'A measurement colours the map this far around it. Further away stays blank.'),
        (New-WmCheck 'sound when a Stand reading is done' { Get-WmSetting 'Beep' } { param($v) $global:WmApp.Settings.Beep = $v }))
    $gen = New-WmDrop { foreach ($g in 5, 6, 7) { @{ Text = ('Wi-Fi {0}' -f $g); Value = $g } } } { [int](Get-WmSetting 'WifiGen') } { param($v) $global:WmApp.Settings.WifiGen = [int]$v; Update-WmGoalChange } 262 'The older one of your access points and your devices decides'
    Update-WmDrop $gen
    Add-WmSection $cols[1] 'SPEED GOAL' @((New-WmLabel 'Access points and devices' 'sub'), $gen,
        (New-WmStepper 'Antennas in devices' { Get-WmSetting 'Streams' } { param($v) $global:WmApp.Settings.Streams = [int]$v; Update-WmGoalChange } 1 1 4 '' 160 'Nearly every phone and laptop has 2.'),
        (New-WmCheck 'suggest places after every walk' { Get-WmSetting 'AutoSuggest' } { param($v) $global:WmApp.Settings.AutoSuggest = $v }))
    Add-WmSection $cols[0] 'PLANNER' @(
        (New-WmStepper 'AP power 2.4 GHz' { Get-WmSetting 'Power24' } { param($v) $global:WmApp.Settings.Power24 = [int]$v; Update-WmMap -Now } 1 5 30 'dBm' 160 'Transmit power (EIRP) from the data sheet. In Europe at most 20 dBm on 2.4 GHz.'),
        (New-WmStepper 'AP power 5 GHz' { Get-WmSetting 'Power5' } { param($v) $global:WmApp.Settings.Power5 = [int]$v; Update-WmMap -Now } 1 5 36 'dBm' 160),
        (New-WmStepper 'AP power 6 GHz' { Get-WmSetting 'Power6' } { param($v) $global:WmApp.Settings.Power6 = [int]$v; Update-WmMap -Now } 1 5 36 'dBm' 160),
        (New-WmStepper 'Real AP stronger by' { Get-WmSetting 'TestOffset' } { param($v) $global:WmApp.Settings.TestOffset = [int]$v; if ($null -ne $global:WmApp.BestRuns) { [void](Update-WmBestRuns) }; Update-WmMap -Now } 1 -10 15 'dB' 160 'How much stronger the access point you will buy is than the test device. A phone hotspot is often 5-10 dB weaker than a real access point.'))
    $keys = New-WmLabel ''
    Set-WmBlock $keys (@('Ctrl+1 .. 5    the five tabs', 'Ctrl+Enter     terminal, and back', 'Ctrl+N         new project', 'Ctrl+O         open project', 'Ctrl+S         save (also automatic)', 'Ctrl+V         paste a floor plan', 'Ctrl+Z         undo last reading', 'Ctrl+0         fit the map', 'Esc            finish what you do', 'Alt+Enter      full screen', 'Wheel          zoom the map', 'Right button   move the map', '', 'In the terminal:', 'Ctrl+N         new terminal', 'Ctrl+W         close terminal', 'Ctrl+Tab       next terminal', 'Tab            complete', 'Up / Down      earlier commands', 'Ctrl+C         stop, or copy') -join "`n")
    Add-WmSection $cols[1] 'KEYS' @($keys)
    Add-WmSection $cols[1] 'FILES' @((New-WmLabel $global:WmApp.DataDir 'sub' 8.5), (New-WmButton 'Open data folder' { Start-Process explorer.exe -ArgumentList ('"{0}"' -f $global:WmApp.DataDir) }))
    foreach ($c in $cols) { $page.Controls.Add($c) }
    $page
}

function Update-WmSettingsTab { Update-WmDrop $script:T.Theme }

Export-ModuleMember -Function *-Wm*
