#Requires -Version 5.1
<#
.SYNOPSIS
    Network tool: live topology of your LAN, real-time latency/throughput, and Edge-powered
    Speedtest and packet-loss tabs, in one window.

.PARAMETER Interval
    Seconds between automatic discovery scans (default 30).

.PARAMETER ProbeHost
    Host used for the "Internet" latency graph (default 1.1.1.1).

.PARAMETER WebView2Dir
    Folder holding the WebView2 wrapper DLLs (default: .\Libs\WebView2, downloaded on demand).

.EXAMPLE
    .\Network_tool.ps1
    .\Network_tool.ps1 -Interval 15 -ProbeHost 8.8.8.8
    powershell -WindowStyle Hidden -File .\Network_tool.ps1     # no console window
#>
[CmdletBinding()]
param(
    [int]$Interval = 30,
    [string]$ProbeHost = '1.1.1.1',
    [string]$WebView2Dir = '',
    [switch]$NoPublicIP,
    [switch]$NoSweep
)

$root = $PSScriptRoot
if (-not $root) { $root = (Get-Location).Path }

# WinForms and WebView2 need a single-threaded apartment. Relaunch in one if necessary.
if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA' -and $PSCommandPath) {
    $argList = @('-STA', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $PSCommandPath))
    foreach ($k in $PSBoundParameters.Keys) {
        $v = $PSBoundParameters[$k]
        if ($v -is [System.Management.Automation.SwitchParameter]) {
            if ($v.IsPresent) { $argList += ('-{0}' -f $k) }
        } else {
            $argList += ('-{0}' -f $k)
            $argList += ('"{0}"' -f $v)
        }
    }
    Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList $argList
    return
}

# ------------------------------------------------------------------ modules
$modDir = Join-Path $root 'Modules'
foreach ($m in 'Core', 'Models', 'Discovery', 'Resolver', 'Theme', 'Live', 'Intel', 'Layout', 'Render', 'Assistant', 'InfoTab', 'Web', 'Speed', 'SpeedTab') {
    $p = Join-Path $modDir ('NetTool.{0}.psm1' -f $m)
    if (-not (Test-Path -LiteralPath $p)) { throw "Missing module file: $p" }
    try {
        Import-Module -Name $p -Force -DisableNameChecking -ErrorAction Stop
    } catch {
        throw ("Could not load {0}: {1}`nIf the files came from a download, run:  Get-ChildItem -Recurse '{2}' | Unblock-File" -f $p, $_.Exception.Message, $root)
    }
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }

# ------------------------------------------------------------------ state
$State = New-NtState -Interval $Interval -ProbeHost $ProbeHost
$State.Runspaces = @{
    Scan    = (New-NtRunspace)
    Resolve = (New-NtRunspace)
    Misc    = (New-NtRunspace)
    Speed   = (New-NtRunspace)
    Intel   = (New-NtRunspace)
}
$libDir = $WebView2Dir
if (-not $libDir) { $libDir = Join-Path $root 'Libs\WebView2' }
$userData = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'NetworkTool\WebView2'
$State.Web = New-NtWebState -LibDir $libDir -UserDataFolder $userData
$State.Web.Runspace = $State.Runspaces.Misc

$script:ScanJob = $null
$script:ResJob = $null
$script:IntelJob = $null
$script:LastIntel = [DateTime]::MinValue
$script:LogShown = -1

# vendor lookup: loads oui.txt (full IEEE list) from the project folder when present
[void](Get-NtVendor -Mac '' -OuiPath (Join-Path $root 'oui.txt'))

Write-NtLog ('Network tool started (PowerShell {0}, root {1})' -f $PSVersionTable.PSVersion, $root)

# ------------------------------------------------------------------ form
$cBack = Get-NtColor 'Back'
$cNode = Get-NtColor 'Node'
$cText = Get-NtColor 'Text'
$cSub  = Get-NtColor 'Sub'

$form = New-Object System.Windows.Forms.Form
$form.Text = 'NETWORK TOOL // root@lan'
$form.Size = New-Object System.Drawing.Size(1280, 820)
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
$form.BackColor = $cBack

# top toolbar
$top = New-Object System.Windows.Forms.FlowLayoutPanel
$top.Dock = [System.Windows.Forms.DockStyle]::Top
$top.Height = 38
$top.Padding = New-Object System.Windows.Forms.Padding(6, 6, 6, 0)
$top.BackColor = $cNode

function New-ToolbarCheck {
    param([string]$Text, [bool]$Checked)
    $c = New-Object System.Windows.Forms.CheckBox
    $c.Text = $Text
    $c.AutoSize = $true
    $c.Checked = $Checked
    $c.ForeColor = $cText
    $c.Margin = New-Object System.Windows.Forms.Padding(12, 5, 0, 0)
    $c
}

$btnScan = New-Object System.Windows.Forms.Button
$btnScan.Text = 'Scan now'
$btnScan.Width = 80
$btnScan.FlatStyle = [System.Windows.Forms.FlatStyle]::System
$chkAuto  = New-ToolbarCheck ('Auto-scan ({0} s)' -f $Interval) $true
$chkSweep = New-ToolbarCheck 'Ping sweep' (-not $NoSweep)
$chkPub   = New-ToolbarCheck 'Public IP' (-not $NoPublicIP)
$chkPause = New-ToolbarCheck 'Pause scans during web tests' $true
$btnExport = New-Object System.Windows.Forms.Button
$btnExport.Text = 'Export PNG'
$btnExport.Width = 90
$btnExport.FlatStyle = [System.Windows.Forms.FlatStyle]::System
$btnExport.Margin = New-Object System.Windows.Forms.Padding(12, 3, 0, 0)
$top.Controls.AddRange(@($btnScan, $chkAuto, $chkSweep, $chkPub, $chkPause, $btnExport))

# status bar
$status = New-Object System.Windows.Forms.Label
$status.Dock = [System.Windows.Forms.DockStyle]::Bottom
$status.Height = 24
$status.ForeColor = $cSub
$status.BackColor = $cNode
$status.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
$status.Padding = New-Object System.Windows.Forms.Padding(8, 0, 0, 0)

# topology tab: canvas (left) + live panel and details (right)
$pageTopo = New-Object System.Windows.Forms.TabPage
$pageTopo.Text = 'Topology'
$pageTopo.BackColor = $cBack

$right = New-Object System.Windows.Forms.Panel
$right.Dock = [System.Windows.Forms.DockStyle]::Right
$right.Width = 310
$right.BackColor = $cBack

$statsPanel = New-Object System.Windows.Forms.Panel
$statsPanel.Dock = [System.Windows.Forms.DockStyle]::Top
$statsPanel.Height = 372
$statsPanel.BackColor = $cBack
$statsPanel.GetType().GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance,NonPublic').SetValue($statsPanel, $true, $null)

$details = New-Object System.Windows.Forms.TextBox
$details.Dock = [System.Windows.Forms.DockStyle]::Fill
$details.Multiline = $true
$details.ReadOnly = $true
$details.BackColor = $cNode
$details.ForeColor = $cText
$details.BorderStyle = [System.Windows.Forms.BorderStyle]::None
$details.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
$details.Font = New-Object System.Drawing.Font('Consolas', 9)
$right.Controls.AddRange(@($details, $statsPanel))      # Fill control first

$scroll = New-Object System.Windows.Forms.Panel
$scroll.Dock = [System.Windows.Forms.DockStyle]::Fill
$scroll.AutoScroll = $true
$scroll.BackColor = $cBack

$canvas = New-Object System.Windows.Forms.Panel
$canvas.Location = New-Object System.Drawing.Point(0, 0)
$canvas.Size = New-Object System.Drawing.Size(800, 600)
$canvas.GetType().GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance,NonPublic').SetValue($canvas, $true, $null)
$scroll.Controls.Add($canvas)
$pageTopo.Controls.AddRange(@($scroll, $right))         # Fill control first

# LAN details tab (adapters, vendors, ports, UPnP)
$pageInfo = New-NtInfoTab -State $State

# native speed + packet loss + jitter test
$State.Speed = New-NtSpeedState
$State.Speed.CanStart = { ($null -eq $script:ScanJob) -and ($null -eq $script:ResJob) -and ($null -eq $script:IntelJob) }
$pageSuite = New-NtSpeedTab -State $State

# web tabs (Edge / WebView2)
$pageSpeed  = New-NtWebTab -State $State -Title 'Speedtest' -Url 'https://www.speedtest.net/'
$pagePacket = New-NtWebTab -State $State -Title 'Packet loss' -Url 'https://packetlosstest.com/'

# log tab
$pageLog = New-Object System.Windows.Forms.TabPage
$pageLog.Text = 'Log'
$pageLog.BackColor = $cBack
$logBox = New-Object System.Windows.Forms.TextBox
$logBox.Dock = [System.Windows.Forms.DockStyle]::Fill
$logBox.Multiline = $true
$logBox.ReadOnly = $true
$logBox.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
$logBox.BackColor = $cNode
$logBox.ForeColor = $cText
$logBox.BorderStyle = [System.Windows.Forms.BorderStyle]::None
$logBox.Font = New-Object System.Drawing.Font('Consolas', 9)
$pageLog.Controls.Add($logBox)

$tabs = New-Object System.Windows.Forms.TabControl
$tabs.Dock = [System.Windows.Forms.DockStyle]::Fill
$tabs.TabPages.AddRange(@($pageTopo, $pageInfo, $pageSuite, $pageSpeed, $pagePacket, $pageLog))

$form.Controls.AddRange(@($tabs, $status))              # Fill control first; the header is added after theming

$tooltip = New-Object System.Windows.Forms.ToolTip
$tooltip.BackColor = $cNode
$tooltip.ForeColor = $cText

# retro terminal look: restyle every control, owner-draw the tabs
Set-NtThemeControl -Control $form
Set-NtThemeControl -Control $top
$form.BackColor = $cBack

# header: banner + toolbar + content-sized tab strip on the left, fixed assistant box on the right
$strip = Enable-NtThemeTabs -Tabs $tabs
$assistant = New-NtAssistantPanel -State $State

$banner = New-Object System.Windows.Forms.Label
$banner.Dock = [System.Windows.Forms.DockStyle]::Fill
$banner.BackColor = $cBack
$banner.ForeColor = $cText
$banner.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
$banner.Padding = New-Object System.Windows.Forms.Padding(10, 0, 0, 0)
$banner.Font = New-NtThemeFont 17 $true
$banner.Text = "> NETWORK_TOOL`r`n" + '  LAN recon terminal :: all your packets are belong to us'

$headerLeft = New-Object System.Windows.Forms.Panel
$headerLeft.BackColor = $cBack
$headerLeft.Controls.AddRange(@($banner, $strip, $top))   # Fill control first

$header = New-Object System.Windows.Forms.Panel
$header.Dock = [System.Windows.Forms.DockStyle]::Top
$header.Height = 158
$header.BackColor = $cBack
$header.Controls.AddRange(@($headerLeft, $assistant))

# explicit layout (no docking): left part takes the remaining width, the assistant box stays fixed top right
function Update-HeaderLayout {
    $w = [int]$header.ClientSize.Width
    $aw = [int]$assistant.Width
    $assistant.Location = New-Object System.Drawing.Point([Math]::Max(0, ($w - $aw)), 0)
    $headerLeft.Location = New-Object System.Drawing.Point(0, 0)
    $headerLeft.Size = New-Object System.Drawing.Size([Math]::Max(100, ($w - $aw)), [int]$header.ClientSize.Height)
}
$header.Add_Resize({
    try { Update-HeaderLayout } catch { Write-GuiError 'Header layout' $_ }
})
$form.Controls.Add($header)
Update-HeaderLayout
$assistant.BringToFront()

# Keep the window wide enough for the toolbar and every tab button next to the assistant box.
# Runs at startup and whenever tabs are added or renamed; never wider than the screen.
function Update-FormFit {
    $empty = [System.Drawing.Size]::Empty
    $tabsW = [int]$strip.GetPreferredSize($empty).Width
    $toolW = [int]$top.GetPreferredSize($empty).Width
    $needClient = [Math]::Max($tabsW, $toolW) + [int]$assistant.Width + 12
    $chrome = [int]($form.Width - $form.ClientSize.Width)
    $minW = $needClient + $chrome
    try {
        $screenW = [int][System.Windows.Forms.Screen]::FromControl($form).WorkingArea.Width
        if ($minW -gt $screenW) { $minW = $screenW }
    } catch { }
    if ($form.MinimumSize.Width -ne $minW) {
        $form.MinimumSize = New-Object System.Drawing.Size($minW, 600)
        if ($form.Width -lt $minW) { $form.Width = $minW }
    }
}
Update-FormFit

# ------------------------------------------------------------------ actions
function Write-GuiError {
    param([string]$Where, $ErrorRecord)
    Write-NtLog -Level Error -Message ('{0}: {1}' -f $Where, $ErrorRecord.Exception.Message)
}

function Update-Canvas {
    $w = [Math]::Max(400, $scroll.ClientSize.Width - [System.Windows.Forms.SystemInformation]::VerticalScrollBarWidth)
    $res = @(Update-NtLayout -State $State -Width $w)
    $h = 120
    if ($res.Count -gt 0) { $h = ConvertTo-NtInt $res[$res.Count - 1] 120 }
    $canvas.Size = New-Object System.Drawing.Size($w, ([Math]::Max($h, $scroll.ClientSize.Height)))

    # keep the selection across refreshes
    $State.Selected = $null
    if ($State.SelKey) {
        foreach ($n in $State.Nodes) {
            if ($n.Key -eq $State.SelKey) { $State.Selected = $n; break }
        }
    }
    $State.LastDetail = Get-NtNodeDetail -State $State -Node $State.Selected
    $details.Text = $State.LastDetail
    $canvas.Invalidate()
    $statsPanel.Invalidate()
}

function Sync-Paused {
    $onWebTab = ([bool]$chkPause.Checked -and (Test-NtWebTabPage $tabs.SelectedTab))
    $State.Paused = ($onWebTab -or (Test-NtSpeedRunning $State))
}

function Start-Scan {
    param([bool]$Manual)
    if ($null -ne $script:ScanJob) { return }
    $btnScan.Enabled = $false
    $needPub = [bool]$chkPub.Checked -and ($Manual -or (((Get-Date) - $State.PubTime).TotalMinutes -gt 10))
    $script:ScanJob = Start-NtDiscoveryJob -State $State -Runspace $State.Runspaces.Scan -Sweep ([bool]$chkSweep.Checked) -Public ([bool]$needPub)
    if ($null -eq $script:ScanJob) {
        $btnScan.Enabled = $true
        $State.Summary = 'Could not start a scan (see Log tab)'
        $State.NextScan = (Get-Date).AddSeconds($Interval)
    }
}

function Complete-Scan {
    $worker = $script:ScanJob
    $script:ScanJob = $null
    try {
        $result = Complete-NtWorker $worker
        if ($null -ne $result -and $null -ne $result.PSObject.Properties['Subnets']) {
            Merge-NtDiscoveryResult -State $State -Result $result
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
        $State.NextScan = (Get-Date).AddSeconds($Interval)
    }
}

function Start-Intel {
    param([bool]$Force)
    if ($null -ne $script:IntelJob -or -not $State.HasData) { return }
    if (-not $Force -and (((Get-Date) - $script:LastIntel).TotalSeconds -lt 150)) { return }
    $script:LastIntel = Get-Date
    $script:IntelJob = Start-NtIntelJob -State $State -Runspace $State.Runspaces.Intel
}

function Start-Resolve {
    if ($null -ne $script:ResJob) { return }
    $script:ResJob = Start-NtResolveJob -State $State -Runspace $State.Runspaces.Resolve
}

# ------------------------------------------------------------------ events
$canvas.Add_Paint({
    param($sender, $e)
    try { Invoke-NtDrawTopology -State $State -Graphics $e.Graphics } catch { Write-GuiError 'Paint (topology)' $_ }
})

$statsPanel.Add_Paint({
    param($sender, $e)
    try { Invoke-NtDrawStats -State $State -Graphics $e.Graphics -Width $statsPanel.Width } catch { Write-GuiError 'Paint (stats)' $_ }
})

$canvas.Add_MouseMove({
    param($sender, $e)
    try {
        $n = Find-NtNode -State $State -Point $e.Location
        if (-not [object]::ReferenceEquals($n, $State.Hover)) {
            $State.Hover = $n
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

$canvas.Add_MouseClick({
    param($sender, $e)
    try {
        $State.Selected = Find-NtNode -State $State -Point $e.Location
        $State.SelKey = ''
        if ($null -ne $State.Selected) { $State.SelKey = [string]$State.Selected.Key }
        $State.LastDetail = Get-NtNodeDetail -State $State -Node $State.Selected
        $details.Text = $State.LastDetail
        $canvas.Invalidate()
        $statsPanel.Invalidate()
    } catch { Write-GuiError 'MouseClick' $_ }
})

$scroll.Add_Resize({
    try { if ($State.HasData) { Update-Canvas } } catch { Write-GuiError 'Resize' $_ }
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

$tabs.Add_SelectedIndexChanged({
    try {
        $sel = $tabs.SelectedTab
        Sync-Paused
        if (Test-NtWebTabPage $sel) { Enable-NtWebTab -State $State -Page $sel }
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
        $dlg.Filter = 'CSV file|*.csv'
        $dlg.FileName = 'network-devices.csv'
        if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            @(Get-NtInfoRows -State $State) | Select-Object IP, Name, Vendor, Type, Mac, Ports, Upnp, Ping, Loss, Os |
                Export-Csv -LiteralPath $dlg.FileName -NoTypeInformation -Encoding UTF8
            $State.Summary = 'Saved ' + $dlg.FileName
        }
    } catch { Write-GuiError 'Export CSV' $_ }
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
    $topo = New-PanelBitmap $cw $ch { param($g) Invoke-NtDrawTopology -State $State -Graphics $g }
    $stats = New-PanelBitmap $sw $sh { param($g) Invoke-NtDrawStats -State $State -Graphics $g -Width $sw }
    try {
        $lines = @(([string]$details.Text) -split "`r?`n")
        $font = New-NtThemeFont 9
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
    ''
}

function Update-ExportButton {
    $t = Get-ExportTarget
    $btnExport.Enabled = ($t -ne '')
    if ($t -eq 'Log') { $btnExport.Text = 'Export TXT' } else { $btnExport.Text = 'Export PNG' }
}

$btnExport.Add_Click({
    try {
        $target = Get-ExportTarget
        if ($target -eq '') { return }
        if ($target -eq 'Topology' -and -not $State.HasData) { return }
        $stamp = (Get-Date).ToString('yyyy-MM-dd_HHmm')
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
        }
        if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
        $bmp = $null
        switch ($target) {
            'Topology'    { $bmp = New-TopologyExport }
            'LAN details' { $bmp = New-NtInfoBitmap -State $State }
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
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 250
$timer.Add_Tick({
    try {
        # discovery job and auto-scan
        if ($null -ne $script:ScanJob) {
            if (Test-NtWorkerDone $script:ScanJob) { Complete-Scan }
            else { $status.Text = 'Scanning... ' + [string]$State.Sync.Status }
        } elseif ($State.Paused) {
            $status.Text = $State.Summary + '   |   scanning paused while a test is running or a web test tab is open'
        } elseif ($chkAuto.Checked) {
            $left = [int][Math]::Ceiling(($State.NextScan - (Get-Date)).TotalSeconds)
            if ($State.NextScan -eq [DateTime]::MaxValue) {
                $status.Text = $State.Summary
            } elseif ($left -le 0) {
                Start-Scan $false
            } else {
                $busy = ''
                if ($null -ne $script:ResJob) { $busy = '   |   resolving names...' }
                $status.Text = '{0}{1}   |   next scan in {2}s' -f $State.Summary, $busy, $left
            }
        } else {
            $status.Text = $State.Summary
        }

        # blinking terminal cursor on the status line
        if ((([Environment]::TickCount -shr 9) -band 1) -eq 1) { $status.Text = ([string]$status.Text).TrimEnd('_', ' ') + ' _' }
        else { $status.Text = ([string]$status.Text).TrimEnd('_', ' ') }

        # name resolver job (also picks up retries and devices found by later scans)
        if ($null -ne $script:ResJob) {
            if (Test-NtWorkerDone $script:ResJob) {
                $w = $script:ResJob
                $script:ResJob = $null
                Complete-NtResolveJob -State $State -Worker $w
            }
        } elseif ($State.HasData -and -not $State.Paused -and (($State.Clock.ElapsedMilliseconds - [long]$State.LastResCheck) -gt 5000)) {
            $State.LastResCheck = [long]$State.Clock.ElapsedMilliseconds
            Start-Resolve
        }

        # port / UPnP probe worker (starts after scans, at most every 150 s)
        if ($null -ne $script:IntelJob) {
            if (Test-NtWorkerDone $script:IntelJob) {
                $w = $script:IntelJob
                $script:IntelJob = $null
                Merge-NtIntelResult -State $State -Result (Complete-NtWorker $w)
                if ($State.HasData) { Update-Canvas }
            }
        } elseif ($State.HasData -and -not $State.Paused -and $null -eq $script:ScanJob) {
            Start-Intel $false
        }
        $State.Info.Rescan.Enabled = ($null -eq $script:IntelJob)

        # names streamed in -> rebuild the layout
        $ver = [int]$State.Sync.CacheVer
        if ($ver -ne [int]$State.RenderedVer) {
            $State.RenderedVer = $ver
            if ($State.HasData) { Update-Canvas }
        }

        # live pings and throughput
        $changed = @(Update-NtLive -State $State) -contains $true
        if ($changed -and $tabs.SelectedTab -eq $pageTopo) {
            $canvas.Invalidate()
            $statsPanel.Invalidate()
            if ($null -ne $State.Selected) {
                $txt = Get-NtNodeDetail -State $State -Node $State.Selected
                if ($txt -ne $State.LastDetail) { $State.LastDetail = $txt; $details.Text = $txt }
            }
        }

        Update-NtTabStrip -Strip $strip
        Update-FormFit
        try {
            Update-NtAssistant -State $State -Context @{
                Scanning = ($null -ne $script:ScanJob)
                Testing  = (Test-NtSpeedRunning $State)
                Tab      = [string]$tabs.SelectedTab.Text
            }
        } catch { Write-GuiError 'Assistant' $_ }

        Update-NtInfoTab -State $State -Visible ($tabs.SelectedTab -eq $pageInfo)

        # speed + loss test tab, then re-evaluate whether scanning must stay paused
        Update-NtSpeedTab -State $State
        Sync-Paused

        # Edge tabs: finish the component download
        Update-NtWebTabs -State $State

        # log tab
        if ($tabs.SelectedTab -eq $pageLog) {
            $lv = Get-NtLogVersion
            if ($lv -ne $script:LogShown) {
                $script:LogShown = $lv
                $logBox.Lines = [string[]]@(Get-NtLog)
                $logBox.SelectionStart = $logBox.TextLength
                $logBox.ScrollToCaret()
            }
        }
    } catch {
        Write-GuiError 'Timer' $_
    }
})

$form.Add_Shown({
    try {
        Update-ExportButton
        Update-Canvas
        Start-Scan $true
        $timer.Start()
    } catch { Write-GuiError 'Startup' $_ }
})

$form.Add_FormClosing({
    try {
        $timer.Stop()
        Stop-NtWorker $script:ScanJob
        Stop-NtWorker $script:ResJob
        Stop-NtWorker $script:IntelJob
        Remove-NtWebTabs -State $State
        Remove-NtSpeedTab -State $State
        Remove-NtAssistant -State $State
        Stop-NtLive -State $State
        foreach ($rs in @($State.Runspaces.Values)) { try { $rs.CloseAsync() } catch { } }
    } catch { }
})

[void]$form.ShowDialog()
