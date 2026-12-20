# Network_tool.ps1, part 11 - Terminal / Browser tab switching and the PNG export.
# Dot-sourced in order by Network_tool.ps1: it runs in the script's own scope, so its variables
# and functions are shared with every other part. Not meant to be run on its own. ASCII only.

# ---- Terminal tab: Ctrl+Enter goes there (opens a terminal if none is open) and back to the
# tab you came from
$script:TermPrevTab = $null
function Switch-TerminalTab {
    if ($tabs.SelectedTab -eq $pageTerm) {
        if ($null -ne $script:TermPrevTab -and $tabs.TabPages.Contains($script:TermPrevTab)) { $tabs.SelectedTab = $script:TermPrevTab }
        return
    }
    $tabs.SelectedTab = $pageTerm
}
$tabs.Add_SelectedIndexChanged({
    try {
        $script:KeyFilter.TermActive = ($tabs.SelectedTab -eq $pageTerm -or $tabs.SelectedTab -eq $pageBrowser)
        if ($tabs.SelectedTab -eq $pageBrowser) {
            $script:TermPrevTab = $tabs.SelectedTab
            [void]$form.BeginInvoke([Action]{ try { Show-NtBrowser } catch { Write-GuiError 'Browser' $_ } })
        } elseif ($tabs.SelectedTab -eq $pageTerm) {
            [void]$form.BeginInvoke([Action]{ try { if (-not (Test-NtTerminalOpen)) { [void](New-NtTerminalSession) }; Show-NtTerminal } catch { Write-GuiError 'Terminal' $_ } })
        } else { $script:TermPrevTab = $tabs.SelectedTab }
    } catch { }
    try {
        $sel = $tabs.SelectedTab
        Sync-Paused
        if (Test-NtWebTabPage $sel) { Enable-NtWebTab -State $State -Page $sel; try { Resume-NtWebTabs -State $State -Only $sel } catch { } }
        Update-ExportButton
        if ($sel -eq $pageTopo -and $State.HasData) { $canvas.Invalidate(); $statsPanel.Invalidate() }
    } catch { Write-GuiError 'Tab change' $_ }
})

$State.Info.Rescan.Add_Click({
    try { Start-Intel $true } catch { Write-GuiError 'Rescan ports' $_ }
})
$State.Info.Copy.Add_Click({
    try {
        $State.Info.Rows = @(Get-NtInfoRows -State $State)
        [System.Windows.Forms.Clipboard]::SetText((ConvertTo-NtInfoTsv -Rows $State.Info.Rows))
        $State.Summary = 'Device table copied to clipboard'
    } catch { Write-GuiError 'Copy table' $_ }
})
$State.Info.Csv.Add_Click({
    try {
        $dlg = New-Object System.Windows.Forms.SaveFileDialog
        $dlg.Filter = 'Network map (HTML)|*.html|Spreadsheet (CSV)|*.csv'
        $dlg.FileName = ('network-inventory_{0}' -f (Get-Date).ToString('yyyy-MM-dd'))
        if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $n = Export-NtInventory -State $State -Path $dlg.FileName
            $State.Summary = ('Saved {0} devices to {1}' -f $n, $dlg.FileName)
            if ($dlg.FileName -match '\.html$') { try { Start-Process $dlg.FileName } catch { } }
        }
    } catch { Write-GuiError 'Export inventory' $_ }
})

# ---- PNG export of the current tab (Topology with live stats, LAN details, Speed + loss test)
function New-PanelBitmap {
    param([int]$Width, [int]$Height, [scriptblock]$Draw)
    $bmp = New-Object System.Drawing.Bitmap([Math]::Max(1, $Width), [Math]::Max(1, $Height))
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try { & $Draw $g } finally { $g.Dispose() }
    $bmp
}

function New-TopologyExport {
    $cw = [int]$canvas.Width; $ch = [int]$canvas.Height
    $sw = [int]$statsPanel.Width; $sh = [int]$statsPanel.Height
    $us = Get-NtUiScale
    $topo = New-PanelBitmap $cw $ch { param($g) $g.ScaleTransform([single]$us, [single]$us); Invoke-NtDrawTopology -State (Get-TopoState) -Graphics $g }
    $stats = New-PanelBitmap $sw $sh { param($g) $g.ScaleTransform([single]$us, [single]$us); Invoke-NtDrawStats -State $State -Graphics $g -Width ([int]($sw / $us)) }
    try {
        $lines = @(([string]$details.Text) -split "`r?`n")
        $font = New-NtThemeFont (9 * $us)
        try {
            $lineH = [int][Math]::Ceiling($font.GetHeight()) + 1
            $detH = 16 + $lines.Count * $lineH
            $h = [Math]::Max($ch, $sh + $detH)
            $bmp = New-Object System.Drawing.Bitmap(($cw + $sw), $h)
            $g = [System.Drawing.Graphics]::FromImage($bmp)
            try {
                $g.Clear($cBack)
                $g.DrawImage($topo, 0, 0)
                $g.DrawImage($stats, $cw, 0)
                $pen = New-Object System.Drawing.Pen((Get-NtColor 'Line'), 1)
                try { $g.DrawLine($pen, $cw, 0, $cw, $h) } finally { $pen.Dispose() }
                $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::SingleBitPerPixelGridFit
                $brush = New-Object System.Drawing.SolidBrush($cText)
                try {
                    $y = $sh + 8
                    foreach ($l in $lines) { $g.DrawString($l, $font, $brush, [single]($cw + 10), [single]$y); $y += $lineH }
                } finally { $brush.Dispose() }
            } finally { $g.Dispose() }
            $bmp
        } finally { $font.Dispose() }
    } finally { $topo.Dispose(); $stats.Dispose() }
}

function Get-ExportTarget {
    $sel = $tabs.SelectedTab
    if ($sel -eq $pageTopo)  { return 'Topology' }
    if ($sel -eq $pageInfo)  { return 'LAN details' }
    if ($sel -eq $pageSuite) { return 'Speed test' }
    if ($sel -eq $pageLog)   { return 'Log' }
    if ($sel -eq $pageTools) { return 'ToolsTxt' }
    if ($sel -eq $pageCmds) { return 'CmdsTxt' }
    if ($sel -eq $pageHealth) { return 'Health' }
    if ($sel -eq $pagePath)  { return 'Path' }
    if ($sel -eq $pageWifi)  { return 'Wifi' }
    if ($sel -eq $pagePing)  { return 'Ping graph' }
    if ($sel -eq $pagePres)  { return 'Device timeline' }
    if ($sel -eq $pageEvents) { return 'Events' }
    if ($sel -eq $pageConns) { return 'Conns' }
    ''
}

function Update-ExportButton {
    $t = Get-ExportTarget
    $btnExport.Enabled = ($t -ne '')
    if ($t -eq 'Log' -or $t -eq 'ToolsTxt' -or $t -eq 'CmdsTxt') { $btnExport.Text = 'Export TXT' } elseif ($t -eq 'Conns') { $btnExport.Text = 'Export CSV' } else { $btnExport.Text = 'Export PNG' }
}

$btnExport.Add_Click({
    try {
        $target = Get-ExportTarget
        if ($target -eq '') { return }
        if ($target -eq 'Topology' -and -not $State.HasData) { return }
        $stamp = (Get-Date).ToString('yyyy-MM-dd_HHmm')
        if ($target -eq 'Conns') { [void](Show-NtConnsExport); return }
        if ($target -eq 'ToolsTxt' -or $target -eq 'CmdsTxt') {
            $o = $(if ($target -eq 'CmdsTxt') { Get-NtToolOutput -Key 'cmds' } else { Get-NtToolOutput })
            $dlg = New-Object System.Windows.Forms.SaveFileDialog
            $dlg.Filter = 'Text file|*.txt'
            $dlg.FileName = ('{0}_{1}.txt' -f $o.Key, $stamp)
            if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
            [System.IO.File]::WriteAllText($dlg.FileName, [string]$o.Text, (New-Object System.Text.UTF8Encoding($false)))
            $State.Summary = 'Saved ' + $dlg.FileName
            return
        }
        if ($target -eq 'Log') {
            $dlg = New-Object System.Windows.Forms.SaveFileDialog
            $dlg.Filter = 'Text file|*.txt'
            $dlg.FileName = 'network-tool-log_' + $stamp + '.txt'
            if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
            $head = @(
                ('Network tool log - exported {0}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')),
                ('Host: {0}   PowerShell {1}' -f [Environment]::MachineName, $PSVersionTable.PSVersion),
                ''
            )
            [System.IO.File]::WriteAllLines($dlg.FileName, [string[]]($head + @(Get-NtLog)), (New-Object System.Text.UTF8Encoding($false)))
            $State.Summary = 'Saved ' + $dlg.FileName
            return
        }
        $dlg = New-Object System.Windows.Forms.SaveFileDialog
        $dlg.Filter = 'PNG image|*.png'
        switch ($target) {
            'Topology'    { $dlg.FileName = 'network-topology_' + $stamp + '.png' }
            'LAN details' { $dlg.FileName = 'lan-details_' + $stamp + '.png' }
            'Speed test'  { $dlg.FileName = 'speed-loss-test_' + $stamp + '.png' }
            'Health'      { $dlg.FileName = 'network-health_' + $stamp + '.png' }
            'Path'        { $dlg.FileName = 'network-path_' + $stamp + '.png' }
            'Wifi'        { $dlg.FileName = 'wifi_' + $stamp + '.png' }
            'Ping graph'  { $dlg.FileName = 'ping-graph_' + $stamp + '.png' }
            'Device timeline' { $dlg.FileName = 'device-timeline_' + $stamp + '.png' }
            'Events'      { $dlg.FileName = 'events_' + $stamp + '.png' }
        }
        if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
        $bmp = $null
        switch ($target) {
            'Topology'    { $bmp = New-TopologyExport }
            'LAN details' { $bmp = New-NtInfoBitmap -State (Get-TopoState) }
            'Health'      { $bmp = New-NtMonitorBitmap -State (Get-TopoState) -Which 'Health' -Width ([Math]::Max(900, [int]($mon.Health.Canvas.Width / (Get-NtUiScale)))) }
            'Path'        { $bmp = New-NtMonitorBitmap -State $State -Which 'Path' -Width ([Math]::Max(900, [int]($mon.Path.Canvas.Width / (Get-NtUiScale)))) }
            'Ping graph'  { $bmp = New-NtPingGraphBitmap -State $State -Width ([Math]::Max(1000, [int]($State.PGUi.Canvas.Width / (Get-NtUiScale)))) }
            'Events'      { $bmp = New-NtEventsBitmap -State $State -Width ([Math]::Max(1000, [int]($State.EvUi.Canvas.Width / (Get-NtUiScale)))) }
            'Device timeline' { $bmp = New-NtPresenceBitmap -State (Get-TopoState) -Width ([Math]::Max(1000, [int]($State.PresUi.Canvas.Width / (Get-NtUiScale)))) }
            'Wifi'        { $bmp = New-NtMonitorBitmap -State $State -Which 'Wifi' -Width ([Math]::Max(900, [int]($mon.Wifi.Canvas.Width / (Get-NtUiScale)))) }
            'Speed test'  {
                $sc = $State.Speed.Canvas
                $w = [int]$sc.ClientSize.Width; $h = [int]$sc.ClientSize.Height
                $bmp = New-PanelBitmap $w $h { param($g) Invoke-NtDrawSpeedTab -State $State -Graphics $g -Width $w -Height $h }
            }
        }
        if ($null -ne $bmp) {
            try { $bmp.Save($dlg.FileName, [System.Drawing.Imaging.ImageFormat]::Png) } finally { $bmp.Dispose() }
            $State.Summary = 'Saved ' + $dlg.FileName
        }
    } catch { Write-GuiError 'Export PNG' $_ }
})

# One timer drives everything: scan job, resolver job, auto-scan, live pings, redraws, web tabs, log view.
