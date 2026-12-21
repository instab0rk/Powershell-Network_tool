# Commands for the built-in terminal. They read the open project through $WmApp; nothing here
# changes it. The results are ordinary objects:  wifi | Where-Object Band -eq '5'

function wmhelp {
    @(
        'wifi              networks heard in the last scan'
        'survey            readings of the open project, one line per place'
        'survey -Detail    one line per access point heard at each place'
        'aps               planned access points with position and channel'
        'project           name, size and counts of the open project'
        ''
        'Examples:'
        '  wifi | Where-Object Band -eq ''5'' | Format-Table'
        '  survey | Sort-Object Dbm | Select-Object -First 5'
        '  survey -Detail | Export-Csv readings.csv -NoTypeInformation'
        '  netsh wlan show interfaces'
    )
}

function wifi {
    # The window keeps the newest scan in $WmApp.LastScan (set by its timer).
    $l = $global:WmApp.LastScan
    if ($null -eq $l) { Write-Warning 'No scan yet. Wait a few seconds; the state is shown at the top right of the window.'; return }
    foreach ($r in ($l.Readings | Sort-Object Rssi -Descending)) {
        [pscustomobject]@{ Network = $r.Ssid; Dbm = $r.Rssi; Channel = $r.Channel; Band = $r.Band; MHz = $r.WidthMHz; Security = $r.Security; AccessPoint = $r.Bssid }
    }
}

function survey {
    param([switch]$Detail)
    $p = $global:WmApp.Project; $k = $(if ($p.Mpp -gt 0) { $p.Mpp } else { 1 })
    foreach ($s in $p.Samples.ToArray()) {
        if (-not $s.Full) { continue }
        $x = [Math]::Round($s.X * $k, 1); $y = [Math]::Round($s.Y * $k, 1); $t = $s.T.ToLocalTime()
        if ($Detail) { foreach ($r in $s.R) { [pscustomobject]@{ Time = $t; X = $x; Y = $y; Test = $s.Run; Network = $r.Ssid; Dbm = $r.Rssi; Channel = $r.Channel; AccessPoint = $r.Bssid } } }
        else {
            $b = $s.R | Sort-Object Rssi -Descending | Select-Object -First 1
            [pscustomobject]@{ Time = $t; X = $x; Y = $y; Test = $s.Run; Heard = @($s.R).Count; Strongest = $b.Ssid; Dbm = $b.Rssi }
        }
    }
}

function aps {
    $p = $global:WmApp.Project
    foreach ($a in $p.Aps.ToArray()) { [pscustomobject]@{ Name = $a.Name; X = [Math]::Round($a.X * $p.Mpp, 1); Y = [Math]::Round($a.Y * $p.Mpp, 1); Channel = $a.Channel; ByHand = -not $a.Auto } }
}

function project {
    $p = $global:WmApp.Project
    [pscustomobject]@{ Name = $p.Name; Width = [Math]::Round($p.Width * $p.Mpp, 1); Depth = [Math]::Round($p.Height * $p.Mpp, 1); Walls = $p.Walls.Count; Readings = $p.Samples.Count; TestPositions = $p.Runs.Count; AccessPoints = $p.Aps.Count; Demo = $p.Demo }
}

Export-ModuleMember -Function wmhelp, wifi, survey, aps, project
