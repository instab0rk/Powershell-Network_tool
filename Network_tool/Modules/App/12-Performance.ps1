# Network_tool.ps1, part 12 - Performance report, live theme switch, smooth drawing.
# Dot-sourced in order by Network_tool.ps1: it runs in the script's own scope, so its variables
# and functions are shared with every other part. Not meant to be run on its own. ASCII only.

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
        try { Update-NtTerminalColors -Map $map } catch { }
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

$State.Hooks.Theme = { param($n) try { Set-LiveTheme $n } catch { Write-GuiError 'Colour theme' $_ } }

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
