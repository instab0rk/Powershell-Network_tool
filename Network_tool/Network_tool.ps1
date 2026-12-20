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
# live. Run as the script both are this folder. Run as NETWORK_TOOL.exe (built by Build-Exe.ps1) the
# code is unpacked to a cache folder and $root is the exe's folder, so the exe and the script share
# the same Data folder when the exe sits next to the script.
# version of this tool; compared with GitHub release tags (v1.2.3) by the update check
$script:AppVersion = '1.0.12'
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
# A second start (pinned button, NETWORK_TOOL.exe, Start menu, the script again) brings the running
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
    # run as NETWORK_TOOL.exe: older unpacked versions are not needed any more (only one copy runs)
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
# main window is shown. NETWORK_TOOL.exe shows its own splash even earlier and this script only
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
# where each module lives: Modules\<area>\NetTool.<name>.psm1
$script:ModGroups = @{ AppIcon = 'Core'; Assistant = 'Tabs'; Bluetooth = 'Network'; Browser = 'Tools'; Checks = 'Network'; ConnsTab = 'Tabs'; Core = 'Core'; DashServer = 'Services'; Dashboard = 'Services'; Discovery = 'Network'; EventsTab = 'Tabs'; Extras = 'Tools'; Extras2 = 'Tools'; InfoTab = 'Tabs'; Intel = 'Network'; Layout = 'Core'; Live = 'Network'; Mdns = 'Network'; Models = 'Core'; Monitor = 'Network'; MonitorTabs = 'Tabs'; Mqtt = 'Services'; Notify = 'Services'; PingGraph = 'Tabs'; Presence = 'Network'; Render = 'Core'; Reports = 'Tools'; Resolver = 'Network'; SecIntel = 'Security'; Security = 'Security'; SecurityTab = 'Security'; Settings = 'Core'; Speed = 'Network'; SpeedTab = 'Tabs'; Terminal = 'Tools'; Theme = 'Core'; ToolsEngine = 'Tools'; ToolsTab = 'Tools'; Update = 'Tools'; Uptime = 'Network'; Watch = 'Network'; Web = 'Tools' }
function Get-AppModuleFile { param([string]$Name) Join-Path $modDir ('{0}\NetTool.{1}.psm1' -f $script:ModGroups[$Name], $Name) }
$modNo = 0
$script:StartMarks['before modules'] = $script:StartClock.ElapsedMilliseconds
$script:ModTimes = [ordered]@{}
foreach ($m in 'Core', 'Models', 'Discovery', 'Resolver', 'Theme', 'Live', 'Intel', 'Uptime', 'Layout', 'Render', 'Assistant', 'InfoTab', 'Web', 'Speed', 'SpeedTab', 'Monitor', 'MonitorTabs', 'Checks', 'ToolsEngine', 'ToolsTab', 'Settings', 'Notify', 'PingGraph', 'Presence', 'Mdns', 'Dashboard', 'EventsTab', 'Mqtt', 'Bluetooth', 'Extras', 'Reports', 'Extras2', 'Watch', 'AppIcon', 'ConnsTab', 'Update', 'Terminal', 'Browser', 'SecIntel', 'Security', 'SecurityTab') {
    $p = Get-AppModuleFile $m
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

# ------------------------------------------------------------------ the rest of the tool
# The rest of the program is split into parts in Modules\App (state, window, scale, actions,
# watches, networks, window modes, events, tabs, keys, terminal / export, performance, timer,
# lifecycle). They are dot-sourced in this order, so they run in this script's scope exactly as
# if they were written here: the same variables, functions and event handlers.
$script:MainScriptPath = $PSCommandPath
$script:AppParts = @('01-State.ps1', '02-Window.ps1', '03-Scale.ps1', '04-Actions.ps1', '05-Watches.ps1', '06-Networks.ps1', '07-WindowModes.ps1', '08-Events.ps1', '09-Tabs.ps1', '10-Keys.ps1', '11-TerminalExport.ps1', '12-Performance.ps1', '13-Timer.ps1', '14-Lifecycle.ps1')
foreach ($part in $script:AppParts) {
    $pp = Join-Path $appDir ('Modules\App\' + $part)
    if (-not (Test-Path -LiteralPath $pp)) { Close-Splash; throw ("Missing program file: {0}" -f $pp) }
    . $pp
}
