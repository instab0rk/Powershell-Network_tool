# Colour themes: the eleven palettes from Network tool. Themes switch live, no restart.

# Scan = darkness of the CRT scanlines (0 = none, for the flat / light themes).
$script:Themes = @{
    amber     = @{ Back = '#0c0700'; Node = '#1a1000'; Text = '#ffb000'; Sub = '#c27f00'; Line = '#7a4f00'; Inet = '#ffe2a6'; Gw = '#ff6a1a'; Pc = '#fff0b8'; Ok = '#ffc23d'; Unk = '#5e3d00'; Bad = '#ff3b30'; Hi = '#fff4d8'; Input = '#3d2700'; Scan = 46 }
    green     = @{ Back = '#020b05'; Node = '#04160a'; Text = '#35ff6b'; Sub = '#1da34b'; Line = '#127a35'; Inet = '#b8ffcf'; Gw = '#ffb000'; Pc = '#3df2ff'; Ok = '#35ff6b'; Unk = '#14602b'; Bad = '#ff3b30'; Hi = '#d8ffe4'; Input = '#0b3d1a'; Scan = 46 }
    blue      = @{ Back = '#01060d'; Node = '#04101f'; Text = '#5cc8ff'; Sub = '#2f86b8'; Line = '#1a4f73'; Inet = '#cdeeff'; Gw = '#ffb000'; Pc = '#c4a7ff'; Ok = '#5cc8ff'; Unk = '#164061'; Bad = '#ff4d4d'; Hi = '#e6f6ff'; Input = '#0b2a3d'; Scan = 46 }
    white     = @{ Back = '#0a0a0a'; Node = '#161616'; Text = '#e8e8e8'; Sub = '#9a9a9a'; Line = '#555555'; Inet = '#ffffff'; Gw = '#ffb000'; Pc = '#6fd3ff'; Ok = '#e8e8e8'; Unk = '#3a3a3a'; Bad = '#ff4d4d'; Hi = '#ffffff'; Input = '#2c2c2c'; Scan = 46 }
    red       = @{ Back = '#0d0202'; Node = '#1a0505'; Text = '#ff4a3d'; Sub = '#b8322a'; Line = '#6e1d18'; Inet = '#ffc9c4'; Gw = '#ffb000'; Pc = '#ff9a8f'; Ok = '#ff6a5e'; Unk = '#4d1410'; Bad = '#ffe14d'; Hi = '#ffe3e0'; Input = '#3d0d0a'; Scan = 46 }
    cyan      = @{ Back = '#010b0c'; Node = '#03181a'; Text = '#33fff0'; Sub = '#1fa8a0'; Line = '#11706b'; Inet = '#c9fffb'; Gw = '#ffb000'; Pc = '#ff7ae0'; Ok = '#33fff0'; Unk = '#0f4f4b'; Bad = '#ff4d4d'; Hi = '#e0fffd'; Input = '#0a3a37'; Scan = 46 }
    synthwave = @{ Back = '#0d0618'; Node = '#1a0d2e'; Text = '#ff6ad5'; Sub = '#b07ad9'; Line = '#5a2d82'; Inet = '#ffd1f2'; Gw = '#ffd319'; Pc = '#3df2ff'; Ok = '#72f1b8'; Unk = '#3b1d5c'; Bad = '#ff3b5c'; Hi = '#fff0fb'; Input = '#2e1650'; Scan = 30 }
    solarized = @{ Back = '#002b36'; Node = '#073642'; Text = '#93a1a1'; Sub = '#839496'; Line = '#2a5a66'; Inet = '#fdf6e3'; Gw = '#b58900'; Pc = '#268bd2'; Ok = '#859900'; Unk = '#34545e'; Bad = '#dc322f'; Hi = '#eee8d5'; Input = '#0b4452'; Scan = 0 }
    nord      = @{ Back = '#2e3440'; Node = '#3b4252'; Text = '#d8dee9'; Sub = '#9aa5b8'; Line = '#4c566a'; Inet = '#eceff4'; Gw = '#ebcb8b'; Pc = '#88c0d0'; Ok = '#a3be8c'; Unk = '#4c566a'; Bad = '#bf616a'; Hi = '#eceff4'; Input = '#434c5e'; Scan = 0 }
    dracula   = @{ Back = '#1e1f29'; Node = '#282a36'; Text = '#f8f8f2'; Sub = '#9aa0c8'; Line = '#44475a'; Inet = '#ffffff'; Gw = '#ffb86c'; Pc = '#8be9fd'; Ok = '#50fa7b'; Unk = '#3a3d4e'; Bad = '#ff5555'; Hi = '#ffffff'; Input = '#383a4a'; Scan = 0 }
    paper     = @{ Back = '#f4f1ea'; Node = '#ffffff'; Text = '#1d2a38'; Sub = '#5b6b7a'; Line = '#c9c2b4'; Inet = '#000000'; Gw = '#b35c00'; Pc = '#0063b1'; Ok = '#1d7a3a'; Unk = '#d9d3c6'; Bad = '#c62828'; Hi = '#000000'; Input = '#ffffff'; Scan = 0 }
}
$script:Order = @('amber', 'green', 'blue', 'cyan', 'red', 'white', 'synthwave', 'solarized', 'nord', 'dracula', 'paper')
$script:Name = 'amber'
$script:Pal = @{}
$script:Fonts = @{}
$script:Family = $null
$script:ScanBrush = $null
$script:Menu = $null

function Get-WmThemeNames { $script:Order }
function Get-WmThemeName { $script:Name }
function Test-WmDarkTheme { $script:Name -ne 'paper' }
function Get-WmColor { param([string]$Key) $script:Pal[$Key] }

function Set-WmTheme {
    param([string]$Name)
    if (-not $script:Themes.ContainsKey($Name)) { $Name = 'amber' }
    $script:Name = $Name
    foreach ($k in $script:Themes[$Name].Keys) { if ($k -ne 'Scan') { $script:Pal[$k] = [System.Drawing.ColorTranslator]::FromHtml($script:Themes[$Name][$k]) } }
    $script:ScanBrush = $null
    $a = [int]$script:Themes[$Name].Scan
    if ($a -gt 0) {
        $b = New-Object System.Drawing.Bitmap 1, 3
        $b.SetPixel(0, 0, [System.Drawing.Color]::FromArgb($a, 0, 0, 0))
        $script:ScanBrush = New-Object System.Drawing.TextureBrush $b
    }
    $mc = New-Object WifiMap.MenuColors
    $mc.Back = $script:Pal.Node; $mc.Line = $script:Pal.Line; $mc.Hover = $script:Pal.Input
    $script:Menu = New-Object System.Windows.Forms.ToolStripProfessionalRenderer $mc
    $script:Menu.RoundedEdges = $false
    # arrows and ticks in menus follow the theme as well
    $script:Menu.add_RenderArrow({ param($s, $e) $e.ArrowColor = Get-WmColor 'Text' })
}

function Get-WmMenuRenderer { $script:Menu }

function Get-WmFont {
    param([double]$Size = 9.5, [bool]$Bold = $false)
    if ($null -eq $script:Family) {
        $script:Family = 'Courier New'
        foreach ($f in 'Cascadia Mono', 'Consolas', 'DejaVu Sans Mono', 'Liberation Mono') {
            $t = New-Object System.Drawing.Font $f, 9
            $ok = $t.Name -eq $f; $t.Dispose()
            if ($ok) { $script:Family = $f; break }
        }
    }
    $k = '{0}|{1}' -f $Size, $Bold
    if (-not $script:Fonts.ContainsKey($k)) {
        $st = $(if ($Bold) { [System.Drawing.FontStyle]::Bold } else { [System.Drawing.FontStyle]::Regular })
        $script:Fonts[$k] = New-Object System.Drawing.Font($script:Family, [single]$Size, $st, [System.Drawing.GraphicsUnit]::Point)
    }
    $script:Fonts[$k]
}

function Add-WmScanlines { param($Graphics, $Rect) if ($null -ne $script:ScanBrush) { $Graphics.FillRectangle($script:ScanBrush, $Rect) } }

# Colours a control and everything in it. The role is kept in the control's Name.
function Set-WmControlTheme {
    param([System.Windows.Forms.Control]$Control)
    $c = $Control; $p = $script:Pal
    $role = [string]$c.Name
    if ($c -is [System.Windows.Forms.DataGridView]) {
        $c.BackgroundColor = $p.Back; $c.GridColor = $p.Line
        $c.DefaultCellStyle.BackColor = $p.Back; $c.DefaultCellStyle.ForeColor = $p.Text
        $c.DefaultCellStyle.SelectionBackColor = $p.Input; $c.DefaultCellStyle.SelectionForeColor = $p.Hi
        $c.ColumnHeadersDefaultCellStyle.BackColor = $p.Node; $c.ColumnHeadersDefaultCellStyle.ForeColor = $p.Sub
        $c.ColumnHeadersDefaultCellStyle.SelectionBackColor = $p.Node; $c.ColumnHeadersDefaultCellStyle.SelectionForeColor = $p.Sub
    } elseif ($c -is [System.Windows.Forms.Button]) {
        $on = $role -eq 'on'
        $c.BackColor = $(if ($on) { $p.Text } else { $p.Node })
        $c.ForeColor = $(if ($on) { $p.Back } else { $p.Text })
        $c.FlatAppearance.BorderColor = $(if ($on) { $p.Text } else { $p.Line })
        $c.FlatAppearance.MouseOverBackColor = $(if ($on) { $p.Text } else { $p.Input })
        $c.FlatAppearance.MouseDownBackColor = $p.Unk
    } elseif ($c -is [System.Windows.Forms.TextBoxBase] -and $role -ne 'term') {
        $c.BackColor = $p.Input; $c.ForeColor = $p.Hi
    } else {
        $c.BackColor = $(switch ($role) { 'line' { $p.Line } 'node' { $p.Node } 'tabon' { $p.Text } default { $p.Back } })
        $c.ForeColor = $(switch ($role) { 'sub' { $p.Sub } 'hi' { $p.Hi } 'tabon' { $p.Back } 'tab' { $p.Sub } 'faint' { $p.Line } default { $p.Text } })
    }
    if ($c.IsHandleCreated -and ($c -is [System.Windows.Forms.TextBoxBase] -or $c -is [System.Windows.Forms.DataGridView] -or $c -is [System.Windows.Forms.ScrollableControl])) { [WifiMap.Win]::Scrollbars($c.Handle, (Test-WmDarkTheme)) }
    foreach ($k in $c.Controls) { Set-WmControlTheme $k }
    $c.Invalidate()
}

Export-ModuleMember -Function *-Wm*
