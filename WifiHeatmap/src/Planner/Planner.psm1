# Where to put access points in a building that has no network yet.
#   predicted  walls + distances give the expected signal; the search finds the fewest good places
#   measured   a phone hotspot or spare router is put in a possible place and the signal walked;
#              the best combination of the tried places comes from real measurements, and the same
#              walk teaches the prediction how much this building really dampens

# Typical losses in dB for 2.4 / 5 / 6 GHz. Real walls differ; a test walk corrects them.
$script:Materials = [ordered]@{
    drywall  = @{ Text = 'Plasterboard, thin inner wall'; Loss = @(3, 4, 5) }
    timber   = @{ Text = 'Timber outer wall, log'; Loss = @(6, 9, 10) }
    brick    = @{ Text = 'Brick, light concrete block'; Loss = @(6, 10, 12) }
    concrete = @{ Text = 'Concrete'; Loss = @(13, 22, 26) }
    glass    = @{ Text = 'Window, glass wall'; Loss = @(3, 4, 5) }
    coated   = @{ Text = 'Energy glass (metal coated)'; Loss = @(15, 22, 25) }
    door     = @{ Text = 'Wooden door'; Loss = @(3, 4, 5) }
    metal    = @{ Text = 'Metal, lift, bath with foil'; Loss = @(20, 28, 32) }
}
$script:Job = $null

function Get-WmMaterials { $script:Materials }
function Get-WmBandIndex { param([string]$Band) switch ($Band) { '2.4' { 0 } '6' { 2 } default { 1 } } }

function Get-WmWallSet {
    param([string]$Band)
    $i = Get-WmBandIndex $Band
    $w = New-Object WifiMap.WallSet
    $ws = @($global:WmApp.Project.Walls)
    if ($ws.Count -eq 0) { return $w }
    $w.X1 = [double[]]@($ws | ForEach-Object { $_.X1 }); $w.Y1 = [double[]]@($ws | ForEach-Object { $_.Y1 })
    $w.X2 = [double[]]@($ws | ForEach-Object { $_.X2 }); $w.Y2 = [double[]]@($ws | ForEach-Object { $_.Y2 })
    $w.Loss = [double[]]@($ws | ForEach-Object { $script:Materials[[string]$_.Mat].Loss[$i] })
    $w
}

# -Plain ignores the calibration (used by the simulator).
function Get-WmModel {
    param([string]$Band, [switch]$Plain)
    $p = $global:WmApp.Project; $s = $global:WmApp.Settings
    $m = New-Object WifiMap.Model
    $power = [double]$s.Power5; $f = 5500.0
    if ($Band -eq '2.4') { $power = [double]$s.Power24; $f = 2440.0 } elseif ($Band -eq '6') { $power = [double]$s.Power6; $f = 6200.0 }
    # free-space loss at one metre, and 5 dB for the small antennas of phones and the person holding them
    $m.At1m = $power - (20 * [Math]::Log10($f) - 27.55) - 5
    # with walls drawn the distance part is close to open air; without them it has to include the walls
    $m.Exponent = $(if ($p.Walls.Count -gt 0) { 2.2 } else { 3.0 })
    if (-not $Plain -and $null -ne $p.Model) { $m.Exponent = $p.Model.N; $m.WallScale = $p.Model.K }
    $m.MetersPerPixel = $(if ($p.Mpp -gt 0) { $p.Mpp } else { 20.0 / [Math]::Max($p.Width, $p.Height) })
    $m
}

function Get-WmPlanLayers {
    param([string]$Band)
    $p = $global:WmApp.Project; $g = Get-WmGrid
    $w = Get-WmWallSet $Band; $m = Get-WmModel $Band
    $l = New-Object 'System.Collections.Generic.List[single[]]'
    foreach ($a in $p.Aps) { $l.Add([WifiMap.HeatEngine]::Predict($w, $m, $a.X, $a.Y, $g.W, $g.H, $p.Width, $p.Height)) }
    , $l.ToArray()
}

# The rectangles that need coverage: drawn by the user, else around the walls, else the whole plan.
function Get-WmCoverRects {
    $p = $global:WmApp.Project
    if ($p.Areas.Count -gt 0) { return @($p.Areas) }
    if ($p.Walls.Count -ge 3) {
        $x = @($p.Walls | ForEach-Object { $_.X1; $_.X2 } | Measure-Object -Minimum -Maximum)[0]
        $y = @($p.Walls | ForEach-Object { $_.Y1; $_.Y2 } | Measure-Object -Minimum -Maximum)[0]
        return @(@{ X = $x.Minimum; Y = $y.Minimum; W = ($x.Maximum - $x.Minimum); H = ($y.Maximum - $y.Minimum) })
    }
    @(@{ X = 0.0; Y = 0.0; W = [double]$p.Width; H = [double]$p.Height })
}

function Get-WmPointsIn {
    param($Rects, [int]$Wanted, [double]$Inset = 0)
    $area = 0.0; foreach ($r in $Rects) { $area += $r.W * $r.H }
    $step = [Math]::Sqrt([Math]::Max(1.0, $area) / $Wanted)
    $xs = New-Object System.Collections.Generic.List[double]; $ys = New-Object System.Collections.Generic.List[double]
    foreach ($r in $Rects) {
        $w = $r.W - 2 * $Inset; $h = $r.H - 2 * $Inset
        if ($w -le 0 -or $h -le 0) { continue }
        $nx = [Math]::Max(1, [int]($w / $step)); $ny = [Math]::Max(1, [int]($h / $step))
        for ($j = 0; $j -lt $ny; $j++) { for ($i = 0; $i -lt $nx; $i++) { $xs.Add($r.X + $Inset + ($i + 0.5) * $w / $nx); $ys.Add($r.Y + $Inset + ($j + 0.5) * $h / $ny) } }
    }
    @{ X = $xs.ToArray(); Y = $ys.ToArray() }
}

# Starts the search in the background. Access points placed by hand stay where they are.
function Start-WmPlan {
    $p = $global:WmApp.Project; $s = $global:WmApp.Settings
    if ($p.Mpp -le 0) { throw 'Set the scale of the floor plan first.' }
    $band = [string]$s.PlanBand
    $rects = Get-WmCoverRects
    $j = New-Object WifiMap.PlanJob
    $j.Walls = Get-WmWallSet $band; $j.Model = Get-WmModel $band
    $c = Get-WmPointsIn $rects 1600; $j.CellX = $c.X; $j.CellY = $c.Y
    $a = Get-WmPointsIn $rects 420 ([Math]::Min(0.4 / $p.Mpp, 0.1 * [Math]::Min($rects[0].W, $rects[0].H))); 
    # not inside a wall: there the prediction would see both sides as open
    $ok = @(for ($i = 0; $i -lt $a.X.Length; $i++) { if ($j.Walls.Nearest($a.X[$i], $a.Y[$i]) * $p.Mpp -ge 0.3) { $i } })
    if ($ok.Count -eq 0) { $ok = @(0..($a.X.Length - 1)) }
    $j.CandX = [double[]]@($ok | ForEach-Object { $a.X[$_] }); $j.CandY = [double[]]@($ok | ForEach-Object { $a.Y[$_] })
    $keep = @($p.Aps | Where-Object { -not $_.Auto })
    $j.FixedX = [double[]]@($keep | ForEach-Object { $_.X }); $j.FixedY = [double[]]@($keep | ForEach-Object { $_.Y })
    $j.Target = [double]$s.TargetDbm; $j.Goal = [double]$s.GoalPct / 100.0
    $j.MaxAps = [Math]::Max(0, [int]$s.MaxAps - $keep.Count)
    $script:Job = $j
    $j.Start()
}

function Get-WmPlanJob { $script:Job }
function Stop-WmPlan { if ($null -ne $script:Job) { $script:Job.Cancel = $true; $script:Job = $null } }

# Called when the search is done: puts the found places on the map.
function Complete-WmPlan {
    $j = $script:Job; $script:Job = $null
    if ($j.Error -ne '') { throw $j.Error }
    $p = $global:WmApp.Project
    foreach ($a in @($p.Aps | Where-Object { $_.Auto })) { $p.Aps.Remove($a) }
    foreach ($i in $j.Picked) { [void]$p.Aps.Add(@{ X = $j.CandX[$i]; Y = $j.CandY[$i]; Name = ''; Auto = $true; Channel = 0 }) }
    Update-WmApNames
    Set-WmPlanChannels ([string]$global:WmApp.Settings.PlanBand)
    $j.Coverage
}

function Update-WmApNames { $n = 1; foreach ($a in $global:WmApp.Project.Aps) { $a.Name = 'AP{0}' -f $n; $n++ } }

# ---------------------------------------------------------------- test positions (measured)
function Get-WmActiveRun {
    $r = @($global:WmApp.Project.Runs | Where-Object { $_.Id -eq $global:WmApp.View.Run })
    if ($r.Count -gt 0) { $r[0] } else { $null }
}

function Add-WmRun {
    param([double]$X, [double]$Y)
    $p = $global:WmApp.Project
    $id = 1; foreach ($r in $p.Runs) { if ($r.Id -ge $id) { $id = $r.Id + 1 } }
    $ssid = ''; if ($p.Runs.Count -gt 0) { $ssid = [string]$p.Runs[$p.Runs.Count - 1].Ssid }
    $letter = [string][char](65 + (($id - 1) % 26)); if ($id -gt 26) { $letter += [string][int](($id - 1) / 26) }
    $r = @{ Id = $id; Name = 'Position ' + $letter; X = $X; Y = $Y; Ssid = $ssid }
    [void]$p.Runs.Add($r)
    $global:WmApp.View.Run = $id
    $r
}

function Remove-WmRun {
    param($Run)
    Clear-WmSamples $Run.Id
    $global:WmApp.Project.Runs.Remove($Run)
}

function Get-WmRunField {
    param($Run)
    if ([string]$Run.Ssid -eq '') { return $null }
    $v = Get-WmSampleValues $Run.Id ([string]$Run.Ssid)
    $o = [double]$global:WmApp.Settings.TestOffset
    if ($o -ne 0) { for ($i = 0; $i -lt $v.V.Length; $i++) { if ($v.V[$i] -gt -95) { $v.V[$i] += $o } } }
    , (Get-WmMeasuredField $v)
}

# Compares all tried positions: each alone, then the smallest combination that reaches the goal.
function Update-WmBestRuns {
    $p = $global:WmApp.Project; $global:WmApp.BestRuns = $null
    $runs = New-Object System.Collections.ArrayList; $layers = New-Object 'System.Collections.Generic.List[single[]]'
    foreach ($r in $p.Runs) {
        $f = Get-WmRunField $r
        if ($null -ne $f) { Set-WmAreaMask $f (Get-WmGrid) $true; [void]$runs.Add($r); $layers.Add($f) }
    }
    if ($runs.Count -eq 0) { return $null }
    # every place that at least one walk visited counts
    $all = [WifiMap.HeatEngine]::Max($layers.ToArray())
    $cells = (Get-WmFieldStats $all).Cells
    $single = @(for ($i = 0; $i -lt $runs.Count; $i++) { $s = Get-WmFieldStats $layers[$i]; [pscustomobject]@{ Name = $runs[$i].Name; Share = $s.Target * $s.Cells / [Math]::Max(1, $cells) } })
    $pick = New-Object System.Collections.ArrayList; $cur = $null; $share = 0.0
    $goal = [double]$global:WmApp.Settings.GoalPct / 100.0
    while ($pick.Count -lt $runs.Count -and $share -lt $goal) {
        $bestI = -1; $bestS = $share; $bestF = $null
        for ($i = 0; $i -lt $runs.Count; $i++) {
            if ($pick -contains $i) { continue }
            $f = $layers[$i]
            if ($null -ne $cur) { $f = [WifiMap.HeatEngine]::Max([single[][]]@($cur, $layers[$i])) }
            $st = Get-WmFieldStats $f; $sh = $st.Target * $st.Cells / [Math]::Max(1, $cells)
            if ($sh -gt $bestS + 0.005) { $bestS = $sh; $bestI = $i; $bestF = $f }
        }
        if ($bestI -lt 0) { break }
        [void]$pick.Add($bestI); $cur = $bestF; $share = $bestS
    }
    if ($pick.Count -eq 0) { $pick = @(0); $cur = $layers[0] }
    $global:WmApp.BestRuns = @{ Field = $cur; Share = $share; Names = (@($pick | ForEach-Object { ([string]$runs[$_].Name).Replace('Position ', '') }) -join ' + '); Single = $single; Picked = @($pick | ForEach-Object { $runs[$_].Id }) }
    $global:WmApp.BestRuns
}

# Learns the building's dampening from all test walks together.
function Invoke-WmCalibration {
    $p = $global:WmApp.Project
    if ($p.Mpp -le 0) { throw 'Set the scale of the floor plan first.' }
    $d = New-Object System.Collections.Generic.List[double]; $w = New-Object System.Collections.Generic.List[double]; $v = New-Object System.Collections.Generic.List[double]
    $sets = @{}
    foreach ($r in $p.Runs) {
        foreach ($s in $p.Samples) {
            if ($s.Run -ne $r.Id -or -not $s.Full) { continue }
            $hit = $null
            foreach ($q in $s.R) { if ($q.Ssid -ceq $r.Ssid -and ($null -eq $hit -or $q.Rssi -gt $hit.Rssi)) { $hit = $q } }
            if ($null -eq $hit) { continue }
            if (-not $sets.ContainsKey($hit.Band)) { $sets[$hit.Band] = Get-WmWallSet $hit.Band }
            $dx = $s.X - $r.X; $dy = $s.Y - $r.Y
            $d.Add([Math]::Sqrt($dx * $dx + $dy * $dy) * $p.Mpp); $w.Add($sets[$hit.Band].Between($r.X, $r.Y, $s.X, $s.Y)); $v.Add($hit.Rssi)
        }
    }
    if ($d.Count -lt 8) { throw ('Only {0} usable readings from test walks. Walk through a few rooms with the test device running (at least 8 readings).' -f $d.Count) }
    $c = [WifiMap.HeatEngine]::Calibrate($d.ToArray(), $w.ToArray(), $v.ToArray(), $(if ($p.Walls.Count -gt 0) { 2.2 } else { 3.0 }))
    $p.Model = @{ N = $c[1]; K = $c[2]; Err = $c[3]; Points = $d.Count }
    $p.Model
}

Export-ModuleMember -Function *-Wm*
