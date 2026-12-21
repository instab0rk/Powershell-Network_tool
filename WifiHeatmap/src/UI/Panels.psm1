# The two side panels next to the map: Survey (existing Wi-Fi) and Planner (no network yet).

$script:U = @{}

function Get-WmBandItems { param([bool]$All) if ($All) { @{ Text = 'All bands'; Value = 'all' } }; @{ Text = '2.4 GHz'; Value = '2.4' }; @{ Text = '5 GHz'; Value = '5' }; @{ Text = '6 GHz'; Value = '6' } }

# The speed goal, colours and suggestion controls are the same in both panels.
function New-WmGoalButton { New-WmButton 'Goal' { Read-WmGoal } 262 'Speed of the internet line, and how much of it you want everywhere' }
function New-WmColourDrop { New-WmDrop { @{ Text = 'Colours: speed (% of uplink)'; Value = 'speed' }; @{ Text = 'Colours: signal (dBm)'; Value = 'signal' } } { [string]$global:WmApp.Settings.ColourBy } { param($v) $global:WmApp.Settings.ColourBy = $v; Update-WmPanels; Update-WmMap -Now } }

function New-WmSurveyPanel {
    $app = $global:WmApp
    $side = New-WmSide
    $script:U.SPlan = New-WmLabel '' 'sub'
    $script:U.SWalk = New-WmButton 'Walk' { Switch-WmMeasure 'walk' 0 } 86 'Click where you start, walk straight at an even pace, click at every turn. Readings are spread along your path.'
    $script:U.SStand = New-WmButton 'Stand' { Switch-WmMeasure 'stand' 0 } 86 'Click where you stand and hold still for a few seconds. Most accurate.'
    $script:U.SState = New-WmLabel '' 'sub'; $script:U.SState.MaximumSize = New-Object System.Drawing.Size (Get-WmPx 268), 0
    Add-WmSection $side '1  FLOOR PLAN' @(
        (New-WmRow @((New-WmButton 'Load picture' { Open-WmPlanImage }), (New-WmButton 'Paste' { Import-WmPlanClipboard } 0 'Use the picture on the clipboard'), (New-WmButton 'Blank' { New-WmBlankSheet } 0 'No drawing? Start with an empty sheet in the size of the floor.'))),
        (New-WmRow @((New-WmButton 'Set scale' { Set-WmTool 'scale' } 0 'Click two points and type the real distance between them'))),
        $script:U.SPlan)
    Add-WmSection $side '2  MEASURE' @(
        (New-WmRow @($script:U.SWalk, $script:U.SStand)),
        (New-WmRow @((New-WmButton 'Undo' { Invoke-WmUndo } 86 'Ctrl+Z'), (New-WmButton 'Clear all' { Clear-WmSurvey } 86))),
        $script:U.SState)
    $script:U.SNet = New-WmDrop { Get-WmNetItems } { $global:WmApp.View.Net } { param($v) $global:WmApp.View.Net = $v; $global:WmApp.View.Bssid = ''; Update-WmPanels; Update-WmMap -Now }
    $script:U.SAp = New-WmDrop { Get-WmApItems } { $global:WmApp.View.Bssid } { param($v) $global:WmApp.View.Bssid = $v; Update-WmMap -Now }
    $script:U.SBand = New-WmDrop { Get-WmBandItems $true } { $global:WmApp.View.Band } { param($v) $global:WmApp.View.Band = $v; $global:WmApp.View.Bssid = ''; Update-WmPanels; Update-WmMap -Now }
    $script:U.SMap = New-WmDrop { @{ Text = 'Coverage'; Value = 'signal' }; @{ Text = 'Strongest access point'; Value = 'serving' }; @{ Text = 'Number of access points'; Value = 'count' } } { $global:WmApp.View.Map } { param($v) $global:WmApp.View.Map = $v; Update-WmMap -Now }
    $script:U.SCol = New-WmColourDrop
    Add-WmSection $side '3  SHOW' @($script:U.SCol, $script:U.SMap, $script:U.SNet, $script:U.SBand, $script:U.SAp,
        (New-WmRow @(
            (New-WmCheck 'heat' { $global:WmApp.View.Heat } { param($v) $global:WmApp.View.Heat = $v; Update-WmMap }),
            (New-WmCheck 'points' { $global:WmApp.View.Points } { param($v) $global:WmApp.View.Points = $v; Update-WmMap }),
            (New-WmCheck 'walls' { $global:WmApp.View.Walls } { param($v) $global:WmApp.View.Walls = $v; Update-WmMap }))))
    $script:U.SStats = New-WmLabel '' ''; $script:U.SStats.MaximumSize = New-Object System.Drawing.Size (Get-WmPx 272), 0
    $script:U.SGoal = New-WmGoalButton
    $script:U.SMain = New-WmButton 'Fixed AP' { Switch-WmTool 'main' } 0 'Click where the first access point (router) is. It stays there; the others are planned around it.'
    $script:U.SGo = New-WmButton 'Suggest places' { Start-WmSuggest } 0 'Where access points should go to reach the goal everywhere, based on this survey'
    Add-WmSection $side '4  RESULT' @($script:U.SGoal, (New-WmRow @($script:U.SMain, $script:U.SGo)), $script:U.SStats, (New-WmRow @((New-WmButton 'Save picture' { Export-WmPicture }), (New-WmButton 'Save CSV' { Export-WmCsv }))))
    $side
}

function New-WmPlannerPanel {
    $side = New-WmSide
    $script:U.PWall = New-WmButton 'Walls' { Switch-WmTool 'wall' } 60 'Click corner to corner. Right-click or Esc ends the line. Ends snap together; hold Shift for free angles.'
    $script:U.PArea = New-WmButton 'Area' { Switch-WmTool 'area' } 54 'Drag a box around what needs coverage. Several boxes are fine. Without a box, everything inside the walls counts.'
    $script:U.PErase = New-WmButton 'Erase' { Switch-WmTool 'erase' } 60 'Click a wall, area, access point or test position to remove it'
    $script:U.PScale = New-WmButton 'Scale' { Switch-WmTool 'scale' } 60 'Click two points and type the real distance between them'
    $script:U.PMat = New-WmDrop { foreach ($k in (Get-WmMaterials).Keys) { $m = (Get-WmMaterials)[$k]; @{ Text = ('{0} (-{1} dB)' -f $m.Text, $m.Loss[(Get-WmBandIndex $global:WmApp.Settings.PlanBand)]); Value = $k } } } { $global:WmApp.View.Material } { param($v) $global:WmApp.View.Material = $v; Set-WmTool 'wall' } 262 'Material of the walls you draw next'
    $script:U.PPlan = New-WmLabel '' 'sub'
    Add-WmSection $side '1  BUILDING' @((New-WmRow @($script:U.PWall, $script:U.PArea, $script:U.PErase, $script:U.PScale)), $script:U.PMat, $script:U.PPlan)

    $script:U.TNew = New-WmButton 'New position' { Switch-WmTool 'test' } 0 'Click the map where the phone hotspot or spare router stands'
    $script:U.TRun = New-WmDrop { Get-WmRunItems } { $global:WmApp.View.Run } { param($v) $global:WmApp.View.Run = $v; $global:WmApp.View.PlanMap = 'test'; Stop-WmMeasure; Update-WmPanels; Update-WmMap -Now }
    $script:U.TNet = New-WmDrop { Get-WmTestNetItems } { $r = Get-WmActiveRun; if ($null -ne $r) { [string]$r.Ssid } else { '' } } { param($v) $r = Get-WmActiveRun; if ($null -eq $r) { throw 'Add a position first.' }; $r.Ssid = $v; $global:WmApp.Dirty = $true; Update-WmPanels; Update-WmMap -Now } 262 'The network name of the test device'
    $script:U.TWalk = New-WmButton 'Walk' { Switch-WmMeasure 'walk' $global:WmApp.View.Run } 60 'Walk the floor while the test device is running'
    $script:U.TStand = New-WmButton 'Stand' { Switch-WmMeasure 'stand' $global:WmApp.View.Run } 60
    $script:U.TState = New-WmLabel '' 'sub'; $script:U.TState.MaximumSize = New-Object System.Drawing.Size (Get-WmPx 268), 0
    Add-WmSection $side '2  TEST WALK (phone hotspot)' @((New-WmRow @($script:U.TNew, $script:U.TWalk, $script:U.TStand)), $script:U.TRun, $script:U.TNet,
        (New-WmRow @((New-WmButton 'Compare' { Invoke-WmCompare } 0 'Which of the tried positions, or which combination, covers the floor'), (New-WmButton 'Calibrate' { Invoke-WmCalibrateUi } 0 'Teach the prediction how much this building dampens, from your test walks'), (New-WmButton 'Undo' { Invoke-WmUndo }))),
        $script:U.TState)

    $script:U.PBand = New-WmDrop { Get-WmBandItems $false } { [string]$global:WmApp.Settings.PlanBand } { param($v) $global:WmApp.Settings.PlanBand = $v; Update-WmDrop $script:U.PMat; Update-WmGoalChange }
    $script:U.PGo = New-WmButton 'Suggest places' { Start-WmSuggest } 0 'Finds the fewest access points that reach the goal. Those you placed by hand stay.'
    $script:U.PAdd = New-WmButton 'Add AP' { Switch-WmTool 'ap' } 0 'Place an access point yourself. Drag it to move it.'
    $script:U.PWidth = New-WmDrop { foreach ($w in 20, 40, 80, 160) { @{ Text = ('{0} MHz wide channels' -f $w); Value = $w } } } { [int]$global:WmApp.Settings.WidthMHz } { param($v) $global:WmApp.Settings.WidthMHz = [int]$v; Update-WmGoalChange } 262 'Wider is faster but there are fewer free channels. 2.4 GHz always uses 20 MHz.'
    $script:U.PGoal = New-WmGoalButton
    $script:U.PNeed = New-WmLabel '' 'sub'; $script:U.PNeed.MaximumSize = New-Object System.Drawing.Size (Get-WmPx 268), 0
    $script:U.PMain = New-WmButton 'Fixed AP' { Switch-WmTool 'main' } 0 'Click where the first access point (router) is, if there is one that cannot be moved.'
    Add-WmSection $side '3  ACCESS POINTS' @($script:U.PGoal, $script:U.PNeed, $script:U.PBand, $script:U.PWidth,
        (New-WmStepper 'Of the floor' { [int]$global:WmApp.Settings.CoverPct } { param($v) $global:WmApp.Settings.CoverPct = [int]$v } 1 50 100 '%' 140 'How much of the floor must reach the goal. The last few percent are often corners behind a wall and can cost an extra access point.'),
        (New-WmStepper 'At most' { [int]$global:WmApp.Settings.MaxAps } { param($v) $global:WmApp.Settings.MaxAps = [int]$v } 1 1 20 'APs' 140 'Including the fixed one'),
        (New-WmRow @($script:U.PMain, $script:U.PAdd, (New-WmButton 'Clear' { Clear-WmAps }), $script:U.PGo)))

    $script:U.PMap = New-WmDrop { @{ Text = 'Predicted coverage'; Value = 'signal' }; @{ Text = 'Predicted: strongest AP'; Value = 'areas' }; @{ Text = 'Measured: chosen test position'; Value = 'test' }; @{ Text = 'Measured: best combination'; Value = 'best' } } { $global:WmApp.View.PlanMap } { param($v) $global:WmApp.View.PlanMap = $v; if ($v -eq 'best') { [void](Update-WmBestRuns) }; Update-WmPanels; Update-WmMap -Now }
    $script:U.PStats = New-WmLabel '' ''; $script:U.PStats.MaximumSize = New-Object System.Drawing.Size (Get-WmPx 272), 0
    $script:U.PCol = New-WmColourDrop
    Add-WmSection $side '4  RESULT' @($script:U.PCol, $script:U.PMap, $script:U.PStats, (New-WmRow @((New-WmButton 'Save picture' { Export-WmPicture }), (New-WmButton 'Copy list' { Copy-WmApList }))))
    $side
}

# ---------------------------------------------------------------- choices in the drop-downs
function Get-WmNetItems {
    @{ Text = "This PC's connection"; Value = '*link' }
    @{ Text = 'Any network'; Value = '*any' }
    $seen = @{}
    foreach ($n in (Get-WmHeardNetworks 0)) { if ($n.Ssid -ne '' -and -not $seen.ContainsKey($n.Ssid)) { $seen[$n.Ssid] = 1; @{ Text = $n.Ssid; Value = $n.Ssid } } }
}
function Get-WmApItems {
    @{ Text = 'All access points'; Value = '' }
    $v = $global:WmApp.View
    foreach ($n in (Get-WmHeardNetworks 0)) {
        if ($v.Net[0] -ne '*' -and $n.Ssid -cne $v.Net) { continue }
        if ($v.Band -ne 'all' -and $n.Band -ne $v.Band) { continue }
        @{ Text = ('{0} ch{1} {2}' -f $n.Bssid, $n.Channel, $n.Ssid); Value = $n.Bssid }
    }
}
function Get-WmRunItems {
    if ($global:WmApp.Project.Runs.Count -eq 0) { return @{ Text = 'no position yet'; Value = 0 } }
    foreach ($r in $global:WmApp.Project.Runs) { @{ Text = ('{0}  ({1} readings)' -f $r.Name, @($global:WmApp.Project.Samples | Where-Object { $_.Run -eq $r.Id }).Count); Value = $r.Id } }
}
function Get-WmTestNetItems {
    @{ Text = 'choose its network ..'; Value = '' }
    $r = Get-WmActiveRun; $seen = @{}
    if ($null -ne $r -and [string]$r.Ssid -ne '') { $seen[[string]$r.Ssid] = 1; @{ Text = [string]$r.Ssid; Value = [string]$r.Ssid } }
    if ($global:WmApp.Demo -and -not $seen.ContainsKey('TestHotspot')) { $seen['TestHotspot'] = 1; @{ Text = 'TestHotspot'; Value = 'TestHotspot' } }
    $l = Get-WmLastScan
    if ($null -ne $l) { foreach ($n in ($l.Readings | Sort-Object Rssi -Descending)) { if ($n.Ssid -ne '' -and -not $seen.ContainsKey($n.Ssid)) { $seen[$n.Ssid] = 1; @{ Text = ('{0}' -f $n.Ssid); Value = $n.Ssid } } } }
}

# ---------------------------------------------------------------- actions
function Switch-WmTool { param([string]$Name) if ((Get-WmTool) -eq $Name) { Set-WmTool '' } else { Set-WmTool $Name } }

function Switch-WmMeasure {
    param([string]$Mode, [int]$Run)
    $app = $global:WmApp
    if ($app.Rec.Mode -eq $Mode) { Complete-WmMeasure; return }
    if ($app.Page -eq 'plan') {
        $r = Get-WmActiveRun
        if ($null -eq $r) { throw 'First press New position and click where the test device stands.' }
        if ([string]$r.Ssid -eq '') { throw 'Choose the network of the test device first.' }
        $app.View.PlanMap = 'test'
    }
    $st = Get-WmWifiState
    if ($st.Colour -eq 'Bad') { throw ('Cannot measure: ' + $st.Text) }
    Set-WmTool ''
    # the map of the PC's own connection stays empty when it has none
    if ($Run -eq 0 -and $app.View.Net -eq '*link' -and $null -eq $st.Link) { $app.View.Net = '*any' }
    Start-WmMeasure $Mode $Run
    & $app.SetStatus ''
    Set-WmTool ''
    Update-WmMap -Now
}

function Invoke-WmUndo {
    $run = $(if ($global:WmApp.Page -eq 'plan') { [int]$global:WmApp.View.Run } else { 0 })
    if (Undo-WmMeasure $run) { $global:WmApp.Dirty = $true }
    Update-WmPanels; Update-WmMap -Now
}

function Clear-WmSurvey {
    $n = @($global:WmApp.Project.Samples | Where-Object { $_.Run -eq 0 }).Count
    if ($n -eq 0) { return }
    if ((Show-WmMessage 'Clear measurements' ('Delete all {0} survey readings of this floor? Test walks in the planner are kept.' -f $n) @('Delete', 'Cancel')) -ne 'Delete') { return }
    Stop-WmMeasure; Clear-WmSamples 0; $global:WmApp.Dirty = $true
    Update-WmPanels; Update-WmMap -Now
}

function Clear-WmAps { foreach ($a in @($global:WmApp.Project.Aps | Where-Object { -not $_.Main })) { $global:WmApp.Project.Aps.Remove($a) }; Update-WmApNames; $global:WmApp.Dirty = $true; Update-WmPanels; Update-WmMap -Now }

# ---------------------------------------------------------------- goal and automatic suggestion
function Read-WmGoal {
    $s = $global:WmApp.Settings
    $r = Read-WmInput 'Speed goal' 'The speed one device should get everywhere on the floor.' @(@{ Key = 'U'; Label = 'Internet line (uplink), Mbps'; Value = $s.UplinkMbps }, @{ Key = 'P'; Label = 'Wanted everywhere, percent of it'; Value = $s.SpeedPct })
    if ($null -eq $r) { return $false }
    $u = ConvertTo-WmNumber $r.U; $q = ConvertTo-WmNumber $r.P
    if ($null -eq $u -or $u -lt 1 -or $u -gt 100000 -or $null -eq $q -or $q -lt 5 -or $q -gt 100) { throw 'Type the speed in Mbps and a percentage from 5 to 100.' }
    $s.UplinkMbps = [int]$u; $s.SpeedPct = [int]$q; $s.UplinkSet = $true
    Export-WmSettings; Update-WmGoalChange
}

# Goal, band or width changed: colours follow at once, and suggestions are searched again.
function Update-WmGoalChange {
    $app = $global:WmApp
    & $app.SetReadout ''
    Update-WmPanels; Update-WmMap -Now
    if (-not (Get-WmGoal).Possible) { & $app.SetStatus (Get-WmGoalText) 'Bad'; return }
    if (@($app.Project.Aps | Where-Object { $_.Auto }).Count -gt 0) { Start-WmSuggest }
    elseif ($app.Project.Aps.Count -gt 0) { Set-WmPlanChannels ([string]$app.Settings.PlanBand) }
}

# End of a walk or of standing readings.
function Complete-WmMeasure {
    $n = $global:WmApp.Rec.Count
    Stop-WmMeasure; Save-WmNow; Set-WmTool ''; Update-WmMap -Now
    if ($n -gt 0 -and $global:WmApp.Settings.AutoSuggest) { Start-WmSuggest }
}

# The click on the map for the access point that cannot be moved.
function Set-WmMainAp {
    param($Q)
    $app = $global:WmApp; $p = $app.Project
    $old = Get-WmMainAp; if ($null -ne $old) { $p.Aps.Remove($old) }
    $p.Aps.Insert(0, @{ X = $Q.X; Y = $Q.Y; Name = ''; Auto = $false; Channel = 0; Main = $true })
    Update-WmApNames; Set-WmTool ''; $app.Dirty = $true
    if ($null -ne $p.Model) { foreach ($k in 'MainBssid', 'MainSsid', 'MainBand', 'MainA', 'MainChannel') { $p.Model.Remove($k) } }
    Set-WmPlanChannels ([string]$app.Settings.PlanBand)
    Update-WmMap -Now
    if ($app.Settings.AutoSuggest -and @($p.Samples | Where-Object { $_.Full }).Count -gt 0) { Start-WmSuggest }
}

# Learns from the readings, then searches. Asks only for what it cannot know.
function Start-WmSuggest {
    $app = $global:WmApp; $p = $app.Project
    if ($null -ne (Get-WmPlanJob)) { Stop-WmPlan; Update-WmPanels; return }
    if ($p.Mpp -le 0) { Set-WmTool 'scale'; & $app.SetStatus 'Set the scale first, then press Suggest places.' 'Gw'; return }
    # asking for the uplink starts this again by itself only when suggestions exist already
    if (-not $app.Settings.UplinkSet) { if ((Read-WmGoal) -eq $false) { & $app.SetStatus 'No suggestion yet: set the speed goal first.' 'Gw'; return }; if ($null -ne (Get-WmPlanJob)) { return } }
    if ($app.Page -eq 'survey' -and $null -eq (Get-WmMainAp)) {
        Set-WmTool 'main'; & $app.SetStatus 'Readings saved. One click left: where is the first access point?' 'Gw'; return
    }
    Set-WmTool ''
    $why = ''
    try { [void](Invoke-WmCalibration) } catch { if (@($p.Samples).Count -gt 0) { $why = ' (typical wall values)' } }
    $app.Dirty = $true; $app.PlanNote = $why
    if ($app.Page -eq 'survey') {
        # judge your own network, not the neighbours'
        if ($null -ne $p.Model -and [string]$p.Model.MainSsid -ne '' -and $app.View.Net -eq '*any') { $app.View.Net = [string]$p.Model.MainSsid }
        $f = Get-WmMeasuredField (Get-WmSampleValues 0 $app.View.Net '' 'all' -Speed)
        if ($null -ne $f) {
            Set-WmAreaMask $f (Get-WmGrid) $true
            $ok = [WifiMap.HeatEngine]::Stats($f, [double[]]@([double]$app.Settings.SpeedPct))[0]
            if ($ok -ge $app.Settings.CoverPct / 100.0) {
                foreach ($a in @($p.Aps | Where-Object { $_.Auto })) { $p.Aps.Remove($a) }
                & $app.SetStatus ('The goal is already met on {0:N0}% of what you walked. No change needed.' -f (100 * $ok)) 'Ok'
                Update-WmPanels; Update-WmMap -Now; return
            }
        }
    }
    Start-WmPlanUi
}

function Start-WmPlanUi {
    Start-WmPlan
    $global:WmApp.View.PlanMap = 'signal'
    Update-WmPanels
}

# Timer: is the search done?
function Update-WmPlanUi {
    $j = Get-WmPlanJob
    if ($null -eq $j) { return }
    if (-not $j.Done) { $script:U.PGo.Text = 'Stop ({0}%)' -f $j.Progress; $script:U.SGo.Text = $script:U.PGo.Text; return }
    $c = Complete-WmPlan
    $global:WmApp.Dirty = $true
    $app = $global:WmApp; $new = @($app.Project.Aps | Where-Object { $_.Auto }).Count; $all = $app.Project.Aps.Count
    $what = $(if ($all -gt $new) { '{0} new access point(s), {1} kept' -f $new, ($all - $new) } else { '{0} access point(s)' -f $new })
    $end = [string]$app.PlanNote + $(if ($app.Page -eq 'survey') { '. Result: Planner tab.' } else { '' })
    if ($c -ge $app.Settings.CoverPct / 100.0) { & $app.SetStatus ('Suggested: {0}. {1:N0}% of the floor at goal{2}' -f $what, [Math]::Floor(100 * $c), $end) 'Ok' }
    else { & $app.SetStatus ('{0}: only {1:N0}% of the floor at goal. Allow more APs{2}' -f $what, [Math]::Floor(100 * $c), $end) 'Gw' }
    Update-WmPanels; Update-WmMap -Now
}

function Invoke-WmCompare {
    $b = Update-WmBestRuns
    if ($null -eq $b) { throw 'No test walk to compare yet.' }
    $global:WmApp.View.PlanMap = 'best'
    Update-WmPanels; Update-WmMap -Now
}

function Invoke-WmCalibrateUi {
    $m = Invoke-WmCalibration
    $global:WmApp.Dirty = $true; $global:WmApp.View.PlanMap = 'signal'
    & $global:WmApp.SetStatus ('Calibrated from {0} readings: distance factor {1:N1}, walls x{2:N1}, typically {3:N0} dB off. Now press Suggest places.' -f $m.Points, $m.N, $m.K, $m.Err) 'Ok'
    Update-WmPanels; Update-WmMap -Now
}

function Get-WmApListText {
    $p = $global:WmApp.Project; $o = New-Object System.Collections.ArrayList
    foreach ($a in $p.Aps) { [void]$o.Add(('{0}  {1,5:N1} m right {2,5:N1} m down  ch {3}{4}' -f $a.Name, ($a.X * $p.Mpp), ($a.Y * $p.Mpp), $a.Channel, $(if ($a.Auto) { '' } else { '  (by hand)' }))) }
    $o -join "`r`n"
}
function Copy-WmApList {
    if ($global:WmApp.Project.Aps.Count -eq 0) { throw 'No access points on the map yet.' }
    [System.Windows.Forms.Clipboard]::SetText((Get-WmApListText)); & $global:WmApp.SetStatus 'List copied. Distances are from the top left corner of the plan.' 'Ok'
}

# ---------------------------------------------------------------- texts and button states
function Get-WmHint {
    $app = $global:WmApp; $p = $app.Project; $rec = $app.Rec
    switch (Get-WmTool) {
        'scale' { return 'SCALE: click two points with a known distance, for example both ends of a wall.' }
        'wall' { return 'WALLS: click corner to corner. Right-click or Esc ends the line.' }
        'area' { return 'AREA: drag a box around what needs coverage.' }
        'main' { return 'FIXED AP: click where the first access point (router) is. It stays there; the rest is planned around it.' }
        'ap' { return 'ADD AP: click where the access point goes. Esc when done.' }
        'test' { return 'NEW POSITION: click where the phone hotspot or spare router stands.' }
        'erase' { return 'ERASE: click what to remove. Esc when done.' }
    }
    if ($rec.Mode -eq 'walk') {
        if ($rec.Points.Count -eq 0) { return 'WALK: go to your starting point and click it on the map.' }
        return 'WALK: go straight at an even pace, click where you are at every turn or stop. Esc when done. ({0} readings, {1} waiting for your next click)' -f $rec.Count, $rec.Wait.Count
    }
    if ($rec.Mode -eq 'stand') { if ($null -ne $rec.Stand) { return 'STAND: hold still ..' }; return 'STAND: click where you are. Esc when done.' }
    if ($app.Page -eq 'survey') {
        if ($p.Blank -and $p.Samples.Count -eq 0) { return 'Start with a picture of the floor plan, or walk on the blank sheet.' }
        if ($p.Mpp -le 0) { return 'Next: Set scale, so distances are right.' }
        if (@($p.Samples | Where-Object { $_.Run -eq 0 }).Count -eq 0) { return 'Next: press Walk (or Stand) to measure.' }
    } else {
        if ($p.Mpp -le 0) { return 'Next: Scale - click two points and type the distance.' }
        if ($p.Walls.Count -eq 0 -and $p.Aps.Count -eq 0 -and $p.Runs.Count -eq 0) { return 'Next: draw the walls, then Suggest places. Best result: also do a test walk with a phone hotspot.' }
        if ($p.Runs.Count -gt 0 -and $null -eq $p.Model -and $p.Walls.Count -gt 0) { return 'Tip: Calibrate makes the prediction follow your test walk.' }
    }
    'Wheel: zoom.  Right button: move the map.'
}

function Get-WmPlanText {
    $p = $global:WmApp.Project
    if ($p.Mpp -gt 0) { '{0:N1} x {1:N1} m' -f ($p.Width * $p.Mpp), ($p.Height * $p.Mpp) } else { 'scale not set' }
}

function Update-WmStats {
    $app = $global:WmApp; $app.StatsDirty = $false
    $m = Get-WmMap; $t = 'Nothing to show yet.'
    if ($null -ne $m -and $m.Kind -eq 'speed') {
        $g = [double]$app.Settings.SpeedPct; $u = [double]$app.Settings.UplinkMbps; $p = $app.Project
        $s = [WifiMap.HeatEngine]::Stats($m.Field, [double[]]@($g, ($g / 2)))
        $t = "{0,3:N0}%  of the floor at goal`n{1,3:N0}%  at half of it or more`nweakest {2:N0}% = {3:N0} Mbps" -f [Math]::Floor(100 * $s[0]), [Math]::Floor(100 * $s[1]), $s[2], ($s[2] / 100 * $u)
        $lo = [WifiMap.HeatEngine]::LowestCell($m.Field)
        if ($p.Mpp -gt 0 -and $lo -ge 0) { $t += "`n     at {0:N1} m, {1:N1} m" -f ((($lo % $m.W) + 0.5) / $m.W * $p.Width * $p.Mpp), (([Math]::Floor($lo / $m.W) + 0.5) / $m.H * $p.Height * $p.Mpp) }
    } elseif ($null -ne $m) {
        if ($m.Kind -eq 'signal') {
            $s = Get-WmFieldStats $m.Field; $p = $app.Project
            $lo = [WifiMap.HeatEngine]::LowestCell($m.Field)
            $where = ''
            if ($p.Mpp -gt 0 -and $lo -ge 0) { $where = "`n     at {0:N1} m, {1:N1} m" -f ((($lo % $m.W) + 0.5) / $m.W * $p.Width * $p.Mpp), (([Math]::Floor($lo / $m.W) + 0.5) / $m.H * $p.Height * $p.Mpp) }
            $t = "{0,3:N0}%  good    from -60 dBm`n{1,3:N0}%  OK      from -67 dBm`n{2,3:N0}%  usable  from -75 dBm`nweakest {3:N0} dBm{4}" -f (100 * $s.Good), (100 * $s.Ok), (100 * $s.Slow), $s.Min, $where
            if ($app.Page -eq 'plan') { $t = ("{0,3:N0}%  reaches {1} dBm`n" -f (100 * $s.Target), [Math]::Ceiling((Get-WmTargetDbm))) + $t }
        } else { $t = $m.Title }
    }
    if ($app.Page -eq 'survey') {
        $new = @($app.Project.Aps | Where-Object { $_.Auto })
        if ($new.Count -gt 0) { $t += "`nSuggested places:"; foreach ($a in $new) { $t += "`n{0,-5}{1:N1} m, {2:N1} m  ch {3}" -f $a.Name, ($a.X * $app.Project.Mpp), ($a.Y * $app.Project.Mpp), $a.Channel } }
        Set-WmBlock $script:U.SStats $t
    }
    else {
        $b = $app.BestRuns
        if ($app.View.PlanMap -eq 'best' -and $null -ne $b) {
            $t = "Reaches {0:N0} Mbps where walked:`n" -f (Get-WmGoal).Mbps
            foreach ($x in ($b.Single | Sort-Object Share -Descending)) { $t += "{0,3:N0}%  {1}`n" -f (100 * $x.Share), $x.Name }
            $t += "Best: {0}  ({1:N0}%)" -f $b.Names, (100 * $b.Share)
        } elseif ($app.View.PlanMap -in 'signal', 'areas' -and $app.Project.Aps.Count -gt 0 -and $app.Project.Mpp -gt 0) {
            $t += "`n"
            foreach ($a in $app.Project.Aps) { $t += "`n{0,-5}{1:N1} m, {2:N1} m  ch {3}" -f $a.Name.Replace(' fixed', '*'), ($a.X * $app.Project.Mpp), ($a.Y * $app.Project.Mpp), $a.Channel }
            $t += "`n(from the top left corner)"
        }
        Set-WmBlock $script:U.PStats $t
    }
}

function Update-WmPanels {
    $app = $global:WmApp; $p = $app.Project; $rec = $app.Rec
    if ($null -eq $script:U.SPlan -or $null -eq $script:U.PGo) { return }
    $tool = Get-WmTool
    if ($app.SetHint) { & $app.SetHint (Get-WmHint) }
    foreach ($b in $script:U.SGoal, $script:U.PGoal) { $b.Text = 'Goal: {0}% of {1:N0} Mbps ..' -f $app.Settings.SpeedPct, $app.Settings.UplinkMbps }
    if ($null -eq (Get-WmPlanJob)) { $script:U.PGo.Text = 'Suggest places'; $script:U.SGo.Text = 'Suggest places' }
    Set-WmButtonOn $script:U.SMain ($tool -eq 'main')
    $script:U.PNeed.Text = Get-WmGoalText
    if ($app.Page -eq 'survey') {
        $n = @($p.Samples | Where-Object { $_.Run -eq 0 -and $_.Full }).Count
        $k = @($p.Samples | Where-Object { $_.Run -eq 0 -and -not $_.Full }).Count
        $script:U.SPlan.Text = Get-WmPlanText
        $script:U.SState.Text = '{0} scans, {1} readings of your connection' -f $n, $k
        Set-WmButtonOn $script:U.SWalk ($rec.Mode -eq 'walk'); Set-WmButtonOn $script:U.SStand ($rec.Mode -eq 'stand')
        $script:U.SWalk.Text = $(if ($rec.Mode -eq 'walk') { 'Finish' } else { 'Walk' }); $script:U.SStand.Text = $(if ($rec.Mode -eq 'stand') { 'Finish' } else { 'Stand' })
        foreach ($d in 'SCol', 'SMap', 'SNet', 'SBand', 'SAp') { Update-WmDrop $script:U[$d] }
    } elseif ($app.Page -eq 'plan') {
        foreach ($q in @(@('PWall', 'wall'), @('PArea', 'area'), @('PErase', 'erase'), @('PScale', 'scale'), @('TNew', 'test'), @('PAdd', 'ap'), @('PMain', 'main'))) { Set-WmButtonOn $script:U[$q[0]] ($tool -eq $q[1]) }
        Set-WmButtonOn $script:U.TWalk ($rec.Mode -eq 'walk'); Set-WmButtonOn $script:U.TStand ($rec.Mode -eq 'stand')
        $script:U.TWalk.Text = $(if ($rec.Mode -eq 'walk') { 'Finish' } else { 'Walk' }); $script:U.TStand.Text = $(if ($rec.Mode -eq 'stand') { 'Finish' } else { 'Stand' })
        $script:U.PPlan.Text = '{0}, {1} walls, {2}' -f (Get-WmPlanText), $p.Walls.Count, $(if ($p.Areas.Count -gt 0) { '{0} area(s)' -f $p.Areas.Count } else { 'whole building' })
        $script:U.TState.Text = $(if ($null -ne $p.Model) { 'Calibrated: distance {0:N1}, walls x{1:N1}, {2:N0} dB off' -f $p.Model.N, $p.Model.K, $p.Model.Err } else { 'Not calibrated: typical values are used' })
        foreach ($d in 'PMat', 'TRun', 'TNet', 'PBand', 'PWidth', 'PCol', 'PMap') { Update-WmDrop $script:U[$d] }
    }
    $app.StatsDirty = $true
}

Export-ModuleMember -Function *-Wm*
