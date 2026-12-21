# Turns measurements or predictions into a grid of values ("field") and that into colours.

$script:Unheard = -95.0        # value for an access point that a full scan did not hear

# The scale from the Wi-Fi walk test in Network tool: green from -60 dBm, yellow -67, orange -75, red from -80.
$script:Scales = @{
    classic = @{ Stops = [double[]]@(-90, -80, -75, -67, -60, -45); Rgb = [int[]]@(0x8E1420, 0xE62828, 0xFF8C00, 0xF0DC28, 0x28DC5A, 0x0FA544) }
    viridis = @{ Stops = [double[]]@(-90, -80, -75, -67, -60, -45); Rgb = [int[]]@(0x2D0B45, 0x46327E, 0x365C8D, 0x1FA187, 0x7AD151, 0xFDE725) }
}
$script:Areas = [int[]]@(0x4E9BE6, 0xF0A030, 0x5FC46B, 0xD9609A, 0x9C7BE0, 0x35C2C2, 0xD8CF45, 0xE0684A, 0x8FA3B8, 0xB88A5A)
$script:CountScale = @{ Stops = [double[]]@(0, 1, 2, 4, 6); Rgb = [int[]]@(0x8E1420, 0xFF8C00, 0xF0DC28, 0x28DC5A, 0x0FA544) }

function Get-WmScale { $n = [string]$global:WmApp.Settings.Colours; if (-not $script:Scales.ContainsKey($n)) { $n = 'classic' }; $script:Scales[$n] }
function Get-WmCountScale { $script:CountScale }
function Get-WmAreaColours { , $script:Areas }

function Get-WmSignalWord {
    param([double]$Dbm)
    if ($Dbm -ge -60) { 'good' } elseif ($Dbm -ge -67) { 'OK' } elseif ($Dbm -ge -75) { 'slow' } else { 'weak' }
}

function Get-WmGrid {
    $p = $global:WmApp.Project
    $k = 180.0 / [Math]::Max($p.Width, $p.Height)
    @{ W = [Math]::Max(8, [int]($p.Width * $k)); H = [Math]::Max(8, [int]($p.Height * $k)) }
}

function Get-WmRadiusPx {
    $p = $global:WmApp.Project
    if ($p.Mpp -gt 0) { return [double]$global:WmApp.Settings.RadiusM / $p.Mpp }
    [Math]::Max($p.Width, $p.Height) * 0.22
}

# The value of each sample for a network choice. Returns X, Y, V arrays.
#   Net: '*link' this PC's connection, '*any' every network, else a network name
function Get-WmSampleValues {
    param([int]$Run = 0, [string]$Net = '*any', [string]$Bssid = '', [string]$Band = 'all', [switch]$Count, [switch]$Speed)
    $sm = $null; if ($Speed) { $sm = Get-WmSpeedModel }
    $off = $(if ($Run -gt 0) { [double]$global:WmApp.Settings.TestOffset } else { 0.0 })
    $xs = New-Object System.Collections.Generic.List[double]; $ys = New-Object System.Collections.Generic.List[double]; $vs = New-Object System.Collections.Generic.List[double]
    foreach ($s in $global:WmApp.Project.Samples) {
        if ($s.Run -ne $Run) { continue }
        if (($Net -eq '*link') -eq [bool]$s.Full) { continue }
        $v = $(if ($Speed) { 0.0 } else { $script:Unheard }); $n = 0
        foreach ($r in $s.R) {
            if ($Net[0] -ne '*' -and $r.Ssid -cne $Net) { continue }
            if ($Bssid -ne '' -and $r.Bssid -ne $Bssid) { continue }
            if ($Band -ne 'all' -and $Net -ne '*link' -and $r.Band -ne $Band) { continue }
            if ($r.Rssi -ge -75) { $n++ }
            if ($Speed) {
                $b = [string]$r.Band; if ($b -eq '' -or $b -eq '?') { $b = [string]$global:WmApp.Settings.PlanBand }
                # a test hotspot stands in for a real access point, so there the planned width counts
                $x = $sm.Share($r.Rssi + $off, (Get-WmWidth $b $(if ($Run -gt 0) { 0 } else { $r.WidthMHz })))
                if ($x -gt $v) { $v = $x }
            } elseif ($r.Rssi -gt $v) { $v = $r.Rssi }
        }
        $xs.Add($s.X); $ys.Add($s.Y)
        if ($Count) { $vs.Add($n) } else { $vs.Add($v) }
    }
    @{ X = $xs.ToArray(); Y = $ys.ToArray(); V = $vs.ToArray() }
}

function Get-WmMeasuredField {
    param($Values)
    if ($Values.X.Length -eq 0) { return $null }
    $p = $global:WmApp.Project; $g = Get-WmGrid
    , [WifiMap.HeatEngine]::Interpolate($Values.X, $Values.Y, $Values.V, $g.W, $g.H, $p.Width, $p.Height, (Get-WmRadiusPx), 2)
}

# Networks and access points in the measurements of a run, strongest first.
function Get-WmHeardNetworks {
    param([int]$Run = 0)
    $h = @{}
    foreach ($s in $global:WmApp.Project.Samples) {
        if ($s.Run -ne $Run -or -not $s.Full) { continue }
        foreach ($r in $s.R) {
            if (-not $h.ContainsKey($r.Bssid)) { $h[$r.Bssid] = [pscustomobject]@{ Bssid = $r.Bssid; Ssid = $r.Ssid; Band = $r.Band; Channel = $r.Channel; Best = $r.Rssi; Count = 0 } }
            $e = $h[$r.Bssid]; $e.Count++
            if ($r.Rssi -gt $e.Best) { $e.Best = $r.Rssi }
        }
    }
    @($h.Values | Sort-Object Best -Descending)
}

# The map for the current choice in the side panel. Returns $null when there is nothing to show:
#   Field, W, H, Bmp, Kind (signal / areas / count), Labels (for areas), Title
function New-WmMap {
    param([string]$Source, $View)
    $p = $global:WmApp.Project; $g = Get-WmGrid
    $m = @{ W = $g.W; H = $g.H; Kind = 'signal'; Labels = @(); Title = ''; Field = $null }
    if ($Source -eq 'survey') {
        if ($View.Map -eq 'serving') {
            $aps = @(Get-WmHeardNetworks 0 | Where-Object { ($View.Net[0] -eq '*' -or $_.Ssid -ceq $View.Net) -and ($View.Band -eq 'all' -or $_.Band -eq $View.Band) } | Select-Object -First 10)
            if ($aps.Count -eq 0) { return $null }
            $layers = New-Object 'System.Collections.Generic.List[single[]]'
            foreach ($a in $aps) { $layers.Add((Get-WmMeasuredField (Get-WmSampleValues 0 '*any' $a.Bssid 'all'))) }
            $m.Field = [WifiMap.HeatEngine]::ArgMax($layers.ToArray(), -90)
            $m.Kind = 'areas'; $m.Title = 'Strongest access point'
            $m.Labels = @($aps | ForEach-Object { '{0} {1}  ch {2}' -f $_.Ssid, $_.Bssid.Substring(9), $_.Channel })
        } elseif ($View.Map -eq 'count') {
            $net = $View.Net; if ($net -eq '*link') { $net = '*any' }
            $m.Field = Get-WmMeasuredField (Get-WmSampleValues 0 $net '' $View.Band -Count)
            $m.Kind = 'count'; $m.Title = 'Access points at -75 dBm or better'
        } else {
            $sp = $global:WmApp.Settings.ColourBy -eq 'speed'
            $m.Field = Get-WmMeasuredField (Get-WmSampleValues 0 $View.Net $View.Bssid $View.Band -Speed:$sp)
            if ($sp) { $m.Kind = 'speed' }
            $m.Title = $(if ($View.Net -eq '*link') { "Signal of this PC's connection" } elseif ($View.Net -eq '*any') { 'Strongest signal, any network' } else { 'Signal of ' + $View.Net })
            if ($View.Bssid -ne '') { $m.Title += ' (' + $View.Bssid + ')' }
        }
    } else {
        $m.Title = ''
        switch ($View.PlanMap) {
            'test' {
                $t = Get-WmActiveRun
                if ($null -eq $t) { return $null }
                $m.Field = Get-WmRunField $t; $m.Title = 'Measured from ' + $t.Name
            }
            'best' {
                $b = $global:WmApp.BestRuns
                if ($null -eq $b) { return $null }
                $m.Field = $b.Field; $m.Title = 'Measured, best positions: ' + $b.Names
            }
            default {
                if ($p.Mpp -le 0 -or $p.Aps.Count -eq 0) { return $null }
                $band = [string]$global:WmApp.Settings.PlanBand
                $layers = Get-WmPlanLayers $band
                if ($View.PlanMap -eq 'areas') {
                    $m.Field = [WifiMap.HeatEngine]::ArgMax($layers, -90); $m.Kind = 'areas'
                    $m.Labels = @($p.Aps | ForEach-Object { $_.Name }); $m.Title = 'Predicted: strongest access point'
                } else { $m.Field = [WifiMap.HeatEngine]::Max($layers); $m.Title = 'Predicted signal, {0} GHz' -f $band }
            }
        }
    }
    if ($null -eq $m.Field) { return $null }
    if ($Source -ne 'survey' -and $m.Kind -eq 'signal' -and $global:WmApp.Settings.ColourBy -eq 'speed') {
        $m.Field = (Get-WmSpeedModel).ShareField($m.Field, (Get-WmWidth ([string]$global:WmApp.Settings.PlanBand))); $m.Kind = 'speed'
        $m.Title = $m.Title.Replace('Predicted signal', 'Predicted speed')
    }
    if ($m.Kind -eq 'speed') { $m.Title = ($m.Title -creplace '^Signal', 'Speed' -creplace '^Strongest signal', 'Speed') + (' - % of {0:N0} Mbps' -f [double]$global:WmApp.Settings.UplinkMbps) }
    Set-WmAreaMask $m.Field $g ($Source -ne 'survey')
    if ($m.Kind -eq 'areas') { $m.Bmp = [WifiMap.HeatEngine]::Paint($m.Field, $g.W, $g.H, $null, $script:Areas, $true) }
    else {
        $sc = $(if ($m.Kind -eq 'count') { $script:CountScale } elseif ($m.Kind -eq 'speed') { Get-WmSpeedScale } else { Get-WmScale })
        $m.Bmp = [WifiMap.HeatEngine]::Paint($m.Field, $g.W, $g.H, $sc.Stops, $sc.Rgb, $false)
    }
    $m
}

# Blanks what is outside the coverage area(s). The planner without drawn areas uses the box around
# the walls, so the shares it shows are about the building and not the garden.
function Set-WmAreaMask {
    param($Field, $Grid, [bool]$Building)
    $p = $global:WmApp.Project
    $rects = $(if ($Building) { @(Get-WmCoverRects) } else { @($p.Areas) })
    if ($rects.Count -eq 0) { return }
    [WifiMap.HeatEngine]::Mask($Field, $Grid.W, $Grid.H, $p.Width, $p.Height,
        [double[]]@($rects | ForEach-Object { $_.X }), [double[]]@($rects | ForEach-Object { $_.Y }),
        [double[]]@($rects | ForEach-Object { $_.W }), [double[]]@($rects | ForEach-Object { $_.H }))
}

function Get-WmFieldStats {
    param($Field)
    $s = [WifiMap.HeatEngine]::Stats($Field, [double[]]@(-60, -67, -75, (Get-WmTargetDbm)))
    @{ Good = $s[0]; Ok = $s[1]; Slow = $s[2]; Target = $s[3]; Min = $s[4]; Avg = $s[5]; Cells = [int]$s[6] }
}

Export-ModuleMember -Function *-Wm*
