# Measuring. Two ways, both started from the side panel:
#   walk   click where you start, walk in a straight line at an even pace, click at every turn.
#          Readings keep coming while you walk and are spread along the line by their time.
#   stand  click where you stand and hold still until the scan is done (a few seconds).

$script:LinkLast = [datetime]::MinValue

function Reset-WmRecorder {
    $global:WmApp.Rec = @{
        Mode = 'none'; Run = 0; Points = (New-Object System.Collections.ArrayList)     # walk: X Y T Grp
        Wait = (New-Object System.Collections.ArrayList); Stand = $null; Count = 0
    }
    [WifiMap.Win]::KeepAwake($false)
}

function Start-WmMeasure {
    param([ValidateSet('walk', 'stand')][string]$Mode, [int]$Run = 0)
    Reset-WmRecorder
    $global:WmApp.Rec.Mode = $Mode
    $global:WmApp.Rec.Run = $Run
    [WifiMap.Win]::KeepAwake($true)
}

function Stop-WmMeasure {
    if ($global:WmApp.Rec.Mode -eq 'none') { return }
    Reset-WmRecorder
}

function Add-WmSample {
    param([double]$X, [double]$Y, $Scan, [int]$Grp, [int]$Run)
    $r = @($Scan.Readings)
    if ($global:WmApp.Demo) { $r = @(Get-WmDemoReadings $X $Y $Run); $global:WmApp.Project.Demo = $true }
    $s = @{ X = $X; Y = $Y; T = $Scan.Middle; Run = $Run; Full = [bool]$Scan.Full; Grp = $Grp; R = $r; Scan = $Scan }
    [void]$global:WmApp.Project.Samples.Add($s)
    $global:WmApp.Rec.Count++
}

# A click on the map while measuring. Position in plan pixels.
function Add-WmMeasurePoint {
    param([double]$X, [double]$Y, [datetime]$Time = [datetime]::UtcNow)
    $rec = $global:WmApp.Rec
    $global:WmApp.LastPos = @{ X = $X; Y = $Y }
    if ($rec.Mode -eq 'stand') { $rec.Stand = @{ X = $X; Y = $Y; T = $Time }; return }
    if ($rec.Mode -ne 'walk') { return }
    $g = $global:WmApp.Project.NextGrp++
    [void]$rec.Points.Add(@{ X = $X; Y = $Y; T = $Time; Grp = $g })
    if ($rec.Points.Count -gt 1) { Move-WmWaiting }
}

# Places waiting readings whose time falls between two clicks.
function Move-WmWaiting {
    $rec = $global:WmApp.Rec
    $keep = New-Object System.Collections.ArrayList
    $n = $rec.Points.Count
    foreach ($s in $rec.Wait) {
        $t = $s.Middle
        if ($n -eq 0 -or $t -lt $rec.Points[0].T) { continue }                     # before the walk began
        if ($t -gt $rec.Points[$n - 1].T) { [void]$keep.Add($s); continue }         # after the last click: wait
        for ($i = 1; $i -lt $n; $i++) {
            $b = $rec.Points[$i]
            if ($t -gt $b.T) { continue }
            $a = $rec.Points[$i - 1]
            $f = ($t - $a.T).TotalMilliseconds / [Math]::Max(1.0, ($b.T - $a.T).TotalMilliseconds)
            Add-WmSample ($a.X + $f * ($b.X - $a.X)) ($a.Y + $f * ($b.Y - $a.Y)) $s $b.Grp $rec.Run
            break
        }
    }
    $rec.Wait = $keep
}

# Called by the window's timer with the newest scans. Returns $true when the map changed.
function Update-WmRecorder {
    param($Scans)
    $rec = $global:WmApp.Rec
    if ($rec.Mode -eq 'none') { return $false }
    $before = $rec.Count
    foreach ($s in @($Scans)) {
        if ($null -eq $s) { continue }
        if (-not $s.Full) {
            # the connected network is read twice a second; one a second is plenty
            if (($s.End - $script:LinkLast).TotalMilliseconds -lt 900) { continue }
            $script:LinkLast = $s.End
        }
        if ($rec.Mode -eq 'walk') { [void]$rec.Wait.Add($s) }
        elseif ($null -ne $rec.Stand) {
            if ($s.Full) {
                # you stood there a moment before you clicked, so a scan that began just before counts
                if (($rec.Stand.T - $s.Start).TotalSeconds -gt 1.5) { continue }
                $st = $rec.Stand; $rec.Stand = $null
                $g = $global:WmApp.Project.NextGrp++
                Add-WmSample $st.X $st.Y $s $g $rec.Run
                if ($null -ne $st.Link) { Add-WmSample $st.X $st.Y $st.Link $g $rec.Run }
                if ($global:WmApp.Settings.Beep) { try { [System.Media.SystemSounds]::Asterisk.Play() } catch { } }
            } elseif ($s.Start -ge $rec.Stand.T.AddSeconds(-0.5)) { $rec.Stand.Link = $s }
        }
    }
    if ($rec.Mode -eq 'walk') { Move-WmWaiting }
    $rec.Count -ne $before
}

# Takes back the last click (walking) or the last measurement of this run.
function Undo-WmMeasure {
    param([int]$Run = 0)
    $rec = $global:WmApp.Rec; $p = $global:WmApp.Project
    if ($rec.Mode -eq 'stand' -and $null -ne $rec.Stand) { $rec.Stand = $null; return $true }
    if ($rec.Mode -eq 'walk' -and $rec.Points.Count -gt 0) {
        $g = $rec.Points[$rec.Points.Count - 1].Grp
        $rec.Points.RemoveAt($rec.Points.Count - 1)
        # its readings wait again: the next click places them on the corrected line
        $back = New-Object System.Collections.ArrayList
        foreach ($s in @($p.Samples | Where-Object { $_.Grp -eq $g })) { [void]$back.Add($s.Scan); $p.Samples.Remove($s) }
        foreach ($s in $rec.Wait) { [void]$back.Add($s) }
        $rec.Wait = $back
        return $true
    }
    $mine = @($p.Samples | Where-Object { $_.Run -eq $Run })
    if ($mine.Count -eq 0) { return $false }
    $g = $mine[$mine.Count - 1].Grp
    foreach ($s in @($mine | Where-Object { $_.Grp -eq $g })) { $p.Samples.Remove($s) }
    $true
}

function Clear-WmSamples {
    param([int]$Run = 0)
    $p = $global:WmApp.Project
    foreach ($s in @($p.Samples | Where-Object { $_.Run -eq $Run })) { $p.Samples.Remove($s) }
}

Export-ModuleMember -Function *-Wm*
