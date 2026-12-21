# The map: floor plan, heat map, walls, measurements, access points - and the mouse on it.
# Wheel zooms, right or middle button drags the view. $script:V turns plan pixels into screen pixels.

# Note: [Math]::Min(1, 0.5) is 0 in PowerShell - the first whole number makes it round. Write 1.0.

$script:V = @{ Zoom = 1.0; X = 0.0; Y = 0.0; Fitted = $false }
$script:Map = $null            # result of New-WmMap
$script:MapDirty = $true
$script:MapAt = [datetime]::MinValue
$script:Tinted = $null; $script:TintKey = ''
$script:Mouse = @{ X = 0.0; Y = 0.0; In = $false; Drag = $null; Ap = $null; Moved = $false }
$script:Tool = @{ Name = ''; P1 = $null }
$script:Canvas = $null

function Get-WmMap { $script:Map }
function Get-WmTool { $script:Tool.Name }
function Get-WmCanvas { $script:Canvas }

function Set-WmTool {
    param([string]$Name)
    $script:Tool.Name = $Name; $script:Tool.P1 = $null
    if ($Name -ne '') { Stop-WmMeasure }
    if ($null -ne $script:Canvas) { $script:Canvas.Cursor = $(if ($Name -ne '' -or $global:WmApp.Rec.Mode -ne 'none') { [System.Windows.Forms.Cursors]::Cross } else { [System.Windows.Forms.Cursors]::Default }) }
    Update-WmPanels
}

# -Now recalculates even in the middle of a walk; without it at most twice a second.
function Update-WmMap { param([switch]$Now) $script:MapDirty = $true; if ($Now) { $script:MapAt = [datetime]::MinValue }; if ($null -ne $script:Canvas) { $script:Canvas.Invalidate() } }

function Reset-WmMapView { $script:V.Fitted = $false; $script:Tinted = $null; $script:TintKey = ''; Update-WmMap -Now }

function ConvertTo-WmPlan { param([double]$X, [double]$Y) @{ X = ($X - $script:V.X) / $script:V.Zoom; Y = ($Y - $script:V.Y) / $script:V.Zoom } }

function New-WmCanvas {
    $c = New-Object WifiMap.Canvas
    $c.Dock = [System.Windows.Forms.DockStyle]::Fill
    $script:Canvas = $c
    $c.Add_Paint({ param($s, $e) try { Invoke-WmPaintScreen $e.Graphics $s.ClientSize } catch { Write-WmLog ('paint: ' + $_.Exception.Message + ' ' + $_.InvocationInfo.PositionMessage) } })
    $c.Add_Resize({ $script:V.Fitted = $false })
    $c.Add_MouseWheel({ param($s, $e) $k = $(if ($e.Delta -gt 0) { 1.2 } else { 1 / 1.2 }); Invoke-WmZoom $k $e.X $e.Y })
    $c.Add_MouseDown({ param($s, $e) try { Invoke-WmMouseDown $e } catch { Write-WmError 'Map' $_ } })
    $c.Add_MouseMove({ param($s, $e) try { Invoke-WmMouseMove $e } catch { Write-WmError 'Map' $_ } })
    $c.Add_MouseUp({ param($s, $e) try { Invoke-WmMouseUp $e } catch { Write-WmError 'Map' $_ } })
    $c.Add_MouseLeave({ $script:Mouse.In = $false; $script:Canvas.Invalidate() })
    $c
}

function Invoke-WmZoom {
    param([double]$Factor, [double]$X, [double]$Y)
    $z = [Math]::Max(0.05, [Math]::Min(20.0, $script:V.Zoom * $Factor)); $f = $z / $script:V.Zoom
    $script:V.X = $X - ($X - $script:V.X) * $f; $script:V.Y = $Y - ($Y - $script:V.Y) * $f; $script:V.Zoom = $z
    $script:Canvas.Invalidate()
}

# ---------------------------------------------------------------- mouse
function Get-WmSnap {
    # wall ends stick to other wall ends, and to horizontal / vertical
    param($Q, $From, [bool]$Straight)
    $r = 10 / $script:V.Zoom; $best = $null
    foreach ($w in $global:WmApp.Project.Walls) {
        foreach ($e in @(@($w.X1, $w.Y1), @($w.X2, $w.Y2))) {
            $d = [Math]::Sqrt([Math]::Pow($e[0] - $Q.X, 2) + [Math]::Pow($e[1] - $Q.Y, 2))
            if ($d -lt $r) { $r = $d; $best = @{ X = $e[0]; Y = $e[1] } }
        }
    }
    if ($null -ne $best) { return $best }
    if ($null -ne $From -and $Straight) {
        $dx = [Math]::Abs($Q.X - $From.X); $dy = [Math]::Abs($Q.Y - $From.Y)
        if ($dy -lt $dx * 0.12) { return @{ X = $Q.X; Y = $From.Y } }
        if ($dx -lt $dy * 0.12) { return @{ X = $From.X; Y = $Q.Y } }
    }
    $Q
}

function Test-WmInside { param($Q) $p = $global:WmApp.Project; $Q.X -ge 0 -and $Q.Y -ge 0 -and $Q.X -le $p.Width -and $Q.Y -le $p.Height }

function Find-WmAp {
    param($Q)
    $r = 14 * $global:WmApp.Scale / $script:V.Zoom
    foreach ($a in $global:WmApp.Project.Aps) { if ([Math]::Abs($a.X - $Q.X) -lt $r -and [Math]::Abs($a.Y - $Q.Y) -lt $r) { return $a } }
    $null
}

function Invoke-WmMouseDown {
    param($E)
    [void]$script:Canvas.Focus()
    $q = ConvertTo-WmPlan $E.X $E.Y
    if ($E.Button -ne [System.Windows.Forms.MouseButtons]::Left) {
        $script:Mouse.Drag = @{ X = $E.X; Y = $E.Y; VX = $script:V.X; VY = $script:V.Y }; $script:Mouse.Moved = $false
        return
    }
    if (-not (Test-WmInside $q)) { return }
    $app = $global:WmApp; $p = $app.Project; $t = $script:Tool
    if ($t.Name -eq '' -and $app.Rec.Mode -ne 'none') {
        Add-WmMeasurePoint $q.X $q.Y
        $app.Dirty = $true
        Update-WmMap; Update-WmPanels
        return
    }
    switch ($t.Name) {
        'scale' {
            if ($null -eq $t.P1) { $t.P1 = $q; break }
            $len = [Math]::Sqrt([Math]::Pow($q.X - $t.P1.X, 2) + [Math]::Pow($q.Y - $t.P1.Y, 2))
            $r = Read-WmInput 'Set scale' 'How long is that line in the real building?' @(@{ Key = 'M'; Label = 'Length in metres'; Value = '' })
            $m = $(if ($null -ne $r) { ConvertTo-WmNumber $r.M })
            if ($null -ne $m -and $m -gt 0 -and $len -gt 2) {
                $p.Mpp = $m / $len; $app.Dirty = $true
                Set-WmTool ''
                & $app.SetStatus ('Scale set: the plan is {0:N1} x {1:N1} m.' -f ($p.Width * $p.Mpp), ($p.Height * $p.Mpp)) 'Ok'
            } else { $t.P1 = $null; & $app.SetStatus 'Scale not changed. Click two points again, or press Esc.' 'Sub' }
            Update-WmMap -Now
        }
        'wall' {
            $s = Get-WmSnap $q $t.P1 (-not ([System.Windows.Forms.Control]::ModifierKeys -band [System.Windows.Forms.Keys]::Shift))
            if ($null -ne $t.P1 -and ([Math]::Abs($s.X - $t.P1.X) + [Math]::Abs($s.Y - $t.P1.Y)) -gt 2) {
                [void]$p.Walls.Add(@{ X1 = $t.P1.X; Y1 = $t.P1.Y; X2 = $s.X; Y2 = $s.Y; Mat = $app.View.Material }); $app.Dirty = $true
            }
            $t.P1 = $s; Update-WmMap
        }
        'area' { $t.P1 = $q }
        'ap' { [void]$p.Aps.Add(@{ X = $q.X; Y = $q.Y; Name = ''; Auto = $false; Channel = 0; Main = $false }); Update-WmApNames; Set-WmPlanChannels ([string]$app.Settings.PlanBand); $app.View.PlanMap = 'signal'; $app.Dirty = $true; Update-WmMap -Now }
        'main' { Set-WmMainAp $q }
        'test' {
            $r = Add-WmRun $q.X $q.Y; $app.Dirty = $true; $app.View.PlanMap = 'test'
            Set-WmTool ''
            & $app.SetStatus ('{0} added. Put the test device there, choose its network, then press Walk.' -f $r.Name) 'Ok'
            Update-WmMap -Now
        }
        'erase' { if (Remove-WmNearest $q) { $app.Dirty = $true; Update-WmMap -Now } }
        default { if ($app.Page -eq 'plan') { $script:Mouse.Ap = Find-WmAp $q; if ($null -ne $script:Mouse.Ap -and $script:Mouse.Ap.Main) { $script:Mouse.Ap = $null; & $app.SetStatus 'This access point is fixed. Press Fixed AP to give it another place.' 'Sub' } } }
    }
    Update-WmPanels
}

function Invoke-WmMouseMove {
    param($E)
    $q = ConvertTo-WmPlan $E.X $E.Y
    $script:Mouse.X = $q.X; $script:Mouse.Y = $q.Y; $script:Mouse.In = $true
    if ($null -ne $script:Mouse.Drag) {
        $d = $script:Mouse.Drag
        if ([Math]::Abs($E.X - $d.X) + [Math]::Abs($E.Y - $d.Y) -gt 4) { $script:Mouse.Moved = $true }
        $script:V.X = $d.VX + $E.X - $d.X; $script:V.Y = $d.VY + $E.Y - $d.Y
    } elseif ($null -ne $script:Mouse.Ap -and (Test-WmInside $q)) {
        $a = $script:Mouse.Ap; $a.X = $q.X; $a.Y = $q.Y; $a.Auto = $false      # moved by hand: stays put from now on
        $global:WmApp.Dirty = $true; $script:MapDirty = $true
    }
    $script:Canvas.Invalidate()
    Show-WmReadout $q
}

function Invoke-WmMouseUp {
    param($E)
    if ($null -ne $script:Mouse.Drag) {
        $script:Mouse.Drag = $null
        # a right click without dragging ends the wall line
        if (-not $script:Mouse.Moved -and $script:Tool.Name -eq 'wall') { $script:Tool.P1 = $null; $script:Canvas.Invalidate() }
        return
    }
    if ($null -ne $script:Mouse.Ap) { $script:Mouse.Ap = $null; Update-WmMap -Now; Update-WmPanels }
    if ($script:Tool.Name -eq 'area' -and $null -ne $script:Tool.P1) {
        $q = ConvertTo-WmPlan $E.X $E.Y; $a = $script:Tool.P1; $script:Tool.P1 = $null
        $p = $global:WmApp.Project
        $x1 = [Math]::Max(0.0, [Math]::Min($a.X, $q.X)); $x2 = [Math]::Min([double]$p.Width, [Math]::Max($a.X, $q.X))
        $y1 = [Math]::Max(0.0, [Math]::Min($a.Y, $q.Y)); $y2 = [Math]::Min([double]$p.Height, [Math]::Max($a.Y, $q.Y))
        if (($x2 - $x1) -gt 10 -and ($y2 - $y1) -gt 10) { [void]$p.Areas.Add(@{ X = $x1; Y = $y1; W = $x2 - $x1; H = $y2 - $y1 }); $global:WmApp.Dirty = $true }
        Update-WmMap -Now; Update-WmPanels
    }
}

function Get-WmSegDistance {
    param($Q, $W)
    $dx = $W.X2 - $W.X1; $dy = $W.Y2 - $W.Y1; $l = $dx * $dx + $dy * $dy
    $t = 0.0; if ($l -gt 0) { $t = [Math]::Max(0.0, [Math]::Min(1.0, (($Q.X - $W.X1) * $dx + ($Q.Y - $W.Y1) * $dy) / $l)) }
    [Math]::Sqrt([Math]::Pow($Q.X - $W.X1 - $t * $dx, 2) + [Math]::Pow($Q.Y - $W.Y1 - $t * $dy, 2))
}

# Removes what is under the mouse: access point, test position, wall, then area.
function Remove-WmNearest {
    param($Q)
    $p = $global:WmApp.Project
    $a = Find-WmAp $Q
    if ($null -ne $a) { $p.Aps.Remove($a); Update-WmApNames; return $true }
    $r = 14 * $global:WmApp.Scale / $script:V.Zoom
    foreach ($t in @($p.Runs)) {
        if ([Math]::Abs($t.X - $Q.X) -lt $r -and [Math]::Abs($t.Y - $Q.Y) -lt $r) {
            $n = @($p.Samples | Where-Object { $_.Run -eq $t.Id }).Count
            if ($n -gt 0 -and (Show-WmMessage 'Remove test position' ('Remove {0} and its {1} readings?' -f $t.Name, $n) @('Remove', 'Cancel')) -ne 'Remove') { return $false }
            Remove-WmRun $t; $global:WmApp.BestRuns = $null; return $true
        }
    }
    $best = $null; $r = 9 / $script:V.Zoom
    foreach ($w in $p.Walls) { $d = Get-WmSegDistance $Q $w; if ($d -lt $r) { $r = $d; $best = $w } }
    if ($null -ne $best) { $p.Walls.Remove($best); return $true }
    foreach ($z in @($p.Areas)) { if ($Q.X -ge $z.X -and $Q.X -le $z.X + $z.W -and $Q.Y -ge $z.Y -and $Q.Y -le $z.Y + $z.H) { $p.Areas.Remove($z); return $true } }
    $false
}

function Show-WmReadout {
    param($Q)
    $p = $global:WmApp.Project; $m = $script:Map; $t = ''
    if (Test-WmInside $Q) {
        if ($p.Mpp -gt 0) { $t = '{0:N1} m, {1:N1} m' -f ($Q.X * $p.Mpp), ($Q.Y * $p.Mpp) }
        if ($null -ne $m) {
            $i = [Math]::Min($m.H - 1, [int][Math]::Floor($Q.Y / $p.Height * $m.H)) * $m.W + [Math]::Min($m.W - 1, [int][Math]::Floor($Q.X / $p.Width * $m.W))
            $v = $m.Field[$i]
            if (-not [single]::IsNaN($v)) {
                if ($m.Kind -eq 'signal') { $t += '   {0:N0} dBm ({1})' -f $v, (Get-WmSignalWord $v) }
                elseif ($m.Kind -eq 'speed') { $t += '   {0:N0}% of the uplink, {1:N0} Mbps' -f $v, ($v / 100.0 * $global:WmApp.Settings.UplinkMbps) }
                elseif ($m.Kind -eq 'count') { $t += '   about {0:N0} access points' -f $v }
                else { $t += '   ' + $m.Labels[[int]$v] }
            }
        }
    }
    & $global:WmApp.SetReadout $t
}

# ---------------------------------------------------------------- drawing
# The plan in theme colours: white paper becomes the background, black lines the text colour.
function Get-WmTintedPlan {
    $p = $global:WmApp.Project
    if ($null -eq $p.Image) { return $null }
    if (-not $global:WmApp.Settings.TintPlan -or -not (Test-WmDarkTheme)) { return $p.Image }
    $key = '{0}|{1}' -f (Get-WmThemeName), $p.Image.GetHashCode()
    if ($script:TintKey -eq $key -and $null -ne $script:Tinted) { return $script:Tinted }
    $n = Get-WmColor 'Node'; $s = Get-WmColor 'Sub'
    $lum = @(0.30, 0.59, 0.11); $rows = New-Object 'single[][]' 5
    for ($r = 0; $r -lt 3; $r++) { $rows[$r] = [single[]]@(($lum[$r] * ($n.R - $s.R) / 255.0), ($lum[$r] * ($n.G - $s.G) / 255.0), ($lum[$r] * ($n.B - $s.B) / 255.0), 0, 0) }
    $rows[3] = [single[]]@(0, 0, 0, 1, 0)
    $rows[4] = [single[]]@(($s.R / 255.0), ($s.G / 255.0), ($s.B / 255.0), 0, 1)
    $ia = New-Object System.Drawing.Imaging.ImageAttributes
    $ia.SetColorMatrix((New-Object System.Drawing.Imaging.ColorMatrix (, $rows)))
    $b = New-Object System.Drawing.Bitmap $p.Image.Width, $p.Image.Height, ([System.Drawing.Imaging.PixelFormat]::Format32bppPArgb)
    $g = [System.Drawing.Graphics]::FromImage($b)
    try { $g.DrawImage($p.Image, (New-Object System.Drawing.Rectangle 0, 0, $b.Width, $b.Height), 0, 0, $b.Width, $b.Height, [System.Drawing.GraphicsUnit]::Pixel, $ia) } finally { $g.Dispose(); $ia.Dispose() }
    if ($null -ne $script:Tinted) { $script:Tinted.Dispose() }
    $script:Tinted = $b; $script:TintKey = $key
    $b
}

function Update-WmHeatNow {
    $app = $global:WmApp
    if (-not $script:MapDirty) { return }
    if (([datetime]::UtcNow - $script:MapAt).TotalMilliseconds -lt 400 -and $null -eq $script:Mouse.Ap) { return }
    $old = $script:Map
    $script:Map = New-WmMap $app.Page $app.View
    if ($null -ne $old) { $old.Bmp.Dispose() }
    $script:MapDirty = $false; $script:MapAt = [datetime]::UtcNow
    $app.StatsDirty = $true
}
function Test-WmMapDirty { $script:MapDirty }

# Colours used on the map; an exported picture uses dark lines on white.
function Get-WmMapInk {
    param([bool]$Export)
    if ($Export) { return @{ Back = [System.Drawing.Color]::White; Text = [System.Drawing.Color]::FromArgb(25, 30, 36); Sub = [System.Drawing.Color]::FromArgb(95, 105, 115); Line = [System.Drawing.Color]::FromArgb(222, 222, 218); Node = [System.Drawing.Color]::White; Hi = [System.Drawing.Color]::Black; Gw = [System.Drawing.Color]::FromArgb(180, 80, 0); Pc = [System.Drawing.Color]::FromArgb(0, 90, 170) } }
    @{ Back = Get-WmColor 'Back'; Text = Get-WmColor 'Text'; Sub = Get-WmColor 'Sub'; Line = Get-WmColor 'Line'; Node = Get-WmColor 'Node'; Hi = Get-WmColor 'Hi'; Gw = Get-WmColor 'Gw'; Pc = Get-WmColor 'Pc' }
}

$script:MatStyle = @{ drywall = @(2, 'Solid'); timber = @(4, 'Solid'); brick = @(4, 'Solid'); concrete = @(6, 'Solid'); glass = @(2, 'Dash'); coated = @(3, 'Dash'); door = @(2, 'Dot'); metal = @(5, 'DashDot') }

# Everything that belongs to the plan. V: Zoom, X, Y. S: size of markers and text.
function Invoke-WmPaintPlan {
    param($G, $V, $Ink, [double]$S, [bool]$Export)
    $app = $global:WmApp; $p = $app.Project
    $G.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $G.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::Half
    $z = $V.Zoom
    $rect = New-Object System.Drawing.RectangleF $V.X, $V.Y, ($p.Width * $z), ($p.Height * $z)
    $brush = New-Object System.Drawing.SolidBrush $Ink.Node
    $pen = New-Object System.Drawing.Pen $Ink.Line, 1
    $f = Get-WmFont 8.5 $true
    try {
        $img = $(if ($Export) { $p.Image } else { Get-WmTintedPlan })
        if ($null -ne $img) {
            $G.InterpolationMode = $(if ($z -lt 1) { [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBilinear } else { [System.Drawing.Drawing2D.InterpolationMode]::Bilinear })
            $G.DrawImage($img, $rect)
        } else {
            $G.FillRectangle($brush, $rect)
            if ($p.Mpp -gt 0) {
                # one line per metre
                $G.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::None
                $pen.Color = [System.Drawing.Color]::FromArgb($(if ($Export) { 255 } else { 90 }), $Ink.Line)
                $st = 1 / $p.Mpp; if ($st * $z -lt 9) { $st *= 5 }
                for ($x = $st; $x -lt $p.Width; $x += $st) { $G.DrawLine($pen, [single]($V.X + $x * $z), $rect.Top, [single]($V.X + $x * $z), $rect.Bottom) }
                for ($y = $st; $y -lt $p.Height; $y += $st) { $G.DrawLine($pen, $rect.Left, [single]($V.Y + $y * $z), $rect.Right, [single]($V.Y + $y * $z)) }
                $G.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
            }
        }
        $m = $script:Map
        if ($null -ne $m -and $app.View.Heat) {
            $cm = New-Object System.Drawing.Imaging.ColorMatrix; $cm.Matrix33 = [single]($app.Settings.Opacity / 100.0)
            $ia = New-Object System.Drawing.Imaging.ImageAttributes; $ia.SetColorMatrix($cm); $ia.SetWrapMode([System.Drawing.Drawing2D.WrapMode]::TileFlipXY)
            $G.InterpolationMode = $(if ($m.Kind -eq 'areas') { [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor } else { [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBilinear })
            $pts = [System.Drawing.PointF[]]@((New-Object System.Drawing.PointF $rect.Left, $rect.Top), (New-Object System.Drawing.PointF $rect.Right, $rect.Top), (New-Object System.Drawing.PointF $rect.Left, $rect.Bottom))
            $G.DrawImage($m.Bmp, $pts, (New-Object System.Drawing.RectangleF 0, 0, $m.W, $m.H), [System.Drawing.GraphicsUnit]::Pixel, $ia)
            $ia.Dispose()
        }
        $pen.Color = $Ink.Line; $pen.Width = 1
        $G.DrawRectangle($pen, $rect.X, $rect.Y, $rect.Width, $rect.Height)

        if ($app.Page -eq 'plan') {
            foreach ($a in $p.Areas) {
                $ap = New-Object System.Drawing.Pen $Ink.Pc, 1.5; $ap.DashStyle = [System.Drawing.Drawing2D.DashStyle]::Dash
                $G.DrawRectangle($ap, [single]($V.X + $a.X * $z), [single]($V.Y + $a.Y * $z), [single]($a.W * $z), [single]($a.H * $z)); $ap.Dispose()
            }
        }
        if ($app.Page -eq 'plan' -or $app.View.Walls) {
            foreach ($w in $p.Walls) {
                $ms = $script:MatStyle[[string]$w.Mat]
                $wp = New-Object System.Drawing.Pen $Ink.Hi, ([single]($ms[0] * $S)); $wp.DashStyle = $ms[1]
                $G.DrawLine($wp, [single]($V.X + $w.X1 * $z), [single]($V.Y + $w.Y1 * $z), [single]($V.X + $w.X2 * $z), [single]($V.Y + $w.Y2 * $z)); $wp.Dispose()
            }
        }

        # measurements, in the colour of their value
        $run = -1
        if ($app.Page -eq 'survey') { $run = 0 } elseif ($app.View.PlanMap -eq 'test' -or $app.Rec.Mode -ne 'none') { $run = $app.View.Run }
        if ($run -ge 0 -and $app.View.Points) {
            $net = $app.View.Net; $bs = $app.View.Bssid; $bd = $app.View.Band
            if ($run -gt 0) { $r = Get-WmActiveRun; $net = '*any'; $bs = ''; $bd = 'all'; if ($null -ne $r -and [string]$r.Ssid -ne '') { $net = [string]$r.Ssid } }
            $sp = $app.Settings.ColourBy -eq 'speed' -and ($run -gt 0 -or $app.View.Map -eq 'signal')
            $sv = Get-WmSampleValues $run $net $bs $bd -Speed:$sp
            $n = $sv.X.Length
            if ($n -gt 0) {
                $xs = New-Object 'single[]' $n; $ys = New-Object 'single[]' $n; $cs = New-Object 'int[]' $n; $sc = $(if ($sp) { Get-WmSpeedScale } else { Get-WmScale })
                for ($i = 0; $i -lt $n; $i++) { $xs[$i] = $V.X + $sv.X[$i] * $z; $ys[$i] = $V.Y + $sv.Y[$i] * $z; $cs[$i] = [WifiMap.HeatEngine]::Ramp($sv.V[$i], $sc.Stops, $sc.Rgb).ToArgb() }
                [WifiMap.HeatEngine]::Dots($G, $xs, $ys, $cs, [single](8 * $S), $Ink.Back)
            }
        }

        if ($app.Page -eq 'plan') {
            foreach ($t in $p.Runs) {
                $on = ($t.Id -eq $app.View.Run) -or ($app.View.PlanMap -eq 'best' -and $null -ne $app.BestRuns -and $app.BestRuns.Picked -contains $t.Id)
                $x = [single]($V.X + $t.X * $z); $y = [single]($V.Y + $t.Y * $z); $q = [single](11 * $S)
                $tri = [System.Drawing.PointF[]]@((New-Object System.Drawing.PointF $x, ($y - $q)), (New-Object System.Drawing.PointF ($x + $q), ($y + $q * 0.8)), (New-Object System.Drawing.PointF ($x - $q), ($y + $q * 0.8)))
                $brush.Color = $(if ($on) { $Ink.Pc } else { $Ink.Node }); $G.FillPolygon($brush, $tri)
                $pen.Color = $Ink.Pc; $pen.Width = [single](1.6 * $S); $G.DrawPolygon($pen, $tri)
                $brush.Color = $Ink.Pc; $G.DrawString(([string]$t.Name).Replace('Position ', ''), $f, $brush, [single]($x + $q), [single]($y - $q))
            }
        }
        # access points also show on the survey, as the suggestion that belongs to it
        if ($app.Page -eq 'plan' -or $app.Rec.Mode -eq 'none') {
            foreach ($a in $p.Aps) {
                $x = [single]($V.X + $a.X * $z); $y = [single]($V.Y + $a.Y * $z); $q = [single](9 * $S)
                $brush.Color = $Ink.Back; $G.FillEllipse($brush, ($x - $q - 2), ($y - $q - 2), ($q * 2 + 4), ($q * 2 + 4))
                $pen.Color = $Ink.Gw; $pen.Width = [single](2 * $S); $G.DrawEllipse($pen, ($x - $q), ($y - $q), ($q * 2), ($q * 2))
                $brush.Color = $Ink.Gw; $h = $(if ($a.Main) { 9 } else { 3.5 }); $G.FillEllipse($brush, [single]($x - $h * $S), [single]($y - $h * $S), [single](2 * $h * $S), [single](2 * $h * $S))
                $lab = [string]$a.Name; if ($a.Channel -gt 0) { $lab += ' ch{0}' -f $a.Channel }
                $sz = $G.MeasureString($lab, $f)
                $brush.Color = [System.Drawing.Color]::FromArgb(215, $Ink.Back); $G.FillRectangle($brush, [single]($x - $sz.Width / 2), [single]($y + $q + 3), $sz.Width, $sz.Height)
                $brush.Color = $Ink.Hi; $G.DrawString($lab, $f, $brush, [single]($x - $sz.Width / 2), [single]($y + $q + 3))
            }
        }
    } finally { $brush.Dispose(); $pen.Dispose() }
}

# Colour key. Returns its height.
function Invoke-WmPaintLegend {
    param($G, $Ink, [double]$X, [double]$Y, [double]$S)
    $m = $script:Map
    if ($null -eq $m) { return }
    $f = Get-WmFont 8; $b = New-Object System.Drawing.SolidBrush $Ink.Text
    $lh = [single]($f.GetHeight($G) + 2)
    try {
        if ($m.Kind -eq 'areas') {
            $cols = Get-WmAreaColours; $w = 0.0
            foreach ($l in $m.Labels) { $w = [Math]::Max($w, $G.MeasureString($l, $f).Width) }
            $h = $lh * ($m.Labels.Count + 1) + 10 * $S
            $b.Color = [System.Drawing.Color]::FromArgb(225, $Ink.Back); $G.FillRectangle($b, [single]$X, [single]($Y - $h), [single]($w + 34 * $S), [single]$h)
            $b.Color = $Ink.Text; $G.DrawString($m.Title, $f, $b, [single]($X + 6 * $S), [single]($Y - $h + 4 * $S))
            for ($i = 0; $i -lt $m.Labels.Count; $i++) {
                $yy = $Y - $h + 5 * $S + $lh * ($i + 1)
                $b.Color = [System.Drawing.Color]::FromArgb(255, [System.Drawing.Color]::FromArgb($cols[$i % $cols.Length])); $G.FillRectangle($b, [single]($X + 7 * $S), [single]($yy + 2), [single](12 * $S), [single]($lh - 5))
                $b.Color = $Ink.Text; $G.DrawString($m.Labels[$i], $f, $b, [single]($X + 24 * $S), [single]$yy)
            }
            return
        }
        $w = 300 * $S; $h = 2 * $lh + 20 * $S
        $tw = [Math]::Max($w, $G.MeasureString($m.Title, $f).Width)
        $b.Color = [System.Drawing.Color]::FromArgb(225, $Ink.Back); $G.FillRectangle($b, [single]$X, [single]($Y - $h), [single]($tw + 20 * $S), [single]$h)
        $b.Color = $Ink.Text; $G.DrawString($m.Title, $f, $b, [single]($X + 6 * $S), [single]($Y - $h + 3 * $S))
        $lo = -90.0; $hi = -45.0; $sc = Get-WmScale; $marks = @(@(-80, 'weak'), @(-67, 'OK'), @(-60, 'good'))
        if ($m.Kind -eq 'count') { $lo = 0.0; $hi = 6.0; $sc = Get-WmCountScale; $marks = @(@(1, ''), @(2, ''), @(4, '')) }
        if ($m.Kind -eq 'speed') { $gp = [double]$global:WmApp.Settings.SpeedPct; $lo = 0.0; $hi = 100.0; $sc = Get-WmSpeedScale; $marks = @(@(0, '%'), @((0.5 * $gp), ''), @($gp, 'goal')) }
        $yy = $Y - $h + $lh + 5 * $S
        for ($i = 0; $i -lt $w; $i += 2) { $b.Color = [WifiMap.HeatEngine]::Ramp($lo + ($hi - $lo) * $i / $w, $sc.Stops, $sc.Rgb); $G.FillRectangle($b, [single]($X + 8 * $S + $i), [single]$yy, 2, [single](8 * $S)) }
        $b.Color = $Ink.Text
        $prev = -1000.0
        foreach ($k in $marks) {
            $xx = $X + 8 * $S + $w * ($k[0] - $lo) / ($hi - $lo); $t = ('{0} {1}' -f $k[0], $k[1]).Trim()
            $G.FillRectangle($b, [single]$xx, [single]($yy + 8 * $S), 1, [single](3 * $S))
            $half = $G.MeasureString($t, $f).Width / 2
            $sx = [Math]::Max($xx - $half, $prev); $prev = $sx + 2 * $half
            $G.DrawString($t, $f, $b, [single]$sx, [single]($yy + 10 * $S))
        }
    } finally { $b.Dispose() }
}

function Invoke-WmPaintScreen {
    param($G, $Size)
    $app = $global:WmApp; $p = $app.Project
    $ink = Get-WmMapInk $false; $S = $app.Scale; $v = $script:V
    if (-not $v.Fitted -and $Size.Width -gt 50) {
        $pad = 26 * $S
        $v.Zoom = [Math]::Max(0.02, [Math]::Min(($Size.Width - 2 * $pad) / $p.Width, ($Size.Height - 2 * $pad) / $p.Height))
        $v.X = ($Size.Width - $p.Width * $v.Zoom) / 2; $v.Y = ($Size.Height - $p.Height * $v.Zoom) / 2; $v.Fitted = $true
    }
    Update-WmHeatNow
    $G.Clear($ink.Back)
    Invoke-WmPaintPlan $G $v $ink $S $false
    $pen = New-Object System.Drawing.Pen $ink.Hi, ([single](2 * $S)); $b = New-Object System.Drawing.SolidBrush $ink.Hi
    $f = Get-WmFont 9 $true
    try {
        $z = $v.Zoom; $mx = [single]($v.X + $script:Mouse.X * $z); $my = [single]($v.Y + $script:Mouse.Y * $z)
        $rec = $app.Rec; $t = $script:Tool
        # the walk so far: corner points, and a line to the mouse
        if ($rec.Mode -eq 'walk' -and $rec.Points.Count -gt 0) {
            $last = $null
            foreach ($q in $rec.Points) {
                $x = [single]($v.X + $q.X * $z); $y = [single]($v.Y + $q.Y * $z)
                if ($null -ne $last) { $G.DrawLine($pen, $last[0], $last[1], $x, $y) }
                $G.FillEllipse($b, [single]($x - 5 * $S), [single]($y - 5 * $S), [single](10 * $S), [single](10 * $S)); $last = @($x, $y)
            }
            if ($script:Mouse.In) { $pen.DashStyle = [System.Drawing.Drawing2D.DashStyle]::Dash; $G.DrawLine($pen, $last[0], $last[1], $mx, $my); $pen.DashStyle = [System.Drawing.Drawing2D.DashStyle]::Solid }
        }
        if ($null -ne $rec.Stand) {
            $x = $v.X + $rec.Stand.X * $z; $y = $v.Y + $rec.Stand.Y * $z
            $r = (12 + 5 * [Math]::Sin([datetime]::UtcNow.TimeOfDay.TotalSeconds * 5)) * $S
            $G.DrawEllipse($pen, [single]($x - $r), [single]($y - $r), [single](2 * $r), [single](2 * $r))
            $G.DrawString('hold still ..', $f, $b, [single]($x + 20 * $S), [single]($y - 8 * $S))
        }
        if ($null -ne $t.P1 -and $script:Mouse.In) {
            $q = @{ X = $script:Mouse.X; Y = $script:Mouse.Y }
            if ($t.Name -eq 'wall') { $q = Get-WmSnap $q $t.P1 (-not ([System.Windows.Forms.Control]::ModifierKeys -band [System.Windows.Forms.Keys]::Shift)) }
            $x1 = [single]($v.X + $t.P1.X * $z); $y1 = [single]($v.Y + $t.P1.Y * $z); $x2 = [single]($v.X + $q.X * $z); $y2 = [single]($v.Y + $q.Y * $z)
            if ($t.Name -eq 'area') { $G.DrawRectangle($pen, [Math]::Min($x1, $x2), [Math]::Min($y1, $y2), [Math]::Abs($x2 - $x1), [Math]::Abs($y2 - $y1)) }
            else {
                $G.DrawLine($pen, $x1, $y1, $x2, $y2)
                if ($p.Mpp -gt 0 -and $t.Name -eq 'wall') { $G.DrawString(('{0:N2} m' -f ([Math]::Sqrt([Math]::Pow($q.X - $t.P1.X, 2) + [Math]::Pow($q.Y - $t.P1.Y, 2)) * $p.Mpp)), $f, $b, [single]($x2 + 12 * $S), [single]($y2 + 8 * $S)) }
            }
        }
        if ($app.View.Heat) { Invoke-WmPaintLegend $G $ink (10 * $S) ($Size.Height - 10 * $S) $S }
        if ($p.Demo -or $app.Demo) { $b.Color = $ink.Gw; $G.DrawString('DEMO DATA - simulated, not measured', $f, $b, [single](10 * $S), [single](8 * $S)) }
    } finally { $pen.Dispose(); $b.Dispose() }
    Add-WmScanlines $G (New-Object System.Drawing.Rectangle 0, 0, $Size.Width, $Size.Height)
}

# The current map as a picture on white, with title and colour key.
function New-WmExportPicture {
    $app = $global:WmApp; $p = $app.Project
    Update-WmMap -Now; Update-WmHeatNow
    $z = [Math]::Max(1.0, 1500.0 / [Math]::Max($p.Width, $p.Height))
    $S = [Math]::Max(1.0, $p.Width * $z / 1400.0)
    $m = [int](24 * $S); $top = [int](64 * $S); $extra = 70
    if ($null -ne $script:Map -and $script:Map.Kind -eq 'areas') { $extra = 30 + 16 * $script:Map.Labels.Count }
    $w = [int]($p.Width * $z) + 2 * $m; $h = [int]($p.Height * $z) + $top + [int]($extra * $S)
    $b = New-Object System.Drawing.Bitmap $w, $h
    $b.SetResolution([single](96 * $S), [single](96 * $S))       # text grows with the picture
    $g = [System.Drawing.Graphics]::FromImage($b)
    $br = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::Black)
    try {
        $ink = Get-WmMapInk $true
        $g.Clear($ink.Back); $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
        $title = $p.Name; if ($p.Demo) { $title += '   (DEMO DATA - simulated)' }
        $g.DrawString($title, (Get-WmFont 14 $true), $br, [single]$m, [single](12 * $S))
        $sub = (Get-Date).ToString('yyyy-MM-dd'); if ($p.Mpp -gt 0) { $sub += '   {0:N1} x {1:N1} m' -f ($p.Width * $p.Mpp), ($p.Height * $p.Mpp) }
        $br.Color = $ink.Sub; $g.DrawString($sub, (Get-WmFont 9), $br, [single]$m, [single](40 * $S))
        Invoke-WmPaintPlan $g @{ Zoom = $z; X = $m; Y = $top } $ink $S $true
        if ($app.View.Heat) { Invoke-WmPaintLegend $g $ink ($m - 6 * $S) ($h - 6 * $S) $S }
    } finally { $g.Dispose(); $br.Dispose() }
    $b
}

Export-ModuleMember -Function *-Wm*
