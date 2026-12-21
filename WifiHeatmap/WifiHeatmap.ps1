<#
.SYNOPSIS
    WiFi Heatmap: measure Wi-Fi coverage while walking, and find good places for access points.

.DESCRIPTION
    Start it with Start.cmd, with this script, or as WifiHeatmap.exe (built by Build-Exe.ps1).
    All three are the same tool and use the same Data folder.

.PARAMETER Demo
    Starts with simulated signals, to try the tool without measuring.

.PARAMETER Attached
    Stays in this PowerShell window instead of starting hidden (to see errors while developing).
#>
[CmdletBinding()]
param([switch]$Demo, [switch]$Attached, [switch]$Detached)

$ErrorActionPreference = 'Stop'
$appDir = $PSScriptRoot
# Run as WifiHeatmap.exe, the code may be unpacked elsewhere; Data stays next to the exe.
$exe = [string]$env:WIFIHEATMAP_EXE
$root = $(if ($exe -ne '' -and (Test-Path -LiteralPath $exe)) { Split-Path -Parent $exe } else { $appDir })

# Windows Forms needs an STA thread, and the console window should not stay open behind the tool.
$sta = [Threading.Thread]::CurrentThread.GetApartmentState() -eq [Threading.ApartmentState]::STA
if (-not $Detached -and (-not $Attached -or -not $sta)) {
    $a = '-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "{0}" -Detached' -f $PSCommandPath
    if ($Demo) { $a += ' -Demo' }
    Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -WindowStyle Hidden -ArgumentList $a
    return
}

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$splash = $null
try {
    # ---- a small window at once, so you can see that it is starting
    [System.Windows.Forms.Application]::EnableVisualStyles()
    $splash = New-Object System.Windows.Forms.Form
    $splash.FormBorderStyle = 'None'; $splash.StartPosition = 'CenterScreen'; $splash.ShowInTaskbar = $false
    $splash.Size = New-Object System.Drawing.Size 340, 90; $splash.BackColor = [System.Drawing.Color]::FromArgb(12, 7, 0)
    $sl = New-Object System.Windows.Forms.Label
    $sl.Dock = 'Fill'; $sl.TextAlign = 'MiddleCenter'; $sl.ForeColor = [System.Drawing.Color]::FromArgb(255, 176, 0)
    $sl.Font = New-Object System.Drawing.Font 'Consolas', 11; $sl.Text = 'WiFi Heatmap is starting ..'
    $splash.Controls.Add($sl); $splash.Show(); $splash.Refresh()

    # ---- native helpers and modules
    $cs = @(Get-ChildItem -LiteralPath (Join-Path $appDir 'src\Native') -Filter *.cs | ForEach-Object { $_.FullName })
    if (-not ('WifiMap.HeatEngine' -as [type])) {
        $refs = @('System.Windows.Forms', 'System.Drawing')
        if ($PSVersionTable.PSEdition -eq 'Core') { $refs = @(Get-ChildItem -LiteralPath (Join-Path $PSHOME 'ref') -Filter *.dll | ForEach-Object { $_.FullName }) + @('System.Windows.Forms', 'System.Windows.Forms.Primitives', 'System.Drawing.Common', 'System.Private.Windows.Core' | ForEach-Object { Join-Path $PSHOME ($_ + '.dll') } | Where-Object { Test-Path -LiteralPath $_ }) }
        Add-Type -Path $cs -ReferencedAssemblies $refs
    }
    [WifiMap.Win]::DpiAware()
    [WifiMap.Win]::AppId('WifiHeatmap.Survey')

    # Data next to the tool; in a write-protected place (Program Files) in the user's own folder.
    $data = Join-Path $root 'Data'
    try {
        [void](New-Item -ItemType Directory -Path $data -Force)
        $probe = Join-Path $data '.write'; [IO.File]::WriteAllText($probe, ''); [IO.File]::Delete($probe)
    } catch { $data = Join-Path $env:LOCALAPPDATA 'WifiHeatmap'; [void](New-Item -ItemType Directory -Path $data -Force) }

    $global:WmApp = @{
        Root = $root; AppDir = $appDir; DataDir = $data; Settings = @{}; Project = $null; Demo = $false
        Rec = $null; Form = $null; Page = 'survey'; Scale = 1.0; LastPos = $null; LastScan = $null; PlanNote = ''; BestRuns = $null
        Dirty = $false; StatsDirty = $true; Errors = (New-Object System.Collections.ArrayList); OnShown = $null
        SetStatus = $null; SetReadout = $null; SetHint = $null; ApplyTheme = $null
        View = @{ Map = 'signal'; Net = '*any'; Bssid = ''; Band = 'all'; Heat = $true; Points = $true; Walls = $true; PlanMap = 'signal'; Run = 0; Material = 'drywall' }
    }
    foreach ($m in 'Core\Settings', 'Core\Project', 'Wifi\Scanner', 'Wifi\Channels', 'Heatmap\Survey', 'Heatmap\Field', 'Planner\Speed', 'Planner\Planner', 'UI\Theme', 'UI\Controls', 'UI\MapView', 'Terminal\Terminal', 'UI\Panels', 'UI\Tabs', 'UI\MainWindow') {
        Import-Module (Join-Path $appDir ('src\{0}.psm1' -f $m)) -DisableNameChecking -Global -Force
    }
    Import-WmSettings
    $g = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero); $global:WmApp.Scale = $g.DpiX / 96.0; $g.Dispose()
    Set-WmTheme ([string]$global:WmApp.Settings.Theme)
    Reset-WmRecorder

    # ---- the last project, or a new one
    $last = [string]$global:WmApp.Settings.LastProject
    $global:WmApp.Demo = [bool]$Demo
    if ($Demo) { Set-WmProject (New-WmDemoProject) }
    else {
        $p = $null
        if ($last -ne '' -and (Get-WmProjectNames) -contains $last) { try { $p = Import-WmProject $last } catch { Write-WmLog ('could not open ' + $last + ': ' + $_.Exception.Message) } }
        # simulated readings must never be mixed with real ones: do not reopen the demo by itself
        if ($null -ne $p -and $p.Demo) { $p = $null }
        if ($null -eq $p) { $p = New-WmProject 'My floor' }
        Set-WmProject $p
    }

    $form = New-WmMainWindow
    $form.Add_Shown({ try { $splash.Close() } catch { } })
    [System.Windows.Forms.Application]::Run($form)
    # everything is saved when the window closes; end at once even if a terminal command still runs
    if ($Detached) { [Environment]::Exit(0) }
} catch {
    $e = $_
    if ($null -ne $splash) { try { $splash.Close() } catch { } }
    $text = '{0}{1}{1}{2}' -f $e.Exception.Message, "`r`n", $e.InvocationInfo.PositionMessage
    try { Add-Content -LiteralPath (Join-Path $root 'start-error.log') -Value ((Get-Date).ToString('s') + ' ' + $text) } catch { }
    [void][System.Windows.Forms.MessageBox]::Show($text, 'WiFi Heatmap could not start', 'OK', 'Error')
}
