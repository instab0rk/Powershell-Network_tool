# NetTool.Theme
# One place for the retro look: green-phosphor palette, monospace font, flat square controls,
# owner-drawn tabs and lists, CRT scanlines. ASCII only.

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Import-Module (Join-Path $PSScriptRoot 'NetTool.Core.psm1') -DisableNameChecking

function ConvertFrom-NtThemeHex {
    param([string]$Hex)
    [System.Drawing.ColorTranslator]::FromHtml($Hex)
}

# CRT phosphor themes. Read at start-up from Data\settings.json ("Theme"); Set-NtThemeLive switches
# while the tool runs (the palette table is updated in place, controls are recoloured).
# Scan = darkness of the CRT scanlines (0 = none, for the flat / light themes).
$script:Themes = @{
    amber     = @{ Back = '#0c0700'; Node = '#1a1000'; Text = '#ffb000'; Sub = '#c27f00'; Line = '#7a4f00'; Inet = '#ffe2a6'
                   Gw = '#ff6a1a'; Pc = '#fff0b8'; Ok = '#ffc23d'; Unk = '#5e3d00'; Bad = '#ff3b30'; Hi = '#fff4d8'; Input = '#3d2700'; Scan = 46 }
    green     = @{ Back = '#020b05'; Node = '#04160a'; Text = '#35ff6b'; Sub = '#1da34b'; Line = '#127a35'; Inet = '#b8ffcf'
                   Gw = '#ffb000'; Pc = '#3df2ff'; Ok = '#35ff6b'; Unk = '#14602b'; Bad = '#ff3b30'; Hi = '#d8ffe4'; Input = '#0b3d1a'; Scan = 46 }
    blue      = @{ Back = '#01060d'; Node = '#04101f'; Text = '#5cc8ff'; Sub = '#2f86b8'; Line = '#1a4f73'; Inet = '#cdeeff'
                   Gw = '#ffb000'; Pc = '#c4a7ff'; Ok = '#5cc8ff'; Unk = '#164061'; Bad = '#ff4d4d'; Hi = '#e6f6ff'; Input = '#0b2a3d'; Scan = 46 }
    white     = @{ Back = '#0a0a0a'; Node = '#161616'; Text = '#e8e8e8'; Sub = '#9a9a9a'; Line = '#555555'; Inet = '#ffffff'
                   Gw = '#ffb000'; Pc = '#6fd3ff'; Ok = '#e8e8e8'; Unk = '#3a3a3a'; Bad = '#ff4d4d'; Hi = '#ffffff'; Input = '#2c2c2c'; Scan = 46 }
    # red phosphor: easy on the eyes at night (keeps night vision)
    red       = @{ Back = '#0d0202'; Node = '#1a0505'; Text = '#ff4a3d'; Sub = '#b8322a'; Line = '#6e1d18'; Inet = '#ffc9c4'
                   Gw = '#ffb000'; Pc = '#ff9a8f'; Ok = '#ff6a5e'; Unk = '#4d1410'; Bad = '#ffe14d'; Hi = '#ffe3e0'; Input = '#3d0d0a'; Scan = 46 }
    # cyan phosphor, like old IBM colour terminals
    cyan      = @{ Back = '#010b0c'; Node = '#03181a'; Text = '#33fff0'; Sub = '#1fa8a0'; Line = '#11706b'; Inet = '#c9fffb'
                   Gw = '#ffb000'; Pc = '#ff7ae0'; Ok = '#33fff0'; Unk = '#0f4f4b'; Bad = '#ff4d4d'; Hi = '#e0fffd'; Input = '#0a3a37'; Scan = 46 }
    # 80s neon
    synthwave = @{ Back = '#0d0618'; Node = '#1a0d2e'; Text = '#ff6ad5'; Sub = '#b07ad9'; Line = '#5a2d82'; Inet = '#ffd1f2'
                   Gw = '#ffd319'; Pc = '#3df2ff'; Ok = '#72f1b8'; Unk = '#3b1d5c'; Bad = '#ff3b5c'; Hi = '#fff0fb'; Input = '#2e1650'; Scan = 30 }
    # flat dark themes (no scanlines)
    solarized = @{ Back = '#002b36'; Node = '#073642'; Text = '#93a1a1'; Sub = '#839496'; Line = '#2a5a66'; Inet = '#fdf6e3'
                   Gw = '#b58900'; Pc = '#268bd2'; Ok = '#859900'; Unk = '#34545e'; Bad = '#dc322f'; Hi = '#eee8d5'; Input = '#0b4452'; Scan = 0 }
    nord      = @{ Back = '#2e3440'; Node = '#3b4252'; Text = '#d8dee9'; Sub = '#9aa5b8'; Line = '#4c566a'; Inet = '#eceff4'
                   Gw = '#ebcb8b'; Pc = '#88c0d0'; Ok = '#a3be8c'; Unk = '#4c566a'; Bad = '#bf616a'; Hi = '#eceff4'; Input = '#434c5e'; Scan = 0 }
    dracula   = @{ Back = '#1e1f29'; Node = '#282a36'; Text = '#f8f8f2'; Sub = '#9aa0c8'; Line = '#44475a'; Inet = '#ffffff'
                   Gw = '#ffb86c'; Pc = '#8be9fd'; Ok = '#50fa7b'; Unk = '#3a3d4e'; Bad = '#ff5555'; Hi = '#ffffff'; Input = '#383a4a'; Scan = 0 }
    # light theme for bright rooms and printing screenshots
    paper     = @{ Back = '#f4f1ea'; Node = '#ffffff'; Text = '#1d2a38'; Sub = '#5b6b7a'; Line = '#c9c2b4'; Inet = '#000000'
                   Gw = '#b35c00'; Pc = '#0063b1'; Ok = '#1d7a3a'; Unk = '#d9d3c6'; Bad = '#c62828'; Hi = '#000000'; Input = '#ffffff'; Scan = 0 }
}
$script:ThemeOrder = @('amber', 'green', 'blue', 'cyan', 'red', 'white', 'synthwave', 'solarized', 'nord', 'dracula', 'paper')
$script:ThemeName = 'amber'
try {
    # the Data folder is next to the script, or next to NETWORK_TOOL.exe when run as the exe
    $dataRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    if ([string]$env:NETTOOL_EXE -ne '' -and (Test-Path -LiteralPath ([string]$env:NETTOOL_EXE))) { $dataRoot = Split-Path -Parent ([string]$env:NETTOOL_EXE) }
    $sf = Join-Path $dataRoot 'Data\settings.json'
    if (Test-Path -LiteralPath $sf) {
        $so = (Get-Content -Raw -LiteralPath $sf) | ConvertFrom-Json
        $tn = ([string]$so.Theme).ToLower()
        # settings saved before amber became the default still say "green": treat that as the default
        if ($tn -eq 'green' -and $null -eq $so.PSObject.Properties['ThemeV']) { $tn = 'amber' }
        if ($script:Themes.ContainsKey($tn)) { $script:ThemeName = $tn }
    }
} catch { }
$script:Palette = @{}
$script:ScanAlpha = [int]$script:Themes[$script:ThemeName].Scan
foreach ($k in @($script:Themes[$script:ThemeName].Keys)) { if ($k -ne 'Scan') { $script:Palette[$k] = ConvertFrom-NtThemeHex ([string]$script:Themes[$script:ThemeName][$k]) } }

function Get-NtThemeName { $script:ThemeName }

# Switches the palette in place (closures that hold the table see the new colours at once).
# Returns old colour (ARGB) -> new colour, for recolouring controls with Update-NtThemeColors.
function Set-NtThemeLive {
    [CmdletBinding()]
    param([string]$Name)
    $Name = $Name.ToLower()
    if (-not $script:Themes.ContainsKey($Name)) { return $null }
    $map = @{}
    foreach ($k in @($script:Themes[$Name].Keys)) {
        if ($k -eq 'Scan') { continue }
        $new = ConvertFrom-NtThemeHex ([string]$script:Themes[$Name][$k])
        if ($script:Palette.ContainsKey($k)) {
            $old = [int]$script:Palette[$k].ToArgb()
            if (-not $map.ContainsKey($old)) { $map[$old] = $new }
        }
        $script:Palette[$k] = $new
    }
    $script:ThemeName = $Name
    $script:ScanAlpha = [int]$script:Themes[$Name].Scan
    foreach ($c in @($script:ComboFrames)) { try { $c.Line = $script:Palette['Line']; $c.Arrow = $script:Palette['Text'] } catch { } }
    $map
}

# Recolours a control tree: every colour that was a palette colour becomes the new one.
function Update-NtThemeColors {
    [CmdletBinding()]
    param([System.Windows.Forms.Control]$Root, [hashtable]$Map)
    $swap = {
        param($c)
        if ($null -eq $c) { return $c }
        $k = [int]$c.ToArgb()
        if ($Map.ContainsKey($k)) { return $Map[$k] }
        $c
    }
    $walk = {
        param($ctl)
        try {
            $ctl.BackColor = & $swap $ctl.BackColor
            $ctl.ForeColor = & $swap $ctl.ForeColor
            if ($ctl -is [System.Windows.Forms.ButtonBase]) {
                $fa = $ctl.FlatAppearance
                if (-not $fa.BorderColor.IsEmpty) { $fa.BorderColor = & $swap $fa.BorderColor }
                if (-not $fa.MouseOverBackColor.IsEmpty) { $fa.MouseOverBackColor = & $swap $fa.MouseOverBackColor }
                if (-not $fa.MouseDownBackColor.IsEmpty) { $fa.MouseDownBackColor = & $swap $fa.MouseDownBackColor }
                if (-not $fa.CheckedBackColor.IsEmpty) { $fa.CheckedBackColor = & $swap $fa.CheckedBackColor }
            }
        } catch { }
        foreach ($x in $ctl.Controls) { & $walk $x }
        $ctl.Invalidate()
    }
    & $walk $Root
}

# ---- combo boxes in the theme: the closed box (text, arrow, border) is drawn by the tool, and
# the list items too, instead of Windows' white box with a blue selection
if (-not ('NtComboPaintV1' -as [type])) {
    Add-NtType -References @('System.Windows.Forms', 'System.Drawing') -Source @'
using System;
using System.Drawing;
using System.Windows.Forms;
public class NtComboPaintV1 : NativeWindow {
    ComboBox cb;
    public Color Line, Arrow;
    public NtComboPaintV1(ComboBox c, Color line, Color arrow) { cb = c; Line = line; Arrow = arrow; AssignHandle(c.Handle); }
    protected override void WndProc(ref Message m) {
        base.WndProc(ref m);
        if (m.Msg == 0x000F || m.Msg == 0x0085) {                   // WM_PAINT, WM_NCPAINT
            try {
                using (Graphics g = Graphics.FromHwnd(Handle)) {
                    Rectangle rc = new Rectangle(0, 0, cb.Width, cb.Height);
                    int bw = Math.Max(14, (int)(rc.Height * 0.8));
                    using (SolidBrush bg = new SolidBrush(cb.Enabled ? cb.BackColor : ControlPaint.Dark(cb.BackColor, 0.1f))) g.FillRectangle(bg, rc);
                    Rectangle tr = new Rectangle(4, 0, Math.Max(1, rc.Width - bw - 6), rc.Height);
                    TextRenderer.DrawText(g, cb.Text, cb.Font, tr, cb.Enabled ? cb.ForeColor : Line,
                        TextFormatFlags.VerticalCenter | TextFormatFlags.Left | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
                    using (Pen p = new Pen(cb.Focused ? Arrow : Line)) {
                        g.DrawRectangle(p, 0, 0, rc.Width - 1, rc.Height - 1);
                        g.DrawLine(p, rc.Width - bw, 3, rc.Width - bw, rc.Height - 4);
                    }
                    float cx = rc.Width - bw / 2f, cy = rc.Height / 2f, a = Math.Max(3f, bw / 5f);
                    using (SolidBrush ab = new SolidBrush(Arrow))
                        g.FillPolygon(ab, new PointF[] { new PointF(cx - a, cy - a / 2), new PointF(cx + a, cy - a / 2), new PointF(cx, cy + a / 2 + 1) });
                }
            } catch { }
        }
    }
}
'@
}
$script:ComboFrames = New-Object System.Collections.ArrayList
$script:ComboDone = New-Object 'System.Collections.Generic.HashSet[object]'

function Enable-NtThemeCombo {
    [CmdletBinding()]
    param([System.Windows.Forms.ComboBox]$Combo)
    if ($null -eq $Combo -or $script:ComboDone.Contains($Combo)) { return }
    if ($Combo.DropDownStyle -ne [System.Windows.Forms.ComboBoxStyle]::DropDownList) { return }
    [void]$script:ComboDone.Add($Combo)
    $Combo.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    if ($Combo.DrawMode -eq [System.Windows.Forms.DrawMode]::Normal) {
        $Combo.DrawMode = [System.Windows.Forms.DrawMode]::OwnerDrawFixed
        $Combo.Add_DrawItem({
            param($sender, $e)
            try {
                if ($e.Index -lt 0) { return }
                $sel = (($e.State -band [System.Windows.Forms.DrawItemState]::Selected) -ne 0)
                $bg = $script:Palette['Node']; $fg = $script:Palette['Text']
                if ($sel) { $bg = $script:Palette['Text']; $fg = $script:Palette['Back'] }
                $b = New-Object System.Drawing.SolidBrush($bg)
                try { $e.Graphics.FillRectangle($b, $e.Bounds) } finally { $b.Dispose() }
                $txt = $sender.GetItemText($sender.Items[$e.Index])
                $rc = [System.Drawing.Rectangle]::new(($e.Bounds.X + 4), $e.Bounds.Y, [Math]::Max(1, $e.Bounds.Width - 6), $e.Bounds.Height)
                [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, $txt, $sender.Font, $rc, $fg,
                    ([System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::Left -bor [System.Windows.Forms.TextFormatFlags]::NoPrefix -bor [System.Windows.Forms.TextFormatFlags]::EndEllipsis))
            } catch { }
        })
    }
    $attach = {
        param($sender, $e)
        try { [void]$script:ComboFrames.Add((New-Object NtComboPaintV1($sender, $script:Palette['Line'], $script:Palette['Text']))) } catch { }
    }
    if ($Combo.IsHandleCreated) { & $attach $Combo $null } else { $Combo.Add_HandleCreated($attach) }
    $Combo.Add_SelectedIndexChanged({ param($sender, $e) try { $sender.Invalidate() } catch { } })
    $Combo.Add_GotFocus({ param($sender, $e) try { $sender.Invalidate() } catch { } })
    $Combo.Add_LostFocus({ param($sender, $e) try { $sender.Invalidate() } catch { } })
}
function Get-NtThemeNames { $script:ThemeOrder }

$script:FontName = 'Consolas'
try {
    $fams = @([System.Drawing.FontFamily]::Families | ForEach-Object { $_.Name })
    if ($fams -notcontains 'Consolas') {
        if ($fams -contains 'Lucida Console') { $script:FontName = 'Lucida Console' } else { $script:FontName = 'Courier New' }
    }
} catch { }

function Get-NtPalette {
    [CmdletBinding()]
    param()
    $copy = @{}
    foreach ($k in $script:Palette.Keys) { $copy[$k] = $script:Palette[$k] }
    $copy
}

function Get-NtFontName { $script:FontName }

function New-NtThemeFont {
    [CmdletBinding()]
    param([double]$Size = 9, [bool]$Bold = $false)
    $style = [System.Drawing.FontStyle]::Regular
    if ($Bold) { $style = [System.Drawing.FontStyle]::Bold }
    New-Object System.Drawing.Font($script:FontName, [single]$Size, $style)
}

function Test-NtThemeColor {
    param([System.Drawing.Color]$Color)
    foreach ($c in $script:Palette.Values) { if ($c.ToArgb() -eq $Color.ToArgb()) { return $true } }
    $false
}

# Restyles a control and everything inside it. Unknown control types (WebView2, ...) are left alone.
function Set-NtThemeControl {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Control)
    $p = $script:Palette
    try {
        if ($Control -is [System.Windows.Forms.Form]) {
            $Control.BackColor = $p['Back']
            $Control.ForeColor = $p['Text']
        } elseif ($Control -is [System.Windows.Forms.TabPage]) {
            $Control.BackColor = $p['Back']
            $Control.ForeColor = $p['Text']
        } elseif ($Control -is [System.Windows.Forms.Button]) {
            $Control.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
            $Control.FlatAppearance.BorderColor = $p['Line']
            $Control.FlatAppearance.BorderSize = 1
            $Control.FlatAppearance.MouseOverBackColor = $p['Line']
            $Control.FlatAppearance.MouseDownBackColor = $p['Sub']
            $Control.BackColor = $p['Node']
            $Control.ForeColor = $p['Text']
            $Control.Font = New-NtThemeFont 9
            $Control.UseVisualStyleBackColor = $false
        } elseif ($Control -is [System.Windows.Forms.CheckBox]) {
            $Control.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
            $Control.ForeColor = $p['Text']
            $Control.BackColor = [System.Drawing.Color]::Transparent
            $Control.Font = New-NtThemeFont 9
            if ([string]$Control.AccessibleDescription -ne 'nt-check') {
                $Control.AccessibleDescription = 'nt-check'
                # extra room on the right: our box is bigger than the native one, and the label moves with it
                if ([string]$Control.Text -ne '') { $Control.Padding = New-Object System.Windows.Forms.Padding(0, 0, 10, 0) }
                $Control.Add_CheckedChanged({ param($sender, $e) try { $sender.Invalidate() } catch { } })
                $Control.Add_EnabledChanged({ param($sender, $e) try { $sender.Invalidate() } catch { } })
                $Control.Add_Paint({
                    param($sender, $e)
                    try { Invoke-NtDrawCheckGlyph -Box $sender -Graphics $e.Graphics } catch { }
                })
            }
        } elseif ($Control -is [System.Windows.Forms.ComboBox]) {
            $Control.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
            $Control.BackColor = $p['Node']
            $Control.ForeColor = $p['Text']
            $Control.Font = New-NtThemeFont 9
        } elseif ($Control -is [System.Windows.Forms.TextBox]) {
            $Control.BackColor = $p['Node']
            $Control.ForeColor = $p['Text']
            $Control.BorderStyle = [System.Windows.Forms.BorderStyle]::None
            $Control.Font = New-NtThemeFont 9
        } elseif ($Control -is [System.Windows.Forms.ListView]) {
            $Control.BackColor = $p['Node']
            $Control.ForeColor = $p['Text']
            $Control.BorderStyle = [System.Windows.Forms.BorderStyle]::None
            $Control.Font = New-NtThemeFont 9
        } elseif ($Control -is [System.Windows.Forms.Label]) {
            $Control.Font = New-NtThemeFont 9
            if (-not (Test-NtThemeColor $Control.ForeColor)) { $Control.ForeColor = $p['Sub'] }
            if ($Control.BackColor.ToArgb() -ne [System.Drawing.Color]::Transparent.ToArgb()) {
                if (-not (Test-NtThemeColor $Control.BackColor)) { $Control.BackColor = $p['Node'] }
            }
        } elseif ($Control -is [System.Windows.Forms.Panel]) {
            if ($Control.BackColor.ToArgb() -ne $p['Back'].ToArgb()) { $Control.BackColor = $p['Node'] }
            $Control.ForeColor = $p['Text']
        }
    } catch { }
    foreach ($child in @($Control.Controls)) { Set-NtThemeControl -Control $child }
}

# Draws the whole check box (box + label) over the native one, so the box can follow the font
# size without ever covering the label. The label starts after our own box; Padding.Right (set
# when themed) gives AutoSize the extra room for the bigger box.
$script:CheckFill = $script:Palette['Input']
function Invoke-NtDrawCheckGlyph {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Windows.Forms.CheckBox]$Box, [Parameter(Mandatory)][System.Drawing.Graphics]$Graphics)
    $p = $script:Palette
    $size = [int][Math]::Round($Box.Font.GetHeight() * 0.9)
    if ($size -lt 11) { $size = 11 }
    $k = $size / 13.0
    $h = [int]$Box.ClientSize.Height
    $y = [int](($h - $size) / 2)
    $bg = $p['Node']
    if ($Box.BackColor.A -eq 255) { $bg = $Box.BackColor } elseif ($null -ne $Box.Parent) { $bg = $Box.Parent.BackColor }
    $g = $Graphics
    $bBg = New-Object System.Drawing.SolidBrush($bg)
    $bFill = New-Object System.Drawing.SolidBrush($script:CheckFill)
    $border = New-Object System.Drawing.Pen($p['Text'], 1)
    $tick = New-Object System.Drawing.Pen($p['Text'], [single](2.2 * $k))
    $tick.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
    $tick.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
    $tick.LineJoin = [System.Drawing.Drawing2D.LineJoin]::Round
    try {
        $g.FillRectangle($bBg, $Box.ClientRectangle)
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::None
        $g.FillRectangle($bFill, 1, $y, ($size - 1), ($size - 1))
        $g.DrawRectangle($border, 1, $y, ($size - 1), ($size - 1))
        if ($Box.Checked) {
            $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
            $pts = [System.Drawing.PointF[]]@(
                [System.Drawing.PointF]::new([single](1 + 2.8 * $k), [single]($y + 6.5 * $k)),
                [System.Drawing.PointF]::new([single](1 + 5.4 * $k), [single]($y + 9.4 * $k)),
                [System.Drawing.PointF]::new([single](1 + 10.2 * $k), [single]($y + 3.2 * $k))
            )
            $g.DrawLines($tick, $pts)
        }
        $txt = [string]$Box.Text
        if ($txt -ne '') {
            $fg = $Box.ForeColor
            if (-not $Box.Enabled) { $fg = $p['Sub'] }
            $x = 1 + $size + [int][Math]::Max(4, $size * 0.45)
            $rect = [System.Drawing.Rectangle]::new($x, 0, [Math]::Max(1, $Box.ClientSize.Width - $x), $h)
            [System.Windows.Forms.TextRenderer]::DrawText($g, $txt, $Box.Font, $rect, $fg,
                ([System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::Left -bor [System.Windows.Forms.TextFormatFlags]::NoPrefix -bor [System.Windows.Forms.TextFormatFlags]::NoPadding))
            if ($Box.Focused -and $Box.ShowFocusCues) {
                $fp = New-Object System.Drawing.Pen($p['Sub'], 1)
                $fp.DashStyle = [System.Drawing.Drawing2D.DashStyle]::Dot
                try { $tw = [System.Windows.Forms.TextRenderer]::MeasureText($txt, $Box.Font).Width; $g.DrawRectangle($fp, ($x - 2), 1, [Math]::Min($tw + 2, $Box.ClientSize.Width - $x + 1), ($h - 3)) } finally { $fp.Dispose() }
            }
        }
    } finally { $bBg.Dispose(); $bFill.Dispose(); $border.Dispose(); $tick.Dispose() }
}

# Hides the native tab header and returns a strip of "[ Name ]" buttons that size to their text.
# Selected tab = inverse video. Call Update-NtTabStrip regularly: it follows renamed, added and
# removed tab pages.
function Enable-NtThemeTabs {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Windows.Forms.TabControl]$Tabs)
    $p = $script:Palette
    $Tabs.Appearance = [System.Windows.Forms.TabAppearance]::Buttons
    $Tabs.SizeMode = [System.Windows.Forms.TabSizeMode]::Fixed
    $Tabs.ItemSize = New-Object System.Drawing.Size(0, 1)

    $strip = New-Object System.Windows.Forms.FlowLayoutPanel
    $strip.Dock = [System.Windows.Forms.DockStyle]::Bottom
    $strip.Height = 30
    $strip.WrapContents = $false
    $strip.AutoScroll = $false
    $strip.BackColor = $p['Back']
    $strip.Padding = New-Object System.Windows.Forms.Padding(4, 3, 0, 0)
    $strip.Tag = @{ Tabs = $Tabs; Buttons = @{} }
    Update-NtTabStrip -Strip $strip
    $strip
}

# Compact tab buttons (small screens): no brackets around the names.
$script:TabFmt = '[ {0} ]'
function Set-NtTabStripCompact {
    [CmdletBinding()]
    param([bool]$On)
    $script:TabFmt = $(if ($On) { '{0}' } else { '[ {0} ]' })
}

function Update-NtTabStrip {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Windows.Forms.FlowLayoutPanel]$Strip)
    $p = $script:Palette
    $tabs = $Strip.Tag.Tabs
    $map = $Strip.Tag.Buttons
    $selected = $tabs.SelectedTab
    $pages = @($tabs.TabPages)

    # drop buttons of removed pages
    foreach ($key in @($map.Keys)) {
        $alive = $false
        foreach ($pg in $pages) { if ([string]$pg.GetHashCode() -eq $key) { $alive = $true } }
        if (-not $alive) {
            $old = $map[$key]
            $map.Remove($key)
            if ($null -ne $old.Parent) { $old.Parent.Controls.Remove($old) }
            $old.Dispose()
        }
    }

    # with groups (NETWORK, MONITOR ...): every group is a framed box with its name in the frame
    # (like a form's field group) around its tab buttons; the boxes wrap as a whole
    $groups = $Strip.Tag.Groups
    if ($null -eq $Strip.Tag.Boxes) { $Strip.Tag.Boxes = @{} }
    $boxes = $Strip.Tag.Boxes
    $compact = ($script:TabFmt -eq '{0}')
    $boxOrder = 0
    $lastGroup = $null
    $inBox = 0
    $order = 0
    $labelW = 0
    foreach ($pg in $pages) {
        $key = [string]$pg.GetHashCode()
        $gname = ''
        if ($null -ne $groups -and $groups.ContainsKey($key)) { $gname = [string]$groups[$key] }
        $parent = $Strip
        if ($gname -ne '') {
            $bx = $boxes[$gname]
            if ($null -eq $bx) {
                $bx = New-Object System.Windows.Forms.FlowLayoutPanel
                $bx.AutoSize = $true
                $bx.AutoSizeMode = [System.Windows.Forms.AutoSizeMode]::GrowAndShrink
                $bx.WrapContents = $false
                $bx.Tag = @{ Name = $gname; Font = (New-Object System.Drawing.Font($script:FontName, [single]7.5, [System.Drawing.FontStyle]::Bold)) }
                try { $bx.GetType().GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance,NonPublic').SetValue($bx, $true, $null) } catch { }
                $bx.Add_Paint({
                    param($sender, $e)
                    try {
                        $t = $sender.Tag
                        $g = $e.Graphics
                        $th = [int]$sender.Padding.Top
                        $cy = [int]($th / 2)
                        $pen = New-Object System.Drawing.Pen($script:Palette['Line'], 1)
                        try { $g.DrawRectangle($pen, 0, $cy, $sender.Width - 1, $sender.Height - $cy - 1) } finally { $pen.Dispose() }
                        # the group name sits in a gap of the top line
                        $sz = [System.Windows.Forms.TextRenderer]::MeasureText([string]$t.Name, $t.Font)
                        $b = New-Object System.Drawing.SolidBrush($script:Palette['Back'])
                        try { $g.FillRectangle($b, 8, 0, $sz.Width + 4, $th) } finally { $b.Dispose() }
                        [System.Windows.Forms.TextRenderer]::DrawText($g, [string]$t.Name, $t.Font, (New-Object System.Drawing.Point(10, [int](($th - $sz.Height) / 2))), $script:Palette['Text'])
                    } catch { }
                })
                $boxes[$gname] = $bx
                $Strip.Controls.Add($bx)
            }
            # room for the name on top; the buttons inside the frame
            $th = [int]([System.Windows.Forms.TextRenderer]::MeasureText('M', $bx.Tag.Font).Height + 2)
            $padNow = New-Object System.Windows.Forms.Padding(6, $th, 6, 6)
            if ($bx.Padding -ne $padNow) { $bx.Padding = $padNow }
            $bx.Margin = New-Object System.Windows.Forms.Padding(0, 0, $(if ($compact) { 6 } else { 10 }), 4)
            $bx.BackColor = $p['Back']
            if ($gname -ne $lastGroup) {
                if ($Strip.Controls.GetChildIndex($bx) -ne $boxOrder) { $Strip.Controls.SetChildIndex($bx, $boxOrder) }
                $boxOrder++
                $inBox = 0
                $lastGroup = $gname
                $bx.Invalidate()
            }
            $parent = $bx
        }
        $btn = $null
        if ($map.ContainsKey($key)) { $btn = $map[$key] }
        if ($null -eq $btn) {
            $btn = New-Object System.Windows.Forms.Button
            $btn.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
            $btn.FlatAppearance.BorderColor = $p['Line']
            $btn.FlatAppearance.BorderSize = 1
            $btn.FlatAppearance.MouseOverBackColor = $p['Line']
            $btn.UseVisualStyleBackColor = $false
            $btn.AutoSize = $true
            $btn.AutoSizeMode = [System.Windows.Forms.AutoSizeMode]::GrowAndShrink
            $btn.Padding = New-Object System.Windows.Forms.Padding(4, 0, 4, 0)
            $btn.Margin = New-Object System.Windows.Forms.Padding(0, 0, 4, 0)
            $btn.Font = New-Object System.Drawing.Font($script:FontName, [single]9, [System.Drawing.FontStyle]::Bold)
            $btn.Tag = $pg
            $btn.Add_Click({
                param($sender, $e)
                try { $tabs.SelectedTab = $sender.Tag } catch { }
            }.GetNewClosure())
            $map[$key] = $btn
            $parent.Controls.Add($btn)
        } elseif (-not [object]::ReferenceEquals($btn.Parent, $parent)) {
            $btn.Parent.Controls.Remove($btn)
            $parent.Controls.Add($btn)
        }
        $label = ($script:TabFmt -f $pg.Text)
        if ($btn.Text -ne $label) { $btn.Text = $label }
        $isSel = [object]::ReferenceEquals($pg, $selected)
        $bg = $p['Node']; $fg = $p['Sub']
        if ($isSel) { $bg = $p['Text']; $fg = $p['Back'] }
        if ($btn.BackColor.ToArgb() -ne $bg.ToArgb()) { $btn.BackColor = $bg }
        if ($btn.ForeColor.ToArgb() -ne $fg.ToArgb()) { $btn.ForeColor = $fg }
        if ([object]::ReferenceEquals($parent, $Strip)) {
            if ($Strip.Controls.GetChildIndex($btn) -ne $boxOrder) { $Strip.Controls.SetChildIndex($btn, $boxOrder) }
            $boxOrder++
        } else {
            if ($parent.Controls.GetChildIndex($btn) -ne $inBox) { $parent.Controls.SetChildIndex($btn, $inBox) }
            $inBox++
        }
        $order++
    }
}

# Details list with black background, green text, inverse-video selection.
function Enable-NtThemeList {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Windows.Forms.ListView]$List)
    $p = $script:Palette
    $List.OwnerDraw = $true
    $List.Add_DrawColumnHeader({
        param($sender, $e)
        try {
            $b = New-Object System.Drawing.SolidBrush($p['Line'])
            try { $e.Graphics.FillRectangle($b, $e.Bounds) } finally { $b.Dispose() }
            $rect = [System.Drawing.Rectangle]::new(($e.Bounds.X + 4), $e.Bounds.Y, ($e.Bounds.Width - 6), $e.Bounds.Height)
            [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, ([string]$e.Header.Text).ToUpper(), $sender.Font, $rect, $p['Hi'],
                ([System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::Left -bor [System.Windows.Forms.TextFormatFlags]::EndEllipsis))
        } catch { }
    }.GetNewClosure())
    $List.Add_DrawItem({
        param($sender, $e)
        $e.DrawDefault = $false
    })
    $List.Add_DrawSubItem({
        param($sender, $e)
        try {
            $sel = $e.Item.Selected
            $bg = $p['Node']; $fg = $p['Text']
            if ($sel) { $bg = $p['Text']; $fg = $p['Back'] }
            # a colour in the item's Tag colours its first column (severity, status)
            elseif ($e.ColumnIndex -eq 0 -and $e.Item.Tag -is [System.Drawing.Color]) { $fg = $e.Item.Tag }
            $b = New-Object System.Drawing.SolidBrush($bg)
            try { $e.Graphics.FillRectangle($b, $e.Bounds) } finally { $b.Dispose() }
            $rect = [System.Drawing.Rectangle]::new(($e.Bounds.X + 4), $e.Bounds.Y, ($e.Bounds.Width - 6), $e.Bounds.Height)
            # device icon in the first column (ImageKey = icon name, drawn by NtGlyphV1 from Render)
            if ($e.ColumnIndex -eq 0 -and [string]$e.Item.ImageKey -ne '') {
                $gt = 'NtGlyphV1' -as [type]
                if ($null -ne $gt) {
                    $isz = [single][Math]::Max(10, $e.Bounds.Height - 6)
                    $gt::Draw($e.Graphics, [string]$e.Item.ImageKey, [single]($e.Bounds.X + 4), [single]($e.Bounds.Y + ($e.Bounds.Height - $isz) / 2), $isz, $fg)
                    $rect = [System.Drawing.Rectangle]::new([int]($e.Bounds.X + 8 + $isz), $e.Bounds.Y, [int][Math]::Max(1, $e.Bounds.Width - 10 - $isz), $e.Bounds.Height)
                }
            }
            [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, [string]$e.SubItem.Text, $sender.Font, $rect, $fg,
                ([System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::Left -bor [System.Windows.Forms.TextFormatFlags]::EndEllipsis))
        } catch { }
    }.GetNewClosure())
}

# CRT scanlines: a dark 1px line every 3 pixels over the visible clip area.
function Invoke-NtDrawScanlines {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Drawing.Graphics]$Graphics)
    if ($script:ScanAlpha -le 0) { return }
    $clip = $Graphics.VisibleClipBounds
    $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb($script:ScanAlpha, 0, 0, 0), 1)
    try {
        $y = [int][Math]::Floor($clip.Top / 3) * 3 + 2
        $x1 = [single]$clip.Left
        $x2 = [single]$clip.Right
        while ($y -lt $clip.Bottom) {
            $Graphics.DrawLine($pen, $x1, [single]$y, $x2, [single]$y)
            $y += 3
        }
    } finally { $pen.Dispose() }
}

# ---------------------------------------------------------------------------- text boxes that keep their scroll position
# Live updates used to replace the whole text, which threw the reader back to the top (or bottom).
if (-not ('NtScrollV1' -as [type])) {
    Add-NtType -Source @'
using System;
using System.Runtime.InteropServices;
public static class NtScrollV1 {
    [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr h, int msg, IntPtr w, IntPtr l);
    public static int FirstVisibleLine(IntPtr h) { return (int)SendMessage(h, 0x00CE, IntPtr.Zero, IntPtr.Zero); }   // EM_GETFIRSTVISIBLELINE
    public static void ScrollLines(IntPtr h, int lines) { SendMessage(h, 0x00B6, IntPtr.Zero, (IntPtr)lines); }        // EM_LINESCROLL
    public static void Redraw(IntPtr h, bool on) { SendMessage(h, 0x000B, (IntPtr)(on ? 1 : 0), IntPtr.Zero); }         // WM_SETREDRAW
}
'@
}

# $true when the last line is visible (the reader is "following" the end).
function Test-NtTextAtBottom {
    param([System.Windows.Forms.TextBoxBase]$Box)
    try {
        if (-not $Box.IsHandleCreated -or $Box.TextLength -eq 0) { return $true }
        $first = [NtScrollV1]::FirstVisibleLine($Box.Handle)
        $total = $Box.GetLineFromCharIndex($Box.TextLength) + 1
        $visible = [Math]::Max(1, [int]($Box.ClientSize.Height / [Math]::Max(1, $Box.Font.GetHeight())))
        return (($first + $visible) -ge ($total - 1))
    } catch { $true }
}

# Replaces the text but keeps the reader where they were (unless $Follow and they were at the end).
function Set-NtTextKeepScroll {
    param([System.Windows.Forms.TextBoxBase]$Box, [string]$Text, [bool]$Follow = $false)
    if ($Box.Text -eq $Text) { return }
    if (-not $Box.IsHandleCreated) { $Box.Text = $Text; return }
    $atEnd = Test-NtTextAtBottom $Box
    $first = [NtScrollV1]::FirstVisibleLine($Box.Handle)
    [NtScrollV1]::Redraw($Box.Handle, $false)
    try {
        $Box.Text = $Text
        if ($Follow -and $atEnd) {
            $Box.SelectionStart = $Box.TextLength
            $Box.ScrollToCaret()
        } else {
            $Box.SelectionStart = 0
            $Box.SelectionLength = 0
            $now = [NtScrollV1]::FirstVisibleLine($Box.Handle)
            if ($first -ne $now) { [NtScrollV1]::ScrollLines($Box.Handle, $first - $now) }
        }
    } finally { [NtScrollV1]::Redraw($Box.Handle, $true); $Box.Invalidate() }
}

# Appends a line; scrolls along only when the reader is at the end.
function Add-NtTextKeepScroll {
    param([System.Windows.Forms.TextBoxBase]$Box, [string]$Line)
    if (-not $Box.IsHandleCreated -or (Test-NtTextAtBottom $Box)) { $Box.AppendText($Line); return }
    $first = [NtScrollV1]::FirstVisibleLine($Box.Handle)
    $selS = $Box.SelectionStart; $selL = $Box.SelectionLength
    [NtScrollV1]::Redraw($Box.Handle, $false)
    try {
        $Box.AppendText($Line)
        $Box.Select($selS, $selL)
        $now = [NtScrollV1]::FirstVisibleLine($Box.Handle)
        if ($first -ne $now) { [NtScrollV1]::ScrollLines($Box.Handle, $first - $now) }
    } finally { [NtScrollV1]::Redraw($Box.Handle, $true); $Box.Invalidate() }
}

Export-ModuleMember -Function Test-NtTextAtBottom, Set-NtTextKeepScroll, Add-NtTextKeepScroll, Get-NtThemeName, Get-NtThemeNames, Invoke-NtDrawCheckGlyph, Get-NtPalette, Get-NtFontName, New-NtThemeFont, Set-NtThemeControl, Enable-NtThemeTabs, Update-NtTabStrip, Set-NtTabStripCompact, Set-NtThemeLive, Update-NtThemeColors, Enable-NtThemeCombo,
    Enable-NtThemeList, Invoke-NtDrawScanlines
