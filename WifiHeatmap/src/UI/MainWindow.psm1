# The main window: tab strip, status line, timer, project menu, shortcuts.

$script:W = @{ Tabs = @{}; Pages = @{}; PrevPage = 'survey'; LastSave = [datetime]::UtcNow; Bounds = $null }
$script:TabList = @(@('survey', 'SURVEY'), @('plan', 'PLANNER'), @('networks', 'NETWORKS'), @('terminal', 'TERMINAL'), @('settings', 'SETTINGS'))

function New-WmMainWindow {
    $app = $global:WmApp
    $f = New-Object WifiMap.AppForm
    $f.Text = 'WiFi Heatmap'; $f.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::None
    $f.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $area = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $f.Size = New-Object System.Drawing.Size ([Math]::Min($area.Width, (Get-WmPx 1280))), ([Math]::Min($area.Height, (Get-WmPx 860)))
    $f.MinimumSize = New-Object System.Drawing.Size (Get-WmPx 820), (Get-WmPx 520)
    $app.Form = $f

    # top: tabs left, project and Wi-Fi state right
    $top = New-Object System.Windows.Forms.Panel
    $top.Dock = [System.Windows.Forms.DockStyle]::Top; $top.Height = Get-WmPx 36
    $strip = New-Object System.Windows.Forms.FlowLayoutPanel
    $strip.Dock = [System.Windows.Forms.DockStyle]::Fill; $strip.WrapContents = $false
    $strip.Padding = New-Object System.Windows.Forms.Padding((Get-WmPx 8), (Get-WmPx 6), 0, 0)
    $i = 1
    foreach ($t in $script:TabList) {
        $l = New-WmLabel ('{0} {1}' -f $i, $t[1]) 'tab' 9.5 $true
        $l.Padding = New-Object System.Windows.Forms.Padding((Get-WmPx 9), (Get-WmPx 4), (Get-WmPx 9), (Get-WmPx 4)); $l.Margin = New-Object System.Windows.Forms.Padding(0, 0, (Get-WmPx 3), 0)
        $l.Cursor = [System.Windows.Forms.Cursors]::Hand; $l.Tag = $t[0]
        $l.Add_Click({ param($s, $e) try { Show-WmPage $s.Tag } catch { Write-WmError 'Tab' $_ } })
        $strip.Controls.Add($l); $script:W.Tabs[$t[0]] = $l; $i++
    }
    $right = New-Object System.Windows.Forms.FlowLayoutPanel
    $right.Dock = [System.Windows.Forms.DockStyle]::Right; $right.AutoSize = $true; $right.WrapContents = $false
    $right.Padding = New-Object System.Windows.Forms.Padding(0, (Get-WmPx 3), (Get-WmPx 6), 0)
    $script:W.Wifi = New-WmLabel '' '' 9; $script:W.Wifi.Margin = New-Object System.Windows.Forms.Padding(0, (Get-WmPx 7), (Get-WmPx 14), 0)
    $script:W.Wifi.Cursor = [System.Windows.Forms.Cursors]::Hand
    $script:W.Wifi.Add_Click({ try { Show-WmWifiHelp } catch { Write-WmError 'Wi-Fi help' $_ } })
    $script:W.Proj = New-WmButton 'PROJECT' { Show-WmProjectMenu } 200
    $right.Controls.AddRange(@($script:W.Wifi, $script:W.Proj))
    $top.Controls.AddRange(@($strip, $right))
    $line = New-Object System.Windows.Forms.Panel; $line.Name = 'line'; $line.Dock = [System.Windows.Forms.DockStyle]::Top; $line.Height = 1

    # bottom: message left, value under the mouse right
    $bot = New-Object System.Windows.Forms.Panel; $bot.Name = 'node'; $bot.Dock = [System.Windows.Forms.DockStyle]::Bottom; $bot.Height = Get-WmPx 26
    $script:W.Status = New-WmLabel '' 'node'; $script:W.Status.AutoSize = $false; $script:W.Status.Dock = [System.Windows.Forms.DockStyle]::Fill; $script:W.Status.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $script:W.Status.Padding = New-Object System.Windows.Forms.Padding((Get-WmPx 8), 0, 0, 0); $script:W.Status.AutoEllipsis = $true
    $script:W.Read = New-WmLabel '' 'node'; $script:W.Read.AutoSize = $false; $script:W.Read.Width = Get-WmPx 470; $script:W.Read.Dock = [System.Windows.Forms.DockStyle]::Right; $script:W.Read.TextAlign = [System.Drawing.ContentAlignment]::MiddleRight
    $bot.Controls.AddRange(@($script:W.Status, $script:W.Read))

    # map page: side panels left, hint and map right
    $mapPage = New-Object System.Windows.Forms.Panel; $mapPage.Dock = [System.Windows.Forms.DockStyle]::Fill
    $side = New-Object System.Windows.Forms.Panel; $side.Dock = [System.Windows.Forms.DockStyle]::Left; $side.Width = Get-WmPx 306
    $script:W.Survey = New-WmSurveyPanel; $script:W.Plan = New-WmPlannerPanel; $script:W.Plan.Visible = $false
    $side.Controls.AddRange(@($script:W.Survey, $script:W.Plan))
    $vl = New-Object System.Windows.Forms.Panel; $vl.Name = 'line'; $vl.Dock = [System.Windows.Forms.DockStyle]::Left; $vl.Width = 1
    $script:W.Hint = New-WmLabel '' 'node' 9.5 $true; $script:W.Hint.AutoSize = $false; $script:W.Hint.Dock = [System.Windows.Forms.DockStyle]::Top; $script:W.Hint.Height = Get-WmPx 40
    $script:W.Hint.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft; $script:W.Hint.Padding = New-Object System.Windows.Forms.Padding((Get-WmPx 10), 0, (Get-WmPx 6), 0)
    $canvas = New-WmCanvas
    $mapPage.Controls.AddRange(@($canvas, $script:W.Hint, $vl, $side))

    $script:W.Pages = @{ map = $mapPage; networks = (New-WmNetworksTab); terminal = (New-WmTerminalTab); settings = (New-WmSettingsTab) }
    $body = New-Object System.Windows.Forms.Panel; $body.Dock = [System.Windows.Forms.DockStyle]::Fill
    foreach ($k in 'map', 'networks', 'terminal', 'settings') { $script:W.Pages[$k].Visible = ($k -eq 'map'); $body.Controls.Add($script:W.Pages[$k]) }
    $f.Controls.AddRange(@($body, $line, $top, $bot))

    $app.SetStatus = { param($Text, $Colour = 'Text') $script:W.Status.Text = $Text; $script:W.Status.ForeColor = Get-WmColor $Colour }
    $app.SetReadout = { param($Text) if ($script:W.Read.Text -ne $Text) { $script:W.Read.Text = $Text } }
    $app.SetHint = { param($Text) if ($script:W.Hint.Text -ne $Text) { $script:W.Hint.Text = $Text } }
    $app.ApplyTheme = { param($Name) Set-WmTheme $Name; $global:WmApp.Settings.Theme = $Name; Update-WmWindowTheme; Update-WmSettingsTab; Export-WmSettings }

    $f.add_KeyCommand({ param($s, $e) try { $e.Handled = [bool](Invoke-WmKey $e.Keys) } catch { Write-WmError 'Shortcut' $_ } })
    $f.Add_FormClosing({ try { Stop-WmMeasure; Save-WmNow; Export-WmSettings; Stop-WmPlan; Stop-WmTerminals; $script:W.Timer.Stop(); Stop-WmScanner } catch { Write-WmLog ('closing: ' + $_.Exception.Message) } })
    $f.Add_Shown({ try { if ($global:WmApp.Settings.FullScreen) { Switch-WmFullScreen }; Start-WmScanner; $script:W.Timer.Start(); if ($global:WmApp.OnShown) { & $global:WmApp.OnShown } } catch { Write-WmError 'Start' $_ } })
    $tm = New-Object System.Windows.Forms.Timer; $tm.Interval = 200
    $tm.Add_Tick({ try { Invoke-WmTick } catch { Write-WmError 'Update' $_ } })
    $script:W.Timer = $tm
    try { $f.Icon = New-WmIcon } catch { }
    Update-WmWindowTheme
    Show-WmPage 'survey'
    Update-WmProjectTitle
    $f
}

function Update-WmWindowTheme {
    $f = $global:WmApp.Form
    Set-WmControlTheme $f
    if ($f.IsHandleCreated) { [WifiMap.Win]::TitleBar($f.Handle, (Test-WmDarkTheme)) } else { $f.Add_HandleCreated({ param($s, $e) [WifiMap.Win]::TitleBar($s.Handle, (Test-WmDarkTheme)) }); $f.Add_Load({ param($s, $e) Set-WmControlTheme $s }) }
    Update-WmTerminalTheme
    $script:W.Hint.ForeColor = Get-WmColor 'Hi'
    $script:W.Wifi.Text = ''        # the timer writes it again in the right colour
    Update-WmMap -Now
}

# The tool's icon: Wi-Fi arcs in the theme's colours.
function New-WmIconBitmap {
    param([int]$Size = 64)
    $b = New-Object System.Drawing.Bitmap $Size, $Size
    $g = [System.Drawing.Graphics]::FromImage($b); $k = $Size / 64.0
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $br = New-Object System.Drawing.SolidBrush (Get-WmColor 'Back'); $g.FillRectangle($br, 0, 0, $Size, $Size)
    $cols = @(0x28DC5A, 0xF0DC28, 0xE62828)
    for ($i = 0; $i -lt 3; $i++) {
        $r = (13 + 13 * $i) * $k
        $p = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(255, [System.Drawing.Color]::FromArgb($cols[$i]))), ([single](7 * $k))
        $g.DrawArc($p, [single](32 * $k - $r), [single](50 * $k - $r), [single](2 * $r), [single](2 * $r), 225, 90); $p.Dispose()
    }
    $br.Color = Get-WmColor 'Text'; $g.FillEllipse($br, [single](27 * $k), [single](45 * $k), [single](10 * $k), [single](10 * $k))
    $g.Dispose(); $br.Dispose()
    $b
}
function New-WmIcon { $b = New-WmIconBitmap 32; $i = [System.Drawing.Icon]::FromHandle($b.GetHicon()); $i }

# ---------------------------------------------------------------- tabs
function Show-WmPage {
    param([string]$Name)
    $app = $global:WmApp
    if ($app.Page -ne $Name -and $app.Page -ne 'terminal') { $script:W.PrevPage = $app.Page }
    if ($app.Page -ne $Name -and $app.Page -in 'survey', 'plan' -and $Name -in 'survey', 'plan') { Stop-WmMeasure; Set-WmTool '' }
    $app.Page = $Name
    $key = $(if ($Name -in 'survey', 'plan') { 'map' } else { $Name })
    foreach ($k in $script:W.Pages.Keys) { $script:W.Pages[$k].Visible = ($k -eq $key) }
    foreach ($k in $script:W.Tabs.Keys) { $script:W.Tabs[$k].Name = $(if ($k -eq $Name) { 'tabon' } else { 'tab' }); Set-WmControlTheme $script:W.Tabs[$k] }
    if ($key -eq 'map') {
        $script:W.Survey.Visible = ($Name -eq 'survey'); $script:W.Plan.Visible = ($Name -eq 'plan')
        Update-WmPanels; Update-WmMap -Now; [void](Get-WmCanvas).Focus()
    }
    & $app.SetReadout ''
    if ($Name -eq 'terminal') { Show-WmTerminal }
    if ($Name -eq 'networks') { Update-WmNetworksTab }
}

function Invoke-WmTick {
    $app = $global:WmApp
    $scans = @(Receive-WmScans)
    $app.LastScan = Get-WmLastScan
    if (Update-WmRecorder $scans) { $app.Dirty = $true; Update-WmMap; Update-WmPanels }
    elseif ($app.Rec.Mode -ne 'none' -and $scans.Count -gt 0) { & $app.SetHint (Get-WmHint) }
    if ($null -ne $app.Rec.Stand) { (Get-WmCanvas).Invalidate() }
    if ((Test-WmMapDirty) -and $app.Page -in 'survey', 'plan') { (Get-WmCanvas).Invalidate() }
    Update-WmPlanUi
    if ($app.StatsDirty -and -not (Test-WmMapDirty) -and $app.Page -in 'survey', 'plan') { Update-WmStats }
    $st = Get-WmWifiState
    if ($script:W.Wifi.Text -ne $st.Text) { $script:W.Wifi.Text = $st.Text; $script:W.Wifi.ForeColor = Get-WmColor $st.Colour }
    if ($app.Page -eq 'networks') { Update-WmNetworksTab }
    if ($app.Dirty -and $app.Rec.Mode -eq 'none' -and ([datetime]::UtcNow - $script:W.LastSave).TotalSeconds -gt 20) { Save-WmNow }
}

function Show-WmWifiHelp {
    $st = Get-WmWifiState
    if ($st.Help -eq '') { Show-WmPage 'networks'; return }
    if ($st.Kind -eq 'denied') { if ((Show-WmMessage 'Wi-Fi' $st.Help @('Open settings', 'Close')) -eq 'Open settings') { Start-Process 'ms-settings:privacy-location' } }
    else { [void](Show-WmMessage 'Wi-Fi' $st.Help) }
}

function Switch-WmFullScreen {
    $f = $global:WmApp.Form
    if ($f.FormBorderStyle -eq [System.Windows.Forms.FormBorderStyle]::None) {
        $f.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::Sizable; $f.WindowState = [System.Windows.Forms.FormWindowState]::Normal
        if ($null -ne $script:W.Bounds) { $f.Bounds = $script:W.Bounds }
    } else {
        if ($f.WindowState -eq [System.Windows.Forms.FormWindowState]::Normal) { $script:W.Bounds = $f.Bounds }
        $f.WindowState = [System.Windows.Forms.FormWindowState]::Normal
        $f.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None; $f.WindowState = [System.Windows.Forms.FormWindowState]::Maximized
    }
}

function Invoke-WmKey {
    param([System.Windows.Forms.Keys]$Keys)
    $app = $global:WmApp; $k = [string]$Keys
    $code = $Keys -band [System.Windows.Forms.Keys]::KeyCode
    $ctrl = [bool]($Keys -band [System.Windows.Forms.Keys]::Control); $alt = [bool]($Keys -band [System.Windows.Forms.Keys]::Alt); $shift = [bool]($Keys -band [System.Windows.Forms.Keys]::Shift)
    $n = [int]$code
    if ($n -eq 13 -and $alt -and -not $ctrl) { Switch-WmFullScreen; return $true }
    if ($n -eq 13 -and $ctrl -and -not $alt) { if ($app.Page -eq 'terminal') { Show-WmPage $script:W.PrevPage } else { Show-WmPage 'terminal' }; return $true }
    if ($ctrl -and -not $alt -and -not $shift -and $n -ge 49 -and $n -le 53) { Show-WmPage $script:TabList[$n - 49][0]; return $true }
    if ($app.Page -eq 'terminal') {
        if (-not $ctrl -or $alt) { return $false }
        if ($n -eq 78) { [void](New-WmTerminalSession); return $true }
        if ($n -eq 87) { Close-WmTerminalSession; return $true }
        if ($n -eq 9) { Switch-WmTerminalSession $(if ($shift) { -1 } else { 1 }); return $true }
        return $false
    }
    if ($n -eq 27) {
        if ($app.Rec.Mode -ne 'none') { Complete-WmMeasure; return $true }
        if ($app.Page -in 'survey', 'plan') { Set-WmTool ''; Update-WmMap -Now }
        return $true
    }
    if ($ctrl -and -not $alt -and -not $shift) {
        switch ($n) {
            83 { Save-WmNow; & $app.SetStatus 'Saved.' 'Ok'; return $true }
            79 { Show-WmProjectMenu; return $true }
            78 { New-WmProjectUi; return $true }
            86 { Import-WmPlanClipboard; return $true }
            90 { if ($app.Page -in 'survey', 'plan') { Invoke-WmUndo }; return $true }
            48 { Reset-WmMapView; return $true }
        }
    }
    $false
}

# ---------------------------------------------------------------- projects and files
function Save-WmNow {
    $app = $global:WmApp
    $script:W.LastSave = [datetime]::UtcNow
    if (-not $app.Dirty) { return }
    try { Save-WmProject $app.Project; $app.Dirty = $false } catch { Write-WmError 'Saving the project' $_ }
}

function Update-WmProjectTitle {
    $n = [string]$global:WmApp.Project.Name
    $global:WmApp.Form.Text = $n + ' - WiFi Heatmap'
    if ($n.Length -gt 22) { $n = $n.Substring(0, 20) + '..' }
    $script:W.Proj.Text = $n + '  v'
}

function Set-WmProject {
    param($Project)
    $app = $global:WmApp
    Stop-WmPlan; Stop-WmMeasure
    if ($null -ne $app.Project -and $null -ne $app.Project.Image) { $app.Project.Image.Dispose() }
    $app.Project = $Project; $app.BestRuns = $null; $app.LastPos = $null; $app.Dirty = $false
    $app.View.Run = $(if ($Project.Runs.Count -gt 0) { [int]$Project.Runs[0].Id } else { 0 })
    $app.View.Net = '*any'; $app.View.Bssid = ''; $app.View.Band = 'all'; $app.View.Map = 'signal'; $app.View.PlanMap = 'signal'
    if (@($Project.Samples | Where-Object { $_.Run -eq 0 -and -not $_.Full }).Count -gt 3) { $app.View.Net = '*link' }
    $app.Settings.LastProject = $Project.Name
    if ($null -ne $app.Form) { Set-WmTool ''; Reset-WmMapView; Update-WmProjectTitle }
}

function Show-WmProjectMenu {
    $m = New-WmMenu
    Add-WmMenuItem $m 'New project ..' { New-WmProjectUi }
    Add-WmMenuItem $m 'Open project folder' { Save-WmNow; $d = Get-WmProjectDir $global:WmApp.Project; if (Test-Path -LiteralPath $d) { Start-Process explorer.exe -ArgumentList ('"{0}"' -f $d) } else { throw 'Nothing saved in this project yet.' } }
    Add-WmMenuItem $m 'Demo mode (simulated signals)' { Switch-WmDemo } $global:WmApp.Demo
    [void]$m.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    $names = @(Get-WmProjectNames)
    if ($names.Count -eq 0) { Add-WmMenuItem $m 'no saved projects yet' { } $false $false }
    foreach ($n in $names) { Add-WmMenuItem $m $n { param($v) Save-WmNow; Open-WmProjectSafe (Import-WmProject $v) } ($n -eq $global:WmApp.Project.Name) $true $n }
    $m.Show($script:W.Proj, 0, $script:W.Proj.Height)
}

function New-WmProjectUi {
    $r = Read-WmInput 'New project' 'One project is one floor. The size only matters when you have no floor plan picture.' @(@{ Key = 'N'; Label = 'Name'; Value = 'Ground floor' }, @{ Key = 'W'; Label = 'Width in metres'; Value = '20' }, @{ Key = 'H'; Label = 'Depth in metres'; Value = '14' }) 'Create'
    if ($null -eq $r) { return }
    $a = ConvertTo-WmNumber $r.W; $b = ConvertTo-WmNumber $r.H
    if ($null -eq $a -or $null -eq $b -or $a -lt 1 -or $b -lt 1 -or $a -gt 2000 -or $b -gt 2000) { throw 'Width and depth must be between 1 and 2000 metres.' }
    Save-WmNow
    $p = New-WmProject $r.N $a $b
    $p.Demo = $global:WmApp.Demo
    Set-WmProject $p; $global:WmApp.Dirty = $true; Save-WmNow
}

# Asks before replacing a plan that already has marks: their positions belong to the old picture.
function Confirm-WmNewPlan {
    $p = $global:WmApp.Project
    if (($p.Samples.Count + $p.Walls.Count + $p.Aps.Count + $p.Runs.Count) -eq 0) { return $true }
    $a = Show-WmMessage 'Replace floor plan' 'This project already has measurements or walls, placed on the current plan. Keep them only if the new picture has exactly the same size and position.' @('Keep them', 'Remove them', 'Cancel')
    if ($a -eq 'Remove them') { Clear-WmProjectMarks $p; return $true }
    $a -eq 'Keep them'
}

function Set-WmPlanFrom {
    param([System.Drawing.Image]$Image)
    if (-not (Confirm-WmNewPlan)) { return }
    $app = $global:WmApp; $p = $app.Project; $w = $p.Width; $h = $p.Height; $mpp = $p.Mpp
    Set-WmPlanImage $p $Image
    if ($p.Width -eq $w -and $p.Height -eq $h) { $p.Mpp = $mpp }
    $app.Dirty = $true; Reset-WmMapView
    if ($p.Mpp -le 0) { Set-WmTool 'scale' } else { Update-WmPanels }
}

function Open-WmPlanImage {
    $d = New-Object System.Windows.Forms.OpenFileDialog
    $d.Filter = 'Pictures|*.png;*.jpg;*.jpeg;*.bmp;*.gif;*.tif;*.tiff'; $d.Title = 'Floor plan'
    if ($d.ShowDialog($global:WmApp.Form) -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $i = [System.Drawing.Image]::FromFile($d.FileName)
    try { Set-WmPlanFrom $i } finally { $i.Dispose() }
}

function Import-WmPlanClipboard {
    $i = [System.Windows.Forms.Clipboard]::GetImage()
    if ($null -eq $i) { throw 'There is no picture on the clipboard. Win+Shift+S copies a part of the screen.' }
    try { Set-WmPlanFrom $i } finally { $i.Dispose() }
}

function New-WmBlankSheet {
    $r = Read-WmInput 'Blank sheet' 'Size of the floor. The sheet gets one line per metre.' @(@{ Key = 'W'; Label = 'Width in metres'; Value = '20' }, @{ Key = 'H'; Label = 'Depth in metres'; Value = '14' })
    if ($null -eq $r) { return }
    $a = ConvertTo-WmNumber $r.W; $b = ConvertTo-WmNumber $r.H
    if ($null -eq $a -or $null -eq $b -or $a -lt 1 -or $b -lt 1 -or $a -gt 2000 -or $b -gt 2000) { throw 'Width and depth must be between 1 and 2000 metres.' }
    if (-not (Confirm-WmNewPlan)) { return }
    Set-WmBlankPlan $global:WmApp.Project $a $b
    $global:WmApp.Dirty = $true; Reset-WmMapView; Update-WmPanels
}

# Simulated and real readings never mix: the mode follows the project that is open.
function Open-WmProjectSafe {
    param($Project)
    $app = $global:WmApp
    if ($Project.Demo) { Stop-WmScanner }
    $app.Demo = [bool]$Project.Demo
    Set-WmProject $Project
    if (-not $Project.Demo) { Start-WmScanner }
    Update-WmPanels; Update-WmMap -Now
}

function Switch-WmDemo {
    Save-WmNow
    if (-not $global:WmApp.Demo) { Open-WmProjectSafe (New-WmDemoProject); return }
    foreach ($n in (Get-WmProjectNames)) { $p = Import-WmProject $n; if (-not $p.Demo) { Open-WmProjectSafe $p; return } }
    Open-WmProjectSafe (New-WmProject 'My floor')
}

# A made-up house to try everything on.
function New-WmDemoProject {
    $old = Join-Path (Get-WmProjectsDir) 'Demo house'
    if (Test-Path -LiteralPath (Join-Path $old 'project.json')) { return (Import-WmProject 'Demo house') }
    $p = New-WmProject 'Demo house' 18 12
    $k = 1 / $p.Mpp
    $o = @(@(1, 1, 17, 1, 'timber'), @(17, 1, 17, 11, 'timber'), @(17, 11, 1, 11, 'timber'), @(1, 11, 1, 1, 'timber'), @(7, 1, 7, 7, 'drywall'), @(1, 7, 7, 7, 'drywall'), @(11, 5, 17, 5, 'drywall'), @(11, 1, 11, 5, 'brick'), @(11, 8, 11, 11, 'concrete'), @(11, 8, 14, 8, 'concrete'))
    foreach ($w in $o) { [void]$p.Walls.Add(@{ X1 = $w[0] * $k; Y1 = $w[1] * $k; X2 = $w[2] * $k; Y2 = $w[3] * $k; Mat = $w[4] }) }
    $p.Demo = $true
    $global:WmApp.Dirty = $true
    $p
}

function Export-WmPicture {
    $d = New-Object System.Windows.Forms.SaveFileDialog
    $d.Filter = 'PNG picture|*.png|Bitmap|*.bmp'; $d.FileName = ('{0} {1} {2}.png' -f $global:WmApp.Project.Name, $global:WmApp.Page, (Get-Date).ToString('yyyy-MM-dd'))
    if ($d.ShowDialog($global:WmApp.Form) -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $b = New-WmExportPicture
    try { $b.Save($d.FileName, $(if ($d.FileName -match '\.bmp$') { [System.Drawing.Imaging.ImageFormat]::Bmp } else { [System.Drawing.Imaging.ImageFormat]::Png })) } finally { $b.Dispose() }
    & $global:WmApp.SetStatus ('Saved ' + $d.FileName) 'Ok'
}

function Export-WmCsv {
    $d = New-Object System.Windows.Forms.SaveFileDialog
    $d.Filter = 'CSV|*.csv'; $d.FileName = ('{0} readings {1}.csv' -f $global:WmApp.Project.Name, (Get-Date).ToString('yyyy-MM-dd'))
    if ($d.ShowDialog($global:WmApp.Form) -ne [System.Windows.Forms.DialogResult]::OK) { return }
    Export-WmSamples $global:WmApp.Project $d.FileName
    & $global:WmApp.SetStatus ('Saved ' + $d.FileName) 'Ok'
}

Export-ModuleMember -Function *-Wm*
