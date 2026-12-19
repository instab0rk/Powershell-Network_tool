# NetTool.MonitorTabs
# The Path, Health and Wi-Fi tabs: page construction and GDI+ drawing in the terminal theme.
# Each Invoke-NtDraw* function paints onto any Graphics (screen or PNG export) and returns the
# height it needed, so the caller can size the scrollable canvas. ASCII only.

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Import-Module (Join-Path $PSScriptRoot 'NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Models.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Live.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Render.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Theme.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Monitor.psm1') -DisableNameChecking

$script:MF = @{
    H = (New-NtThemeFont 10 $true)
    N = (New-NtThemeFont 9)
    B = (New-NtThemeFont 9 $true)
    S = (New-NtThemeFont 8)
}
$script:MB = @{}
function Get-NtMBrush {
    param([string]$Name)
    if (-not $script:MB.ContainsKey($Name)) { $script:MB[$Name] = New-Object System.Drawing.SolidBrush((Get-NtColor $Name)) }
    $script:MB[$Name]
}

# ============================================================================ drawing helpers

function Initialize-NtMG {
    param([System.Drawing.Graphics]$G)
    $G.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $G.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::SingleBitPerPixelGridFit
    $G.Clear((Get-NtColor 'Back'))
}

function Invoke-NtSection {
    param([System.Drawing.Graphics]$G, [string]$Title, [int]$Y, [int]$Width)
    $G.DrawString(('> ' + $Title), $script:MF.H, (Get-NtMBrush 'Text'), [single]12, [single]$Y)
    $pen = New-Object System.Drawing.Pen((Get-NtColor 'Line'), 1)
    try { $G.DrawLine($pen, 12, ($Y + 20), ($Width - 12), ($Y + 20)) } finally { $pen.Dispose() }
    $Y + 26
}

function Invoke-NtText {
    param([System.Drawing.Graphics]$G, [string]$Text, [int]$X, [int]$Y, [string]$Color = 'Text', [string]$Font = 'N')
    $G.DrawString($Text, $script:MF[$Font], (Get-NtMBrush $Color), [single]$X, [single]$Y)
}

# Wrapped paragraph; returns the new Y.
function Invoke-NtPara {
    param([System.Drawing.Graphics]$G, [string]$Text, [int]$X, [int]$Y, [int]$Width, [string]$Color = 'Text', [string]$Font = 'N')
    $rect = [System.Drawing.RectangleF]::new([single]$X, [single]$Y, [single]([Math]::Max(50, $Width)), [single]1000)
    $size = $G.MeasureString($Text, $script:MF[$Font], [int][Math]::Max(50, $Width))
    $G.DrawString($Text, $script:MF[$Font], (Get-NtMBrush $Color), $rect)
    $Y + [int][Math]::Ceiling($size.Height) + 4
}

# Cols: array of @(title, widthPx). Rows: array of @{ Cells = string[]; Color = 'Text' }.
function Invoke-NtTable {
    param([System.Drawing.Graphics]$G, [int]$X, [int]$Y, [object[]]$Cols, [object[]]$Rows, [int]$MaxWidth = 2000)
    $lh = 17
    $total = 0
    foreach ($c in $Cols) { $total += [int]$c[1] }
    $total = [Math]::Min($total, $MaxWidth - $X - 12)
    $G.FillRectangle((Get-NtMBrush 'Line'), $X - 4, $Y - 1, $total + 8, $lh)
    $cx = $X
    foreach ($c in $Cols) {
        $G.DrawString(([string]$c[0]).ToUpper(), $script:MF.S, (Get-NtMBrush 'Back'), [single]$cx, [single]($Y + 2))
        $cx += [int]$c[1]
    }
    $Y += $lh + 2
    if (@($Rows).Count -eq 0) {
        Invoke-NtText $G '(nothing yet)' $X $Y 'Sub'
        return ($Y + $lh)
    }
    foreach ($r in $Rows) {
        $cx = $X
        $color = 'Text'
        if ($null -ne $r.Color -and [string]$r.Color -ne '') { $color = [string]$r.Color }
        $i = 0
        foreach ($c in $Cols) {
            $txt = ''
            if ($i -lt @($r.Cells).Count) { $txt = [string]$r.Cells[$i] }
            $w = [int]$c[1]
            $maxChars = [int][Math]::Max(3, ($w - 6) / 7)
            if ($txt.Length -gt $maxChars) { $txt = $txt.Substring(0, $maxChars - 1) + '~' }
            $G.DrawString($txt, $script:MF.N, (Get-NtMBrush $color), [single]$cx, [single]$Y)
            $cx += $w
            $i++
        }
        $Y += $lh
    }
    $Y
}

# Line graph of a list of numbers (negative = gap). Returns the bottom Y.
function Invoke-NtLineGraph {
    param([System.Drawing.Graphics]$G, [int]$X, [int]$Y, [int]$W, [int]$H, $Values, [double]$Max = 0, [string]$Color = 'Text', [string]$Title = '', [string]$Unit = '')
    $box = New-Object System.Drawing.Pen((Get-NtColor 'Line'), 1)
    $pen = New-Object System.Drawing.Pen((Get-NtColor $Color), 1.6)
    try {
        $G.FillRectangle((Get-NtMBrush 'Node'), $X, $Y, $W, $H)
        $G.DrawRectangle($box, $X, $Y, $W, $H)
        $vals = @($Values)
        if ($Max -le 0) {
            foreach ($v in $vals) { if ([double]$v -gt $Max) { $Max = [double]$v } }
            if ($Max -le 0) { $Max = 1 }
            $Max = $Max * 1.15
        }
        if ($vals.Count -ge 2) {
            $step = $W / [double]([Math]::Max(1, $vals.Count - 1))
            $prev = $null
            for ($i = 0; $i -lt $vals.Count; $i++) {
                $v = [double]$vals[$i]
                if ($v -lt 0) { $prev = $null; continue }
                $px = [single]($X + $i * $step)
                $py = [single]($Y + $H - 2 - ($H - 4) * [Math]::Min(1.0, $v / $Max))
                if ($null -ne $prev) { $G.DrawLine($pen, $prev[0], $prev[1], $px, $py) }
                $prev = @($px, $py)
            }
        }
        $last = ''
        if ($vals.Count -gt 0) { $last = ('{0:N0}{1}' -f [double]$vals[$vals.Count - 1], $Unit) }
        Invoke-NtText $G ('{0}  {1}' -f $Title, $last) ($X + 4) ($Y + 2) 'Sub' 'S'
        Invoke-NtText $G ('{0:N0}' -f $Max) ($X + $W - 40) ($Y + 2) 'Sub' 'S'
    } finally { $box.Dispose(); $pen.Dispose() }
    $Y + $H
}

function Get-NtLevelColor {
    param([string]$Level)
    switch ($Level) {
        'up'       { 'Ok' }
        'degraded' { 'Gw' }
        'down'     { 'Bad' }
        'warn'     { 'Gw' }
        'bad'      { 'Bad' }
        default    { 'Sub' }
    }
}

# ============================================================================ Health tab drawing

function Invoke-NtDrawHealth {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][System.Drawing.Graphics]$Graphics, [int]$Width)
    $g = $Graphics
    Initialize-NtMG $g
    $m = $State.Mon
    $W = [Math]::Max(600, $Width)
    $y = 10

    # ---- status boxes + verdict
    $y = Invoke-NtSection $g 'STATUS' $y $W
    $boxW = [int](($W - 48) / 3)
    $i = 0
    foreach ($scope in 'Gateway', 'Internet', 'Dns') {
        $st = Get-NtScopeStatus -State $State -Scope $scope
        $col = Get-NtLevelColor $st
        $bx = 12 + $i * ($boxW + 12)
        $pen = New-Object System.Drawing.Pen((Get-NtColor $col), 2)
        try {
            $g.FillRectangle((Get-NtMBrush 'Node'), $bx, $y, $boxW, 48)
            $g.DrawRectangle($pen, $bx, $y, $boxW, 48)
        } finally { $pen.Dispose() }
        $title = @{ Gateway = ('ROUTER ' + $State.GwIP); Internet = ('INTERNET ' + $State.ProbeHost); Dns = 'DNS' }[$scope]
        Invoke-NtText $g $title ($bx + 8) ($y + 4) 'Sub' 'S'
        $detail = $st.ToUpper()
        if ($scope -ne 'Dns') {
            $ip = [string]$State.ProbeHost
            if ($scope -eq 'Gateway') { $ip = [string]$State.GwIP }
            if ($ip -ne '' -and $State.Stats.ContainsKey($ip)) {
                $sum = Get-NtStatSummary $State.Stats[$ip]
                if ($sum.Last -ge 0) { $detail += ('   {0} ms  loss {1} %' -f $sum.Last, $sum.LossPct) }
            }
        } else {
            $best = $null
            foreach ($d in @($m.Dns)) { if ([string]$d.Server -ne 'system' -and [int]$d.AvgMs -ge 0 -and ($null -eq $best -or [int]$d.AvgMs -lt [int]$best.AvgMs)) { $best = $d } }
            if ($null -ne $best) { $detail += ('   fastest {0} ms' -f $best.AvgMs) }
        }
        Invoke-NtText $g $detail ($bx + 8) ($y + 22) $col 'B'
        $i++
    }
    $y += 58
    $y = Invoke-NtPara $g (Get-NtVerdict -State $State) 12 $y ($W - 24) 'Text' 'B'
    $y += 6

    # ---- outage timeline
    $y = Invoke-NtSection $g 'OUTAGE TIMELINE (LAST 24 H, 1 PX = MINUTES)' $y $W
    $left = 90
    $stripW = $W - $left - 16
    $now = Get-Date
    $nowMin = New-Object DateTime($now.Year, $now.Month, $now.Day, $now.Hour, $now.Minute, 0)
    foreach ($scope in 'Gateway', 'Internet', 'Dns') {
        Invoke-NtText $g $scope 12 $y 'Sub'
        $g.FillRectangle((Get-NtMBrush 'Node'), $left, $y + 2, $stripW, 14)
        foreach ($b in @($m.Buckets[$scope])) {
            $age = ($nowMin - [DateTime]$b.T).TotalMinutes
            if ($age -lt 0 -or $age -ge 1440) { continue }
            $x1 = $left + $stripW * (1 - ($age + 1) / 1440.0)
            $bw = [Math]::Max(1.0, $stripW / 1440.0)
            $col = 'Line'
            if ([int]$b.Lost -gt 0 -and [int]$b.Ok -gt 0) { $col = 'Gw' }
            elseif ([int]$b.Lost -gt 0) { $col = 'Bad' }
            $g.FillRectangle((Get-NtMBrush $col), [single]$x1, [single]($y + 2), [single]$bw, [single]14)
        }
        $y += 20
    }
    for ($h = 24; $h -ge 0; $h -= 3) {
        $x = $left + $stripW * (1 - $h / 24.0)
        $lbl = '-{0}h' -f $h
        if ($h -eq 0) { $lbl = 'now' }
        Invoke-NtText $g $lbl ([int]$x - 10) $y 'Sub' 'S'
    }
    $y += 18
    Invoke-NtText $g 'green = answered   amber = some loss   red = no answer   dark = no data (paused or not started)' 12 $y 'Sub' 'S'
    $y += 20

    $rows = New-Object System.Collections.ArrayList
    foreach ($e in @($m.Events | Select-Object -First 8)) {
        $dur = 'ongoing'
        $col = 'Bad'
        if ($null -ne $e.End) { $dur = Format-NtDuration ([int]$e.Seconds); $col = 'Gw' }
        [void]$rows.Add(@{ Cells = @($e.Scope, ([DateTime]$e.Start).ToString('yyyy-MM-dd HH:mm:ss'), $dur); Color = $col })
    }
    $y = Invoke-NtTable $g 12 $y @(@('Outage', 110), @('Started', 180), @('Duration', 140)) $rows.ToArray() $W
    $y += 12

    # ---- DNS health
    $when = 'not checked yet'
    if ($m.DnsTime -gt [DateTime]::MinValue) { $when = 'checked ' + $m.DnsTime.ToString('HH:mm:ss') + ', every 60 s' }
    $y = Invoke-NtSection $g ('DNS HEALTH  (' + $when + ')') $y $W
    $rows = New-Object System.Collections.ArrayList
    foreach ($d in @($m.Dns)) {
        $avg = '-'
        if ([int]$d.AvgMs -ge 0) { $avg = ('{0} ms' -f $d.AvgMs) }
        $col = 'Text'
        $status = 'ok'
        if ([int]$d.Fail -gt 0 -and [int]$d.Ok -gt 0) { $col = 'Gw'; $status = 'partial: ' + $d.Error }
        elseif ([int]$d.Ok -eq 0) { $col = 'Bad'; $status = 'failed: ' + $d.Error }
        elseif ([int]$d.AvgMs -gt 150) { $col = 'Gw'; $status = 'slow' }
        [void]$rows.Add(@{ Cells = @($d.Label, $d.Server, $avg, ('{0}/{1}' -f $d.Ok, ([int]$d.Ok + [int]$d.Fail)), $status); Color = $col })
    }
    $y = Invoke-NtTable $g 12 $y @(@('Resolver', 220), @('Address', 130), @('Avg', 80), @('OK', 60), @('Status', 260)) $rows.ToArray() $W
    $y += 12

    # ---- services
    $y = Invoke-NtSection $g 'SERVICE CHECKS  (Data\services.json, every 60 s)' $y $W
    $rows = New-Object System.Collections.ArrayList
    foreach ($s in @($m.Services)) {
        $name = [string]$s.Name
        $target = [string]$s.Target
        if ([string]$s.Type -eq 'http') { $target = [string]$s.Url }
        elseif ([string]$s.Type -eq 'tcp') { $target = ('{0}:{1}' -f $s.Target, $s.Port) }
        $res = $null
        if ($m.SvcResults.ContainsKey($name)) { $res = $m.SvcResults[$name] }
        $status = 'waiting'; $ms = '-'; $det = ''; $col = 'Sub'
        if ($null -ne $res) {
            if ($res.Ok) { $status = 'UP'; $col = 'Ok' } else { $status = 'DOWN'; $col = 'Bad' }
            $ms = ('{0} ms' -f $res.Ms)
            $det = [string]$res.Detail
        }
        $up = '-'
        if ($m.SvcHist.ContainsKey($name) -and $m.SvcHist[$name].Count -gt 0) {
            $okN = @($m.SvcHist[$name] | Where-Object { $_ }).Count
            $up = ('{0:N1} %' -f (100.0 * $okN / $m.SvcHist[$name].Count))
        }
        [void]$rows.Add(@{ Cells = @($name, ([string]$s.Type).ToUpper(), $target, $status, $ms, $up, $det); Color = $col })
    }
    $y = Invoke-NtTable $g 12 $y @(@('Service', 150), @('Type', 50), @('Target', 260), @('Status', 60), @('Time', 70), @('Uptime', 70), @('Detail', 200)) $rows.ToArray() $W
    $y += 12

    # ---- alerts
    $y = Invoke-NtSection $g 'ALERTS  (also in Data\alerts.log)' $y $W
    $rows = New-Object System.Collections.ArrayList
    foreach ($a in @($m.Alerts | Select-Object -First 14)) {
        [void]$rows.Add(@{ Cells = @(([DateTime]$a.Time).ToString('MM-dd HH:mm:ss'), ([string]$a.Level).ToUpper(), $a.Text); Color = (Get-NtLevelColor ([string]$a.Level)) })
    }
    $y = Invoke-NtTable $g 12 $y @(@('Time', 120), @('Level', 60), @('Message', 900)) $rows.ToArray() $W
    $y += 12

    # ---- speed history
    $next = ''
    if ($null -ne $m.NextSpeed) { $next = '  next automatic test ' + ([DateTime]$m.NextSpeed).ToString('yyyy-MM-dd HH:mm') }
    $y = Invoke-NtSection $g ('SPEED + LOSS HISTORY' + $next) $y $W
    $hist = @($m.SpeedHist)
    $down = @($hist | ForEach-Object { [double](ConvertTo-NtDouble $_.DownMbps) })
    $upv = @($hist | ForEach-Object { [double](ConvertTo-NtDouble $_.UpMbps) })
    $gw2 = [int](($W - 36) / 2)
    [void](Invoke-NtLineGraph $g 12 $y $gw2 70 $down 0 'Ok' 'Download' ' Mbps')
    [void](Invoke-NtLineGraph $g (24 + $gw2) $y $gw2 70 $upv 0 'Pc' 'Upload' ' Mbps')
    $y += 80
    $rows = New-Object System.Collections.ArrayList
    foreach ($r in @($hist | Select-Object -Last 8)) {
        [void]$rows.Add(@{ Cells = @($r.Time, $r.Trigger, $r.DownMbps, $r.UpMbps, $r.IdleMs, $r.JitterMs, $r.LossInternet, $r.Bufferbloat) })
    }
    $rows.Reverse()
    $y = Invoke-NtTable $g 12 $y @(@('Time', 160), @('Trigger', 90), @('Down Mbps', 90), @('Up Mbps', 80), @('Idle ms', 70), @('Jitter', 70), @('Loss %', 70), @('Bloat', 60)) $rows.ToArray() $W
    Invoke-NtDrawScanlines -Graphics $g
    $y + 16
}

function ConvertTo-NtDouble {
    param($Value)
    $d = 0.0
    $s = ([string]$Value).Replace(',', '.')
    if ([double]::TryParse($s, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$d)) { return $d }
    0.0
}

# ============================================================================ Path tab drawing

function Invoke-NtDrawPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][System.Drawing.Graphics]$Graphics, [int]$Width)
    $g = $Graphics
    Initialize-NtMG $g
    $p = $State.Mon.Path
    $W = [Math]::Max(600, $Width)
    $y = 10
    $head = 'PATH'
    if ($null -ne $p -and $p.Target -ne '') {
        $head = ('PATH TO {0} ({1})   round {2}' -f $p.Target, $p.TargetIP, $p.Round)
        if (-not $p.Running) { $head += '   [stopped]' }
    }
    $y = Invoke-NtSection $g $head $y $W
    if ($null -ne $p -and $p.Error -ne '') { $y = Invoke-NtPara $g $p.Error 12 $y ($W - 24) 'Bad' }
    $y = Invoke-NtPara $g (Get-NtPathVerdict -State $State) 12 $y ($W - 24) 'Text' 'B'
    $y += 6

    $cols = @(@('Hop', 40), @('Host', 300), @('Loss %', 70), @('Sent', 50), @('Last', 60), @('Avg', 60), @('Best', 60), @('Worst', 60), @('Jitter', 60))
    $graphX = 12
    foreach ($c in $cols) { $graphX += [int]$c[1] }
    $rows = New-Object System.Collections.ArrayList
    $hops = @()
    if ($null -ne $p) { $hops = @($p.Hops) }
    foreach ($h in $hops) {
        if ($h.IP -eq '') {
            [void]$rows.Add(@{ Cells = @([string]$h.Ttl, '* (no reply)', '', '', '', '', '', '', ''); Color = 'Sub' })
            continue
        }
        $host1 = $h.IP
        if ($h.Name -ne '' -and $h.Name -ne $h.IP) { $host1 = ('{0}  {1}' -f $h.Name, $h.IP) }
        if ($h.IP -eq [string]$State.GwIP) { $host1 = 'router  ' + $host1 }
        $loss = 0.0
        if ([int]$h.Sent -gt 0) { $loss = 100.0 * [int]$h.Lost / [int]$h.Sent }
        $avg = '-'; $best = '-'; $jit = '-'; $last = '*'
        if ([int]$h.Ok -gt 0) { $avg = ('{0:N0}' -f ([double]$h.Sum / [int]$h.Ok)) }
        if ([int]$h.Best -ge 0) { $best = [string]$h.Best }
        if ([int]$h.JitN -gt 0) { $jit = ('{0:N1}' -f ([double]$h.JitSum / [int]$h.JitN)) }
        if ([int]$h.Last -ge 0) { $last = [string]$h.Last }
        $col = 'Text'
        if ($loss -ge 20) { $col = 'Bad' } elseif ($loss -ge 2) { $col = 'Gw' }
        [void]$rows.Add(@{ Cells = @([string]$h.Ttl, $host1, ('{0:N1}' -f $loss), [string]$h.Sent, $last, $avg, $best, [string]$h.Worst, $jit); Color = $col; Hop = $h })
    }
    $tableY = $y
    $y = Invoke-NtTable $g 12 $y $cols $rows.ToArray() $W

    # per-hop sparkline (last 60 samples)
    $gw = $W - $graphX - 16
    if ($gw -gt 60) {
        Invoke-NtText $g 'LAST 60 S' $graphX ($tableY + 2) 'Back' 'S'
        $pen = New-Object System.Drawing.Pen((Get-NtColor 'Ok'), 1)
        try {
            $ry = $tableY + 19
            foreach ($r in $rows) {
                if ($null -ne $r.Hop) {
                    $vals = @($r.Hop.Hist)
                    $max = 1.0
                    foreach ($v in $vals) { if ([double]$v -gt $max) { $max = [double]$v } }
                    $step = $gw / 60.0
                    for ($i = 0; $i -lt $vals.Count; $i++) {
                        $v = [double]$vals[$i]
                        $x = [single]($graphX + $i * $step)
                        if ($v -lt 0) { $g.FillRectangle((Get-NtMBrush 'Bad'), $x, [single]($ry + 2), [single][Math]::Max(1, $step - 1), [single]12); continue }
                        $hgt = [single]([Math]::Max(1.0, 12.0 * $v / $max))
                        $g.FillRectangle((Get-NtMBrush 'Line'), $x, [single]($ry + 14 - $hgt), [single][Math]::Max(1, $step - 1), $hgt)
                    }
                }
                $ry += 17
            }
        } finally { $pen.Dispose() }
    }
    $y += 10
    $y = Invoke-NtPara $g 'How to read it: loss that starts at one hop and continues to the last hop is real. Loss on a middle hop only is usually a router that deprioritises ping. Hop 1 is normally your router; the next few hops are your ISP.' 12 $y ($W - 24) 'Sub' 'S'
    Invoke-NtDrawScanlines -Graphics $g
    $y + 10
}

# ============================================================================ Wi-Fi tab drawing

function Invoke-NtDrawWifi {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][System.Drawing.Graphics]$Graphics, [int]$Width)
    $g = $Graphics
    Initialize-NtMG $g
    $m = $State.Mon
    $wifi = $m.Wifi
    $W = [Math]::Max(600, $Width)
    $y = 10
    $sum = Get-NtWifiSummary $wifi.Info

    $y = Invoke-NtSection $g 'WI-FI CONNECTION' $y $W
    if (-not $wifi.Present) {
        $y = Invoke-NtPara $g 'This PC is not connected over Wi-Fi (or netsh returned nothing). Adapter counters below still apply.' 12 $y ($W - 24) 'Sub'
    } else {
        $sig = '-'
        if ($sum.Signal -ge 0) { $sig = ('{0} %' -f $sum.Signal) }
        $lines = @(
            ('SSID {0}    BSSID {1}' -f $sum.SSID, $sum.BSSID),
            ('Signal {0}    Channel {1} ({2})    {3}    {4}' -f $sig, $sum.Channel, $sum.Band, $sum.Radio, $sum.Auth),
            ('Link rate: receive {0} Mbit/s, transmit {1} Mbit/s' -f $sum.Rx, $sum.Tx)
        )
        foreach ($l in $lines) { Invoke-NtText $g $l 12 $y 'Text'; $y += 18 }
        $hint = 'Signal is good.'
        if ($sum.Signal -ge 0 -and $sum.Signal -lt 40) { $hint = 'Weak signal: move closer to the router, remove obstacles, or use the 2.4 GHz band / a mesh node.' }
        elseif ($sum.Signal -ge 0 -and $sum.Signal -lt 60) { $hint = 'Fair signal: fine for browsing, may limit speed tests and video calls.' }
        Invoke-NtText $g $hint 12 $y 'Sub'
        $y += 24
        $gw2 = [int](($W - 36) / 2)
        [void](Invoke-NtLineGraph $g 12 $y $gw2 80 @($wifi.Signal) 100 'Ok' 'Signal (last hour)' ' %')
        [void](Invoke-NtLineGraph $g (24 + $gw2) $y $gw2 80 @($wifi.Rx) 0 'Pc' 'Receive link rate' ' Mbit/s')
        $y += 92
    }

    # nearby networks + channel crowding
    $when = 'not scanned yet'
    if ($wifi.NetTime -gt [DateTime]::MinValue) { $when = 'scanned ' + $wifi.NetTime.ToString('HH:mm:ss') + ', every 60 s while this tab is open' }
    $y = Invoke-NtSection $g ('NEARBY NETWORKS  (' + $when + ')') $y $W
    $nets = @($wifi.Networks | Sort-Object -Property Signal -Descending)
    $rows = New-Object System.Collections.ArrayList
    foreach ($n in ($nets | Select-Object -First 18)) {
        $col = 'Text'
        if ($sum.BSSID -ne '' -and [string]$n.BSSID -eq $sum.BSSID.ToLower()) { $col = 'Pc' }
        [void]$rows.Add(@{ Cells = @($n.SSID, $n.BSSID, ('{0} %' -f $n.Signal), [string]$n.Channel, $n.Band, $n.Radio, $n.Auth); Color = $col })
    }
    $y = Invoke-NtTable $g 12 $y @(@('SSID', 200), @('BSSID', 150), @('Signal', 70), @('Ch', 40), @('Band', 70), @('Radio', 90), @('Security', 150)) $rows.ToArray() $W
    $y += 12

    $y = Invoke-NtSection $g 'CHANNEL CROWDING  2.4 GHz (overlap counted)' $y $W
    $load = @{}
    foreach ($ch in 1..13) { $load[$ch] = 0.0 }
    foreach ($n in $nets) {
        $c = [int]$n.Channel
        if ($c -lt 1 -or $c -gt 14) { continue }
        foreach ($k in ($c - 2)..($c + 2)) { if ($load.ContainsKey($k)) { $load[$k] += [double]$n.Signal / 100.0 } }
    }
    $maxL = 1.0
    foreach ($v in $load.Values) { if ($v -gt $maxL) { $maxL = $v } }
    $bw = [int][Math]::Min(48, ($W - 60) / 13)
    $baseY = $y + 70
    foreach ($ch in 1..13) {
        $hgt = [int](60 * $load[$ch] / $maxL)
        $col = 'Line'
        if ($ch -eq $sum.Channel) { $col = 'Pc' }
        $x = 20 + ($ch - 1) * ($bw + 4)
        $g.FillRectangle((Get-NtMBrush $col), $x, $baseY - $hgt, $bw, [Math]::Max(1, $hgt))
        Invoke-NtText $g ([string]$ch) ($x + 4) ($baseY + 2) 'Sub' 'S'
    }
    $bestCh = 1
    foreach ($ch in 1, 6, 11) { if ($load[$ch] -lt $load[$bestCh]) { $bestCh = $ch } }
    $y = $baseY + 20
    if ($nets.Count -gt 0) {
        $y = Invoke-NtPara $g ('Least crowded of the non-overlapping channels 1/6/11: channel {0}. Your connection is shown in cyan.' -f $bestCh) 12 $y ($W - 24) 'Sub' 'S'
        $five = @($nets | Where-Object { [int]$_.Channel -gt 14 } | Group-Object -Property Channel | Sort-Object -Property Count -Descending | ForEach-Object { ('ch {0}: {1}' -f $_.Name, $_.Count) })
        if ($five.Count -gt 0) { $y = Invoke-NtPara $g ('5 GHz networks per channel: ' + ($five -join ', ')) 12 $y ($W - 24) 'Sub' 'S' }
    }
    $y += 8

    # adapters
    $y = Invoke-NtSection $g 'ADAPTERS  (errors and discards since the tool started)' $y $W
    $rows = New-Object System.Collections.ArrayList
    foreach ($n in @($m.Nics.Values | Sort-Object -Property Name)) {
        $d = @{}
        foreach ($k in 'InErr', 'InDisc', 'OutErr', 'OutDisc') { $d[$k] = [long]$n.Cur[$k] - [long]$n.Base[$k] }
        $col = 'Text'
        if (-not $n.Up) { $col = 'Sub' }
        elseif (($d.InErr + $d.OutErr) -gt 0) { $col = 'Gw' }
        $nicState = 'down'
        if ($n.Up) { $nicState = 'up' }
        [void]$rows.Add(@{ Cells = @($n.Name, $n.Type, $nicState, ('{0}' -f $n.Speed), [string]$d.InErr, [string]$d.InDisc, [string]$d.OutErr, [string]$d.OutDisc, [string]$n.Changes); Color = $col })
    }
    $y = Invoke-NtTable $g 12 $y @(@('Adapter', 200), @('Type', 120), @('State', 50), @('Mbit/s', 70), @('In err', 70), @('In disc', 70), @('Out err', 70), @('Out disc', 70), @('Changes', 70)) $rows.ToArray() $W
    Invoke-NtDrawScanlines -Graphics $g
    $y + 16
}

# ============================================================================ pages

function New-NtScrollCanvas {
    $scroll = New-Object System.Windows.Forms.Panel
    $scroll.Dock = [System.Windows.Forms.DockStyle]::Fill
    $scroll.AutoScroll = $true
    $scroll.BackColor = Get-NtColor 'Back'
    $canvas = New-Object System.Windows.Forms.Panel
    $canvas.Location = New-Object System.Drawing.Point(0, 0)
    $canvas.Size = New-Object System.Drawing.Size(800, 600)
    $canvas.BackColor = Get-NtColor 'Back'
    $canvas.GetType().GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance,NonPublic').SetValue($canvas, $true, $null)
    $scroll.Controls.Add($canvas)
    @{ Scroll = $scroll; Canvas = $canvas }
}

function New-NtToolbar {
    $bar = New-Object System.Windows.Forms.FlowLayoutPanel
    $bar.Dock = [System.Windows.Forms.DockStyle]::Top
    $bar.Height = 38
    $bar.Padding = New-Object System.Windows.Forms.Padding(6, 6, 6, 0)
    $bar.BackColor = Get-NtColor 'Node'
    $bar
}

function New-NtButton {
    param([string]$Text, [int]$Width = 90)
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $Text
    $b.Width = $Width
    $b.Margin = New-Object System.Windows.Forms.Padding(6, 3, 0, 0)
    $b
}

# Builds the three pages and returns @{ Path; Health; Wifi } with their controls.
function New-NtMonitorTabs {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $ui = @{}

    # ---- Path
    $page = New-Object System.Windows.Forms.TabPage
    $page.Text = 'Path'
    $page.BackColor = Get-NtColor 'Back'
    $bar = New-NtToolbar
    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = 'Target'
    $lbl.AutoSize = $true
    $lbl.Margin = New-Object System.Windows.Forms.Padding(0, 8, 4, 0)
    $box = New-Object System.Windows.Forms.TextBox
    $box.Width = 200
    $box.Text = [string]$State.ProbeHost
    $box.Margin = New-Object System.Windows.Forms.Padding(0, 6, 0, 0)
    $btnStart = New-NtButton 'Start' 70
    $btnStop = New-NtButton 'Stop' 70
    $btnStop.Enabled = $false
    $bar.Controls.AddRange(@($lbl, $box, $btnStart, $btnStop))
    $sc = New-NtScrollCanvas
    $page.Controls.Add($sc.Scroll)
    $page.Controls.Add($bar)
    $ui.Path = @{ Page = $page; Target = $box; Start = $btnStart; Stop = $btnStop; Scroll = $sc.Scroll; Canvas = $sc.Canvas; LastVer = -1 }

    # ---- Health
    $page = New-Object System.Windows.Forms.TabPage
    $page.Text = 'Health'
    $page.BackColor = Get-NtColor 'Back'
    $bar = New-NtToolbar
    $btnCheck = New-NtButton 'Check now' 90
    $btnEdit = New-NtButton 'Edit services' 110
    $btnFolder = New-NtButton 'Open data folder' 130
    $chkNotify = New-Object System.Windows.Forms.CheckBox
    $chkNotify.Text = 'Desktop notifications'
    $chkNotify.AutoSize = $true
    $chkNotify.Checked = $true
    $chkNotify.Margin = New-Object System.Windows.Forms.Padding(14, 6, 0, 0)
    $bar.Controls.AddRange(@($btnCheck, $btnEdit, $btnFolder, $chkNotify))
    $sc = New-NtScrollCanvas
    $page.Controls.Add($sc.Scroll)
    $page.Controls.Add($bar)
    $ui.Health = @{ Page = $page; Check = $btnCheck; Edit = $btnEdit; Folder = $btnFolder; Notify = $chkNotify; Scroll = $sc.Scroll; Canvas = $sc.Canvas; LastVer = -1 }

    # ---- Wi-Fi
    $page = New-Object System.Windows.Forms.TabPage
    $page.Text = 'Wi-Fi'
    $page.BackColor = Get-NtColor 'Back'
    $bar = New-NtToolbar
    $btnScanW = New-NtButton 'Scan networks' 120
    $bar.Controls.Add($btnScanW)
    $sc = New-NtScrollCanvas
    $page.Controls.Add($sc.Scroll)
    $page.Controls.Add($bar)
    $ui.Wifi = @{ Page = $page; ScanNets = $btnScanW; Scroll = $sc.Scroll; Canvas = $sc.Canvas; LastVer = -1 }

    $ui
}

# Paints a page canvas and grows it to the height the drawing needed.
function Invoke-NtPaintMonitorCanvas {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Ui, [string]$Which, [System.Drawing.Graphics]$Graphics)
    $canvas = $Ui.Canvas
    $w = [Math]::Max(600, $Ui.Scroll.ClientSize.Width - [System.Windows.Forms.SystemInformation]::VerticalScrollBarWidth)
    $h = 0
    switch ($Which) {
        'Path'   { $h = Invoke-NtDrawPath -State $State -Graphics $Graphics -Width $w }
        'Health' { $h = Invoke-NtDrawHealth -State $State -Graphics $Graphics -Width $w }
        'Wifi'   { $h = Invoke-NtDrawWifi -State $State -Graphics $Graphics -Width $w }
    }
    $h = [Math]::Max([int]$h, $Ui.Scroll.ClientSize.Height)
    if ($canvas.Width -ne $w -or $canvas.Height -ne $h) {
        $canvas.Size = New-Object System.Drawing.Size($w, $h)
    }
}

# Renders a page to a bitmap for PNG export.
function New-NtMonitorBitmap {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [string]$Which, [int]$Width = 1100)
    # measure first, then draw at the needed height
    $probe = New-Object System.Drawing.Bitmap($Width, 4000)
    $h = 600
    $g = [System.Drawing.Graphics]::FromImage($probe)
    try {
        switch ($Which) {
            'Path'   { $h = Invoke-NtDrawPath -State $State -Graphics $g -Width $Width }
            'Health' { $h = Invoke-NtDrawHealth -State $State -Graphics $g -Width $Width }
            'Wifi'   { $h = Invoke-NtDrawWifi -State $State -Graphics $g -Width $Width }
        }
    } finally { $g.Dispose(); $probe.Dispose() }
    $bmp = New-Object System.Drawing.Bitmap($Width, [Math]::Max(200, [int]$h))
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        switch ($Which) {
            'Path'   { [void](Invoke-NtDrawPath -State $State -Graphics $g -Width $Width) }
            'Health' { [void](Invoke-NtDrawHealth -State $State -Graphics $g -Width $Width) }
            'Wifi'   { [void](Invoke-NtDrawWifi -State $State -Graphics $g -Width $Width) }
        }
    } finally { $g.Dispose() }
    $bmp
}

Export-ModuleMember -Function Invoke-NtDrawHealth, Invoke-NtDrawPath, Invoke-NtDrawWifi, New-NtMonitorTabs, Invoke-NtPaintMonitorCanvas,
    New-NtMonitorBitmap, ConvertTo-NtDouble
