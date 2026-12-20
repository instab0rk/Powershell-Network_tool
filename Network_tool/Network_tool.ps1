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
    .\Network_tool.ps1 -SpeedTestHours 12      # automatic speed + loss test every 12 h (default 24)
    .\Network_tool.ps1 -StartMinimized         # start in the system tray (used by "Start with Windows")
    .\Network_tool.ps1 -Attached               # stay in this console (shows errors there; for debugging)

    By default the tool relaunches itself as its own hidden process and returns the prompt at
    once: closing the PowerShell window does not close the tool.
#>
[CmdletBinding()]
param(
    [int]$Interval = 30,
    [string]$ProbeHost = '1.1.1.1',
    [string]$WebView2Dir = '',
    [switch]$NoPublicIP,
    [switch]$NoSweep,
    [double]$SpeedTestHours = 24,
    [switch]$StartMinimized,
    [switch]$Attached,          # run inside the current console instead of detaching
    [switch]$Detached,          # set by the relaunch itself
    [switch]$Restarted          # set by "Restart as administrator": wait for the old copy to close
)

# $appDir: where the code is (this script and Modules). $root: where Data, Libs and the launcher
# live. Run as the script both are this folder. Run as NetworkTool.exe (built by Build-Exe.ps1) the
# code is unpacked to a cache folder and $root is the exe's folder, so the exe and the script share
# the same Data folder when the exe sits next to the script.
# version of this tool; compared with GitHub release tags (v1.2.3) by the update check
$script:AppVersion = '1.0.11'
# The GitHub repository (owner/name) whose releases this copy checks for updates. Built into the
# code so that a freshly downloaded copy (with no Data folder yet) knows where to look; the
# setting Settings -> UPDATES -> repository overrides it when filled in.
$script:UpdateRepoDefault = 'instab0rk/Powershell-Network_tool'

$script:StartClock = [System.Diagnostics.Stopwatch]::StartNew()
$script:StartMarks = [ordered]@{}
$appDir = $PSScriptRoot
if (-not $appDir) { $appDir = (Get-Location).Path }
$script:ExePath = [string]$env:NETTOOL_EXE
$root = $appDir
if ($script:ExePath -ne '' -and (Test-Path -LiteralPath $script:ExePath)) { $root = Split-Path -Parent $script:ExePath } else { $script:ExePath = '' }

# Run detached: relaunch as a separate, hidden PowerShell process (single-threaded apartment, which
# WinForms and WebView2 need) and give the console back at once. Closing the console no longer
# closes the tool. -Attached keeps it in the current console, if that is already STA.
$needSta = ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA')
if ($PSCommandPath -and $script:ExePath -eq '' -and -not $Detached -and (-not $Attached -or $needSta)) {
    $argList = @('-STA', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"{0}"' -f $PSCommandPath), '-Detached')
    foreach ($k in $PSBoundParameters.Keys) {
        if ($k -eq 'Attached' -or $k -eq 'Detached') { continue }
        $v = $PSBoundParameters[$k]
        if ($v -is [System.Management.Automation.SwitchParameter]) {
            if ($v.IsPresent) { $argList += ('-{0}' -f $k) }
        } else {
            $argList += ('-{0}' -f $k)
            $argList += ('"{0}"' -f ([string]$v).Replace('"', '\"'))
        }
    }
    # always Windows PowerShell 5.1 (the tool is built for it), even when started from pwsh 7
    $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (-not (Test-Path -LiteralPath $exe)) { $exe = (Get-Process -Id $PID).Path }
    Start-Process -FilePath $exe -ArgumentList $argList -WindowStyle Hidden
    Write-Host 'Network tool started in its own window. You can close this console.'
    return
}

# Starts a new copy of the tool the same way this one runs (exe or script), e.g. after a theme
# change or to get administrator rights. -Restarted makes it wait until this copy has closed.
function Start-NtSelfCopy {
    param([bool]$Admin = $false)
    if ($script:ExePath -ne '') {
        if ($Admin) { Start-Process -FilePath $script:ExePath -ArgumentList '-Restarted' -Verb RunAs }
        else { Start-Process -FilePath $script:ExePath -ArgumentList '-Restarted' }
        return
    }
    $sp = $PSCommandPath
    if (-not $sp) { $sp = Join-Path $appDir 'Network_tool.ps1' }
    $a = ('-STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Detached -Restarted' -f $sp)
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if ($Admin) { Start-Process -FilePath $ps -Verb RunAs -WindowStyle Hidden -ArgumentList $a }
    else { Start-Process -FilePath $ps -WindowStyle Hidden -ArgumentList $a }
}

# ------------------------------------------------------------------ one copy at a time
# A second start (pinned button, NetworkTool.exe, Start menu, the script again) brings the running
# window to the front - also out of the tray - instead of opening the tool twice.
$script:ShowEvent = $null
$script:InstanceMutex = $null
try {
    $script:InstanceMutex = New-Object System.Threading.Mutex($false, 'Local\NetworkTool.LanTerminal')
    $gotIt = $false
    try { $gotIt = $script:InstanceMutex.WaitOne($(if ($Restarted) { 20000 } else { 0 })) }
    catch [System.Threading.AbandonedMutexException] { $gotIt = $true }      # the last copy crashed
    if (-not $gotIt) {
        try {
            if (-not ('NtFgV1' -as [type])) { Add-Type -TypeDefinition 'public static class NtFgV1 { [System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool AllowSetForegroundWindow(int pid); }' }
            [void][NtFgV1]::AllowSetForegroundWindow(-1)
        } catch { }
        try { $ev = [System.Threading.EventWaitHandle]::OpenExisting('Local\NetworkTool.LanTerminal.Show'); [void]$ev.Set(); $ev.Dispose() } catch { }
        return
    }
    $script:ShowEvent = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, 'Local\NetworkTool.LanTerminal.Show')
    # run as NetworkTool.exe: older unpacked versions are not needed any more (only one copy runs)
    $cacheNow = [string]$env:NETTOOL_APPCACHE
    # (only inside the tool's own cache folder ...\NetworkTool\app - never anywhere else)
    if ($script:ExePath -ne '' -and $cacheNow -ne '' -and (Test-Path -LiteralPath $cacheNow) -and (Split-Path -Parent $cacheNow) -match '\\NetworkTool\\app$') {
        foreach ($old in @(Get-ChildItem -LiteralPath (Split-Path -Parent $cacheNow) -Directory -ErrorAction SilentlyContinue)) {
            if ($old.FullName -ne $cacheNow -and $old.Name -match '^[0-9a-f]{16}(\.tmp\d+)?$' -and ((Get-Date) - $old.LastWriteTime).TotalMinutes -ge 2) { try { Remove-Item -LiteralPath $old.FullName -Recurse -Force -ErrorAction Stop } catch { } }
        }
    }
} catch [System.UnauthorizedAccessException] {
    # the running copy is elevated and this one is not: Windows does not let them share the lock
    if (-not $Restarted) {
        try { Add-Type -AssemblyName System.Windows.Forms; [void][System.Windows.Forms.MessageBox]::Show('The Network tool is already running (as administrator). Open it from the tray icon.', 'Network tool') } catch { }
        return
    }
} catch { }

# ------------------------------------------------------------------ splash
# A small "starting..." window while the modules load (they take a few seconds); closed when the
# main window is shown. NetworkTool.exe shows its own splash even earlier and this script only
# updates and closes it.
$script:Splash = $null
$script:SplashExe = ('NetworkToolHost' -as [type])
function Set-SplashText {
    param([string]$Text)
    try {
        if ($null -ne $script:SplashExe) { [NetworkToolHost]::SetSplashText($Text); return }
        if ($null -ne $script:Splash) { $script:Splash.Label.Text = $Text; $script:Splash.Form.Refresh(); [System.Windows.Forms.Application]::DoEvents() }
    } catch { }
}
function Close-Splash {
    try {
        if ($null -ne $script:SplashExe) { [NetworkToolHost]::CloseSplash() }
        if ($null -ne $script:Splash) { $script:Splash.Form.Close(); $script:Splash.Form.Dispose(); $script:Splash = $null }
    } catch { }
}
if (-not $StartMinimized -and $null -eq $script:SplashExe) {
    try {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing
        $spBack = [System.Drawing.Color]::FromArgb(12, 7, 0); $spText = [System.Drawing.Color]::FromArgb(255, 176, 0); $spSub = [System.Drawing.Color]::FromArgb(194, 127, 0)
        $spForm = New-Object System.Windows.Forms.Form
        $spForm.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
        $spForm.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
        $spForm.Size = New-Object System.Drawing.Size(460, 150)
        $spForm.BackColor = $spBack
        $spForm.ShowInTaskbar = $false
        $spForm.TopMost = $true
        $spForm.Add_Paint({ param($sender, $e) try { $pn = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(255, 176, 0), 2); $e.Graphics.DrawRectangle($pn, 1, 1, ($sender.ClientSize.Width - 3), ($sender.ClientSize.Height - 3)); $pn.Dispose() } catch { } })
        $spIcon = @(Get-ChildItem -LiteralPath (Join-Path $root 'Data') -Filter 'icon-*.ico' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)[0]
        if ($null -ne $spIcon) {
            try {
                $pb = New-Object System.Windows.Forms.PictureBox
                $pb.Image = (New-Object System.Drawing.Icon($spIcon.FullName, 64, 64)).ToBitmap()
                $pb.SizeMode = [System.Windows.Forms.PictureBoxSizeMode]::Zoom
                $pb.SetBounds(22, 40, 64, 64)
                $spForm.Controls.Add($pb)
            } catch { }
        }
        $spTitle = New-Object System.Windows.Forms.Label
        $spTitle.Text = '> NETWORK_TOOL'
        $spTitle.Font = New-Object System.Drawing.Font('Consolas', 16, [System.Drawing.FontStyle]::Bold)
        $spTitle.ForeColor = $spText
        $spTitle.AutoSize = $true
        $spTitle.Location = New-Object System.Drawing.Point(104, 38)
        $spLabel = New-Object System.Windows.Forms.Label
        $spLabel.Text = 'starting...'
        $spLabel.Font = New-Object System.Drawing.Font('Consolas', 9.5)
        $spLabel.ForeColor = $spSub
        $spLabel.AutoSize = $false
        $spLabel.SetBounds(106, 76, 340, 40)
        $spForm.Controls.AddRange(@($spTitle, $spLabel))
        $spForm.Show()
        $spForm.Refresh()
        $script:Splash = @{ Form = $spForm; Label = $spLabel }
    } catch { $script:Splash = $null }
}

# ------------------------------------------------------------------ modules
$modDir = Join-Path $appDir 'Modules'
$modNo = 0
$script:StartMarks['before modules'] = $script:StartClock.ElapsedMilliseconds
$script:ModTimes = [ordered]@{}
foreach ($m in 'Core', 'Models', 'Discovery', 'Resolver', 'Theme', 'Live', 'Intel', 'Uptime', 'Layout', 'Render', 'Assistant', 'InfoTab', 'Web', 'Speed', 'SpeedTab', 'Monitor', 'MonitorTabs', 'Checks', 'ToolsEngine', 'ToolsTab', 'Settings', 'Notify', 'PingGraph', 'Presence', 'Mdns', 'Dashboard', 'EventsTab', 'Mqtt', 'Bluetooth', 'Extras', 'Reports', 'Extras2', 'Watch', 'AppIcon', 'ConnsTab', 'Update', 'Terminal', 'Browser', 'SecIntel', 'Security', 'SecurityTab') {
    $p = Join-Path $modDir ('NetTool.{0}.psm1' -f $m)
    $modNo++
    Set-SplashText ('loading {0} ({1} of 41)...' -f $m.ToLower(), $modNo)
    $script:ModT0 = $script:StartClock.ElapsedMilliseconds
    if (-not (Test-Path -LiteralPath $p)) { Close-Splash; throw "Missing module file: $p" }
    try {
        Import-Module -Name $p -Force -DisableNameChecking -ErrorAction Stop
        $script:ModTimes[$m] = $script:StartClock.ElapsedMilliseconds - $script:ModT0
    } catch {
        Close-Splash
        throw ("Could not load {0}: {1}`nIf the files came from a download, run:  Get-ChildItem -Recurse '{2}' | Unblock-File" -f $p, $_.Exception.Message, $appDir)
    }
}

$script:StartMarks['after modules'] = $script:StartClock.ElapsedMilliseconds
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
# DPI aware: Windows no longer stretches (blurs) the window at 125/150 % display scaling; the tool
# scales itself instead (see "UI scale" below). Must happen before the first window exists.
try {
    if (-not ('NtDpiV1' -as [type])) {
        Add-NtType -Source @'
using System;
using System.Runtime.InteropServices;
public static class NtDpiV1 {
    [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int value);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
}
'@
    }
    try { [void][NtDpiV1]::SetProcessDpiAwareness(1) } catch { [void][NtDpiV1]::SetProcessDPIAware() }
} catch { }
[System.Windows.Forms.Application]::EnableVisualStyles()
$script:DpiScale = 1.0
try { $gfx = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero); $script:DpiScale = [double]$gfx.DpiX / 96.0; $gfx.Dispose() } catch { }
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }

# ------------------------------------------------------------------ state
Set-SplashText 'reading settings and history...'
$State = New-NtState -Interval $Interval -ProbeHost $ProbeHost
$State.Runspaces = @{
    Scan    = (New-NtRunspace)
    Resolve = (New-NtRunspace)
    Misc    = (New-NtRunspace)
    Speed   = (New-NtRunspace)
    Intel   = (New-NtRunspace)
    Health  = (New-NtRunspace)
    Wifi    = (New-NtRunspace)
    History = (New-NtRunspace)
    Checks  = (New-NtRunspace)
    Security = (New-NtRunspace)
    SecIntel = (New-NtRunspace)
    SecWatch = (New-NtRunspace)
    Mdns    = (New-NtRunspace)
    Route   = (New-NtRunspace)
    Bt      = (New-NtRunspace)
    Poe     = (New-NtRunspace)
    Guard   = (New-NtRunspace)
}
$State.Mdns = @{}

# monitoring: Data folder holds devices.json, services.json, speed-history.csv, outages.csv, alerts.log
$dataDir = Join-Path $root 'Data'
Initialize-NtMonitor -State $State -DataDir $dataDir

# settings: Data\settings.json over defaults; launch parameters given explicitly win for this session
$overrides = @{}
if ($PSBoundParameters.ContainsKey('Interval')) { $overrides['ScanInterval'] = $Interval }
if ($PSBoundParameters.ContainsKey('ProbeHost')) { $overrides['ProbeHost'] = $ProbeHost }
if ($PSBoundParameters.ContainsKey('SpeedTestHours')) { $overrides['SpeedTestHours'] = $SpeedTestHours }
[void](Initialize-NtAppSettings -State $State -Overrides $overrides)
if ([double]$State.Settings.SpeedTestHours -le 0) { $State.Settings.SpeedTestHours = 24 }
if ([int]$State.Settings.ScanInterval -lt 10) { $State.Settings.ScanInterval = 30 }
$State.ProbeHost = [string]$State.Settings.ProbeHost
try { Initialize-NtPresence -State $State } catch { Write-NtLog -Level Warn -Message ('Device timeline: {0}' -f $_.Exception.Message) }
$State.Hooks = @{}
$State.Sched = @{ NextAutoSpeed = (Get-Date).AddHours([double]$State.Settings.SpeedTestHours); AppliedHours = [double]$State.Settings.SpeedTestHours }
$libDir = $WebView2Dir
if (-not $libDir) { $libDir = Join-Path $root 'Libs\WebView2' }
$userData = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'NetworkTool\WebView2'
$State.Web = New-NtWebState -LibDir $libDir -UserDataFolder $userData
$State.Web.Runspace = $State.Runspaces.Misc

$script:ScanJob = $null
$script:ResJob = $null
$script:IntelJob = $null
$script:MdnsJob = $null
$script:RouteJob = $null
$script:NextRoute = (Get-Date).AddMinutes(2)
$script:BtJob = $null
$script:NextBt = (Get-Date).AddMinutes(1)
$script:NextPoe = (Get-Date).AddMinutes(1)
$script:PoeJob = $null
$script:LastArpGuard = [DateTime]::MinValue
$script:LocTold = $false
$script:NetIdNext = (Get-Date).AddSeconds(20)
$script:NetIdForce = $false
$script:NetIdPending = $false
$script:HistStale = $false
$script:LastBookmark = [DateTime]::MinValue
$script:LastMdns = [DateTime]::MinValue
$script:FirstDataAt = [DateTime]::MinValue
$script:LastIntel = [DateTime]::MinValue
$script:LogShown = -1
$script:HealthJob = $null
$script:WifiJob = $null
$script:LastHealth = [DateTime]::MinValue
$script:LastWifi = [DateTime]::MinValue
$script:LastNets = [DateTime]::MinValue
$script:SpeedTrigger = 'Manual'
$script:SpeedWasRunning = $false
$script:LastSecondBit = 0
$script:HistJob = $null
$script:ChecksJob = $null
$script:LastChecks = (Get-Date).AddSeconds(-240)       # first network checks about a minute after start
$script:LastMtu = [DateTime]::MinValue
$script:TrayHintShown = $false
$script:NetSigInit = $false
$script:NetSig = ''              # adapters / IPs / gateways last seen (network-change detection)
$script:NetSigPending = '<none>'
$script:NetSigSince = [DateTime]::MinValue
$script:NetSigTick = [DateTime]::MinValue
$script:LastSsid = ''
$script:RescanNow = $false
$script:LinkErrShown = $false
$script:ReallyExit = $false

# vendor lookup: Data\oui.tsv (downloaded IEEE list, refreshed every 60 days), else oui.txt next to
# the script, else the small built-in table
$ouiTsv = Join-Path $dataDir 'oui.tsv'
if (Test-Path -LiteralPath $ouiTsv) { [void](Get-NtVendor -Mac '' -OuiPath $ouiTsv) }
else { [void](Get-NtVendor -Mac '' -OuiPath (Join-Path $root 'oui.txt')) }
$script:OuiJob = $null
$script:OuiRs = $null
$script:OuiTried = $false

Write-NtLog ('Network tool started (PowerShell {0}, root {1})' -f $PSVersionTable.PSVersion, $root)

# ------------------------------------------------------------------ form
Set-SplashText 'building the window...'
$cBack = Get-NtColor 'Back'
$cNode = Get-NtColor 'Node'
$cText = Get-NtColor 'Text'
$cSub  = Get-NtColor 'Sub'

# ---- own icon in the theme colours (window, taskbar, tray, startup shortcut)
# An own taskbar identity, so Windows shows this icon instead of grouping it under PowerShell
# (the same identity as NetworkTool.exe, so a pinned launcher and the window share one button).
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
        $r = Set-NtWindowTaskbarInfo -Handle $form.Handle -Root $root -IconPath ([string]$script:AppIconPath) -ScriptPath ([string]$PSCommandPath) -ExePath $script:ExePath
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
$tabs.TabPages.AddRange(@($pageTopo, $pageInfo, $pagePres, $pageHealth, $pageEvents, $pagePing, $pagePath, $pageWifi, $pageSuite, $pageSec, $pageTools, $pageCmds, $pageConns, $pageTerm, $pageBrowser, $pageSettings, $pageLog))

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

# ------------------------------------------------------------------ UI scale
# Scale = screen DPI x a factor from the window size (designed for about 1700 x 950 logical px)
# x your UI size (Settings / Ctrl+Plus / Ctrl+Minus), so text stays readable from small laptops
# to 4K and ultrawide screens. Below about 1700 x 1000 logical px (e.g. 1920 x 1200 at 125 %)
# the layout turns compact: smaller assistant and usage boxes, a one-line banner and tab
# buttons without brackets, so the pages keep their room. Settings -> WINDOW can force either. Standard controls get scaled fonts,
# sizes, margins and column widths (from their design values, remembered on first use);
# custom-drawn pages zoom with Graphics.ScaleTransform.
$script:UiBase = New-Object 'System.Collections.Generic.Dictionary[object,object]'
$script:UiFonts = @{}
$script:UiApplied = 0.0
$script:UiCompact = $false
$script:UiKey = ('{0}|{1}' -f $State.Settings['UiZoom'], $State.Settings['UiDensity'])
# Ctrl+Plus / Ctrl+Minus: UI size in steps of 10 % (saved)
function Set-UiZoom {
    param([int]$Step)
    $z = 100
    try { $z = [int]$State.Settings['UiZoom'] } catch { }
    $z = [Math]::Max(70, [Math]::Min(160, $z + $Step))
    $State.Settings['UiZoom'] = $z
    try { Save-NtAppSettings -State $State } catch { }
    Update-UiScale -Force
    $State.Summary = ('UI size {0} %  (Ctrl+Plus / Ctrl+Minus; Settings -> WINDOW)' -f $z)
}

function Get-UiFont {
    param([System.Drawing.Font]$Base, [double]$Scale)
    $size = [Math]::Max(6.0, [Math]::Round($Base.SizeInPoints * $Scale * 2) / 2)
    $k = ('{0}|{1}|{2}' -f $Base.FontFamily.Name, $size, [int]$Base.Style)
    if (-not $script:UiFonts.ContainsKey($k)) { $script:UiFonts[$k] = New-Object System.Drawing.Font($Base.FontFamily, [single]$size, $Base.Style, [System.Drawing.GraphicsUnit]::Point) }
    $script:UiFonts[$k]
}

function Save-UiBase {
    param([System.Windows.Forms.Control]$C)
    if (-not $script:UiBase.ContainsKey($C)) {
        $cols = $null
        # lists tagged 'AutoCols' size their own columns to the content
        if ($C -is [System.Windows.Forms.ListView] -and [string]$C.Tag -ne 'AutoCols') { $cols = @($C.Columns | ForEach-Object { [int]$_.Width }) }
        $itemH = 0
        if ($C -is [System.Windows.Forms.ListBox] -and [string]$C.DrawMode -ne 'Normal') { $itemH = [int]$C.ItemHeight }
        $script:UiBase[$C] = @{ Font = $C.Font; W = $C.Width; H = $C.Height; Margin = $C.Margin; Padding = $C.Padding; Cols = $cols; ItemH = $itemH }
    }
    foreach ($ch in $C.Controls) { Save-UiBase $ch }
}

function Scale-Pad {
    param([System.Windows.Forms.Padding]$P, [double]$S)
    New-Object System.Windows.Forms.Padding([int]($P.Left * $S), [int]($P.Top * $S), [int]($P.Right * $S), [int]($P.Bottom * $S))
}

function Set-UiScaleOn {
    param([System.Windows.Forms.Control]$C, [double]$S)
    if (-not $script:UiBase.ContainsKey($C)) { Save-UiBase $C }
    $b = $script:UiBase[$C]
    try {
        $C.Font = Get-UiFont $b.Font $S
        $C.Margin = Scale-Pad $b.Margin $S
        $C.Padding = Scale-Pad $b.Padding $S
        $dock = [string]$C.Dock
        $isHost = ($C -is [System.Windows.Forms.Form] -or $C -is [System.Windows.Forms.TabControl] -or $C -is [System.Windows.Forms.TabPage])
        if (-not $isHost) {
            if ($dock -eq 'Top' -or $dock -eq 'Bottom') { $C.Height = [int]($b.H * $S) }
            elseif ($dock -eq 'Left' -or $dock -eq 'Right') { $C.Width = [int]($b.W * $S) }
            elseif ($dock -eq 'None' -and -not $C.AutoSize -and -not ($C -is [System.Windows.Forms.Panel])) {
                $C.Size = New-Object System.Drawing.Size([int]($b.W * $S), [int]($b.H * $S))
            }
        }
        if ([int]$b.ItemH -gt 0) { $C.ItemHeight = [Math]::Min(255, [int]($b.ItemH * $S)) }
        if ($null -ne $b.Cols) { for ($i = 0; $i -lt $C.Columns.Count -and $i -lt @($b.Cols).Count; $i++) { $C.Columns[$i].Width = [int]($b.Cols[$i] * $S) } }
    } catch { }
    foreach ($ch in $C.Controls) { Set-UiScaleOn $ch $S }
}

# Centres the stage and works out the scale; re-applies it when it changed noticeably.
function Update-UiScale {
    param([switch]$Force)
    if ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Minimized) { return }
    Update-FrameEdge
    $ed = [int]$script:Edge
    $cw = [int]$form.ClientSize.Width - 2 * $ed; $ch = [int]$form.ClientSize.Height - 2 * $ed
    if ($cw -lt 50 -or $ch -lt 50) { return }
    # ultrawide: no wider than about 16:9 (+ a little), centred
    $sw = [int][Math]::Min($cw, [Math]::Round($ch * 1.9))
    $stage.Bounds = New-Object System.Drawing.Rectangle([int]($ed + ($cw - $sw) / 2), $ed, $sw, $ch)
    $d = [double]$script:DpiScale
    $lw = $sw / $d; $lh = $ch / $d
    $f = [Math]::Min($lw / 1700.0, $lh / 950.0)
    # never much smaller than Windows' own scaling: small screens get a compact layout instead
    $f = [Math]::Max(0.92, [Math]::Min(1.6, $f))
    $zoom = 1.0
    try { $zoom = [Math]::Max(0.7, [Math]::Min(1.6, [double]$State.Settings['UiZoom'] / 100.0)) } catch { }
    $s = [Math]::Round($d * $f * $zoom, 2)
    $dens = [string]$State.Settings['UiDensity']
    $compact = $(if ($dens -eq 'Compact') { $true } elseif ($dens -eq 'Comfortable') { $false } else { ($lw / $zoom) -lt 1700 -or ($lh / $zoom) -lt 1000 })
    if (-not $Force -and [Math]::Abs($s - $script:UiApplied) -lt 0.04 -and $compact -eq $script:UiCompact) { return }
    $script:UiApplied = $s
    $script:UiCompact = $compact
    Set-NtUiScale $s
    # suspend layout on every container while fonts and sizes change, then lay out once
    $boxes = New-Object System.Collections.ArrayList
    $walk = { param($c) if ($c.Controls.Count -gt 0) { [void]$boxes.Add($c); foreach ($x in $c.Controls) { & $walk $x } } }
    & $walk $stage
    foreach ($b in $boxes) { $b.SuspendLayout() }
    try {
        Set-UiScaleOn $stage $s
        $hdr = $(if ($compact) { 0.74 } else { 1.0 })
        $assistant.Size = New-Object System.Drawing.Size([int](380 * $s * $hdr), [int](158 * $s * $hdr))
        $appUsage.Size = New-Object System.Drawing.Size([int](190 * $s * $hdr), [int](158 * $s * $hdr))
        Set-NtTabStripCompact $compact
        Update-NtTabStrip -Strip $strip
        if ($compact) {
            $banner.Text = '> NETWORK_TOOL'
            $banner.Font = Get-UiFont $script:UiBase[$banner].Font ($s * 0.8)
        } else {
            $banner.Text = "> NETWORK_TOOL`r`n" + '  LAN recon terminal :: all your packets are belong to us'
        }
    } finally {
        for ($i = $boxes.Count - 1; $i -ge 0; $i--) { $boxes[$i].ResumeLayout($false) }
        $stage.PerformLayout()
    }
    $script:FitKey = ''
    Update-HeaderLayout
    Update-FormFit
    Update-HeaderLayout
    if ($State.HasData) { try { Update-Canvas } catch { } }
    foreach ($c in @($canvas, $statsPanel, $assistant)) { try { $c.Invalidate() } catch { } }
    try { $tabs.SelectedTab.Invalidate($true) } catch { }
}
# Live resize: while the window edge is dragged, a picture of the tool is stretched to the new
# size on every step (one image, so it is fluid); whenever the mouse rests for a quarter of a
# second, and when the drag ends, the real layout, text size and drawings take its place.
# Maximize / restore / snap apply at once.
$script:InSizeMove = $false
$script:LiveTick = [System.Diagnostics.Stopwatch]::StartNew()
$script:CanvasPending = $false
$script:LiveFit = [System.Diagnostics.Stopwatch]::StartNew()
$script:LiveSettled = $true
# During a resize drag: when the mouse has rested for 120 ms, the text size, the header wrapping
# and the drawn pages are brought up to date (one short step), then it waits for the next move.
if (-not ('NtRedrawV1' -as [type])) {
    Add-NtType -Source @'
using System;
using System.Runtime.InteropServices;
public static class NtRedrawV1 {
    [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr h, int m, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern bool RedrawWindow(IntPtr h, IntPtr r, IntPtr rgn, uint flags);
    public static void Off(IntPtr h) { SendMessage(h, 0x000B, IntPtr.Zero, IntPtr.Zero); }
    // back on, and repaint the whole area with its children in one go
    public static void On(IntPtr h) { SendMessage(h, 0x000B, (IntPtr)1, IntPtr.Zero); RedrawWindow(h, IntPtr.Zero, IntPtr.Zero, 0x0001 | 0x0004 | 0x0080 | 0x0100); }
}
'@
}
# Snapshot of the tool shown while a resize is dragged (Paint below stretches it to the new size).
$script:SnapOn = $false
$script:Snap = $null
function Get-StageRect {
    $ed = [int]$script:Edge
    $cw = [int]$form.ClientSize.Width - 2 * $ed; $ch = [int]$form.ClientSize.Height - 2 * $ed
    $sw = [int][Math]::Min($cw, [Math]::Round($ch * 1.9))
    New-Object System.Drawing.Rectangle([int]($ed + ($cw - $sw) / 2), $ed, [Math]::Max(1, $sw), [Math]::Max(1, $ch))
}
function Start-LiveSnap {
    try {
        $stage.Update()
        $r = $stage.RectangleToScreen($stage.ClientRectangle)
        if ($r.Width -lt 10 -or $r.Height -lt 10) { return }
        $bmp = New-Object System.Drawing.Bitmap($r.Width, $r.Height, [System.Drawing.Imaging.PixelFormat]::Format32bppPArgb)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        try { $g.CopyFromScreen($r.Location, [System.Drawing.Point]::Empty, $r.Size) } finally { $g.Dispose() }
        if ($null -ne $script:Snap) { $script:Snap.Dispose() }
        $script:Snap = $bmp
        $script:SnapOn = $true
        $script:SnapFocus = $form.ActiveControl
        $stage.Visible = $false
    } catch { $script:SnapOn = $false }
}
function Stop-LiveSnap {
    if (-not $script:SnapOn) { return }
    $script:SnapOn = $false
    Set-StageBounds
    $stage.Visible = $true
    try { if ($null -ne $script:SnapFocus -and $script:SnapFocus.CanFocus) { [void]$script:SnapFocus.Focus() } } catch { }
    if ($null -ne $script:Snap) { $script:Snap.Dispose(); $script:Snap = $null }
    $form.Invalidate()
}
$script:LiveTimer = New-Object System.Windows.Forms.Timer
$script:LiveTimer.Interval = 40
$script:LiveTimer.Add_Tick({
    try {
        if (-not $script:InSizeMove) { $script:LiveTimer.Stop(); return }
        if ($script:LiveSettled -or $script:LiveFit.ElapsedMilliseconds -lt 250) { return }
        $script:LiveSettled = $true
        Set-NtUiBusy $false
        try {
            Stop-LiveSnap
            Update-UiScale
            Update-FormFit
            if ($State.HasData -and $tabs.SelectedTab -eq $pageTopo) { $script:CanvasTick.Restart(); $script:CanvasPending = $false; Update-Canvas }
            $tabs.SelectedTab.Invalidate($true); $statsPanel.Invalidate()
            $form.Update()
        } finally { Set-NtUiBusy $true }
    } catch { }
})
function Set-StageBounds {
    $ed = [int]$script:Edge
    $cw = [int]$form.ClientSize.Width - 2 * $ed; $ch = [int]$form.ClientSize.Height - 2 * $ed
    $sw = [int][Math]::Min($cw, [Math]::Round($ch * 1.9))
    $r = New-Object System.Drawing.Rectangle([int]($ed + ($cw - $sw) / 2), $ed, $sw, $ch)
    if ($stage.Bounds -ne $r) { $stage.Bounds = $r }
}
# Thin border (resizable) only for a normal window with the own frame; none when maximized or full screen.
function Update-FrameEdge {
    $e = 0
    if ($script:OwnFrame -and -not $script:FullScreen -and $form.WindowState -eq [System.Windows.Forms.FormWindowState]::Normal) { $e = [int][Math]::Max(4, [Math]::Round(5 * $script:DpiScale)) }
    if ($e -ne [int]$script:Edge) {
        $script:Edge = $e
        if ($null -ne $script:Frame) { $script:Frame.Edge = $e }
        try { $form.Invalidate() } catch { }
    }
    try { Update-WinButtons } catch { }
}
$form.Add_Paint({
    param($sender, $e)
    try {
        if ($script:SnapOn -and $null -ne $script:Snap) {
            $g = $e.Graphics
            $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::Low
            $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighSpeed
            $g.DrawImage($script:Snap, (Get-StageRect))
        }
        if ([int]$script:Edge -le 0) { return }
        $pen = New-Object System.Drawing.Pen((Get-NtColor 'Line'), 1)
        try { $e.Graphics.DrawRectangle($pen, 0, 0, $form.ClientSize.Width - 1, $form.ClientSize.Height - 1) } finally { $pen.Dispose() }
    } catch { }
})
$form.Add_Resize({
    try {
        if (-not $script:InSizeMove) { Update-UiScale; return }
        # while the border moves only cheap work: the layout follows at once, drawn pages stretch
        # their last picture; text size and a fresh drawing follow as soon as the mouse rests
        $script:LiveSettled = $false
        $script:LiveFit.Restart()
        # while the border moves, a picture of the tool follows the mouse (one image per step,
        # so it stays fluid); the real layout comes back whenever the mouse rests
        if (-not $script:SnapOn) { Start-LiveSnap }
        $form.Invalidate()
        if (-not $script:LiveTimer.Enabled) { $script:LiveTimer.Start() }
    } catch { Write-GuiError 'Scale' $_ }
})
$script:SizeAtBegin = [System.Drawing.Size]::Empty
$form.Add_ResizeBegin({ $script:InSizeMove = $true; $script:SizeAtBegin = $form.ClientSize; Set-NtUiBusy $true })
$form.Add_ResizeEnd({
    $script:InSizeMove = $false
    try { $script:LiveTimer.Stop() } catch { }
    try { Stop-LiveSnap } catch { }
    Set-NtUiBusy $false
    if ($form.ClientSize -eq $script:SizeAtBegin) { return }      # the window was only moved
    try {
        Set-StageBounds
        Update-UiScale
        if ($State.HasData) { Update-Canvas }
        $script:CanvasPending = $false
        try { $tabs.SelectedTab.Invalidate($true) } catch { }
        $statsPanel.Invalidate()
    } catch { Write-GuiError 'Scale' $_ }
})
# fewer flickers: double-buffer the form and the stage
foreach ($c in @($form, $stage)) { try { $c.GetType().GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance,NonPublic').SetValue($c, $true, $null) } catch { } }
Save-UiBase $stage
Update-UiScale -Force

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

# ---- public Wi-Fi mode: on open Wi-Fi or behind a captive portal (hotel, cafe, airport) the tool
# keeps watching its own connection but stops scanning, probing and name lookups of other
# people's devices. Checked every minute in the background.
$script:PublicMode = $false
$script:PublicWhy = ''
$script:PublicJob = $null
$script:PublicForce = $false
$script:NextPublic = (Get-Date).AddSeconds(20)
function Test-PublicIgnored {
    $lbl = ''
    try { $lbl = [string](Get-NtDataNetworkLabel -State $State) } catch { }
    if ($lbl -eq '') { return $false }
    foreach ($x in (([string]$State.Settings['PublicModeIgnore']) -split ',')) { if ($x.Trim() -ne '' -and $x.Trim() -eq $lbl) { return $true } }
    $false
}
function Set-PublicMode {
    param([bool]$On, [string]$Why = '')
    if ($On -eq $script:PublicMode -and $Why -eq $script:PublicWhy) { return }
    $was = $script:PublicMode
    $script:PublicMode = $On
    $State.PublicMode = $On
    $script:PublicWhy = $Why
    Sync-Paused
    try { Sync-NtDashboard -State $State } catch { }
    if ($On -and -not $was) {
        Add-NtAlert -State $State -Level 'info' -Text ('Public Wi-Fi mode on ({0}): no scanning of other devices here. Ctrl+L -> "public" switches it off for this network.' -f $Why)
        try { Set-NtAssistantSay -State $State -Text ('Public Wi-Fi ({0})! I will keep my scanners to myself here and only watch our own connection.' -f $Why) -Mood 'normal' } catch { }
    } elseif (-not $On -and $was) {
        Add-NtAlert -State $State -Level 'info' -Text 'Public Wi-Fi mode off: normal monitoring again'
        if ($State.HasData) { $State.NextScan = (Get-Date).AddSeconds(2) }
    }
}
function Update-PublicMode {
    if ($null -ne $script:PublicJob) {
        if (-not (Test-NtWorkerDone $script:PublicJob)) { return }
        $w = $script:PublicJob; $script:PublicJob = $null
        $r = $null
        try { $r = Complete-NtWorker $w } catch { }
        if ($null -eq $r) { return }
        $why = ''
        $wifi = $null
        try { $wifi = Get-NtWifiSummary $State.Mon.Wifi.Info } catch { }
        if ([bool]$r.Captive) { $why = 'login page / captive portal' }
        elseif ($null -ne $wifi -and [string]$wifi.SSID -ne '' -and [string]$wifi.Auth -match '(?i)^open') { $why = ('open Wi-Fi "{0}" without password' -f $wifi.SSID) }
        elseif ([bool]$State.Settings['PublicModeWinPublic'] -and [string]$r.Category -eq 'Public') { $why = 'Windows calls this network Public' }
        $on = ($why -ne '' -and [bool]$State.Settings['PublicModeAuto'] -and -not (Test-PublicIgnored))
        if ($script:PublicForce) { $on = $true; if ($why -eq '') { $why = 'switched on by you' } }
        Set-PublicMode -On $on -Why $(if ($on) { $why } else { '' })
        return
    }
    if ($script:UserPaused -or (Get-Date) -lt $script:NextPublic) { return }
    $script:NextPublic = (Get-Date).AddSeconds(60)
    $script:PublicJob = Start-NtWorker -Runspace $State.Runspaces.Guard -Modules @((Get-NtCoreModulePath), (Join-Path $appDir 'Modules\NetTool.Extras2.psm1')) -Command 'Get-NtPublicNetInfo'
}
function Switch-PublicModeHere {
    $lbl = ''
    try { $lbl = [string](Get-NtDataNetworkLabel -State $State) } catch { }
    $list = @((([string]$State.Settings['PublicModeIgnore']) -split ',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
    if ($script:PublicMode) {
        # off for this network from now on
        $script:PublicForce = $false
        if ($lbl -ne '' -and $list -notcontains $lbl) { $list += $lbl }
        $State.Settings['PublicModeIgnore'] = ($list -join ', ')
        try { Save-NtAppSettings -State $State; Update-NtSettingsUi } catch { }
        Set-PublicMode -On $false
    } else {
        $State.Settings['PublicModeIgnore'] = ((@($list | Where-Object { $_ -ne $lbl })) -join ', ')
        try { Save-NtAppSettings -State $State; Update-NtSettingsUi } catch { }
        $script:PublicForce = $true
        Set-PublicMode -On $true -Why 'switched on by you'
    }
}

# ---- VPN watch: VPN adapters (local, every 10 s); on a change, and every 15 minutes, the public
# IP and its country are looked up in the background
$script:VpnNames = $null
$script:VpnTag = ''
$script:VpnJob = $null
$script:NextVpn = [DateTime]::MinValue
$script:NextVpnGeo = [DateTime]::MinValue
$script:VpnGeoWanted = $true
function Update-VpnWatch {
    if (-not [bool]$State.Settings['VpnWatch']) { $script:VpnTag = ''; return }
    if ($null -ne $script:VpnJob) {
        if (-not (Test-NtWorkerDone $script:VpnJob)) { return }
        $w = $script:VpnJob; $script:VpnJob = $null
        $g = $null
        try { $g = Complete-NtWorker $w } catch { }
        $on = (@($script:VpnNames).Count -gt 0)
        $where = ''
        if ($null -ne $g -and [bool]$g.Ok) {
            $where = [string]$g.Country
            if ([string]$g.City -ne '') { $where += ', ' + [string]$g.City }
            if ([string]$g.Org -ne '') { $where += ' - ' + [string]$g.Org }
        }
        $script:VpnTag = $(if ($on) { 'VPN on' } else { 'no VPN' }) + $(if ($where -ne '') { ': internet sees you in ' + $where } else { '' })
        return
    }
    if ((Get-Date) -lt $script:NextVpn) { return }
    $script:NextVpn = (Get-Date).AddSeconds(10)
    $now = @()
    Enter-NtLocalIo
    try { $now = @(Get-NtVpnAdapters) } finally { Exit-NtLocalIo }
    $sig = ($now -join ', ')
    if ($null -ne $script:VpnNames) {
        $old = ((@($script:VpnNames)) -join ', ')
        if ($sig -ne $old) {
            if ($now.Count -gt 0 -and $old -eq '') { Add-NtAlert -State $State -Level 'info' -Text ('VPN connected ({0})' -f $sig) }
            elseif ($now.Count -eq 0) { Add-NtAlert -State $State -Level 'warn' -Text ('VPN disconnected ({0}) - traffic goes through your own internet connection again' -f $old) }
            else { Add-NtAlert -State $State -Level 'info' -Text ('VPN changed: {0}' -f $sig) }
            $script:VpnGeoWanted = $true
            $script:VpnTag = $(if ($now.Count -gt 0) { 'VPN on' } else { 'no VPN' })
        }
    }
    $script:VpnNames = $now
    if (-not $script:VpnGeoWanted -and (Get-Date) -lt $script:NextVpnGeo) { return }
    if ($script:UserPaused) { return }
    $script:VpnGeoWanted = $false
    $script:NextVpnGeo = (Get-Date).AddMinutes(15)
    $script:VpnJob = Start-NtWorker -Runspace $State.Runspaces.Guard -Modules @((Get-NtCoreModulePath), (Join-Path $appDir 'Modules\NetTool.Extras2.psm1')) -Command 'Get-NtPublicGeo'
}

# ---- updates from GitHub: checked in the background about 20 s after every start (also when
# monitoring is paused - it is one small HTTPS request to GitHub) and then once a day while the
# tool runs (the daily repeat not while paused or on public Wi-Fi). If there is one you are asked; "Yes" updates (git pull,
# or the latest release), and the tool restarts - as the exe it rebuilds NetworkTool.exe first.
$script:UpdJob = $null
$script:UpdApplyJob = $null
$script:UpdInfo = $null
$script:NextUpdCheck = (Get-Date).AddSeconds(20)
$script:UpdStartDone = $false
$script:UpdManual = $false
function Get-UpdModules { @((Get-NtCoreModulePath), (Join-Path $appDir 'Modules\NetTool.Update.psm1')) }
function Start-UpdateCheck {
    param([bool]$Manual = $false)
    if ($null -ne $script:UpdJob -or $null -ne $script:UpdApplyJob) { return }
    $script:UpdManual = $Manual
    $script:UpdJob = Start-NtWorker -Runspace $State.Runspaces.Guard -Modules (Get-UpdModules) -Command 'Get-NtUpdateInfo' -Arguments @{ Root = [string]$root; Repo = $(if ([string]$State.Settings['UpdateRepo'] -ne '') { [string]$State.Settings['UpdateRepo'] } else { [string]$script:UpdateRepoDefault }); Current = [string]$script:AppVersion }
}
function Update-UpdateCheck {
    if ($null -ne $script:UpdApplyJob) {
        if (-not (Test-NtWorkerDone $script:UpdApplyJob)) { $State.Summary = 'Updating the Network tool...'; return }
        $w = $script:UpdApplyJob; $script:UpdApplyJob = $null
        $r = $null; try { $r = Complete-NtWorker $w } catch { }
        if ($null -eq $r -or -not [bool]$r.Ok) {
            $msg = $(if ($null -ne $r) { [string]$r.Message } else { 'no answer' })
            Add-NtAlert -State $State -Level 'warn' -Text ('Update failed: ' + $msg)
            [void][System.Windows.Forms.MessageBox]::Show(('The update did not work:' + [Environment]::NewLine + [Environment]::NewLine + $msg + [Environment]::NewLine + [Environment]::NewLine + 'Nothing was changed if git refused; a release update keeps the old files in Data\backups.'), 'Network tool update', 'OK', 'Warning')
            return
        }
        Write-NtLog ('Update applied: {0}' -f $r.Message)
        Restart-AfterUpdate
        return
    }
    if ($null -ne $script:UpdJob) {
        if (-not (Test-NtWorkerDone $script:UpdJob)) { return }
        $w = $script:UpdJob; $script:UpdJob = $null
        $i = $null; try { $i = Complete-NtWorker $w } catch { }
        $State.Settings['LastUpdateCheck'] = (Get-Date).ToString('yyyy-MM-dd HH:mm'); try { Save-NtAppSettings -State $State } catch { }
        if ($null -eq $i) { return }
        if ([string]$i.Error -ne '') {
            Write-NtLog -Level Warn -Message ('Update check: ' + $i.Error)
            if (-not $script:UpdManual) { Add-NtAlert -State $State -Level 'info' -Text ('Could not check for updates: {0}' -f $i.Error) }
        }
        if ([string]$i.Error -ne '') { if ($script:UpdManual) { [void][System.Windows.Forms.MessageBox]::Show(('Could not check for updates: ' + $i.Error), 'Network tool update') }; return }
        if (-not [bool]$i.Available) { Write-NtLog ('Update check: up to date ({0}; newest release {1})' -f $i.Current, $i.Latest); if ($script:UpdManual) { [void][System.Windows.Forms.MessageBox]::Show(('The Network tool is up to date.{0}{0}This copy: {1}{0}Newest on GitHub: {2}{0}Checked: {3}' -f [Environment]::NewLine, $i.Current, $(if ([string]$i.Latest -ne '') { [string]$i.Latest } else { '-' }), $(if ([string]$i.Mode -eq 'git') { 'git (this folder is a git copy)' } else { 'releases of ' + [string]$i.Repo })), 'Network tool update') }; return }
        if (-not $script:UpdManual -and [string]$State.Settings['UpdateSkip'] -ne '' -and [string]$State.Settings['UpdateSkip'] -eq [string]$i.Latest) { return }
        Show-UpdatePrompt $i
        return
    }
    if (-not [bool]$State.Settings['UpdateCheck'] -or (Get-Date) -lt $script:NextUpdCheck) { return }
    if ($script:UpdStartDone -and ($script:UserPaused -or $script:PublicMode)) { return }
    $script:UpdStartDone = $true
    $script:NextUpdCheck = (Get-Date).AddHours(24)
    Start-UpdateCheck $false
}
function Show-UpdatePrompt {
    param($I)
    $nl = [Environment]::NewLine
    if ([string]$I.Mode -eq 'git') {
        $what = ('{0} new commit(s) on GitHub (you have {1}, GitHub has {2}):' -f $I.Behind, $I.Current, $I.Latest) + $nl + ((@($I.Log) | Select-Object -First 12 | ForEach-Object { '  ' + $_ }) -join $nl)
        if ([bool]$I.Dirty) {
            Add-NtAlert -State $State -Level 'info' -Text ('Update available ({0} commits), but this folder has uncommitted changes - commit or stash them, then Ctrl+L -> "check for updates"' -f $I.Behind)
            [void][System.Windows.Forms.MessageBox]::Show(($what + $nl + $nl + 'Your folder has uncommitted changes, so the tool will not pull. Commit or stash them first, then check again (Ctrl+L -> "check for updates").'), 'Network tool update', 'OK', 'Information')
            return
        }
    } else {
        $notes = [string]$I.Notes; if ($notes.Length -gt 900) { $notes = $notes.Substring(0, 900) + ' ...' }
        $what = ('Version {0} is available (you have {1}).' -f $I.Latest, $I.Current) + $(if ($notes -ne '') { $nl + $nl + $notes } else { '' })
    }
    $q = $what + $nl + $nl + 'Update now and restart the tool?' + $nl + 'Yes = update now     No = ask again next time     Cancel = skip this version'
    $ans = [System.Windows.Forms.MessageBox]::Show($q, 'Network tool - update available', [System.Windows.Forms.MessageBoxButtons]::YesNoCancel, [System.Windows.Forms.MessageBoxIcon]::Question)
    if ($ans -eq [System.Windows.Forms.DialogResult]::Cancel) { $State.Settings['UpdateSkip'] = [string]$I.Latest; try { Save-NtAppSettings -State $State } catch { }; return }
    if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { return }
    $script:UpdInfo = $I
    Add-NtAlert -State $State -Level 'info' -Text ('Updating to {0}...' -f $I.Latest)
    $bk = ''; try { $bk = Get-NtDataFile -State $State -Name 'backups' } catch { }
    if ([string]$bk -eq '') { $bk = Join-Path $root 'Data\backups' }
    $script:UpdApplyJob = Start-NtWorker -Runspace $State.Runspaces.Guard -Modules (Get-UpdModules) -Command 'Invoke-NtUpdateApply' -Arguments @{ Root = [string]$root; Mode = [string]$I.Mode; ZipUrl = [string]$I.ZipUrl; BackupDir = [string]$bk; Current = [string]$I.Current }
}
# Restart on the new code. As the exe: a small helper waits for this copy to close, rebuilds
# NetworkTool.exe from the updated files (Build-Exe.ps1) and starts it again.
function Restart-AfterUpdate {
    try { if (-not $State.SkipSave) { Save-NtPresence -State $State; Save-NtApStats -State $State } } catch { }
    if ($script:ExePath -ne '') {
        $build = Join-Path $root 'Build-Exe.ps1'
        $helper = Join-Path ([System.IO.Path]::GetTempPath()) ('nettool-update-{0}.ps1' -f [Guid]::NewGuid().ToString('N').Substring(0, 8))
        $body = @(
            ('$p = {0}' -f $PID),
            'try { Wait-Process -Id $p -Timeout 60 -ErrorAction SilentlyContinue } catch { }',
            ('$exe = ''{0}''' -f $script:ExePath.Replace("'", "''")),
            ('$build = ''{0}''' -f $build.Replace("'", "''")),
            'if (Test-Path -LiteralPath $build) { & (Join-Path $env:SystemRoot ''System32\WindowsPowerShell\v1.0\powershell.exe'') -NoProfile -ExecutionPolicy Bypass -File $build -NoStartMenu -NoPrompt *> (Join-Path $env:TEMP ''nettool-update-build.log'') }',
            'Start-Process -FilePath $exe',
            'Remove-Item -LiteralPath $MyInvocation.MyCommand.Path -Force -ErrorAction SilentlyContinue'
        )
        [System.IO.File]::WriteAllLines($helper, [string[]]$body)
        Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -WindowStyle Hidden -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $helper)
    } else {
        Start-NtSelfCopy -Admin $false
    }
    $script:ReallyExit = $true
    $form.Close()
}

# ---- rebuild reminder: the code next to NetworkTool.exe is newer than the exe
$script:NextRebuildCheck = (Get-Date).AddSeconds(45)
$script:RebuildTold = $false
function Test-RebuildNeeded {
    if ($script:RebuildTold -or -not [bool]$State.Settings['RebuildReminder'] -or (Get-Date) -lt $script:NextRebuildCheck) { return }
    $script:NextRebuildCheck = (Get-Date).AddMinutes(30)
    $exe = $script:ExePath
    if ($exe -eq '') { $exe = Join-Path $root 'NetworkTool.exe' }
    if (-not (Test-Path -LiteralPath $exe)) { return }
    $codeDir = Split-Path -Parent $exe
    if (-not (Test-Path -LiteralPath (Join-Path $codeDir 'Network_tool.ps1'))) { return }
    $files = @(Get-Item -LiteralPath (Join-Path $codeDir 'Network_tool.ps1')) + @(Get-ChildItem -LiteralPath (Join-Path $codeDir 'Modules') -File -ErrorAction SilentlyContinue)
    foreach ($x in 'speed-servers.json', 'Launcher\NetworkTool.cs') { $f = Join-Path $codeDir $x; if (Test-Path -LiteralPath $f) { $files += @(Get-Item -LiteralPath $f) } }
    $newest = @($files | Sort-Object LastWriteTime -Descending)[0]
    $built = (Get-Item -LiteralPath $exe).LastWriteTime
    if ($null -eq $newest -or $newest.LastWriteTime -le $built.AddMinutes(1)) { return }
    $script:RebuildTold = $true
    $msg = ('The code has changed since NetworkTool.exe was built ({0} is from {1}, the exe from {2}). Run Build-Exe.ps1 to update the exe.' -f $newest.Name, $newest.LastWriteTime.ToString('yyyy-MM-dd HH:mm'), $built.ToString('yyyy-MM-dd HH:mm'))
    Add-NtAlert -State $State -Level 'info' -Text $msg
    try { Set-NtAssistantSay -State $State -Text ('Psst! My code is newer than NetworkTool.exe. Run Build-Exe.ps1 so the exe gets the new stuff{0}' -f $(if ($script:ExePath -ne '') { ', then restart me.' } else { '.' })) -Mood 'happy' } catch { }
}


# Stop / resume all monitoring (button in the APP USAGE box): no pings, scans, name lookups, port
# probes, health / Wi-Fi checks, watches, scheduled tests or tasks while paused. Tools you start
# yourself still work. The paused time is treated like sleep, so it is not counted as an outage
# or as devices being offline.
$script:UserPaused = $false
$script:UserPausedAt = [DateTime]::MinValue

# Pause = quiet: stops every background job and tool that talks to the network, the path trace and
# a running speed test, closes kept-alive web connections and the phone dashboard (via
# Sync-NtDashboard), and lets Windows clean up the sockets of the stopped jobs. Returns how many
# of the tool's own connections / sockets went away.
function Close-AppConnections {
    $before = 0
    try { $before = @(Get-NtAppSockets | Where-Object { [int]$_[6] -eq $PID -and [string]$_[5] -ne 'TIME_WAIT' }).Count } catch { }
    # background jobs of the main timer
    foreach ($n in 'ScanJob', 'ResJob', 'IntelJob', 'HealthJob', 'ChecksJob', 'WifiJob', 'MdnsJob', 'RouteJob', 'BtJob', 'PoeJob', 'OuiJob', 'PublicJob', 'VpnJob') {
        $w = Get-Variable -Scope Script -Name $n -ValueOnly -ErrorAction SilentlyContinue
        if ($null -ne $w) { try { Stop-NtWorker $w } catch { }; Set-Variable -Scope Script -Name $n -Value $null }
    }
    try { $btnScan.Enabled = $true } catch { }
    try { if ($null -ne $State.Mqtt -and $null -ne $State.Mqtt.Job) { Stop-NtWorker $State.Mqtt.Job; $State.Mqtt.Job = $null } } catch { }
    # tools you started, the path trace, a speed test
    try { Stop-NtAllToolJobs } catch { }
    try { if ($null -ne $State.Mon.Path -and [bool]$State.Mon.Path.Running) { Stop-NtPath -State $State } } catch { }
    try { if (Test-NtSpeedRunning $State) { Stop-NtSpeedRun -State $State } } catch { }
    # kept-alive web connections, then the sockets left behind by the stopped jobs
    [void](Close-NtHttpPool -Paused $true)
    try { [GC]::Collect(); [GC]::WaitForPendingFinalizers(); [GC]::Collect() } catch { }
    [void](Close-NtHttpPool -Paused $true)
    if ($script:TcpResetAllowed) { if ((Reset-NtOwnTcp) -lt 0) { $script:TcpResetAllowed = $false } }
    $after = 0
    try { $after = @(Get-NtAppSockets | Where-Object { [int]$_[6] -eq $PID -and [string]$_[5] -ne 'TIME_WAIT' }).Count } catch { }
    # stopped jobs finish a moment later: clean up once more after 3 seconds
    try {
        $t = New-Object System.Windows.Forms.Timer
        $t.Interval = 3000
        $t.Add_Tick({ param($sender, $e) try { $sender.Stop(); $sender.Dispose() } catch { }; if ($script:UserPaused) { [void](Close-NtHttpPool -Paused $true); try { [GC]::Collect(); [GC]::WaitForPendingFinalizers() } catch { }; [void](Close-NtHttpPool -Paused $true) } })
        $t.Start()
    } catch { }
    [Math]::Max(0, $before - $after)
}
function Set-MonitoringPaused {
    param([bool]$Paused, [string]$Reason = '', [bool]$ByUser = $true, [bool]$Quiet = $false)
    # pressed by you: remembered for this network (paused here / monitored here), also next session
    if ($ByUser) { if ($Paused) { Set-NetworkPauseMemory -Paused $true } else { Set-NetworkPauseMemory -Paused $false } }
    if ($Paused -eq $script:UserPaused) { return }
    $script:UserPaused = $Paused
    $State.MonPaused = $Paused
    if ($Paused) {
        $script:UserPausedAt = Get-Date
        $script:PauseSweepAt = (Get-Date).AddSeconds(5)
        $script:PauseKidsDone = $false
        $closed = 0
        try { $closed = Close-AppConnections } catch { Write-GuiError 'Close connections' $_ }
        $why = $(if ($Reason -ne '') { $Reason } else { 'Monitoring paused (press the button in APP USAGE to resume)' })
        if (-not $Quiet) { Add-NtAlert -State $State -Level 'info' -Text ('{0}{1}' -f $why, $(if ($closed -gt 0) { ('; closed {0} open connection(s)' -f $closed) } else { '' })) }
    } else {
        $from = $script:UserPausedAt
        $to = Get-Date
        try { if (($to - $from).TotalSeconds -ge 60) { Register-NtSleep -State $State -From $from -To $to } } catch { }
        [void](Close-NtHttpPool -Paused $false)            # normal keep-alive again
        if ($State.HasData) { $State.NextScan = (Get-Date).AddSeconds(2) } else { try { Start-Scan $true } catch { } }
        Add-NtAlert -State $State -Level 'info' -Text $(if ($Reason -ne '') { $Reason } else { ('Monitoring {0}' -f $(if (($to - $from).TotalSeconds -ge 60) { 'resumed after ' + (Format-NtDuration ([int]($to - $from).TotalSeconds)) } else { 'started' })) })
    }
    # web test tabs keep loading (ads, live widgets): closed while paused
    try { if ($Paused) { Suspend-NtWebTabs -State $State -Keep $null } else { Resume-NtWebTabs -State $State } } catch { Write-GuiError 'Pause web tabs' $_ }
    Sync-Paused
    Set-NtAppUsageToggle -Paused $Paused
    try { $miPauseMon.Checked = $Paused } catch { }
    try { Sync-NtDashboard -State $State } catch { }
    try { $appUsage.Invalidate() } catch { }
}

# While paused: every 10 seconds close kept-alive web connections again and let Windows clean up
# sockets of stopped jobs; as administrator also reset any TCP connection the tool still has; and
# end the speed-test web view processes once their tabs are closed.
$script:PauseSweepAt = [DateTime]::MinValue
$script:PauseKidsDone = $true
$script:TcpResetAllowed = $true
function Invoke-PauseSweep {
    if (-not $script:UserPaused -or (Get-Date) -lt $script:PauseSweepAt) { return }
    # an update check or download in progress keeps its connection (it ends by itself), and so
    # does a command you run in the Terminal tab (it runs inside this process)
    if ($null -ne $script:UpdJob -or $null -ne $script:UpdApplyJob) { return }
    try { if (Test-NtTerminalBusy) { return } } catch { }
    try { if (Test-NtSecBusy) { return } } catch { }
    $script:PauseSweepAt = (Get-Date).AddSeconds(10)
    [void](Close-NtHttpPool -Paused $true)
    try { [GC]::Collect(); [GC]::WaitForPendingFinalizers() } catch { }
    if ($script:TcpResetAllowed) { $n = Reset-NtOwnTcp; if ($n -lt 0) { $script:TcpResetAllowed = $false } elseif ($n -gt 0) { Write-NtLog ('Paused: reset {0} remaining TCP connection(s)' -f $n) } }
    if (-not $script:PauseKidsDone) {
        $script:PauseKidsDone = $true
        try {
            # the Browser tab is yours (like the terminal): its Edge processes stay
            $keep = @(); try { $keep = @(Get-NtBrowserPids) } catch { }
            foreach ($k in @(Get-CimInstance -ClassName Win32_Process -Filter ('ParentProcessId={0}' -f $PID) -ErrorAction Stop | Where-Object { [string]$_.Name -match '(?i)webview' -and $keep -notcontains [int]$_.ProcessId })) {
                try { Stop-Process -Id ([int]$k.ProcessId) -Force -ErrorAction Stop; Write-NtLog ('Paused: closed web view process {0}' -f $k.ProcessId) } catch { }
            }
        } catch { }
    }
}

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

# ------------------------------------------------------------------ events
$canvas.Add_Paint({
    param($sender, $e)
    try {
        [void](Invoke-NtCachedPaint $sender $e {
            param($g)
            $s = Get-NtUiScale
            $g.ScaleTransform([single]$s, [single]$s)
            Invoke-NtDrawTopology -State (Get-TopoState) -Graphics $g
        })
    } catch { Write-GuiError 'Paint (topology)' $_ }
})

$statsPanel.Add_Paint({
    param($sender, $e)
    try {
        [void](Invoke-NtCachedPaint $sender $e {
            param($g)
            $s = Get-NtUiScale
            $g.ScaleTransform([single]$s, [single]$s)
            Invoke-NtDrawStats -State $State -Graphics $g -Width ([int]($statsPanel.Width / $s))
        })
    } catch { Write-GuiError 'Paint (stats)' $_ }
})

$canvas.Add_MouseMove({
    param($sender, $e)
    try {
        $s = Get-NtUiScale
        $ts = Get-TopoState
        $n = Find-NtNode -State $ts -Point (New-Object System.Drawing.Point([int]($e.X / $s), [int]($e.Y / $s)))
        if (-not [object]::ReferenceEquals($n, $ts.Hover)) {
            $ts.Hover = $n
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

# right-click a device on the map: the same menu as in LAN details
function Show-TopoDeviceMenu {
    param($Node, [System.Drawing.Point]$At)
    $script:MenuRow = $null
    if ($null -eq $Node -or $null -eq $Node.Device -or [string]$Node.Key -eq '') { return }
    $ip = [string]$Node.Key
    $row = $null
    foreach ($r in @(Get-NtInfoRows -State $State)) { if ([string]$r.IP -eq $ip) { $row = $r; break } }
    if ($null -eq $row) { return }
    $script:MenuRow = $row
    $infoMenu.Show($canvas, $At)
}
$infoMenu.Add_Closed({
    param($sender, $e)
    # the click handler of a menu item runs after Closed: clear the map's device a moment later
    try {
        if ($null -ne $script:MenuRow) {
            $t = New-Object System.Windows.Forms.Timer
            $t.Interval = 300
            $t.Add_Tick({ param($ts2, $te) try { $ts2.Stop(); $ts2.Dispose() } catch { }; if (-not $infoMenu.Visible) { $script:MenuRow = $null } })
            $t.Start()
        }
    } catch { }
})

$canvas.Add_MouseClick({
    param($sender, $e)
    try {
        $s = Get-NtUiScale
        $ts = Get-TopoState
        $ts.Selected = Find-NtNode -State $ts -Point (New-Object System.Drawing.Point([int]($e.X / $s), [int]($e.Y / $s)))
        $ts.SelKey = ''
        if ($null -ne $ts.Selected) { $ts.SelKey = [string]$ts.Selected.Key }
        $ts.LastDetail = Get-NtNodeDetail -State $ts -Node $ts.Selected
        $details.Text = $ts.LastDetail
        $canvas.Invalidate()
        $statsPanel.Invalidate()
        if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Right -and $null -ne $ts.Selected) { Show-TopoDeviceMenu $ts.Selected $e.Location }
    } catch { Write-GuiError 'MouseClick' $_ }
})

$script:CanvasTick = [System.Diagnostics.Stopwatch]::StartNew()
$scroll.Add_Resize({
    try {
        if (-not $State.HasData) { return }
        if (Test-NtUiBusy) { $script:CanvasPending = $true; return }
        $script:CanvasTick.Restart()
        $script:CanvasPending = $false
        Update-Canvas
    } catch { Write-GuiError 'Resize' $_ }
})

# ---- ISP report
function New-IspReportFile {
    $days = [Microsoft.VisualBasic.Interaction]::InputBox('How many days should the report cover? (1-30)', 'ISP report', '7')
    if ([string]::IsNullOrWhiteSpace($days)) { return }
    $n = 7
    if (-not [int]::TryParse($days.Trim(), [ref]$n)) { $n = 7 }
    $n = [Math]::Max(1, [Math]::Min(30, $n))

    $set = $State.Settings
    if ([double]$set.SubscribedDown -le 0) {
        $ans = [Microsoft.VisualBasic.Interaction]::InputBox('Your subscribed speed in Mbit/s as download/upload, e.g. 500/500. Leave empty to skip. (Saved in Data\settings.json)', 'ISP report', '')
        if ($ans -match '^\s*(\d+(?:[.,]\d+)?)\s*/\s*(\d+(?:[.,]\d+)?)\s*$') {
            $set.SubscribedDown = ConvertTo-NtDouble $Matches[1]
            $set.SubscribedUp = ConvertTo-NtDouble $Matches[2]
            Save-NtAppSettings -State $State
            Update-NtSettingsUi
        }
    }
    $dlg = New-Object System.Windows.Forms.SaveFileDialog
    $dlg.Filter = 'PNG image|*.png'
    $dlg.FileName = ('isp-report_{0}d_{1}.png' -f $n, (Get-Date).ToString('yyyy-MM-dd'))
    if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $rep = New-NtIspReport -State $State -Days $n -SubDown ([double]$set.SubscribedDown) -SubUp ([double]$set.SubscribedUp)
    try {
        $rep.Bitmap.Save($dlg.FileName, [System.Drawing.Imaging.ImageFormat]::Png)
    } finally { $rep.Bitmap.Dispose() }
    $txt = [System.IO.Path]::ChangeExtension($dlg.FileName, '.txt')
    [System.IO.File]::WriteAllText($txt, [string]$rep.Text, (New-Object System.Text.UTF8Encoding($false)))
    $State.Summary = 'Saved ' + $dlg.FileName + ' and ' + [System.IO.Path]::GetFileName($txt)
    Write-NtLog ('ISP report saved: {0}' -f $dlg.FileName)
    try { Start-Process -FilePath $dlg.FileName } catch { }
}

# ---- tray mode and start with Windows
$startupLink = Join-Path ([Environment]::GetFolderPath('Startup')) 'Network tool.lnk'

function Test-StartWithWindows { Test-Path -LiteralPath $startupLink }

function Set-StartWithWindows {
    param([bool]$Enable)
    if (-not $Enable) {
        if (Test-Path -LiteralPath $startupLink) { Remove-Item -LiteralPath $startupLink -Force }
        Write-NtLog 'Start with Windows: off'
        return
    }
    $scriptPath = $PSCommandPath
    if (-not $scriptPath) { $scriptPath = Join-Path $appDir 'Network_tool.ps1' }
    $shell = New-Object -ComObject WScript.Shell
    $lnk = $shell.CreateShortcut($startupLink)
    $launcher = $script:ExePath
    if ($launcher -eq '') { $launcher = Join-Path $root 'NetworkTool.exe' }
    if (Test-Path -LiteralPath $launcher) {
        $lnk.TargetPath = $launcher
        $lnk.Arguments = '-StartMinimized'
        $lnk.IconLocation = ('{0},0' -f $launcher)
    } else {
        $lnk.TargetPath = (Join-Path $PSHOME 'powershell.exe')
        $lnk.Arguments = ('-STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Detached -StartMinimized' -f $scriptPath)
        if ([string]$script:AppIconPath -ne '' -and (Test-Path -LiteralPath $script:AppIconPath)) { $lnk.IconLocation = ('{0},0' -f $script:AppIconPath) }
    }
    $lnk.WorkingDirectory = $root
    $lnk.Description = 'Network tool (starts minimized in the system tray)'
    $lnk.Save()
    [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
    Write-NtLog ('Start with Windows: on ({0})' -f $startupLink)
}

function Hide-ToTray {
    if ($form.Visible -and -not $State.SkipSave) { Save-WindowPlacement }
    $form.Hide()
    if (-not $script:TrayHintShown) {
        $script:TrayHintShown = $true
        try { $notify.ShowBalloonTip(4000, 'Network tool', 'Still monitoring in the background. Double-click the tray icon to open; right-click it and choose Exit to quit.', [System.Windows.Forms.ToolTipIcon]::Info) } catch { }
    }
}

function Show-FromTray {
    $form.Show()
    if ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Minimized) { $form.WindowState = [System.Windows.Forms.FormWindowState]::Normal }
    $form.Activate()
}

$trayMenu = New-Object System.Windows.Forms.ContextMenuStrip
$miOpen = $trayMenu.Items.Add('Open Network tool')
$miOpen.Font = New-Object System.Drawing.Font($miOpen.Font, [System.Drawing.FontStyle]::Bold)
$miSpeed = $trayMenu.Items.Add('Run speed + loss test now')
$miReport = $trayMenu.Items.Add('ISP report...')
$miRouter = $trayMenu.Items.Add('Router admin page')
$miPinned = New-Object System.Windows.Forms.ToolStripMenuItem('Pinned')
[void]$trayMenu.Items.Add($miPinned)
[void]$trayMenu.Items.Add('-')
$miRouter.Add_Click({ try { $u = Get-NtRouterAdminUrl -State $State; if ($u -ne '') { [void](Open-NtWebUrl $u) } } catch { Write-GuiError 'Router admin page' $_ } })
$trayMenu.Add_Opening({
    try {
        $miPinned.DropDownItems.Clear()
        $any = $false
        foreach ($p in @(Get-Pins)) {
            if ($p.StartsWith('dev:')) {
                $k = $p.Substring(4)
                $d = Get-PinDevice $k
                if ($null -eq $d) { continue }
                $any = $true
                $mi = New-Object System.Windows.Forms.ToolStripMenuItem(('{0}  ({1}){2}' -f $d.Name, $d.IP, $(if ($d.Online) { '' } else { ' - offline' })))
                foreach ($a in @(@('Show in LAN details', 'show'), @('Wake up (Wake-on-LAN)', 'wake'), @('Ping until stopped', 'ping'), @('Open web page', 'web'), @('Remote Desktop', 'rdp'))) {
                    if ([string]$a[1] -eq 'wake' -and [string]$d.Mac -eq '') { continue }
                    $sub = New-Object System.Windows.Forms.ToolStripMenuItem([string]$a[0])
                    $sub.Tag = ('{0}|{1}' -f $k, $a[1])
                    $sub.Add_Click({ param($sender, $e) try { $t = ([string]$sender.Tag).Split('|'); Invoke-PinAction $t[0] $t[1] } catch { Write-GuiError 'Pinned' $_ } })
                    [void]$mi.DropDownItems.Add($sub)
                }
                [void]$miPinned.DropDownItems.Add($mi)
            } elseif ($p.StartsWith('tool:')) {
                $k = $p.Substring(5)
                $nm = $k
                foreach ($t in @(Get-NtToolCatalog)) { if ([string]$t.Key -eq $k) { $nm = [string]$t.Name } }
                $any = $true
                $mi = New-Object System.Windows.Forms.ToolStripMenuItem(('Tool: {0}' -f $nm))
                $mi.Tag = $k
                $mi.Add_Click({ param($sender, $e) try { Show-FromTray; $tabs.SelectedTab = $pageTools; Show-NtTool -State $State -Key ([string]$sender.Tag) } catch { Write-GuiError 'Pinned' $_ } })
                [void]$miPinned.DropDownItems.Add($mi)
            }
        }
        if (-not $any) {
            $mi = New-Object System.Windows.Forms.ToolStripMenuItem('Right-click a device (LAN details) or a tool to pin it')
            $mi.Enabled = $false
            [void]$miPinned.DropDownItems.Add($mi)
        }
    } catch { }
})
$miPauseMon = New-Object System.Windows.Forms.ToolStripMenuItem('Pause all monitoring')
$miKnownNets = New-Object System.Windows.Forms.ToolStripMenuItem('Known networks...')
$miKnownNets.Add_Click({ try { Show-FromTray; Show-KnownNetworks } catch { Write-GuiError 'Known networks' $_ } })
$miPauseMon.Add_Click({ try { Set-MonitoringPaused (-not $script:UserPaused) } catch { Write-GuiError 'Pause monitoring' $_ } })
$miStartup = New-Object System.Windows.Forms.ToolStripMenuItem('Start with Windows (minimized)')
$miStartup.CheckOnClick = $true
$miStartup.Checked = (Test-StartWithWindows)
# keep the startup shortcut's icon in step with the theme
if ($miStartup.Checked) { try { Set-StartWithWindows $true } catch { } }
[void]$trayMenu.Items.Add($miPauseMon)
[void]$trayMenu.Items.Add($miKnownNets)
[void]$trayMenu.Items.Add($miStartup)
$miMinTray = New-Object System.Windows.Forms.ToolStripMenuItem('Minimize to tray')
$miMinTray.CheckOnClick = $true
$miMinTray.Checked = [bool]$State.Settings.TrayOnMinimize
[void]$trayMenu.Items.Add($miMinTray)
$miCloseTray = New-Object System.Windows.Forms.ToolStripMenuItem('Close button keeps it running in the tray')
$miCloseTray.CheckOnClick = $true
$miCloseTray.Checked = [bool]$State.Settings.CloseToTray
[void]$trayMenu.Items.Add($miCloseTray)
$miCloseTray.Add_CheckedChanged({ try { $State.Settings.CloseToTray = [bool]$miCloseTray.Checked; Save-NtAppSettings -State $State; Update-NtSettingsUi } catch { } })
$miDash = New-Object System.Windows.Forms.ToolStripMenuItem('Phone dashboard')
$miDashCopy = New-Object System.Windows.Forms.ToolStripMenuItem('Copy link')
$miDashOpen = New-Object System.Windows.Forms.ToolStripMenuItem('Open in browser')
$miDashOn = New-Object System.Windows.Forms.ToolStripMenuItem('Enabled')
[void]$miDash.DropDownItems.AddRange(@($miDashOn, $miDashCopy, $miDashOpen))
$miDash.Add_DropDownOpening({ try { $miDashOn.Checked = [bool]$State.Settings['DashboardEnabled']; $miDashCopy.Enabled = $miDashOn.Checked; $miDashOpen.Enabled = $miDashOn.Checked } catch { } })
$miDashOn.Add_Click({
    try {
        $State.Settings['DashboardEnabled'] = -not [bool]$State.Settings['DashboardEnabled']
        & $State.Hooks.SaveSettings
        Sync-NtDashboard -State $State
    } catch { Write-GuiError 'Phone dashboard' $_ }
})
$miDashCopy.Add_Click({ try { [System.Windows.Forms.Clipboard]::SetText((Get-NtDashUrl -State $State)); $State.Summary = 'Dashboard link copied: ' + (Get-NtDashUrl -State $State) } catch { } })
$miDashOpen.Add_Click({ try { Start-Process (Get-NtDashUrl -State $State) } catch { } })
[void]$trayMenu.Items.Add($miDash)
$miTheme = New-Object System.Windows.Forms.ToolStripMenuItem('Colour theme')
foreach ($tn in (Get-NtThemeNames)) {
    $mi = New-Object System.Windows.Forms.ToolStripMenuItem($tn)
    $mi.Tag = $tn
    $mi.Checked = ($tn -eq (Get-NtThemeName))
    $mi.Add_Click({
        param($sender, $e)
        try {
            $State.Settings['Theme'] = [string]$sender.Tag
            & $State.Hooks.SaveSettings
            & $State.Hooks.ApplySettings
        } catch { Write-GuiError 'Theme' $_ }
    })
    [void]$miTheme.DropDownItems.Add($mi)
}
[void]$trayMenu.Items.Add($miTheme)
[void]$trayMenu.Items.Add('-')
$miExit = $trayMenu.Items.Add('Exit')
$notify.ContextMenuStrip = $trayMenu

$miOpen.Add_Click({ try { Show-FromTray } catch { Write-GuiError 'Tray open' $_ } })
$miSpeed.Add_Click({
    try {
        $script:SpeedTrigger = 'Manual'
        Start-NtSpeedRun -State $State
        $notify.ShowBalloonTip(3000, 'Network tool', 'Speed + loss test started.', [System.Windows.Forms.ToolTipIcon]::Info)
    } catch { Write-GuiError 'Tray speed test' $_ }
})
$miReport.Add_Click({ try { Show-FromTray; New-IspReportFile } catch { Write-GuiError 'ISP report' $_ } })
$State.Settings.StartWithWindows = [bool]$miStartup.Checked
$miStartup.Add_CheckedChanged({
    try {
        if ((Test-StartWithWindows) -ne [bool]$miStartup.Checked) { Set-StartWithWindows ([bool]$miStartup.Checked) }
        $State.Settings.StartWithWindows = [bool]$miStartup.Checked
        Save-NtAppSettings -State $State; Update-NtSettingsUi
    } catch { Write-GuiError 'Start with Windows' $_ }
})
$miMinTray.Add_CheckedChanged({ try { $State.Settings.TrayOnMinimize = [bool]$miMinTray.Checked; Save-NtAppSettings -State $State; Update-NtSettingsUi } catch { } })
$miExit.Add_Click({ try { $script:ReallyExit = $true; $form.Close() } catch { } })

$form.Add_Resize({
    try {
        if ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Minimized -and $miMinTray.Checked) { Hide-ToTray }
    } catch { Write-GuiError 'Minimize' $_ }
})

# ---- settings hooks (called from the Settings tab)
$State.Hooks.SaveSettings = { Save-NtAppSettings -State $State; Update-NtSettingsUi }
$State.Hooks.ApplySettings = {
    $set = $State.Settings
    $uiKey = ('{0}|{1}' -f $set['UiZoom'], $set['UiDensity'])
    if ($uiKey -ne $script:UiKey) { $script:UiKey = $uiKey; try { Update-UiScale -Force } catch { } }
    $State.ProbeHost = [string]$set.ProbeHost
    $chkAuto.Text = ('Auto-scan ({0} s)' -f $set.ScanInterval)
    if ([double]$set.SpeedTestHours -ne [double]$State.Sched.AppliedHours) {
        $State.Sched.AppliedHours = [double]$set.SpeedTestHours
        $State.Sched.NextAutoSpeed = (Get-Date).AddHours([double]$set.SpeedTestHours)
    }
    $miMinTray.Checked = [bool]$set.TrayOnMinimize
    $miCloseTray.Checked = [bool]$set.CloseToTray
    if ($miStartup.Checked -ne [bool]$set.StartWithWindows) { $miStartup.Checked = [bool]$set.StartWithWindows }
    $State.Mon.NotifyOn = [bool]$set.DesktopNotify
    $mon.Health.Notify.Checked = [bool]$set.DesktopNotify
    $State.PGUi.Box.Text = [string]$set.PingTargets
    Set-NtPingTargets -State $State -Spec ([string]$set.PingTargets)
    try { Sync-NtDashboard -State $State } catch { Write-GuiError 'Phone dashboard' $_ }
    Write-NtLog 'Settings applied'
    # a new colour theme switches at once
    $want = ([string]$set.Theme).ToLower()
    if ($want -ne '' -and $want -ne (Get-NtThemeName)) { try { Set-LiveTheme $want } catch { Write-GuiError 'Colour theme' $_ } }
}
$State.Hooks.FlushData = {
    try { Save-NtAppSettings -State $State } catch { }
    try { Save-NtInventory -State $State } catch { }
    try { Save-NtPresence -State $State } catch { }
    try { Save-NtApStats -State $State } catch { }
}
$State.Hooks.PauseAll = { try { $timer.Stop() } catch { } }
$State.Hooks.ResumeAll = { try { $timer.Start() } catch { } }
$State.Hooks.Restart = {
    try {
        if (-not $State.SkipSave) {
            try { Save-NtPresence -State $State } catch { }
            try { Save-NtApStats -State $State } catch { }
        }
        # hidden: no console window for the new copy (the GUI is the only window); it waits for this one to close
        Start-NtSelfCopy -Admin $false
        # ReallyExit makes FormClosing skip the hide-to-tray step; the "close to tray" setting itself
        # must stay untouched, or the new copy would start with it switched off
        $script:ReallyExit = $true
        $form.Close()
    } catch { Write-GuiError 'Restart' $_ }
}
$State.Hooks.TestRemote = {
    param([string]$Which)
    Send-NtRemoteNow -State $State -Only $Which -Level 'warn' -Title ('Network tool test from {0}' -f [Environment]::MachineName) -Text ('Test message sent {0}. Alerts from the network tool will arrive here.' -f (Get-Date).ToString('yyyy-MM-dd HH:mm'))
    Write-NtLog ('Test message sent to {0}' -f $Which)
}
$State.Hooks.SendSummary = {
    $sum = Get-NtDailySummary -State $State
    Send-NtRemoteNow -State $State -Title $sum.Title -Text $sum.Text -Level 'info'
    try { $notify.ShowBalloonTip(8000, $sum.Title, ([string]$sum.Short), [System.Windows.Forms.ToolTipIcon]::Info) } catch { }
    try {
        $f = Join-Path $dataDir 'daily-summaries.log'
        [System.IO.File]::AppendAllText($f, ('== {0}{1}{2}{1}{1}' -f $sum.Title, [Environment]::NewLine, $sum.Text.Replace("`n", [Environment]::NewLine)))
    } catch { }
    Write-NtLog ('Daily summary: ' + $sum.Short)
}
try { Sync-NtDashboard -State $State } catch { Write-GuiError 'Phone dashboard' $_ }
$State.Hooks.SendWeekly = {
    $sum = Get-NtWeeklySummary -State $State
    Send-NtRemoteNow -State $State -Title $sum.Title -Text $sum.Text -Level 'info'
    try { $notify.ShowBalloonTip(8000, $sum.Title, ([string]$sum.Short), [System.Windows.Forms.ToolTipIcon]::Info) } catch { }
    try {
        $f = Get-NtDataFile -State $State -Name 'weekly-reports.log'
        if ($f) { [System.IO.File]::AppendAllText($f, ('== {0}{1}{2}{1}{1}' -f $sum.Title, [Environment]::NewLine, $sum.Text.Replace("`n", [Environment]::NewLine))) }
    } catch { }
    Write-NtLog ('Weekly report: ' + $sum.Short)
}
$mon.Health.Notify.Checked = [bool]$State.Settings.DesktopNotify
$State.Mon.NotifyOn = [bool]$State.Settings.DesktopNotify

$mon.Health.WatchSite.Add_Click({
    try {
        $site = [Microsoft.VisualBasic.Interaction]::InputBox('Website to watch (e.g. example.com). The tool warns before its HTTPS certificate or domain registration expires.', 'Watch a website', '')
        if ([string]$site -eq '') { return }
        $err = Add-NtSiteWatch -State $State -Site $site
        if ($err -ne '') { [void][System.Windows.Forms.MessageBox]::Show($err, 'Watch a website'); return }
        $script:LastHealth = [DateTime]::MinValue
        $mon.Health.Canvas.Invalidate()
    } catch { Write-GuiError 'Watch website' $_ }
})
$mon.Health.Report.Add_Click({ try { New-IspReportFile } catch { Write-GuiError 'ISP report' $_ } })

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
    param([string]$Title, [string]$Text, [string[]]$Buttons, [int]$Default = 0)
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
    $row.BackColor = Get-NtColor 'Back'
    $d.Tag = -1
    for ($i = 0; $i -lt $Buttons.Count; $i++) {
        $b = New-Object System.Windows.Forms.Button
        $b.Text = $Buttons[$i]
        $b.AutoSize = $true
        $b.Tag = $i
        $b.Margin = New-Object System.Windows.Forms.Padding(0, 0, 8, 0)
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
        $r = Show-ThemedChoice -Title 'Network tool' -Text ('You are at the start. What do you want to do?' + "`r`n`r`n" + '"Close to tray" keeps monitoring in the background (your tray setting); "Exit completely" stops the tool.') -Buttons @('Settings', 'Minimize', 'Close to tray', 'Exit completely', 'Cancel') -Default 4
        switch ($r) {
            0 { $tabs.SelectedTab = $pageSettings }
            1 { $form.WindowState = [System.Windows.Forms.FormWindowState]::Minimized }
            2 { Hide-ToTray }
            3 { $script:ReallyExit = $true; $form.Close() }
        }
        return
    }
    $r = Show-ThemedChoice -Title 'Network tool' -Text 'You are at the start. What do you want to do?' -Buttons @('Settings', 'Minimize', 'Exit', 'Cancel') -Default 3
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
# ---- performance: time spent per part of the timer tick (Ctrl+L -> "performance report")
$script:TickSw = [System.Diagnostics.Stopwatch]::new()
$script:TickLast = 0.0
$script:TickNo = 0
$script:UiOn = $true
$script:AikoHealth = $null
$script:TickStats = [ordered]@{}
$script:TickTotal = @{ Sum = 0.0; N = 0; Max = 0.0; Slow = 0; Since = (Get-Date) }
function Add-TickTime {
    param([string]$Name)
    $now = $script:TickSw.Elapsed.TotalMilliseconds
    $d = $now - $script:TickLast
    $script:TickLast = $now
    $t = $script:TickStats[$Name]
    if ($null -eq $t) { $t = @{ Sum = 0.0; N = 0; Max = 0.0 }; $script:TickStats[$Name] = $t }
    $t.Sum += $d; $t.N++
    if ($d -gt $t.Max) { $t.Max = $d }
}
function Complete-TickTime {
    $ms = $script:TickSw.Elapsed.TotalMilliseconds
    $tt = $script:TickTotal
    $tt.Sum += $ms; $tt.N++
    if ($ms -gt $tt.Max) { $tt.Max = $ms }
    if ($ms -gt 150) { $tt.Slow++ }
}
if (-not ('NtGuiResV1' -as [type])) {
    Add-NtType -Source @'
using System;
using System.Runtime.InteropServices;
public static class NtGuiResV1 {
    [DllImport("user32.dll")] static extern uint GetGuiResources(IntPtr hProcess, uint flags);
    public static uint Gdi() { return GetGuiResources(System.Diagnostics.Process.GetCurrentProcess().Handle, 0); }
    public static uint User() { return GetGuiResources(System.Diagnostics.Process.GetCurrentProcess().Handle, 1); }
}
'@
}
function Show-PerfReport {
    $tt = $script:TickTotal
    $p = [System.Diagnostics.Process]::GetCurrentProcess()
    $mins = [Math]::Max(0.1, ((Get-Date) - $tt.Since).TotalMinutes)
    $lines = New-Object System.Collections.ArrayList
    [void]$lines.Add(('Measured over {0:N0} min, {1:N0} timer ticks' -f $mins, $tt.N))
    [void]$lines.Add(('Tick: average {0:N1} ms, slowest {1:N0} ms, {2} tick(s) over 150 ms' -f ($tt.Sum / [Math]::Max(1, $tt.N)), $tt.Max, $tt.Slow))
    [void]$lines.Add(('Process: CPU {0:N0} s in total, memory {1:N0} MB (private {2:N0} MB), {3} threads, {4} handles, GDI objects {5}, USER objects {6}' -f $p.TotalProcessorTime.TotalSeconds, ($p.WorkingSet64 / 1MB), ($p.PrivateMemorySize64 / 1MB), $p.Threads.Count, $p.HandleCount, [NtGuiResV1]::Gdi(), [NtGuiResV1]::User()))
    try {
        [void]$lines.Add(('Startup: modules {0:N1} s, window shown after {1:N1} s, ready after {2:N1} s' -f (([long]$script:StartMarks['after modules'] - [long]$script:StartMarks['before modules']) / 1000.0), ([long]$script:StartMarks['window shown'] / 1000.0), ([long]$script:StartMarks['startup steps done'] / 1000.0)))
        [void]$lines.Add(('Slowest modules to load: ' + ((@($script:ModTimes.Keys | Sort-Object { - [long]$script:ModTimes[$_] } | Select-Object -First 8 | ForEach-Object { '{0} {1} ms' -f $_, $script:ModTimes[$_] })) -join ', ')))
    } catch { }
    [void]$lines.Add('')
    [void]$lines.Add('Time per part of the tick (average / slowest, ms):')
    foreach ($k in @($script:TickStats.Keys | Sort-Object { - ($script:TickStats[$_].Sum) })) {
        $t = $script:TickStats[$k]
        [void]$lines.Add(('  {0,-26} {1,7:N2} / {2,6:N0}' -f $k, ($t.Sum / [Math]::Max(1, $t.N)), $t.Max))
    }
    $txt = ($lines -join "`r`n")
    Write-NtLog ('Performance report:' + "`r`n" + $txt)
    try { [System.Windows.Forms.Clipboard]::SetText($txt) } catch { }
    [void][System.Windows.Forms.MessageBox]::Show(($txt + "`r`n`r`n(Copied to the clipboard and written to the Log tab.)"), 'Network tool - performance', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information)
}
# Double-buffered lists and panels: less flicker when they are redrawn. Text boxes and the web
# view are left alone.
$script:DarkTheme = ((Get-NtColor 'Back').GetBrightness() -lt 0.5)
# Switches the colour theme while the tool runs: palette, every control, drawn pages, icon,
# scroll bars and the tab frame.
function Set-LiveTheme {
    param([string]$Name)
    $map = Set-NtThemeLive -Name $Name
    if ($null -eq $map) { return }
    Update-NtRenderPalette
    Clear-NtPaintCache
    $form.SuspendLayout()
    try {
        Update-NtThemeColors -Root $form -Map $map
        $script:cBack = Get-NtColor 'Back'; $script:cNode = Get-NtColor 'Node'; $script:cText = Get-NtColor 'Text'; $script:cSub = Get-NtColor 'Sub'
        $script:DarkTheme = ((Get-NtColor 'Back').GetBrightness() -lt 0.5)
        if ($null -ne $script:TabFrame) { $script:TabFrame.Back = Get-NtColor 'Back'; $script:TabFrame.Line = Get-NtColor 'Line' }
        Update-NtTabStrip -Strip $strip
        try {
            $ip = New-NtAppIconFile -Path (Join-Path $dataDir ('icon-{0}.ico' -f (Get-NtThemeName))) -Back (Get-NtColor 'Back') -Line (Get-NtColor 'Line') -Text (Get-NtColor 'Text') -Hi (Get-NtColor 'Hi')
            if ([string]$ip -ne '') {
                $script:AppIconPath = $ip
                $form.Icon = New-Object System.Drawing.Icon($ip)
                $notify.Icon = New-Object System.Drawing.Icon($ip, [System.Windows.Forms.SystemInformation]::SmallIconSize)
            }
        } catch { }
        foreach ($mi in $miTheme.DropDownItems) { try { $mi.Checked = ([string]$mi.Tag -eq (Get-NtThemeName)) } catch { } }
        Enable-SmoothDrawing $form
    } finally { $form.ResumeLayout() }
    try { if ($State.HasData) { Update-Canvas } } catch { }
    $form.Invalidate($true)
    $State.Summary = ('Colour theme: ' + (Get-NtThemeName))
}

function Enable-SmoothDrawing {
    param([System.Windows.Forms.Control]$Root)
    $pi = [System.Windows.Forms.Control].GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance,NonPublic')
    $walk = {
        param($c)
        if ($c -is [System.Windows.Forms.ListView] -or $c -is [System.Windows.Forms.TabPage] -or $c -is [System.Windows.Forms.FlowLayoutPanel] -or $c -is [System.Windows.Forms.TableLayoutPanel] -or $c -is [System.Windows.Forms.SplitterPanel] -or ($c.GetType() -eq [System.Windows.Forms.Panel])) {
            try { $pi.SetValue($c, $true, $null) } catch { }
        }
        if ($c -is [System.Windows.Forms.ComboBox]) { try { Enable-NtThemeCombo -Combo $c } catch { } }
        # dark themes: dark scroll bars instead of white ones
        if (($c -is [System.Windows.Forms.TextBoxBase] -or $c -is [System.Windows.Forms.ListView] -or $c -is [System.Windows.Forms.ListBox] -or $c -is [System.Windows.Forms.TreeView] -or ($c -is [System.Windows.Forms.ScrollableControl] -and $c.AutoScroll))) {
            try { [NtDarkScrollV1]::Apply($c.Handle, [bool]$script:DarkTheme) } catch { }
        }
        foreach ($x in $c.Controls) { & $walk $x }
    }
    & $walk $Root
}

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 250
$script:LastTickWall = [DateTime]::MinValue
$script:AppUseTick = [System.Diagnostics.Stopwatch]::StartNew()
$timer.Add_Tick({
    $script:TickSw.Restart(); $script:TickLast = 0.0
    # hidden in the tray / minimized: everything that only draws is skipped, and the timer slows
    # down to once a second (monitoring keeps its own clock)
    $script:UiOn = ($form.Visible -and $form.WindowState -ne [System.Windows.Forms.FormWindowState]::Minimized)
    $want = $(if ($script:UiOn) { 250 } else { 1000 })
    if ($timer.Interval -ne $want) { $timer.Interval = $want }
    $script:TickNo++
    try {
        # another start of the tool asked for this window
        if ($null -ne $script:ShowEvent -and $script:ShowEvent.WaitOne(0)) {
            try { Show-FromTray; $form.TopMost = $true; $form.TopMost = $false; $form.Activate() } catch { }
        }
        if ($script:AppUseTick.ElapsedMilliseconds -ge 1000 -and $form.WindowState -ne [System.Windows.Forms.FormWindowState]::Minimized -and $form.Visible) {
            $script:AppUseTick.Restart()
            $pcD = 0.0; $pcU = 0.0
            try { if ($State.Down.Count -gt 0) { $pcD = [double]$State.Down[$State.Down.Count - 1]; $pcU = [double]$State.Up[$State.Up.Count - 1] } } catch { }
            try { [void](Update-NtAppUsage -PcDown $pcD -PcUp $pcU); $appUsage.Invalidate() } catch { }
        }
        # sleep awareness: a long gap between ticks means the PC slept (or the tool was frozen)
        $nowWall = Get-Date
        if ($script:LastTickWall -ne [DateTime]::MinValue -and ($nowWall - $script:LastTickWall).TotalSeconds -gt 45) {
            try { Register-NtSleep -State $State -From $script:LastTickWall -To $nowWall } catch { Write-GuiError 'Sleep' $_ }
        }
        $script:LastTickWall = $nowWall
        # live resize: catch up the layout and the drawn page even when the mouse pauses
        if ($script:InSizeMove) { try { Set-StageBounds } catch { } }
        Enter-NtLocalIo
        try {
            try { Test-NetworkChange } catch { Write-GuiError 'Network change' $_ }
            try { Update-DataNetwork } catch { Write-GuiError 'Data folder per network' $_ }
        } finally { Exit-NtLocalIo }
        try {
            Enter-NtLocalIo
            try { $lk = Update-NtLinks -State $State } finally { Exit-NtLocalIo }
            if ($lk) { $canvas.Invalidate() }
        } catch {
            if (-not $script:LinkErrShown) { $script:LinkErrShown = $true; Write-GuiError 'Link status' $_ }
        }
        # discovery job and auto-scan
        if ($null -ne $script:ScanJob -and ((Get-Date) - [DateTime]$script:ScanJob.Started).TotalSeconds -gt 120) {
            # watchdog: a scan should take seconds; give up on a hung one and try again
            Write-NtLog -Level Warn -Message ('Scan did not finish in 120 s (last step: {0}); restarting it' -f $State.Sync.Status)
            Stop-NtWorker $script:ScanJob
            $script:ScanJob = $null
            $btnScan.Enabled = $true
            $State.Summary = 'Previous scan hung; retrying'
            $State.NextScan = (Get-Date).AddSeconds(5)
        }
        if ($null -ne $script:ScanJob) {
            if (Test-NtWorkerDone $script:ScanJob) { Complete-Scan }
            else { $status.Text = 'Scanning... ' + [string]$State.Sync.Status }
        } elseif ($script:UserPaused) {
            $status.Text = $State.Summary + ('   |   MONITORING PAUSED since {0} - press the button in APP USAGE (top right) to resume' -f $script:UserPausedAt.ToString('HH:mm'))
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

        if (-not $State.HasData -and $tabs.SelectedTab -eq $pageTopo) { $canvas.Invalidate() }

        if ($script:PublicMode) { $status.Text = ([string]$status.Text) + ('   |   PUBLIC WI-FI MODE ({0}) - no device scans' -f $script:PublicWhy) }
        if ($script:VpnTag -ne '') { $status.Text = ([string]$status.Text) + '   |   ' + $script:VpnTag }
        # blinking terminal cursor on the status line
        if ((([Environment]::TickCount -shr 9) -band 1) -eq 1) { $status.Text = ([string]$status.Text).TrimEnd('_', ' ') + ' _' }
        else { $status.Text = ([string]$status.Text).TrimEnd('_', ' ') }

    } catch { Write-GuiError ('Timer ({0})' -f 'resolver') $_ }
    Add-TickTime 'scan + status'
    try {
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

    } catch { Write-GuiError ('Timer ({0})' -f 'intel') $_ }
    Add-TickTime 'name resolver'
    try {
        # port / UPnP probe worker (starts after scans, at most every 150 s)
        if ($null -ne $script:IntelJob) {
            if (Test-NtWorkerDone $script:IntelJob) {
                $w = $script:IntelJob
                $script:IntelJob = $null
                Merge-NtIntelResult -State $State -Result (Complete-NtWorker $w)
                try { Update-NtPortWatch -State $State } catch { Write-GuiError 'Port watch' $_ }
                if ($State.HasData) { Update-Canvas }
            }
        } elseif ($State.HasData -and -not $State.Paused -and $null -eq $script:ScanJob) {
            Start-Intel $false
        }
        $State.Info.Rescan.Enabled = ($null -eq $script:IntelJob)

        # full vendor list: download in the background when missing or older than 60 days
        if ($null -ne $script:OuiJob) {
            if (Test-NtWorkerDone $script:OuiJob) {
                $n = ConvertTo-NtInt (Complete-NtWorker $script:OuiJob) 0
                $script:OuiJob = $null
                try { $script:OuiRs.Dispose() } catch { }
                if ($n -gt 0) {
                    Import-NtOuiFile -Path $ouiTsv
                    $State.IntelVer = [int]$State.IntelVer + 1
                    Write-NtLog ('Vendor database updated: {0} manufacturers' -f $n)
                    if ($State.HasData) { Update-Canvas }
                } else { Write-NtLog -Level Warn -Message 'Vendor database download failed; using the built-in list (will retry next start)' }
            }
        } elseif (-not $script:UserPaused -and -not $script:OuiTried -and $State.HasData -and $script:FirstDataAt -ne [DateTime]::MinValue -and ((Get-Date) - $script:FirstDataAt).TotalSeconds -ge 30) {
            $script:OuiTried = $true
            $stale = $true
            if (Test-Path -LiteralPath $ouiTsv) { $stale = (((Get-Date) - (Get-Item -LiteralPath $ouiTsv).LastWriteTime).TotalDays -gt 60) }
            if ($stale) {
                $script:OuiRs = New-NtRunspace
                $script:OuiJob = Start-NtWorker -Runspace $script:OuiRs -Modules @((Get-NtCoreModulePath), (Join-Path $appDir 'Modules\NetTool.Intel.psm1')) -Command 'Update-NtOuiDatabase' -Arguments @{ OutPath = $ouiTsv }
            }
        }

        # service discovery (mDNS): 15 s after the first scan, then every 5 minutes
        if ($State.HasData -and $script:FirstDataAt -eq [DateTime]::MinValue) { $script:FirstDataAt = Get-Date }
        if ($null -ne $script:MdnsJob) {
            if (Test-NtWorkerDone $script:MdnsJob) {
                $w = $script:MdnsJob
                $script:MdnsJob = $null
                Merge-NtMdnsResult -State $State -Result (Complete-NtWorker $w)
                if ($State.HasData) { Update-Canvas }
            }
        } elseif ($State.HasData -and -not $State.Paused -and ((Get-Date) - $script:FirstDataAt).TotalSeconds -ge 15 -and ((Get-Date) - $script:LastMdns).TotalSeconds -ge 300) {
            $script:LastMdns = Get-Date
            $script:MdnsJob = Start-NtMdnsJob -Runspace $State.Runspaces.Mdns
        }

        # names streamed in -> rebuild the layout
        $ver = [int]$State.Sync.CacheVer
        if ($ver -ne [int]$State.RenderedVer) {
            $State.RenderedVer = $ver
            if ($State.HasData) { Update-Canvas }
        }

    } catch { Write-GuiError ('Timer ({0})' -f 'live') $_ }
    Add-TickTime 'ports, vendors, mDNS'
    try {
        # live pings and throughput
        $changed = $false
        if (-not $script:UserPaused) { $changed = @(Update-NtLive -State $State) -contains $true }
        if ($changed -and $tabs.SelectedTab -eq $pageTopo) {
            $canvas.Invalidate()
            $statsPanel.Invalidate()
            if ($null -ne $State.Selected) {
                $txt = Get-NtNodeDetail -State $State -Node $State.Selected
                if ($txt -ne $State.LastDetail) { $State.LastDetail = $txt; Set-NtTextKeepScroll $details $txt }
            }
        }

        # header fit and tab buttons: four times a second is plenty, and not at all when hidden
        if ($script:UiOn -and ($script:TickNo % 2) -eq 0) { Update-NtTabStrip -Strip $strip; Update-FormFit }
        if ($script:UiOn) { try {
            $greet = ''
            if ([bool]$State.Settings['AikoGreeting'] -and (Get-Date).Hour -ge 6 -and [string]$State.Settings['LastGreet'] -ne (Get-Date).ToString('yyyy-MM-dd') -and $State.HasData -and [bool]$State.Mon.HistoryLoaded) {
                $State.Settings['LastGreet'] = (Get-Date).ToString('yyyy-MM-dd')
                try { Save-NtAppSettings -State $State } catch { }
                try { $ng = Get-NtNightSummary -State $State; $greet = ('{0}|{1}' -f $ng.Mood, $ng.Text) } catch { }
            }
            if (($script:TickNo % 8) -eq 0 -or $null -eq $script:AikoHealth) {
                $health = 'good'
                if ($State.Mon.Open.Count -gt 0) { $health = 'bad' }
                elseif (@($State.Mon.Checks.Values | Where-Object { [string]$_.Status -eq 'bad' }).Count -gt 0) { $health = 'warn' }
                elseif ($null -ne $State.Spikes -and @($State.Spikes.Recent | Select-Object -First 3 | Where-Object { ((Get-Date) - [DateTime]::ParseExact([string]$_.Time, 'yyyy-MM-dd HH:mm:ss', $null)).TotalMinutes -le 15 }).Count -ge 3) { $health = 'warn' }
                $script:AikoHealth = $health
            }
            $health = $script:AikoHealth
            Update-NtAssistant -State $State -Context @{
                Scanning = ($null -ne $script:ScanJob)
                Testing  = (Test-NtSpeedRunning $State)
                Tab      = [string]$tabs.SelectedTab.Text
                Quiet    = [bool]$State.Settings['AikoQuiet']
                Health   = $health
                Greeting = $greet
            }
        } catch { Write-GuiError 'Assistant' $_ } }

        Update-NtInfoTab -State $State -Visible ($tabs.SelectedTab -eq $pageInfo)
        try { Update-NtConnsTab -State $State -Visible ($tabs.SelectedTab -eq $pageConns) } catch { Write-GuiError 'App connections' $_ }
        try { Update-NtSecurity -Visible ($tabs.SelectedTab -eq $pageSec) } catch { Write-GuiError 'Security' $_ }
        Update-NtToolsTab -State $State
        if ($script:UiOn) { try { Update-NavBar } catch { } }
        try { Update-ViewHistory } catch { }
        try { Update-NtSyslog -State $State } catch { Write-GuiError 'Router logs' $_ }
        try { Invoke-PauseSweep } catch { }
        if (-not $script:LocTold) {
            try {
                $wi = $State.Mon.Wifi.Info
                if ($null -ne $wi -and $wi -is [hashtable] -and [string]$wi['LocationBlocked'] -eq 'yes') {
                    $script:LocTold = $true
                    Add-NtAlert -State $State -Level 'warn' -Text ('Windows hides Wi-Fi details from apps without Location permission. The tool uses the signal from the WLAN API and the Wi-Fi name from the network profile ("{0}"); access point (BSSID), roaming, nearby networks and the evil-twin check need Location. Ctrl+L -> "location settings" to allow it.' -f [string]$wi['SSID'])
                    try { Set-NtAssistantSay -State $State -Text 'Windows is hiding the Wi-Fi details from me. Turn on Location (Settings -> Privacy & security -> Location, also for desktop apps) and I can see the access points again.' -Mood 'normal' -HoldMs 15000 } catch { }
                }
            } catch { }
        }
        if ($script:UiOn) { try { Update-FormTitle } catch { } }
        try { Update-PublicMode } catch { Write-GuiError 'Public Wi-Fi mode' $_ }
        try { Update-VpnWatch } catch { Write-GuiError 'VPN watch' $_ }
        try { Test-RebuildNeeded } catch { }
        try { Update-UpdateCheck } catch { Write-GuiError 'Update check' $_ }
        if (-not $script:UserPaused -and $State.HasData -and ((Get-Date) - $script:LastArpGuard).TotalSeconds -ge 15) { $script:LastArpGuard = Get-Date; try { Update-NtArpGuard -State $State } catch { Write-GuiError 'IP conflict watch' $_ } }
        if (-not $script:UserPaused) {
            try { Update-NtSpikes -State $State -SpeedRunning (Test-NtSpeedRunning $State) } catch { Write-GuiError 'Spike hunter' $_ }
            try { Invoke-NtSchedules -State $State } catch { Write-GuiError 'Scheduled tasks' $_ }
        }
        if (((Get-Date) - $script:LastBookmark).TotalSeconds -ge 60) { $script:LastBookmark = Get-Date; try { Update-NtRouterBookmark -State $State } catch { } }

    } catch { Write-GuiError ('Timer ({0})' -f 'graph/alerts') $_ }
    Add-TickTime 'live pings + UI'
    try {
        # ---- ping graph, change log, phone alerts, daily summary
        $pgChanged = $false
        if (-not $script:UserPaused) { $pgChanged = Update-NtPingGraph -State $State }
        if ($pgChanged -and $tabs.SelectedTab -eq $pagePing) { $State.PGUi.Canvas.Invalidate() }
        Update-NtChangeLog -State $State
        Update-NtRemote -State $State
        if ([bool]$State.Settings.DailySummary -and [bool]$State.Mon.HistoryLoaded) {
            $today = (Get-Date).ToString('yyyy-MM-dd')
            $at = [TimeSpan]::Zero
            if ([TimeSpan]::TryParse([string]$State.Settings.DailySummaryTime, [ref]$at) -and (Get-Date).TimeOfDay -ge $at -and [string]$State.Mon.LastSummary -ne $today) {
                $State.Mon.LastSummary = $today
                Save-NtLastState -State $State
                $yesterday = (Get-Date).Date.AddDays(-1).ToString('yyyy-MM-dd')
                if ($State.Mon.Days.ContainsKey($yesterday)) { & $State.Hooks.SendSummary }
                else { Write-NtLog 'Daily summary skipped: no data for yesterday' }
            }
        }
        if ([bool]$State.Settings.WeeklyReport -and [bool]$State.Mon.HistoryLoaded) {
            $now = Get-Date
            $today = $now.ToString('yyyy-MM-dd')
            $at = [TimeSpan]::Zero
            if ($now.DayOfWeek.ToString() -eq [string]$State.Settings.WeeklyDay -and [TimeSpan]::TryParse([string]$State.Settings.WeeklyTime, [ref]$at) -and $now.TimeOfDay -ge $at -and [string]$State.Settings.LastWeekly -ne $today) {
                $State.Settings.LastWeekly = $today
                try { Save-NtAppSettings -State $State } catch { }
                & $State.Hooks.SendWeekly
            }
        }

    } catch { Write-GuiError ('Timer ({0})' -f 'history') $_ }
    Add-TickTime 'ping graph, alerts'
    try {
        # ---- saved 30-day history (loaded once in the background at startup)
        if ($null -ne $script:HistJob -and (Test-NtWorkerDone $script:HistJob)) {
            $w = $script:HistJob
            $script:HistJob = $null
            $hres = Complete-NtWorker $w
            if ($script:HistStale) {
                # loaded for the network used before: load the current one's instead
                $script:HistStale = $false
                $script:HistJob = Start-NtHistoryLoad -State $State -Runspace $State.Runspaces.History
            } else { Merge-NtHistoryLoad -State $State -Result $hres }
        }

    } catch { Write-GuiError ('Timer ({0})' -f 'monitoring') $_ }
    Add-TickTime 'history load'
    try {
        # ---- monitoring: outage timeline, adapters, DNS/services, Wi-Fi, path
        if (-not $script:UserPaused) {
            if (Update-NtPresence -State $State) { if ($tabs.SelectedTab -eq $pagePres) { $State.PresUi.Canvas.Invalidate() } }
            if ($State.HasData) { try { Update-NtIotCheck -State $State } catch { Write-GuiError 'IoT check' $_ } }
            try { Update-NtDeviceWatch -State $State } catch { Write-GuiError 'Device watch' $_ }
        }
        try { Update-NtEventsTab -State $State -Visible ($tabs.SelectedTab -eq $pageEvents) } catch { Write-GuiError 'Events' $_ }
        try { Update-NtDashboard -State $State } catch { Write-GuiError 'Phone dashboard' $_ }
        if (-not $script:UserPaused) { try { Update-NtMqtt -State $State } catch { Write-GuiError 'MQTT' $_ } }
        if (-not $script:UserPaused) { Update-NtOutages -State $State }
        Enter-NtLocalIo
        try { Update-NtNicStats -State $State } finally { Exit-NtLocalIo }
        if ($null -ne $script:HealthJob) {
            if (Test-NtWorkerDone $script:HealthJob) {
                $w = $script:HealthJob
                $script:HealthJob = $null
                Merge-NtHealthResult -State $State -Result (Complete-NtWorker $w)
            }
        } else { Start-Health $false }
        if ($null -ne $script:ChecksJob) {
            if (Test-NtWorkerDone $script:ChecksJob) {
                $w = $script:ChecksJob
                $script:ChecksJob = $null
                Merge-NtChecksResult -State $State -Result (Complete-NtWorker $w)
            }
        } elseif ($State.HasData) { Start-Checks $false }
        $mon.Health.RunChecks.Enabled = ($null -eq $script:ChecksJob)
        if ($null -ne $script:RouteJob) {
            if (Test-NtWorkerDone $script:RouteJob) {
                $w = $script:RouteJob
                $script:RouteJob = $null
                Merge-NtRouteResult -State $State -Result (Complete-NtWorker $w)
                if ($tabs.SelectedTab -eq $pagePath) { $mon.Path.Canvas.Invalidate() }
            }
        } elseif ($State.HasData -and -not $State.Paused -and (Get-Date) -ge $script:NextRoute) {
            $script:NextRoute = (Get-Date).AddMinutes(15)
            $script:RouteJob = Start-NtRouteJob -State $State -Runspace $State.Runspaces.Route
        }
        if ($null -ne $script:BtJob) {
            if (Test-NtWorkerDone $script:BtJob) {
                $w = $script:BtJob
                $script:BtJob = $null
                $btRes = $null
                try { $btRes = Complete-NtWorker $w } catch { }
                try { Merge-NtBtWatch -State $State -Scan $btRes -Alert { param($lv, $tx) Add-NtAlert -State $State -Level $lv -Text $tx } } catch { Write-NtLog -Level Warn -Message ('Bluetooth watch: ' + $_.Exception.Message) }
            }
        } elseif ([bool]$State.Settings['BtWatch'] -and -not $State.Paused -and (Get-Date) -ge $script:NextBt) {
            $btMin = 10
            try { $btMin = [Math]::Max(2, [int]$State.Settings['BtWatchMinutes']) } catch { }
            $script:NextBt = (Get-Date).AddMinutes($btMin)
            $script:BtJob = Start-NtBtWatchJob -Runspace $State.Runspaces.Bt -Seconds 15
        }
        if ($null -ne $script:PoeJob) {
            if (Test-NtWorkerDone $script:PoeJob) {
                $w = $script:PoeJob
                $script:PoeJob = $null
                $poeRes = $null
                try { $poeRes = Complete-NtWorker $w } catch { }
                if ($poeRes -is [array]) { $poeRes = @($poeRes | Where-Object { $_ -is [hashtable] })[-1] }
                try { Merge-NtPoeWatch -State $State -Data $poeRes } catch { Write-NtLog -Level Warn -Message ('PoE watch: ' + $_.Exception.Message) }
            }
        } elseif ([bool]$State.Settings['PoeWatch'] -and [string]$State.Settings['PoeHost'] -ne '' -and -not $State.Paused -and (Get-Date) -ge $script:NextPoe) {
            $poeMin = 5
            try { $poeMin = [Math]::Max(1, [int]$State.Settings['PoeMinutes']) } catch { }
            $script:NextPoe = (Get-Date).AddMinutes($poeMin)
            $script:PoeJob = Start-NtPoeWatchJob -State $State -Runspace $State.Runspaces.Poe
        }
        if ($null -ne $script:WifiJob) {
            if (Test-NtWorkerDone $script:WifiJob) {
                $w = $script:WifiJob
                $script:WifiJob = $null
                Merge-NtWifiSample -State $State -Result (Complete-NtWorker $w)
                if ($tabs.SelectedTab -eq $pageTopo) { $canvas.Invalidate() }
            }
        } else { Start-Wifi $false }
        $pathChanged = $false
        if (-not $script:UserPaused) { $pathChanged = Update-NtPath -State $State }
        $pathRunning = ($null -ne $State.Mon.Path -and [bool]$State.Mon.Path.Running)
        # Start stays clickable: with a trace running it restarts with whatever target is in the box
        $mon.Path.Start.Enabled = $true
        if ($pathRunning) { if ($mon.Path.Start.Text -ne 'Restart') { $mon.Path.Start.Text = 'Restart' } }
        elseif ($mon.Path.Start.Text -ne 'Start') { $mon.Path.Start.Text = 'Start' }
        $mon.Path.Stop.Enabled = $pathRunning
        $mon.Health.Check.Enabled = ($null -eq $script:HealthJob)
        $mon.Wifi.ScanNets.Enabled = ($null -eq $script:WifiJob)
        $sel = $tabs.SelectedTab
        $everySecond = ((([Environment]::TickCount -shr 10) -band 1) -ne [int]$script:LastSecondBit)
        $script:LastSecondBit = (([Environment]::TickCount -shr 10) -band 1)
        if ($sel -eq $pagePath -and ($pathChanged -or $everySecond)) { $mon.Path.Canvas.Invalidate() }
        if ($sel -eq $pageHealth -and $everySecond) { $mon.Health.Canvas.Invalidate() }
        if ($sel -eq $pageWifi -and $everySecond) { $mon.Wifi.Canvas.Invalidate() }

    } catch { Write-GuiError ('Timer ({0})' -f 'schedule') $_ }
    Add-TickTime 'monitoring'
    try {
        # ---- scheduled speed + loss test (first run SpeedTestHours after launch, then every SpeedTestHours)
        $State.Mon.NextSpeed = $State.Sched.NextAutoSpeed
        if ($script:UserPaused -and (Get-Date) -ge $State.Sched.NextAutoSpeed) { $State.Sched.NextAutoSpeed = (Get-Date).AddMinutes(5) }
        if ((Get-Date) -ge $State.Sched.NextAutoSpeed -and -not (Test-NtSpeedRunning $State)) {
            $script:SpeedTrigger = 'Scheduled'
            Start-NtSpeedRun -State $State
            if (Test-NtSpeedRunning $State) {
                $State.Sched.NextAutoSpeed = (Get-Date).AddHours([double]$State.Settings.SpeedTestHours)
                Add-NtAlert -State $State -Level 'info' -Text 'Scheduled speed + loss test started'
            } else {
                $script:SpeedTrigger = 'Manual'
                $State.Sched.NextAutoSpeed = (Get-Date).AddMinutes(1)     # a scan was busy: try again shortly
            }
        }
        $lblNextSpeed.Text = ('Next automatic test: {0} (every {1} h)' -f $State.Sched.NextAutoSpeed.ToString('yyyy-MM-dd HH:mm'), $State.Settings.SpeedTestHours)

    } catch { Write-GuiError ('Timer ({0})' -f 'speed tab') $_ }
    Add-TickTime 'schedules'
    try {
        # speed + loss test tab, then re-evaluate whether scanning must stay paused
        Update-NtSpeedTab -State $State
        $speedRunning = Test-NtSpeedRunning $State
        if ($script:SpeedWasRunning -and -not $speedRunning) {
            if ([string]$State.Speed.Sync.Stage -eq 'done') {
                Add-NtSpeedHistory -State $State -Result $State.Speed.Sync.Result -Trigger $script:SpeedTrigger
                try { Add-NtApSpeed -State $State -Result $State.Speed.Sync.Result } catch { }
            }
            $script:SpeedTrigger = 'Manual'
        }
        $script:SpeedWasRunning = $speedRunning
        Sync-Paused

    } catch { Write-GuiError ('Timer ({0})' -f 'web tabs') $_ }
    Add-TickTime 'speed tab'
    try {
        # Edge tabs: finish the component download
        Update-NtWebTabs -State $State
        try { Update-NtBrowser } catch { }

    } catch { Write-GuiError ('Timer ({0})' -f 'log tab') $_ }
    Add-TickTime 'web, browser'
    try {
        # log tab
        if ($tabs.SelectedTab -eq $pageLog) {
            $lv = Get-NtLogVersion
            if ($lv -ne $script:LogShown) {
                $script:LogShown = $lv
                # follows new lines only while you are at the bottom; scrolled up, it stays put
                Set-NtTextKeepScroll $logBox ((@(Get-NtLog)) -join "`r`n") $true
            }
        }
    } catch {
        Write-GuiError 'Timer' $_
    }
    Add-TickTime 'log tab'
    Complete-TickTime
})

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
