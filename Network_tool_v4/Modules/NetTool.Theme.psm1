# NetTool.Theme
# One place for the retro look: green-phosphor palette, monospace font, flat square controls,
# owner-drawn tabs and lists, CRT scanlines. ASCII only.

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

function ConvertFrom-NtThemeHex {
    param([string]$Hex)
    [System.Drawing.ColorTranslator]::FromHtml($Hex)
}

$script:Palette = @{
    Back = (ConvertFrom-NtThemeHex '#020b05')
    Node = (ConvertFrom-NtThemeHex '#04160a')
    Text = (ConvertFrom-NtThemeHex '#35ff6b')
    Sub  = (ConvertFrom-NtThemeHex '#1da34b')
    Line = (ConvertFrom-NtThemeHex '#127a35')
    Inet = (ConvertFrom-NtThemeHex '#b8ffcf')
    Gw   = (ConvertFrom-NtThemeHex '#ffb000')
    Pc   = (ConvertFrom-NtThemeHex '#3df2ff')
    Ok   = (ConvertFrom-NtThemeHex '#35ff6b')
    Unk  = (ConvertFrom-NtThemeHex '#14602b')
    Bad  = (ConvertFrom-NtThemeHex '#ff3b30')
    Hi   = (ConvertFrom-NtThemeHex '#d8ffe4')
}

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

# Paints a dark-green box with a bright check over the standard check box glyph.
$script:CheckFill = ConvertFrom-NtThemeHex '#0b3d1a'
function Invoke-NtDrawCheckGlyph {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Windows.Forms.CheckBox]$Box, [Parameter(Mandatory)][System.Drawing.Graphics]$Graphics)
    $p = $script:Palette
    $size = 13
    $y = [int](($Box.ClientSize.Height - $size) / 2)
    $bg = $p['Node']
    if ($null -ne $Box.Parent) { $bg = $Box.Parent.BackColor }
    $g = $Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $bBg = New-Object System.Drawing.SolidBrush($bg)
    $bFill = New-Object System.Drawing.SolidBrush($script:CheckFill)
    $border = New-Object System.Drawing.Pen($p['Text'], 1)
    $tick = New-Object System.Drawing.Pen($p['Text'], 2.2)
    $tick.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
    $tick.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
    $tick.LineJoin = [System.Drawing.Drawing2D.LineJoin]::Round
    try {
        $g.FillRectangle($bBg, 0, ($y - 2), ($size + 3), ($size + 4))
        $g.FillRectangle($bFill, 1, $y, ($size - 1), ($size - 1))
        $g.DrawRectangle($border, 1, $y, ($size - 1), ($size - 1))
        if ($Box.Checked) {
            $pts = [System.Drawing.PointF[]]@(
                [System.Drawing.PointF]::new(3.5, ($y + 6.5)),
                [System.Drawing.PointF]::new(6.0, ($y + 9.5)),
                [System.Drawing.PointF]::new(11.0, ($y + 3.0))
            )
            $g.DrawLines($tick, $pts)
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
            $Strip.Controls.Remove($old)
            $old.Dispose()
        }
    }

    $order = 0
    foreach ($pg in $pages) {
        $key = [string]$pg.GetHashCode()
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
            $Strip.Controls.Add($btn)
        }
        $label = ('[ {0} ]' -f $pg.Text)
        if ($btn.Text -ne $label) { $btn.Text = $label }
        $isSel = [object]::ReferenceEquals($pg, $selected)
        $bg = $p['Node']; $fg = $p['Sub']
        if ($isSel) { $bg = $p['Text']; $fg = $p['Back'] }
        if ($btn.BackColor.ToArgb() -ne $bg.ToArgb()) { $btn.BackColor = $bg }
        if ($btn.ForeColor.ToArgb() -ne $fg.ToArgb()) { $btn.ForeColor = $fg }
        if ($Strip.Controls.GetChildIndex($btn) -ne $order) { $Strip.Controls.SetChildIndex($btn, $order) }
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
            $b = New-Object System.Drawing.SolidBrush($bg)
            try { $e.Graphics.FillRectangle($b, $e.Bounds) } finally { $b.Dispose() }
            $rect = [System.Drawing.Rectangle]::new(($e.Bounds.X + 4), $e.Bounds.Y, ($e.Bounds.Width - 6), $e.Bounds.Height)
            [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, [string]$e.SubItem.Text, $sender.Font, $rect, $fg,
                ([System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::Left -bor [System.Windows.Forms.TextFormatFlags]::EndEllipsis))
        } catch { }
    }.GetNewClosure())
}

# CRT scanlines: a dark 1px line every 3 pixels over the visible clip area.
function Invoke-NtDrawScanlines {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Drawing.Graphics]$Graphics)
    $clip = $Graphics.VisibleClipBounds
    $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(46, 0, 0, 0), 1)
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

Export-ModuleMember -Function Invoke-NtDrawCheckGlyph, Get-NtPalette, Get-NtFontName, New-NtThemeFont, Set-NtThemeControl, Enable-NtThemeTabs, Update-NtTabStrip,
    Enable-NtThemeList, Invoke-NtDrawScanlines
