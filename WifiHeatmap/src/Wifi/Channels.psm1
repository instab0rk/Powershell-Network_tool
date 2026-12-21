# Which channels are busy, and which ones to use for new access points (European channel set).

$script:Sets = @{
    '2.4' = @(@{ Ch = 1; Lo = 2401; Hi = 2423 }, @{ Ch = 6; Lo = 2426; Hi = 2448 }, @{ Ch = 11; Lo = 2451; Hi = 2473 })
    '5'   = @(@{ Ch = 36; Lo = 5170; Hi = 5250 }, @{ Ch = 52; Lo = 5250; Hi = 5330 }, @{ Ch = 100; Lo = 5490; Hi = 5570 }, @{ Ch = 116; Lo = 5570; Hi = 5650 })
    '6'   = @(@{ Ch = 5; Lo = 5945; Hi = 6025 }, @{ Ch = 21; Lo = 6025; Hi = 6105 }, @{ Ch = 37; Lo = 6105; Hi = 6185 }, @{ Ch = 53; Lo = 6185; Hi = 6265 }, @{ Ch = 69; Lo = 6265; Hi = 6345 }, @{ Ch = 85; Lo = 6345; Hi = 6425 })
}

# For every channel block: how many access points reach into it and the strongest of them.
function Get-WmChannelLoad {
    param([string]$Band, $Readings)
    foreach ($c in $script:Sets[$Band]) {
        $mw = 0.0; $n = 0; $top = -100
        foreach ($r in @($Readings)) {
            if ($null -eq $r -or $r.Band -ne $Band) { continue }
            $f = [double]$r.FreqMHz
            if (($f + 10) -le $c.Lo -or ($f - 10) -ge $c.Hi) { continue }
            $n++; $mw += [Math]::Pow(10, $r.Rssi / 10.0)
            if ($r.Rssi -gt $top) { $top = $r.Rssi }
        }
        [pscustomobject]@{ Channel = $c.Ch; Count = $n; Strongest = $top; Power = $mw }
    }
}

# Strongest reading per access point over all full scans of the live survey, else the last scan.
function Get-WmNeighbours {
    $best = @{}
    foreach ($s in $global:WmApp.Project.Samples) {
        if (-not $s.Full) { continue }
        foreach ($r in $s.R) { if (-not $best.ContainsKey($r.Bssid) -or $best[$r.Bssid].Rssi -lt $r.Rssi) { $best[$r.Bssid] = $r } }
    }
    if ($best.Count -eq 0) { $l = Get-WmLastScan; if ($null -ne $l) { return @($l.Readings) } }
    # the test hotspot is not a neighbour
    $own = @($global:WmApp.Project.Runs | ForEach-Object { [string]$_.Ssid } | Where-Object { $_ -ne '' })
    @($best.Values | Where-Object { $own -notcontains $_.Ssid })
}

# Gives each planned access point the channel with the least noise from neighbours and from the
# access points that already have one.
function Set-WmPlanChannels {
    param([string]$Band)
    $p = $global:WmApp.Project
    if ($p.Aps.Count -eq 0) { return }
    $load = @(Get-WmChannelLoad $Band (Get-WmNeighbours))
    $m = Get-WmModel $Band; $w = Get-WmWallSet $Band
    $done = New-Object System.Collections.ArrayList
    foreach ($a in $p.Aps) {
        $bestCh = 0; $bestMw = [double]::MaxValue
        foreach ($c in $load) {
            $mw = $c.Power
            foreach ($o in $done) { if ($o.Channel -eq $c.Channel) { $mw += [Math]::Pow(10, $m.Rssi($w, $o.X, $o.Y, $a.X, $a.Y) / 10.0) } }
            if ($mw -lt $bestMw) { $bestMw = $mw; $bestCh = $c.Channel }
        }
        $a.Channel = $bestCh
        [void]$done.Add($a)
    }
}

Export-ModuleMember -Function *-Wm*
