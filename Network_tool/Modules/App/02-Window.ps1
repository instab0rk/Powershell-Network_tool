# Network_tool.ps1, part 02 - The main window: own frame, top bar, header, tabs and pages, address bar.
# Dot-sourced in order by Network_tool.ps1: it runs in the script's own scope, so its variables
# and functions are shared with every other part. Not meant to be run on its own. ASCII only.

# ------------------------------------------------------------------ form
Set-SplashText 'building the window...'
$cBack = Get-NtColor 'Back'
$cNode = Get-NtColor 'Node'
$cText = Get-NtColor 'Text'
$cSub  = Get-NtColor 'Sub'

# ---- own icon in the theme colours (window, taskbar, tray, startup shortcut)
# An own taskbar identity, so Windows shows this icon instead of grouping it under PowerShell
# (the same identity as NETWORK_TOOL.exe, so a pinned launcher and the window share one button).
Set-NtProcessAppId
$script:AppIconPath = ''
try {
    $script:AppIconPath = New-NtAppIconFile -Path (Join-Path $dataDir ('icon-{0}.ico' -f (Get-NtThemeName))) -Back (Get-NtColor 'Back') -Line (Get-NtColor 'Line') -Text (Get-NtColor 'Text') -Hi (Get-NtColor 'Hi')
} catch { Write-NtLog -Level Warn -Message ('App icon: {0}' -f $_.Exception.Message); $script:AppIconPath = '' }

# ---- own window frame: Windows' title bar and border are replaced by the tool's top bar (drag it
# to move, double-click to maximize, Win+arrows and snapping keep working) and a thin border that
# resizes. Settings -> WINDOW -> "Windows title bar" switches back to the normal one.
if (-not ('NtFrameV1' -as [type])) {
    Add-NtType -References @('System.Windows.Forms') -Source @'
using System;
using System.Runtime.InteropServices;
using System.Windows.Forms;
public class NtFrameV1 : NativeWindow {
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }
    [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr h);
    [DllImport("user32.dll")] static extern int GetSystemMetrics(int i);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern bool ReleaseCapture();
    [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr h, int m, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    public int Edge = 5;
    public NtFrameV1(IntPtr h) { AssignHandle(h); Refresh(); }
    public void Refresh() { SetWindowPos(Handle, IntPtr.Zero, 0, 0, 0, 0, 0x0027); }   // NOMOVE|NOSIZE|NOZORDER|FRAMECHANGED
    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x0083 && m.WParam != IntPtr.Zero) {            // WM_NCCALCSIZE: no title bar / border
            if (IsZoomed(m.HWnd)) {
                // maximized windows hang over the screen edge by the frame size: keep the content on screen
                RECT r = (RECT)Marshal.PtrToStructure(m.LParam, typeof(RECT));
                int fx = GetSystemMetrics(32) + GetSystemMetrics(92), fy = GetSystemMetrics(33) + GetSystemMetrics(92);
                r.L += fx; r.T += fy; r.R -= fx; r.B -= fy;
                Marshal.StructureToPtr(r, m.LParam, false);
            }
            m.Result = IntPtr.Zero;
            return;
        }
        if (m.Msg == 0x0086) { m.Result = (IntPtr)1; return; }      // WM_NCACTIVATE: nothing to repaint
        if (m.Msg == 0x0084) {                                       // WM_NCHITTEST: the thin border resizes
            base.WndProc(ref m);
            if (Edge > 0 && !IsZoomed(m.HWnd)) {
                long lp = m.LParam.ToInt64();
                int x = (short)(lp & 0xFFFF), y = (short)((lp >> 16) & 0xFFFF);
                RECT w; GetWindowRect(m.HWnd, out w);
                int g = Edge * 2;
                bool l = x < w.L + Edge, rr = x >= w.R - Edge, t = y < w.T + Edge, b = y >= w.B - Edge;
                bool lc = x < w.L + g, rc = x >= w.R - g, tc = y < w.T + g, bc = y >= w.B - g;
                if ((t && lc) || (l && tc)) m.Result = (IntPtr)13;
                else if ((t && rc) || (rr && tc)) m.Result = (IntPtr)14;
                else if ((b && lc) || (l && bc)) m.Result = (IntPtr)16;
                else if ((b && rc) || (rr && bc)) m.Result = (IntPtr)17;
                else if (l) m.Result = (IntPtr)10;
                else if (rr) m.Result = (IntPtr)11;
                else if (t) m.Result = (IntPtr)12;
                else if (b) m.Result = (IntPtr)15;
            }
            return;
        }
        base.WndProc(ref m);
    }
    // move the window like dragging a title bar (also snaps to screen edges)
    public static void Drag(IntPtr form) { ReleaseCapture(); SendMessage(form, 0x00A1, (IntPtr)2, IntPtr.Zero); }
}
'@
}
$script:OwnFrame = -not [bool]$State.Settings['NativeTitleBar']
$script:Frame = $null
$script:Edge = 0

$form = New-Object System.Windows.Forms.Form
$script:TitleBase = ('NETWORK_TOOL // root@lan // v{0}' -f $script:AppVersion)
$form.Text = $script:TitleBase
if ($script:AppIconPath -ne '') { try { $form.Icon = New-Object System.Drawing.Icon($script:AppIconPath) } catch { } }
$form.Add_HandleCreated({
    if ($script:OwnFrame) { try { $script:Frame = New-Object NtFrameV1($form.Handle); $script:Frame.Edge = [int]$script:Edge } catch { $script:OwnFrame = $false } }
    try {
        $r = Set-NtWindowTaskbarInfo -Handle $form.Handle -Root $root -IconPath ([string]$script:AppIconPath) -ScriptPath ([string]$script:MainScriptPath) -ExePath $script:ExePath
        if ([string]$r -ne '') { Write-NtLog -Level Warn -Message ('Taskbar pin info: ' + $r) }
    } catch { }
})
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
# start centred on the screen the mouse is on, at 85 % of its usable height (no wider than about
# 16:9 on ultrawide screens, never wider than 85 % of the screen)
$startScreen = [System.Windows.Forms.Screen]::FromPoint([System.Windows.Forms.Cursor]::Position)
$wa = $startScreen.WorkingArea
$startH = [int]($wa.Height * 0.85)
$startW = [int][Math]::Min($wa.Width * 0.85, $startH * 1.9)
$form.Bounds = New-Object System.Drawing.Rectangle(([int]($wa.X + ($wa.Width - $startW) / 2)), ([int]($wa.Y + ($wa.Height - $startH) / 2)), $startW, $startH)
$form.MinimumSize = New-Object System.Drawing.Size([int](900 * $script:DpiScale), [int](600 * $script:DpiScale))
# window size / position / mode of the last session (Settings: WindowBounds "x,y,w,h", WindowMode
# Normal | Maximized | Full). Only used if the window is still mostly on a connected screen.
$script:FullScreen = $false
$script:PreFull = $null
$script:StartMode = [string]$State.Settings['WindowMode']
try {
    $wb = @(([string]$State.Settings['WindowBounds']).Split(',') | ForEach-Object { [int]$_ })
    if ($wb.Count -eq 4 -and $wb[2] -ge $form.MinimumSize.Width -and $wb[3] -ge $form.MinimumSize.Height) {
        $rb = New-Object System.Drawing.Rectangle($wb[0], $wb[1], $wb[2], $wb[3])
        $onScreen = $false
        foreach ($scr in [System.Windows.Forms.Screen]::AllScreens) {
            $ix = [System.Drawing.Rectangle]::Intersect($scr.WorkingArea, $rb)
            if ($ix.Width -ge [Math]::Min(300, $rb.Width) -and $ix.Height -ge [Math]::Min(200, $rb.Height) -and $ix.Y -le $rb.Y + 40) { $onScreen = $true }
        }
        if ($onScreen) { $form.Bounds = $rb }
    }
} catch { }
if ($script:StartMode -eq 'Maximized') { $form.WindowState = [System.Windows.Forms.FormWindowState]::Maximized }

$form.BackColor = $cBack

# top toolbar
$top = New-Object System.Windows.Forms.FlowLayoutPanel
$top.Dock = [System.Windows.Forms.DockStyle]::Top
$top.Height = 38
$top.Padding = New-Object System.Windows.Forms.Padding(8, 6, 8, 0)
$top.BackColor = $cNode

# One look for the whole top bar: buttons of the same height and padding (width follows the
# text), check boxes centred on the buttons, the same gaps everywhere.
function New-ToolbarButton {
    param([string]$Text, [int]$Gap = 8)
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $Text
    $b.AutoSize = $true
    $b.AutoSizeMode = [System.Windows.Forms.AutoSizeMode]::GrowAndShrink
    $b.MinimumSize = New-Object System.Drawing.Size(0, 26)
    $b.Padding = New-Object System.Windows.Forms.Padding(8, 0, 8, 0)
    $b.Margin = New-Object System.Windows.Forms.Padding($Gap, 0, 0, 0)
    $b.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $b.FlatStyle = [System.Windows.Forms.FlatStyle]::System
    $b
}
function New-ToolbarCheck {
    param([string]$Text, [bool]$Checked)
    $c = New-Object System.Windows.Forms.CheckBox
    $c.Text = $Text
    $c.AutoSize = $true
    $c.Checked = $Checked
    $c.ForeColor = $cText
    $c.Margin = New-Object System.Windows.Forms.Padding(14, 4, 0, 0)
    $c
}

$btnScan = New-ToolbarButton 'Scan now' 0
$chkAuto  = New-ToolbarCheck ('Auto-scan ({0} s)' -f $State.Settings.ScanInterval) $true
$chkSweep = New-ToolbarCheck 'Ping sweep' (-not $NoSweep)
$chkPub   = New-ToolbarCheck 'Public IP' (-not $NoPublicIP)
$chkPause = New-ToolbarCheck 'Pause scans during web tests' $true
$btnExport = New-ToolbarButton 'Export PNG' 18
$btnKeys = New-ToolbarButton 'Shortcuts (F1)' 8
$btnKeys.Add_Click({ try { Show-Hotkeys } catch { } })
$top.Controls.AddRange(@($btnScan, $chkAuto, $chkSweep, $chkPub, $chkPause, $btnExport, $btnKeys))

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

# saved networks: a drop-down in the address bar to look at another network in Data\Networks
# (Topology, LAN details, Device timeline, Health and Events; read-only), and a button back to
# the network this PC is on. The controls are placed in the address bar further down.
$topoNets = New-Object System.Windows.Forms.ComboBox
$topoNets.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$topoNets.Dock = [System.Windows.Forms.DockStyle]::Left
$topoNets.Width = 300
$topoLive = New-Object System.Windows.Forms.Button
$topoLive.Text = ''
$topoLive.Dock = [System.Windows.Forms.DockStyle]::Left
$topoLive.Width = 34
$topoLive.Enabled = $false
# icon button: "active network" picture, bright when there is a saved network to leave
$topoLive.Add_Paint({
    param($sender, $e)
    try {
        $c = Get-NtColor 'Text'
        if (-not $sender.Enabled) { $c = Get-NtColor 'Line' }
        $sz = [single]([Math]::Min($sender.ClientSize.Width, $sender.ClientSize.Height) - 10)
        if ($sz -lt 8) { $sz = 8 }
        [NtGlyphV1]::Draw($e.Graphics, 'live', [single](($sender.ClientSize.Width - $sz) / 2), [single](($sender.ClientSize.Height - $sz) / 2), $sz, $c)
    } catch { }
})
$script:TopoView = $null          # $null = live; else a read-only state built from a saved network folder
$script:TopoNetDirs = @()
$script:TopoComboBusy = $false

# LAN details tab (adapters, vendors, ports, UPnP)
$pageInfo = New-NtInfoTab -State $State

# native speed + packet loss + jitter test
$State.Speed = New-NtSpeedState
$State.Speed.CanStart = { ($null -eq $script:ScanJob) -and ($null -eq $script:ResJob) -and ($null -eq $script:IntelJob) }
$pageSuite = New-NtSpeedTab -State $State

# next automatic speed test, shown in the speed tab toolbar
$lblNextSpeed = New-Object System.Windows.Forms.Label
$lblNextSpeed.AutoSize = $true
$lblNextSpeed.ForeColor = $cSub
$lblNextSpeed.Margin = New-Object System.Windows.Forms.Padding(16, 8, 0, 0)
$State.Speed.BtnCopy.Parent.Controls.Add($lblNextSpeed)

# monitoring tabs: Health, Path, Wi-Fi
$mon = New-NtMonitorTabs -State $State
$pageHealth = $mon.Health.Page
$pagePath = $mon.Path.Page
$pageWifi = $mon.Wifi.Page

# ping graph and settings tabs
$pagePing = New-NtPingGraphTab -State $State -Spec ([string]$State.Settings.PingTargets)
$pageSettings = New-NtSettingsTab -State $State
$pagePres = New-NtPresenceTab -State $State
$pageEvents = New-NtEventsTab -State $State

# tools tab: Wake-on-LAN, port scan, DNS, IP info, subnet calc, LAN speed, walk test, capture
$pageTools = New-NtToolsTab -State $State
$pageCmds = New-NtQuickCmdsTab -State $State
$pageConns = New-NtConnsTab -State $State
$pageTerm = New-NtTerminalTab -State $State
$pageBrowser = New-NtBrowserTab -State $State
$pageSec = New-NtSecurityTab -State $State -DataDir $dataDir

# web tabs (Edge / WebView2)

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
$tabs.TabPages.AddRange(@($pageTopo, $pageInfo, $pagePres, $pageHealth, $pageEvents, $pagePing, $pagePath, $pageWifi, $pageSuite, $pageSec, $pageTools, $pageCmds, $pageTerm, $pageBrowser, $pageConns, $pageSettings, $pageLog))
# the tab buttons in groups, with the group name in front of each group
$tabGroups = @{}
foreach ($pair in @(
        @('NETWORK', @($pageTopo, $pageInfo, $pagePres)), @('MONITORING', @($pageHealth, $pageEvents, $pagePing, $pagePath, $pageWifi)),
        @('TESTS AND SECURITY', @($pageSuite, $pageSec)), @('TOOLS', @($pageTools, $pageCmds, $pageTerm, $pageBrowser)),
        @('THIS APP', @($pageConns, $pageSettings, $pageLog)))) {
    foreach ($pg in $pair[1]) { if ($null -ne $pg) { $tabGroups[[string]$pg.GetHashCode()] = $pair[0] } }
}

# all content lives on a "stage" panel: full width on normal screens, centred on ultrawide ones
# (the sides then show the plain background)
$stage = New-Object System.Windows.Forms.Panel
$stage.BackColor = $cBack
$stage.Controls.AddRange(@($tabs, $status))             # Fill control first; the header is added after theming
$form.Controls.Add($stage)

# tray icon for alert balloons
$notify = New-Object System.Windows.Forms.NotifyIcon
$notify.Icon = [System.Drawing.SystemIcons]::Information
if ($script:AppIconPath -ne '') { try { $notify.Icon = New-Object System.Drawing.Icon($script:AppIconPath, [System.Windows.Forms.SystemInformation]::SmallIconSize) } catch { } }
$notify.Text = ('Network tool v{0}' -f $script:AppVersion)
$notify.Visible = $true
$State.Mon.Notify = $notify
$notify.Add_DoubleClick({ try { Show-FromTray } catch { } })

$tooltip = New-Object System.Windows.Forms.ToolTip
$tooltip.BackColor = $cNode
$tooltip.ForeColor = $cText
$tooltip.AutoPopDelay = 20000          # device hover text (with your notes) stays up long enough to read
$tooltip.InitialDelay = 400

# retro terminal look: restyle every control, owner-draw the tabs
Set-NtThemeControl -Control $form
Set-NtThemeControl -Control $top
$form.BackColor = $cBack
# input fields need to stand out from the toolbar: dark-green fill, bright text
$inputBack = (Get-NtPalette)['Input']
$mon.Path.Target.BackColor = $inputBack
$mon.Path.Target.ForeColor = $cText
$mon.Path.Target.FlatStyle = [System.Windows.Forms.FlatStyle]::Standard
$mon.Path.Target.Font = New-NtThemeFont 10
Set-NtToolInputStyle
Set-NtSettingsInputStyle
foreach ($c in @($State.PGUi.Inputs)) {
    $c.BackColor = $inputBack
    $c.ForeColor = $cText
    $c.Font = New-NtThemeFont 9.5
    if ($c -is [System.Windows.Forms.TextBox]) { $c.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle }
    if ($c -is [System.Windows.Forms.ComboBox]) { $c.FlatStyle = [System.Windows.Forms.FlatStyle]::Standard }
}

# header: banner + toolbar + content-sized tab strip on the left, fixed assistant box on the right
$strip = Enable-NtThemeTabs -Tabs $tabs
$strip.Tag.Groups = $tabGroups
Update-NtTabStrip -Strip $strip
# The page frame of the tab control is drawn by Windows in white: the pages now cover it, apart
# from a 1-pixel frame that is drawn in the theme's line colour.
if (-not ('NtTabFrameV1' -as [type])) {
    Add-NtType -References @('System.Windows.Forms', 'System.Drawing') -Source @'
using System;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Windows.Forms;
public class NtTabFrameV1 : NativeWindow {
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }
    public Color Back, Line;
    Control ctl;
    public NtTabFrameV1(Control c, Color back, Color line) { ctl = c; Back = back; Line = line; AssignHandle(c.Handle); }
    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x1328 && m.WParam == IntPtr.Zero) {           // TCM_ADJUSTRECT: page area = all but 1 px
            RECT r = (RECT)Marshal.PtrToStructure(m.LParam, typeof(RECT));
            base.WndProc(ref m);
            r.L += 1; r.T += 1; r.R -= 1; r.B -= 1;
            Marshal.StructureToPtr(r, m.LParam, false);
            return;
        }
        base.WndProc(ref m);
        if (m.Msg == 0x000F) {                                      // WM_PAINT: our frame over Windows' one
            try {
                using (Graphics g = Graphics.FromHwnd(Handle)) {
                    Rectangle rc = ctl.ClientRectangle;
                    using (SolidBrush b = new SolidBrush(Back)) g.FillRectangle(b, rc);
                    using (Pen p = new Pen(Line)) g.DrawRectangle(p, 0, 0, rc.Width - 1, rc.Height - 1);
                }
            } catch { }
        }
    }
}
// Dark scroll bars (Windows 10 1809 and newer) for text boxes, lists and scrolling panels.
public static class NtDarkScrollV1 {
    [DllImport("uxtheme.dll", CharSet = CharSet.Unicode)] static extern int SetWindowTheme(IntPtr h, string app, string idList);
    public static void Apply(IntPtr h, bool dark) { try { SetWindowTheme(h, dark ? "DarkMode_Explorer" : "Explorer", null); } catch { } }
}
'@
}
$tabs.Add_HandleCreated({ try { $script:TabFrame = New-Object NtTabFrameV1($tabs, (Get-NtColor 'Back'), (Get-NtColor 'Line')); $tabs.PerformLayout() } catch { } })
if ($tabs.IsHandleCreated) { try { $script:TabFrame = New-Object NtTabFrameV1($tabs, (Get-NtColor 'Back'), (Get-NtColor 'Line')) } catch { } }
$assistant = New-NtAssistantPanel -State $State
$appUsage = New-NtAppUsagePanel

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
$headerLeft.Controls.AddRange(@($banner, $strip))   # Fill control first

$header = New-Object System.Windows.Forms.Panel
$header.Dock = [System.Windows.Forms.DockStyle]::Top
$header.Height = 158
$header.BackColor = $cBack
$header.Controls.AddRange(@($headerLeft, $appUsage, $assistant))

# explicit layout (no docking): left part takes the remaining width, the assistant box stays fixed top right
function Update-HeaderLayout {
    $w = [int]$header.ClientSize.Width
    $aw = [int]$assistant.Width
    $uw = [int]$appUsage.Width
    $assistant.Location = New-Object System.Drawing.Point([Math]::Max(0, ($w - $aw)), 0)
    $appUsage.Location = New-Object System.Drawing.Point([Math]::Max(0, ($w - $aw - $uw)), 0)
    $appUsage.Height = [Math]::Max([int]$assistant.Height, 40)
    $headerLeft.Location = New-Object System.Drawing.Point(0, 0)
    $headerLeft.Size = New-Object System.Drawing.Size([Math]::Max(100, ($w - $aw - $uw)), [int]$header.ClientSize.Height)
}
$header.Add_Resize({
    try { Update-HeaderLayout } catch { Write-GuiError 'Header layout' $_ }
})
$stage.Controls.Add($header)
# full-width top bar: the toolbar, and minimize / close at the right end (above the assistant;
# also in full screen, where Windows' own buttons are hidden)
$topBar = New-Object System.Windows.Forms.Panel
$topBar.Dock = [System.Windows.Forms.DockStyle]::Top
$topBar.Height = 38
$topBar.BackColor = $cNode
$top.Dock = [System.Windows.Forms.DockStyle]::Fill
$winBox = New-Object System.Windows.Forms.FlowLayoutPanel
$winBox.Dock = [System.Windows.Forms.DockStyle]::Right
$winBox.AutoSize = $true
$winBox.WrapContents = $false
$winBox.Padding = New-Object System.Windows.Forms.Padding(0, 6, 8, 0)
$winBox.BackColor = $cNode
# the title sits between the toolbar and the buttons; it gets what space is left (shortened with
# "..." or hidden on narrow windows) - the buttons always stay
$winTitle = New-Object System.Windows.Forms.Label
$winTitle.AutoSize = $false
$winTitle.AutoEllipsis = $true
$winTitle.Dock = [System.Windows.Forms.DockStyle]::Right
$winTitle.TextAlign = [System.Drawing.ContentAlignment]::MiddleRight
$winTitle.ForeColor = $cSub
$winTitle.BackColor = $cNode
$winTitle.Padding = New-Object System.Windows.Forms.Padding(0, 0, 12, 0)
$winTitle.Width = 0
$winTitle.Text = $form.Text
$winMin = New-ToolbarButton ' ' 0
$winMax = New-ToolbarButton ' ' 6
$winClose = New-ToolbarButton ' ' 6
$winMin.Tag = 'min'; $winMax.Tag = 'max'; $winClose.Tag = 'close'
foreach ($b in @($winMin, $winMax, $winClose)) {
    $b.AutoSize = $false
    $b.Size = New-Object System.Drawing.Size(40, 26)
    # the symbol is drawn (thin lines in the text colour), like Windows' own buttons
    $b.Add_Paint({
        param($sender, $e)
        try {
            $g = $e.Graphics
            $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
            $pen = New-Object System.Drawing.Pen($sender.ForeColor, [single][Math]::Max(1.0, [Math]::Round($sender.Height / 22.0)))
            try {
                $cx = [single]($sender.Width / 2.0); $cy = [single]($sender.Height / 2.0)
                $h = [single]([Math]::Round($sender.Height * 0.18))
                switch ([string]$sender.Tag) {
                    'min'     { $g.DrawLine($pen, $cx - $h, $cy, $cx + $h, $cy) }
                    'max'     { $g.DrawRectangle($pen, [single]($cx - $h), [single]($cy - $h), [single](2 * $h), [single](2 * $h)) }
                    'restore' {
                        $o = [single][Math]::Max(2.0, $h / 2.5)
                        $g.DrawRectangle($pen, [single]($cx - $h), [single]($cy - $h + $o), [single](2 * $h - $o), [single](2 * $h - $o))
                        $g.DrawLine($pen, [single]($cx - $h + $o), [single]($cy - $h), [single]($cx + $h), [single]($cy - $h))
                        $g.DrawLine($pen, [single]($cx + $h), [single]($cy - $h), [single]($cx + $h), [single]($cy + $h - $o))
                    }
                    'close'   { $g.DrawLine($pen, $cx - $h, $cy - $h, $cx + $h, $cy + $h); $g.DrawLine($pen, $cx - $h, $cy + $h, $cx + $h, $cy - $h) }
                }
            } finally { $pen.Dispose() }
        } catch { }
    })
}
$winBox.Controls.AddRange(@($winMin, $winMax, $winClose))
$topBar.Controls.AddRange(@($top, $winTitle, $winBox))
foreach ($b in @($winMin, $winMax, $winClose)) { Set-NtThemeControl -Control $b; $b.Font = $btnScan.Font; $b.TabStop = $false }
$winTitle.Font = New-NtThemeFont 8.5
$winMin.Add_Click({ try { $form.WindowState = [System.Windows.Forms.FormWindowState]::Minimized } catch { } })
$winMax.Add_Click({ try { Switch-Maximize } catch { } })
$winClose.Add_Click({ try { $form.Close() } catch { } })
# maximize / restore; from full screen it goes back to the window
function Switch-Maximize {
    if ($script:FullScreen) { Set-FullScreen $false; return }
    if ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Maximized) { $form.WindowState = [System.Windows.Forms.FormWindowState]::Normal }
    else { $form.WindowState = [System.Windows.Forms.FormWindowState]::Maximized }
}
function Update-WinButtons {
    $t = $(if ($script:FullScreen -or $form.WindowState -eq [System.Windows.Forms.FormWindowState]::Maximized) { 'restore' } else { 'max' })
    if ([string]$winMax.Tag -ne $t) { $winMax.Tag = $t; $winMax.Invalidate() }
}
# the top bar is the title bar: drag to move, double-click to maximize / restore
$dragBar = {
    param($sender, $e)
    try {
        if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
        if ($e.Clicks -ge 2) { Switch-Maximize; return }
        if ($script:FullScreen) { return }
        if ($script:OwnFrame) { [NtFrameV1]::Drag($form.Handle) }
    } catch { }
}
foreach ($c in @($topBar, $top, $winBox, $winTitle)) { $c.Add_MouseDown($dragBar) }
$stage.Controls.Add($topBar)
Update-HeaderLayout
$assistant.BringToFront()

# ---- address bar (like a browser): back / forward, the path of what is shown, and the Ctrl+L
# search with its results dropping down under it
$nav = New-Object System.Windows.Forms.Panel
$nav.Dock = [System.Windows.Forms.DockStyle]::Top
$nav.Height = 34
$nav.BackColor = $cBack
$nav.Padding = New-Object System.Windows.Forms.Padding(8, 3, 8, 3)
$navBack = New-Object System.Windows.Forms.Button
$navBack.Text = '<'
$navBack.Dock = [System.Windows.Forms.DockStyle]::Left
$navBack.Width = 34
$navFwd = New-Object System.Windows.Forms.Button
$navFwd.Text = '>'
$navFwd.Dock = [System.Windows.Forms.DockStyle]::Left
$navFwd.Width = 34
$navGap = New-Object System.Windows.Forms.Panel
$navGap.Dock = [System.Windows.Forms.DockStyle]::Left
$navGap.Width = 6
$navGap.BackColor = $cBack
$omniHost = New-Object System.Windows.Forms.Panel
$omniHost.Dock = [System.Windows.Forms.DockStyle]::Fill
$omniHost.BackColor = (Get-NtPalette)['Input']
$omniHost.Padding = New-Object System.Windows.Forms.Padding(8, 4, 8, 0)
$omni = New-Object System.Windows.Forms.TextBox
$omni.Dock = [System.Windows.Forms.DockStyle]::Fill
$omni.BorderStyle = [System.Windows.Forms.BorderStyle]::None
$omni.BackColor = (Get-NtPalette)['Input']
$omni.ForeColor = $cText
$omni.Font = New-NtThemeFont 10.5
$omni.TabStop = $false
$omniHost.Controls.Add($omni)
$navGap2 = New-Object System.Windows.Forms.Panel
$navGap2.Dock = [System.Windows.Forms.DockStyle]::Left
$navGap2.Width = 6
$navGap2.BackColor = $cBack
# Fill first, then the left-docked parts from the inside out: < > | live | drop-down | bar
$navGap4 = New-Object System.Windows.Forms.Panel
$navGap4.Dock = [System.Windows.Forms.DockStyle]::Left
$navGap4.Width = 4
$navGap4.BackColor = $cBack
$navNets = New-Object System.Windows.Forms.Button
$navNets.Text = 'Networks'
$navNets.Dock = [System.Windows.Forms.DockStyle]::Left
$navNets.Width = 92
$navGap5 = New-Object System.Windows.Forms.Panel
$navGap5.Dock = [System.Windows.Forms.DockStyle]::Left
$navGap5.Width = 4
$navGap5.BackColor = $cBack
# full-screen note on the right of the address bar (only shown in full screen; click = window)
$navFull = New-Object System.Windows.Forms.Label
$navFull.Dock = [System.Windows.Forms.DockStyle]::Right
$navFull.AutoSize = $true
$navFull.Text = 'FULL SCREEN  -  Alt+Enter for a window'
$navFull.TextAlign = [System.Drawing.ContentAlignment]::MiddleRight
$navFull.Padding = New-Object System.Windows.Forms.Padding(10, 6, 2, 0)
$navFull.BackColor = $cBack
$navFull.Cursor = [System.Windows.Forms.Cursors]::Hand
$navFull.Visible = $false
$navFull.Add_Click({ try { Set-FullScreen $false } catch { } })
$navGap7 = New-Object System.Windows.Forms.Panel
$navGap7.Dock = [System.Windows.Forms.DockStyle]::Right
$navGap7.Width = 6
$navGap7.BackColor = $cBack
$nav.Controls.AddRange(@($omniHost, $navGap7, $navFull, $navGap2, $navNets, $navGap5, $topoNets, $navGap4, $topoLive, $navGap, $navFwd, $navBack))

$navFull.Font = New-NtThemeFont 9 $true
$navFull.ForeColor = Get-NtColor 'Sub'
foreach ($b in @($navBack, $navFwd, $topoLive)) { Set-NtThemeControl -Control $b; $b.Font = New-NtThemeFont 10 $true; $b.TabStop = $false }
Set-NtThemeControl -Control $navNets; $navNets.Font = New-NtThemeFont 9; $navNets.TabStop = $false
$navNets.Add_Click({ try { Show-KnownNetworks } catch { Write-GuiError 'Known networks' $_ } })
$tooltip.SetToolTip($topoLive, 'Back to connected network')
$tooltip.SetToolTip($navFull, 'Full screen. Alt+Enter or a click here switches to a normal window; Alt+Enter again goes back to full screen. Settings -> WINDOW: start in full screen.')
$tooltip.SetToolTip($navNets, 'Known networks: which are monitored and which are paused; start or pause monitoring per network')
$tooltip.SetToolTip($appUsage, ('What this tool itself uses right now: download and upload (pings, scans, lookups, speed tests and the speed-test web views), ' + 'the last minute as graphs, total this session, CPU, memory and open TCP connections. The button top right pauses / resumes all monitoring. ' + 'Run as administrator for an exact download / upload split; without it (shown with ~) the split follows the PC''s current traffic.'))
$topoNets.BackColor = (Get-NtPalette)['Input']
$topoNets.ForeColor = $cText
$topoNets.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
$topoNets.Font = New-NtThemeFont 10.5
$topoNets.TabStop = $false
$tooltip.SetToolTip($topoNets, 'Network shown in Topology, LAN details, Device timeline, Health and Events (saved networks are read-only)')
$tooltip.SetToolTip($navBack, 'Back (Alt+Left, Esc, mouse back button)')
$tooltip.SetToolTip($winMin, 'Minimize (to the taskbar; Settings -> WINDOW can send it to the tray instead)')
$tooltip.SetToolTip($winMax, 'Maximize / restore (or double-click the top bar)')
$tooltip.SetToolTip($winClose, 'Close (like the window''s X: keeps running in the tray if that is switched on in Settings)')
$tooltip.SetToolTip($navFwd, 'Forward (Alt+Right, mouse forward button)')
$stage.Controls.Add($nav)
$stage.Controls.SetChildIndex($nav, $stage.Controls.GetChildIndex($header))   # docked under the header
$stage.Controls.SetChildIndex($topBar, $stage.Controls.Count - 1)                # and the top bar above everything

$omniList = New-Object System.Windows.Forms.ListBox
$omniList.Visible = $false
$omniList.IntegralHeight = $false
$omniList.TabStop = $false
$omniList.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
$omniList.BackColor = $cNode
$omniList.ForeColor = $cText
$omniList.Font = New-NtThemeFont 10.5
$omniList.DrawMode = [System.Windows.Forms.DrawMode]::OwnerDrawFixed
# drawn like the rest: kind in the dim colour, name in the text colour, selection in inverse video
$omniList.Add_DrawItem({
    param($sender, $e)
    try {
        if ($e.Index -lt 0) { return }
        $sel = (($e.State -band [System.Windows.Forms.DrawItemState]::Selected) -ne 0)
        $bg = Get-NtColor 'Node'; $fg = Get-NtColor 'Text'; $fk = Get-NtColor 'Sub'
        if ($sel) { $bg = Get-NtColor 'Text'; $fg = Get-NtColor 'Back'; $fk = Get-NtColor 'Back' }
        $b = New-Object System.Drawing.SolidBrush($bg)
        try { $e.Graphics.FillRectangle($b, $e.Bounds) } finally { $b.Dispose() }
        $txt = [string]$sender.Items[$e.Index]
        $kind = $txt.Substring(0, [Math]::Min(8, $txt.Length)).Trim()
        $rest = $txt.Substring([Math]::Min(9, $txt.Length))
        $flags = [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::Left -bor [System.Windows.Forms.TextFormatFlags]::NoPrefix -bor [System.Windows.Forms.TextFormatFlags]::EndEllipsis
        $kw = [int]([System.Windows.Forms.TextRenderer]::MeasureText('Command  ', $sender.Font).Width)
        $r1 = [System.Drawing.Rectangle]::new(($e.Bounds.X + 8), $e.Bounds.Y, $kw, $e.Bounds.Height)
        $r2 = [System.Drawing.Rectangle]::new(($e.Bounds.X + 8 + $kw), $e.Bounds.Y, [Math]::Max(1, $e.Bounds.Width - $kw - 12), $e.Bounds.Height)
        [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, $kind, $sender.Font, $r1, $fk, $flags)
        [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, $rest, $sender.Font, $r2, $fg, $flags)
    } catch { }
})
$form.Controls.Add($omniList)
$omniList.BringToFront()
$script:OmniEditing = $false
$script:NavHist = New-Object System.Collections.ArrayList
$script:NavPos = -1
$script:NavJump = $false

# Header fit: the toolbar and the tab buttons wrap onto extra rows when the space next to the
# assistant box is too narrow, and the header grows to hold them. Runs at start-up, on resize and
# whenever tabs are added or renamed.
$script:FitKey = ''
function Update-FormFit {
    $s = Get-NtUiScale
    $avail = [Math]::Max(200, [int]$headerLeft.ClientSize.Width - 4)
    # top bar: the window buttons first, then the title gets what the toolbar does not need
    $room = [Math]::Max(0, [int]$topBar.ClientSize.Width - [int]$winBox.GetPreferredSize([System.Drawing.Size]::Empty).Width - 4)
    $tw = 0
    if ($room -gt 0) {
        $pref = [System.Windows.Forms.TextRenderer]::MeasureText([string]$winTitle.Text, $winTitle.Font).Width + [int]$winTitle.Padding.Horizontal + 4
        $minBar = [int](560 * $s)
        $tw = [int][Math]::Min($pref, [Math]::Max(0, $room - $minBar))
        if ($tw -lt [int](110 * $s)) { $tw = 0 }
    }
    if ([int]$winTitle.Width -ne $tw) { $winTitle.Width = $tw; $winTitle.Visible = ($tw -gt 0) }
    $availTop = [Math]::Max(120, $room - $tw)
    $key = ('{0}|{1}|{2:F3}|{3}|{4}' -f $avail, $availTop, $s, $strip.Controls.Count, $winTitle.Text.Length)
    foreach ($b in $strip.Controls) { $key += '|' + $b.Text }
    if ($key -eq $script:FitKey) { return }
    $script:FitKey = $key
    $strip.WrapContents = $true
    $top.WrapContents = $true
    $hs = [int]$strip.GetPreferredSize((New-Object System.Drawing.Size($avail, 0))).Height
    $ht = [int]$top.GetPreferredSize((New-Object System.Drawing.Size($availTop, 0))).Height
    $hs = [Math]::Max([int](30 * $s), $hs + [int](3 * $s))
    $ht = [Math]::Max([int](38 * $s), $ht + [int](2 * $s))
    if ($strip.Height -ne $hs) { $strip.Height = $hs }
    if ($topBar.Height -ne $ht) { $topBar.Height = $ht }
    # banner needs ~2 lines of its font; the header is at least as tall as the assistant box
    $bannerH = [int]($banner.Font.GetHeight() * $(if ($script:UiCompact) { 1.5 } else { 2.4 }))
    $hh = [Math]::Max([int]$assistant.Height, $hs + $bannerH)
    if ($header.Height -ne $hh) { $header.Height = $hh }
}
