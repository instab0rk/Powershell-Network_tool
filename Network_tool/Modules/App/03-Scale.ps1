# Network_tool.ps1, part 03 - UI scale, compact layout, live resizing.
# Dot-sourced in order by Network_tool.ps1: it runs in the script's own scope, so its variables
# and functions are shared with every other part. Not meant to be run on its own. ASCII only.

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
