# The speed goal: "at least 80 % of the internet line, everywhere". Turns signal into expected
# real download speed for one device, and the goal into the signal it needs.

function Get-WmSpeedModel {
    $s = $global:WmApp.Settings
    $m = New-Object WifiMap.SpeedModel
    $m.Generation = [int]$s.WifiGen; $m.Streams = [int]$s.Streams; $m.UplinkMbps = [Math]::Max(1.0, [double]$s.UplinkMbps)
    $m
}

# Channel width that counts: never wider than the setting; 2.4 GHz only has room for 20 MHz.
function Get-WmWidth {
    param([string]$Band, [int]$Heard = 0)
    if ($Band -eq '2.4') { return 20 }
    $w = [int]$global:WmApp.Settings.WidthMHz
    # 6 GHz announces its width in another way, so there the setting is used
    if ($Band -eq '5' -and $Heard -gt 0) { $w = [Math]::Min($w, $Heard) }
    $w
}

# What the goal means: Mbps wanted, Dbm needed on the planned band, Max Mbps this Wi-Fi can give.
function Get-WmGoal {
    $s = $global:WmApp.Settings; $m = Get-WmSpeedModel; $w = Get-WmWidth ([string]$s.PlanBand)
    $mbps = [double]$s.UplinkMbps * [double]$s.SpeedPct / 100.0
    $max = $m.Mbps(-20, $w)
    @{ Mbps = $mbps; Max = $max; Possible = ($mbps -le $max); Dbm = $m.NeedDbm($mbps, $w); Pct = [double]$s.SpeedPct }
}
function Get-WmTargetDbm { (Get-WmGoal).Dbm }

function Get-WmGoalText {
    $g = Get-WmGoal
    if (-not $g.Possible) { return 'Not possible: this Wi-Fi gives at most about {0:N0} Mbps. Use a wider channel or a lower goal.' -f $g.Max }
    '= {0:N0} Mbps everywhere, needs {1:N0} dBm' -f $g.Mbps, [Math]::Ceiling($g.Dbm)
}

# Red far below the goal, yellow just below, green from the goal and up.
function Get-WmSpeedScale {
    $g = [double]$global:WmApp.Settings.SpeedPct; $sc = Get-WmScale
    @{ Stops = [double[]]@(0, (0.3 * $g), (0.6 * $g), (0.95 * $g), $g, [Math]::Max(100.0, $g + 5)); Rgb = $sc.Rgb }
}

Export-ModuleMember -Function *-Wm*
