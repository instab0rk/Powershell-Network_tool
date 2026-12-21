# Building blocks for the window: side panel sections, buttons, drop-downs, dialogs.
# Sizes are given for 100 % screen scaling and multiplied with the real one.

$script:Tip = $null

function Get-WmPx { param([double]$N) [int][Math]::Round($N * $global:WmApp.Scale) }

function Set-WmTip {
    param($Control, [string]$Text)
    if ($null -eq $script:Tip) { $script:Tip = New-Object System.Windows.Forms.ToolTip; $script:Tip.AutoPopDelay = 15000 }
    $script:Tip.SetToolTip($Control, $Text)
}

function New-WmLabel {
    param([string]$Text, [string]$Role = '', [double]$Size = 9, [bool]$Bold = $false)
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $Text; $l.Name = $Role; $l.AutoSize = $true; $l.UseMnemonic = $false
    $l.Font = Get-WmFont $Size $Bold
    $l.Margin = New-Object System.Windows.Forms.Padding(0, (Get-WmPx 3), 0, (Get-WmPx 3))
    $l
}

# Text with fixed line breaks (tables): as high as it has lines, never wrapped or cut off.
function Set-WmBlock {
    param($Label, [string]$Text)
    if ($Label.Text -eq $Text -and -not $Label.AutoSize) { return }
    $n = ($Text.TrimEnd() -split "`n").Count
    $Label.AutoSize = $false; $Label.MaximumSize = New-Object System.Drawing.Size 0, 0
    $Label.Size = New-Object System.Drawing.Size (Get-WmPx 276), ([int][Math]::Ceiling($Label.Font.GetHeight(96 * $global:WmApp.Scale) * $n) + (Get-WmPx 8))
    $Label.Text = $Text
}

function New-WmButton {
    param([string]$Text, [scriptblock]$OnClick, [int]$Width = 0, [string]$Tip = '')
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $Text; $b.UseMnemonic = $false
    $b.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $b.Font = Get-WmFont 9
    $b.Height = Get-WmPx 27
    if ($Width -gt 0) { $b.Width = Get-WmPx $Width } else { $b.Width = [System.Windows.Forms.TextRenderer]::MeasureText($Text, $b.Font).Width + (Get-WmPx 16) }
    $b.Margin = New-Object System.Windows.Forms.Padding(0, (Get-WmPx 2), (Get-WmPx 5), (Get-WmPx 3))
    $b.TabStop = $false
    $b.Tag = @{ Click = $OnClick; Name = $Text }
    $b.Add_Click({ param($s, $e) try { & $s.Tag.Click } catch { Write-WmError $s.Tag.Name $_ } })
    if ($Tip -ne '') { Set-WmTip $b $Tip }
    $b
}

function Set-WmButtonOn { param($Button, [bool]$On) $n = $(if ($On) { 'on' } else { '' }); if ($Button.Name -ne $n) { $Button.Name = $n; Set-WmControlTheme $Button } }

function New-WmMenu {
    $m = New-Object System.Windows.Forms.ContextMenuStrip
    $m.Renderer = Get-WmMenuRenderer
    $m.Font = Get-WmFont 9
    $m.ShowImageMargin = $false; $m.ShowCheckMargin = $true
    $m
}

function Add-WmMenuItem {
    param($Menu, [string]$Text, [scriptblock]$OnClick, [bool]$Checked = $false, [bool]$Enabled = $true, $Value = $null)
    $i = New-Object System.Windows.Forms.ToolStripMenuItem
    $i.Text = $Text.Replace('&', '&&'); $i.ForeColor = Get-WmColor $(if ($Enabled) { 'Text' } else { 'Sub' })
    $i.Checked = $Checked; $i.Enabled = $Enabled
    $i.Tag = @{ Click = $OnClick; Value = $Value }
    $i.Add_Click({ param($s, $e) try { & $s.Tag.Click $s.Tag.Value } catch { Write-WmError $s.Text $_ } })
    [void]$Menu.Items.Add($i)
}

# A drop-down in the theme's colours. $Items: scriptblock giving @{ Text; Value } entries, read
# each time it opens. $Get gives the current value, $Set takes the chosen one.
function New-WmDrop {
    param([scriptblock]$Items, [scriptblock]$Get, [scriptblock]$Set, [int]$Width = 262, [string]$Tip = '')
    $b = New-WmButton 'x' { } $Width $Tip
    $b.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $b.AutoEllipsis = $true
    $b.Tag = @{ Items = $Items; Get = $Get; Set = $Set; Name = 'drop-down'; Click = $null; Self = $b }
    $b.Tag.Click = { }
    $b.Add_Click({
        param($s, $e)
        try {
            $m = New-WmMenu
            $cur = & $s.Tag.Get
            foreach ($i in @(& $s.Tag.Items)) {
                Add-WmMenuItem $m $i.Text { param($v) & $v.Drop.Tag.Set $v.Value; Update-WmDrop $v.Drop } ($i.Value -eq $cur) $true @{ Drop = $s; Value = $i.Value }
            }
            $m.MinimumSize = New-Object System.Drawing.Size $s.Width, 0
            $m.Show($s, 0, $s.Height)
        } catch { Write-WmError 'drop-down' $_ }
    })
    $b.Add_Paint({
        param($s, $e)
        try {
            $q = [single](Get-WmPx 4); $x = [single]($s.Width - (Get-WmPx 16)); $y = [single]($s.Height / 2 - $q / 2)
            $br = New-Object System.Drawing.SolidBrush $s.ForeColor
            $e.Graphics.FillPolygon($br, [System.Drawing.PointF[]]@((New-Object System.Drawing.PointF $x, $y), (New-Object System.Drawing.PointF ($x + 2 * $q), $y), (New-Object System.Drawing.PointF ($x + $q), ($y + $q))))
            $br.Dispose()
        } catch { }
    })
    $b
}

function Update-WmDrop {
    param($Drop)
    $cur = & $Drop.Tag.Get
    $t = [string]$cur
    foreach ($i in @(& $Drop.Tag.Items)) { if ($i.Value -eq $cur) { $t = $i.Text; break } }
    $max = $Drop.Width - (Get-WmPx 30)
    $full = $t
    while ($t.Length -gt 4 -and [System.Windows.Forms.TextRenderer]::MeasureText($t, $Drop.Font).Width -gt $max) { $t = $t.Substring(0, $t.Length - 3) + '..' }
    if ($Drop.Text -ne $t) { $Drop.Text = $t }
    if ($t -ne $full) { Set-WmTip $Drop $full }
}

# On/off switch drawn as [x] text.
function New-WmCheck {
    param([string]$Text, [scriptblock]$Get, [scriptblock]$Set, [string]$Tip = '')
    $l = New-WmLabel ('[ ] ' + $Text)
    $l.Cursor = [System.Windows.Forms.Cursors]::Hand
    $l.Tag = @{ Text = $Text; Get = $Get; Set = $Set }
    $l.Margin = New-Object System.Windows.Forms.Padding(0, (Get-WmPx 3), (Get-WmPx 12), (Get-WmPx 3))
    $l.Add_Click({ param($s, $e) try { & $s.Tag.Set (-not (& $s.Tag.Get)); Update-WmCheck $s } catch { Write-WmError $s.Tag.Text $_ } })
    if ($Tip -ne '') { Set-WmTip $l $Tip }
    Update-WmCheck $l
    $l
}
function Update-WmCheck { param($Check) $Check.Text = $(if (& $Check.Tag.Get) { '[x] ' } else { '[ ] ' }) + $Check.Tag.Text }

# A number with - and + buttons.
function New-WmStepper {
    param([string]$Text, [scriptblock]$Get, [scriptblock]$Set, [double]$Step, [double]$Min, [double]$Max, [string]$Unit = '', [int]$LabelWidth = 150, [string]$Tip = '')
    $f = New-WmRow
    $t = New-WmLabel $Text 'sub'; $t.AutoSize = $false; $t.Width = Get-WmPx $LabelWidth; $t.Height = Get-WmPx 20
    $t.Margin = New-Object System.Windows.Forms.Padding(0, (Get-WmPx 7), 0, 0)
    $v = New-WmLabel '' 'hi'; $v.AutoSize = $false; $v.Width = Get-WmPx 62; $v.Height = Get-WmPx 20; $v.TextAlign = [System.Drawing.ContentAlignment]::TopCenter
    $v.Margin = New-Object System.Windows.Forms.Padding(0, (Get-WmPx 7), 0, 0)
    $st = @{ Get = $Get; Set = $Set; Step = $Step; Min = $Min; Max = $Max; Unit = $Unit; Value = $v }
    $minus = New-WmButton '-' { } 24 $Tip; $plus = New-WmButton '+' { } 24 $Tip
    $minus.Margin = New-Object System.Windows.Forms.Padding(0, (Get-WmPx 2), 0, (Get-WmPx 2)); $plus.Margin = $minus.Margin
    foreach ($q in @(@($minus, -1), @($plus, 1))) {
        $q[0].Tag = @{ Name = $Text; Click = { }; S = $st; Dir = $q[1] }
        $q[0].Add_Click({ param($s, $e) try { $x = $s.Tag.S; $n = [Math]::Max($x.Min, [Math]::Min($x.Max, [double](& $x.Get) + $s.Tag.Dir * $x.Step)); & $x.Set $n; Update-WmStepper $x } catch { Write-WmError $s.Tag.Name $_ } })
    }
    if ($Tip -ne '') { Set-WmTip $t $Tip }
    $f.Controls.AddRange(@($t, $minus, $v, $plus))
    $f.Tag = $st
    Update-WmStepper $st
    $f
}
function Update-WmStepper { param($State) $State.Value.Text = ('{0} {1}' -f (& $State.Get), $State.Unit).Trim() }

function New-WmRow {
    param([object[]]$Controls = @())
    $f = New-Object System.Windows.Forms.FlowLayoutPanel
    $f.AutoSize = $true; $f.WrapContents = $true
    $f.MaximumSize = New-Object System.Drawing.Size (Get-WmPx 282), 0
    $f.Margin = New-Object System.Windows.Forms.Padding(0)
    foreach ($c in $Controls) { $f.Controls.Add($c) }
    $f
}

# The scrolling column on the left of the map.
function New-WmSide {
    $s = New-Object System.Windows.Forms.FlowLayoutPanel
    $s.FlowDirection = [System.Windows.Forms.FlowDirection]::TopDown
    $s.WrapContents = $false; $s.AutoScroll = $true
    $s.Dock = [System.Windows.Forms.DockStyle]::Fill
    $s.Padding = New-Object System.Windows.Forms.Padding((Get-WmPx 12), (Get-WmPx 4), 0, (Get-WmPx 8))
    $s
}

function Add-WmSection {
    param($Side, [string]$Title, [object[]]$Controls)
    $h = New-WmLabel $Title 'hi' 9 $true
    $h.Margin = New-Object System.Windows.Forms.Padding(0, (Get-WmPx 9), 0, 0)
    $l = New-Object System.Windows.Forms.Panel
    $l.Name = 'line'; $l.Height = 1; $l.Width = Get-WmPx 270
    $l.Margin = New-Object System.Windows.Forms.Padding(0, (Get-WmPx 2), 0, (Get-WmPx 4))
    $Side.Controls.Add($h); $Side.Controls.Add($l)
    foreach ($c in $Controls) { $Side.Controls.Add($c) }
}

# ---------------------------------------------------------------- dialogs
function New-WmDialog {
    param([string]$Title, [int]$Width = 440)
    $f = New-Object System.Windows.Forms.Form
    $f.Text = $Title; $f.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $f.MaximizeBox = $false; $f.MinimizeBox = $false; $f.ShowInTaskbar = $false
    $f.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterParent
    $f.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::None
    $f.KeyPreview = $true
    $f.Tag = @{ Panel = $null; Result = $null; Width = $Width }
    $p = New-Object System.Windows.Forms.FlowLayoutPanel
    $p.FlowDirection = [System.Windows.Forms.FlowDirection]::TopDown; $p.WrapContents = $false; $p.AutoSize = $true
    $p.Location = New-Object System.Drawing.Point (Get-WmPx 16), (Get-WmPx 12)
    $f.Controls.Add($p); $f.Tag.Panel = $p
    $f.Add_KeyDown({ param($s, $e) if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Escape) { $s.Close() } })
    $f
}

function Show-WmDialog {
    param($Dialog)
    $p = $Dialog.Tag.Panel
    Set-WmControlTheme $Dialog
    $sz = $p.GetPreferredSize((New-Object System.Drawing.Size (Get-WmPx $Dialog.Tag.Width), 0))
    $Dialog.ClientSize = New-Object System.Drawing.Size ([Math]::Max((Get-WmPx $Dialog.Tag.Width), $sz.Width + (Get-WmPx 32))), ($sz.Height + (Get-WmPx 24))
    $Dialog.Add_HandleCreated({ param($s, $e) [WifiMap.Win]::TitleBar($s.Handle, (Test-WmDarkTheme)) })
    $Dialog.Icon = $global:WmApp.Form.Icon
    [void]$Dialog.ShowDialog($global:WmApp.Form)
    $r = $Dialog.Tag.Result
    $Dialog.Dispose()
    $r
}

# Asks for one or more values. $Fields: @{ Key; Label; Value }. Returns a hashtable or $null.
function Read-WmInput {
    param([string]$Title, [string]$Text, [object[]]$Fields, [string]$Ok = 'OK')
    $f = New-WmDialog $Title
    $p = $f.Tag.Panel
    if ($Text -ne '') { $l = New-WmLabel $Text; $l.MaximumSize = New-Object System.Drawing.Size (Get-WmPx 410), 0; $p.Controls.Add($l) }
    $f.Tag.Boxes = @{}
    foreach ($q in $Fields) {
        $p.Controls.Add((New-WmLabel $q.Label 'sub'))
        $t = New-Object System.Windows.Forms.TextBox
        $t.Font = Get-WmFont 10; $t.Width = Get-WmPx 400; $t.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
        $t.Text = [string]$q.Value
        $p.Controls.Add($t); $f.Tag.Boxes[$q.Key] = $t
    }
    $script:Dlg = $f
    $okb = New-WmButton $Ok { $h = @{}; foreach ($k in $script:Dlg.Tag.Boxes.Keys) { $h[$k] = $script:Dlg.Tag.Boxes[$k].Text.Trim() }; $script:Dlg.Tag.Result = $h; $script:Dlg.Close() } 110
    $no = New-WmButton 'Cancel' { $script:Dlg.Close() } 110
    $r = New-WmRow @($okb, $no); $r.Margin = New-Object System.Windows.Forms.Padding(0, (Get-WmPx 10), 0, 0)
    $p.Controls.Add($r)
    $f.AcceptButton = $okb
    Show-WmDialog $f
}

# A message with buttons; returns the text of the pressed one ('' if closed).
function Show-WmMessage {
    param([string]$Title, [string]$Text, [string[]]$Buttons = @('OK'))
    $f = New-WmDialog $Title
    $l = New-WmLabel $Text; $l.MaximumSize = New-Object System.Drawing.Size (Get-WmPx 520), 0
    $f.Tag.Panel.Controls.Add($l); $f.Tag.Result = ''
    $script:Dlg = $f
    $row = New-WmRow; $row.MaximumSize = New-Object System.Drawing.Size (Get-WmPx 520), 0; $row.Margin = New-Object System.Windows.Forms.Padding(0, (Get-WmPx 10), 0, 0)
    foreach ($t in $Buttons) {
        $b = New-WmButton $t { }
        $b.Tag = @{ Click = { }; Name = $t }
        $b.Add_Click({ param($s, $e) $script:Dlg.Tag.Result = $s.Tag.Name; $script:Dlg.Close() })
        $row.Controls.Add($b)
        if ($t -eq $Buttons[0]) { $f.AcceptButton = $b }
    }
    $f.Tag.Panel.Controls.Add($row)
    Show-WmDialog $f
}

# "3,5" and "3.5" both work.
function ConvertTo-WmNumber {
    param([string]$Text)
    $v = 0.0
    $t = ($Text -replace '[^\d,.\-]', '').Replace(',', '.')
    if ([double]::TryParse($t, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$v)) { return $v }
    $null
}

Export-ModuleMember -Function *-Wm*
