# NetTool.MonitorTabs
# The Path, Health and Wi-Fi tabs: page construction and GDI+ drawing in the terminal theme.
# Each Invoke-NtDraw* function paints onto any Graphics (screen or PNG export) and returns the
# height it needed, so the caller can size the scrollable canvas. ASCII only.

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Models.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Live.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Render.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Theme.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Monitor.psm1') -DisableNameChecking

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
        $sep = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(70, (Get-NtColor 'Line')), 1)
        try { $G.DrawLine($sep, ($X + 1), ($Y + 17), ($X + $W - 1), ($Y + 17)) } finally { $sep.Dispose() }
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
                # the top 18 px hold the title and scale: the line stays below them
                $py = [single]($Y + $H - 3 - ($H - 22) * [Math]::Min(1.0, $v / $Max))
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


# ============================================================================ hour-of-day grid + day table

# Rows = dates (newest at the bottom), columns = hours. Cell colour: green fine, amber some loss or
# slow, red no answer for at least a minute, dark = no data. Average ping (ms) printed in the cell.
function Invoke-NtDrawHourGrid {
    param([System.Drawing.Graphics]$G, [Parameter(Mandatory)]$State, [int]$X, [int]$Y, [int]$Width, [int]$DayCount = 7)
    $dates = New-Object System.Collections.ArrayList
    for ($i = $DayCount - 1; $i -ge 0; $i--) { [void]$dates.Add((Get-Date).Date.AddDays(-$i).ToString('yyyy-MM-dd')) }
    # median latency as the "normal" level
    $avgs = New-Object System.Collections.ArrayList
    foreach ($d in $dates) { foreach ($h in 0..23) {
        $c = Get-NtHourCell -State $State -Date $d -Hour $h
        if ($null -ne $c -and [long]$c.Ok -gt 0) { [void]$avgs.Add([double]$c.Sum / [long]$c.Ok) }
    } }
    $median = 0.0
    if ($avgs.Count -gt 0) { $sorted = @($avgs | Sort-Object); $median = [double]$sorted[[int]($sorted.Count / 2)] }
    $left = $X + 86
    $cw = [Math]::Max(14.0, ($Width - $left - 12) / 24.0)
    for ($h = 0; $h -lt 24; $h += 2) { Invoke-NtText $G ('{0:D2}' -f $h) ([int]($left + $h * $cw + 2)) $Y 'Sub' 'S' }
    $Y += 16
    foreach ($d in $dates) {
        Invoke-NtText $G $d $X ($Y + 1) 'Sub' 'S'
        foreach ($h in 0..23) {
            $c = Get-NtHourCell -State $State -Date $d -Hour $h
            $col = 'Node'
            $txt = ''
            if ($null -ne $c -and ([long]$c.Ok + [long]$c.Lost) -gt 0) {
                $n = [long]$c.Ok + [long]$c.Lost
                $loss = 100.0 * [long]$c.Lost / $n
                $avg = 0.0
                if ([long]$c.Ok -gt 0) { $avg = [double]$c.Sum / [long]$c.Ok; $txt = ('{0:N0}' -f $avg) }
                $col = 'Line'
                if ([int]$c.DownMin -gt 0 -or $loss -ge 5) { $col = 'Bad' }
                elseif ($loss -ge 1 -or ($median -gt 0 -and $avg -gt [Math]::Max(2 * $median, $median + 20))) { $col = 'Gw' }
            }
            $cx = [single]($left + $h * $cw)
            $G.FillRectangle((Get-NtMBrush $col), $cx, [single]$Y, [single]($cw - 2), [single]15)
            if ($txt -ne '' -and $cw -ge 22) { $G.DrawString($txt, $script:MF.S, (Get-NtMBrush 'Back'), [single]($cx + 1), [single]($Y + 1)) }
        }
        $Y += 17
    }
    $Y + 4
}

function Get-NtDayRows {
    param([Parameter(Mandatory)]$State, [int]$Days = 30, [int]$Max = 30)
    $rows = New-Object System.Collections.ArrayList
    foreach ($d in @(Get-NtDaySummaries -State $State -Days $Days | Select-Object -First $Max)) {
        $col = 'Text'
        if ($d.DownMin -gt 0 -or $d.LossPct -ge 5) { $col = 'Bad' } elseif ($d.LossPct -ge 1) { $col = 'Gw' }
        $fmt = { param($v, $f) if ([double]$v -lt 0) { '-' } else { ([double]$v).ToString($f) } }
        [void]$rows.Add(@{ Cells = @($d.Date, (& $fmt $d.Availability 'N2'), [string]$d.DownMin, (& $fmt $d.LossPct 'N2'), (& $fmt $d.AvgMs 'N1'), (& $fmt $d.GwLossPct 'N2'), (& $fmt $d.GwAvgMs 'N1'), (& $fmt $d.DnsFailPct 'N1'), ('{0:N1} h' -f ($d.Minutes / 60.0))); Color = $col })
    }
    , $rows.ToArray()
}

$script:DayCols = @(@('Date', 100), @('Internet up %', 110), @('Down min', 80), @('Loss %', 70), @('Avg ms', 70), @('Router loss %', 110), @('Router ms', 80), @('DNS fail %', 90), @('Monitored', 90))


# Rows of check results: [STATUS] name  value  wrapped detail. Returns the new Y.
function Invoke-NtCheckRows {
    param([System.Drawing.Graphics]$G, [object[]]$Checks, [int]$Y, [int]$Width)
    foreach ($c in $Checks) {
        if ($null -eq $c) { continue }
        $col = 'Text'
        switch ([string]$c.Status) {
            'warn'    { $col = 'Gw' }
            'bad'     { $col = 'Bad' }
            'info'    { $col = 'Pc' }
            'unknown' { $col = 'Sub' }
        }
        $mark = @{ ok = '[ OK ]'; warn = '[WARN]'; bad = '[FAIL]'; info = '[INFO]'; unknown = '[ -- ]' }[[string]$c.Status]
        if ($null -eq $mark) { $mark = '[ -- ]' }
        Invoke-NtText $G $mark 12 $Y $col 'B'
        Invoke-NtText $G ([string]$c.Name) 70 $Y 'Text'
        $vy = Invoke-NtPara $G ([string]$c.Value) 290 $Y 210 $col 'B'
        $ny = Invoke-NtPara $G ([string]$c.Detail) 510 $Y ($Width - 522) 'Sub' 'S'
        $Y = [Math]::Max([Math]::Max($Y + 18, $ny), $vy)
    }
    $Y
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

    # ---- network checks (DHCP, duplicate IP, DNS integrity, captive portal, proxy/VPN, clock, MTU, router)
    $when = 'first run about a minute after start'
    if ($m.ChecksTime -gt [DateTime]::MinValue) { $when = 'last run ' + $m.ChecksTime.ToString('HH:mm:ss') + ', every 5 min; MTU every 6 h' }
    $y = Invoke-NtSection $g ('NETWORK CHECKS  (' + $when + ')') $y $W
    $checkRows = New-Object System.Collections.ArrayList
    foreach ($k in @($m.Checks.Keys)) { [void]$checkRows.Add($m.Checks[$k]) }
    $flap = @($m.DupIP.Keys)
    if ($flap.Count -gt 0) {
        $txt = (@($flap | ForEach-Object { '{0} ({1})' -f $_, $m.DupIP[$_].Macs }) -join '; ')
        [void]$checkRows.Add([pscustomobject]@{ Name = 'Duplicate IP (ARP)'; Status = 'bad'; Value = ('{0} address(es)' -f $flap.Count); Detail = ('Several devices answer for: ' + $txt) })
    } elseif ($State.HasData) {
        [void]$checkRows.Add([pscustomobject]@{ Name = 'Duplicate IP (ARP)'; Status = 'ok'; Value = 'none'; Detail = 'No address has flipped between devices this session' })
    }
    if ($checkRows.Count -eq 0) {
        Invoke-NtText $g '(waiting for the first run)' 12 $y 'Sub'
        $y += 20
    }
    foreach ($c in $checkRows) {
        $col = 'Text'
        switch ([string]$c.Status) {
            'warn'    { $col = 'Gw' }
            'bad'     { $col = 'Bad' }
            'info'    { $col = 'Pc' }
            'unknown' { $col = 'Sub' }
        }
        $mark = @{ ok = '[ OK ]'; warn = '[WARN]'; bad = '[FAIL]'; info = '[INFO]'; unknown = '[ -- ]' }[[string]$c.Status]
        if ($null -eq $mark) { $mark = '[ -- ]' }
        Invoke-NtText $g $mark 12 $y $col 'B'
        Invoke-NtText $g ([string]$c.Name) 70 $y 'Text'
        $vy = Invoke-NtPara $g ([string]$c.Value) 290 $y 210 $col 'B'
        $ny = Invoke-NtPara $g ([string]$c.Detail) 510 $y ($W - 522) 'Sub' 'S'
        $y = [Math]::Max([Math]::Max($y + 18, $ny), $vy)
    }

    # ---- IoT / smart-home devices
    $iot = @($m['Iot'])
    if ($iot.Count -gt 0 -and $null -ne $iot[0]) {
        $y += 6
        $y = Invoke-NtSection $g ('IOT / SMART-HOME DEVICES ON THIS NETWORK  ({0})' -f $iot.Count) $y $W
        $rows = New-Object System.Collections.ArrayList
        foreach ($r in $iot) {
            $col = 'Text'
            if ($r.Level -eq 'warn') { $col = 'Gw' } elseif ($r.Level -eq 'bad') { $col = 'Bad' }
            $risk = [string]$r.Risks
            if ($risk -eq '') { $risk = 'nothing risky seen' }
            [void]$rows.Add(@{ Cells = @($r.Name, $r.IP, $r.Kind, $r.Why, $risk); Color = $col })
        }
        $y = Invoke-NtTable $g 12 $y @(@('Device', 200), @('IP', 110), @('Looks like', 190), @('Why IoT', 220), @('Risks', 420)) $rows.ToArray() $W
        $y = Invoke-NtPara $g 'Best practice: give smart-home gadgets their own network (most routers call it "guest" or "IoT" network) so a hacked plug or camera cannot reach your PCs, keep their apps/firmware updated, and turn off UPnP on devices that do not need it. Note: casting from your phone to a TV/Chromecast only works when both are on the same network.' 12 ($y + 4) ($W - 24) 'Sub' 'S'
    }
    $y += 10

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
    # PC asleep: one lane across the last 24 h
    Invoke-NtText $g 'PC asleep' 12 $y 'Sub'
    $g.FillRectangle((Get-NtMBrush 'Node'), $left, $y + 2, $stripW, 14)
    foreach ($sl in @($m.Sleeps)) {
        if ($null -eq $sl) { continue }
        $a = ($nowMin - [DateTime]$sl.Start).TotalMinutes
        $b = ($nowMin - [DateTime]$sl.End).TotalMinutes
        if ($a -lt 0 -or $b -ge 1440) { continue }
        $a = [Math]::Min(1440.0, $a); $b = [Math]::Max(0.0, $b)
        $x1 = $left + $stripW * (1 - $a / 1440.0)
        $x2 = $left + $stripW * (1 - $b / 1440.0)
        $g.FillRectangle((Get-NtMBrush 'Pc'), [single]$x1, [single]($y + 5), [single][Math]::Max(1.0, $x2 - $x1), [single]8)
    }
    $y += 20
    for ($h = 24; $h -ge 0; $h -= 3) {
        $x = $left + $stripW * (1 - $h / 24.0)
        $lbl = '-{0}h' -f $h
        if ($h -eq 0) { $lbl = 'now' }
        Invoke-NtText $g $lbl ([int]$x - 10) $y 'Sub' 'S'
    }
    $y += 18
    Invoke-NtText $g 'green = answered   amber = some loss   red = no answer   dark = no data (tool not running)   cyan = PC asleep (not counted as outage)' 12 $y 'Sub' 'S'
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
        $expiry = ([string]$s.Type -in 'cert', 'domain')
        $res = $null
        if ($m.SvcResults.ContainsKey($name)) { $res = $m.SvcResults[$name] }
        $status = 'waiting'; $ms = '-'; $det = ''; $col = 'Sub'
        if ($null -ne $res) {
            if ($res.Ok) { $status = 'UP'; $col = 'Ok' } else { $status = 'DOWN'; $col = 'Bad' }
            if ($expiry) { if ($res.Ok) { $status = 'OK' } else { $status = 'WARN'; $col = 'Gw' } }
            $ms = ('{0} ms' -f $res.Ms)
            $det = [string]$res.Detail
        }
        $up = '-'
        if (-not $expiry -and $m.SvcHist.ContainsKey($name) -and $m.SvcHist[$name].Count -gt 0) {
            $okN = @($m.SvcHist[$name] | Where-Object { $_ }).Count
            $up = ('{0:N1} %' -f (100.0 * $okN / $m.SvcHist[$name].Count))
        }
        [void]$rows.Add(@{ Cells = @($name, ([string]$s.Type).ToUpper(), $target, $status, $ms, $up, $det); Color = $col })
    }
    $y = Invoke-NtTable $g 12 $y @(@('Service', 150), @('Type', 60), @('Target', 240), @('Status', 60), @('Time', 70), @('Uptime', 70), @('Detail', 470)) $rows.ToArray() $W
    $y += 12

    # ---- alerts
    $y = Invoke-NtSection $g 'ALERTS  (also in Data\alerts.log)' $y $W
    $rows = New-Object System.Collections.ArrayList
    foreach ($a in @($m.Alerts | Select-Object -First 14)) {
        [void]$rows.Add(@{ Cells = @(([DateTime]$a.Time).ToString('MM-dd HH:mm:ss'), ([string]$a.Level).ToUpper(), $a.Text); Color = (Get-NtLevelColor ([string]$a.Level)) })
    }
    $y = Invoke-NtTable $g 12 $y @(@('Time', 120), @('Level', 60), @('Message', 900)) $rows.ToArray() $W
    $y += 12

    # ---- change log
    $y = Invoke-NtSection $g 'CHANGE LOG  (public IP, gateway, DNS, DHCP, Wi-Fi network, access point; Data\changes.log)' $y $W
    $rows = New-Object System.Collections.ArrayList
    foreach ($c in @($m.Changes | Select-Object -First 10)) {
        $col = 'Text'
        if ([string]$c.What -in 'Gateway', 'DNS servers', 'DHCP server') { $col = 'Gw' }
        [void]$rows.Add(@{ Cells = @(([DateTime]$c.Time).ToString('yyyy-MM-dd HH:mm'), $c.What, $c.From, $c.To); Color = $col })
    }
    $y = Invoke-NtTable $g 12 $y @(@('Time', 140), @('What', 120), @('From', 300), @('To', 300)) $rows.ToArray() $W
    $y += 12

    # ---- long-term history
    $note = ''
    if (-not [bool]$m.HistoryLoaded) { $note = '  (loading saved history...)' }
    $y = Invoke-NtSection $g ('LAST 30 DAYS  (Data\history)' + $note) $y $W
    $y = Invoke-NtTable $g 12 $y $script:DayCols (Get-NtDayRows -State $State -Days 30 -Max 14) $W
    $y += 12
    $y = Invoke-NtSection $g 'HOUR OF DAY, LAST 7 DAYS  (internet: avg ms per hour; amber = loss or slow, red = outage)' $y $W
    $y = Invoke-NtDrawHourGrid -G $g -State $State -X 12 -Y $y -Width $W -DayCount 7
    $y += 10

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

    # ---- route watch (scheduled traceroutes)
    $y += 10
    $routes = $null
    if ($State.Mon.ContainsKey('Routes')) { $routes = $State.Mon.Routes }
    $y = Invoke-NtSection $g 'ROUTE WATCH  (automatic traceroute every 15 min; changes and new loss are alerted)' $y $W
    if ($null -eq $routes -or $routes.Count -eq 0) {
        Invoke-NtText $g 'First check about 2 minutes after start.' 12 $y 'Sub'
        $y += 22
    } else {
        foreach ($k in @($routes.Keys | Sort-Object)) {
            $rt = $routes[$k]
            $hops = @($rt.Trace.Hops)
            $reach = 'reached'
            if (-not $rt.Trace.Reached) { $reach = 'NOT reached' }
            Invoke-NtText $g ('{0} ({1})  {2} hops, {3}, checked {4}' -f $k, $rt.Trace.Address, $hops.Count, $reach, ([DateTime]$rt.Time).ToString('HH:mm')) 12 $y 'Text' 'B'
            $y += 18
            $line = (@($hops | ForEach-Object {
                $ipT = [string]$_.IP; if ($ipT -eq '') { $ipT = '*' }
                $ms = ''; if ([double]$_.Ms -ge 0) { $ms = (' {0:N0}ms' -f $_.Ms) }
                $ls = ''; if ([double]$_.Loss -gt 0) { $ls = (' {0}%!' -f $_.Loss) }
                ('{0}:{1}{2}{3}' -f $_.Ttl, $ipT, $ms, $ls)
            }) -join '  >  ')
            $col = 'Sub'
            if ([int]$rt.LossFrom -gt 0) { $col = 'Gw' }
            $y = Invoke-NtPara $g $line 24 $y ($W - 36) $col 'S'
            $y += 4
        }
        $chg = @()
        if ($State.Mon.ContainsKey('RouteChanges')) { $chg = @($State.Mon.RouteChanges | Select-Object -First 8) }
        if ($chg.Count -gt 0) {
            Invoke-NtText $g 'Recent changes:' 12 $y 'Text'
            $y += 18
            foreach ($c in $chg) { $y = Invoke-NtPara $g (('{0}  {1}' -f ([DateTime]$c.Time).ToString('dd.MM HH:mm'), $c.Text)) 24 $y ($W - 36) 'Sub' 'S' }
        } else { Invoke-NtText $g 'No route changes since start.' 12 $y 'Sub'; $y += 18 }
    }
    Invoke-NtDrawScanlines -Graphics $g
    $y + 10
}

# ============================================================================ Wi-Fi tab drawing

# ---------------------------------------------------------------------------- Wi-Fi channel planner

# Which of the nearby networks are "yours": same SSID as now, or the same name with an extender
# suffix (_EXT, -EXT, _5G, -2.4 ...), or a known access point for your SSID.
function Get-NtOwnNetworks {
    param($State, $Nets, $Sum)
    $own = @()
    if ([string]$Sum.SSID -eq '') { return $own }
    $base = ([string]$Sum.SSID) -replace '(?i)[ _\-.]*(ext|extender|rpt|repeater|5g|5ghz|2\.4g?|2g|24g?|plus|mesh)$', ''
    $base = $base -replace '^(?i)(5\.0|2\.4)[ _\-.]*', ''
    foreach ($n in @($Nets)) {
        $sid = [string]$n.SSID
        $nb = ($sid -replace '(?i)[ _\-.]*(ext|extender|rpt|repeater|5g|5ghz|2\.4g?|2g|24g?|plus|mesh)$', '') -replace '^(?i)(5\.0|2\.4)[ _\-.]*', ''
        if ($sid -eq [string]$Sum.SSID -or ($base.Length -ge 3 -and $nb -eq $base)) { $own += $n }
    }
    $own
}

function Invoke-NtDrawChannelBars {
    param([System.Drawing.Graphics]$G, [int[]]$Channels, [hashtable]$Load, [int[]]$Mine, [int[]]$Best, [int]$X, [int]$Y, [int]$W)
    $maxL = 0.5
    foreach ($c in $Channels) { if ([double]$Load[$c] -gt $maxL) { $maxL = [double]$Load[$c] } }
    $n = $Channels.Count
    $bw = [int][Math]::Max(10, [Math]::Min(44, ($W - 20) / $n - 4))
    $baseY = $Y + 64
    for ($i = 0; $i -lt $n; $i++) {
        $c = $Channels[$i]
        $hgt = [int](58 * [double]$Load[$c] / $maxL)
        $col = 'Line'
        if ($Best -contains $c) { $col = 'Ok' }
        if ($Mine -contains $c) { $col = 'Pc' }
        $bx = $X + $i * ($bw + 4)
        $G.FillRectangle((Get-NtMBrush $col), $bx, $baseY - $hgt, $bw, [Math]::Max(1, $hgt))
        Invoke-NtText $G ([string]$c) $bx ($baseY + 2) 'Sub' 'S'
    }
    $baseY + 20
}

# Crowding per channel on both bands, where your router / extender sit, and which channels to use.
function Invoke-NtDrawChannelPlanner {
    param([System.Drawing.Graphics]$G, $State, $Nets, $Sum, [int]$Top, [int]$W)
    $y = Invoke-NtSection $G 'CHANNEL PLANNER  (cyan = your network, green = recommended)' $Top $W
    $netList = @($Nets)
    if ($netList.Count -eq 0) {
        Invoke-NtText $G 'Press "Scan networks" (or keep this tab open for a minute) to see how crowded each channel is.' 12 $y 'Sub'
        return ($y + 28)
    }
    $own = @(Get-NtOwnNetworks -State $State -Nets $netList -Sum $Sum)
    $ownB = @{}
    foreach ($o in $own) { $ownB[[string]$o.BSSID] = $true }
    $others = @($netList | Where-Object { -not $ownB.ContainsKey([string]$_.BSSID) })

    # --- 2.4 GHz: a 20 MHz network spills over +-2 channels; only 1/6/11 do not overlap
    $l24 = @{}
    foreach ($c in 1..13) { $l24[$c] = 0.0 }
    foreach ($n in $others) {
        $c = [int]$n.Channel
        if ($c -lt 1 -or $c -gt 14) { continue }
        foreach ($k in ($c - 2)..($c + 2)) { if ($l24.ContainsKey($k)) { $l24[$k] += [double]$n.Signal / 100.0 } }
    }
    $mine24 = @($own | Where-Object { [int]$_.Channel -ge 1 -and [int]$_.Channel -le 14 } | ForEach-Object { [int]$_.Channel })
    $best24 = 1
    foreach ($c in 1, 6, 11) { if ($l24[$c] -lt $l24[$best24]) { $best24 = $c } }
    Invoke-NtText $G '2.4 GHz' 12 $y 'Text' 'B'
    $y = Invoke-NtDrawChannelBars -G $G -Channels @(1..13) -Load $l24 -Mine $mine24 -Best @($best24) -X 80 -Y $y -W ([Math]::Min(700, $W - 100))

    # --- 5 GHz: count 80 MHz blocks (most routers use 80 MHz there)
    $ch5 = @(36, 40, 44, 48, 52, 56, 60, 64, 100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140, 144, 149, 153, 157, 161, 165)
    $l5 = @{}
    foreach ($c in $ch5) { $l5[$c] = 0.0 }
    $blockOf = { param([int]$c) if ($c -ge 149) { return 149 + 16 * [int][Math]::Floor(($c - 149) / 16) }; 36 + 16 * [int][Math]::Floor(($c - 36) / 16) }
    foreach ($n in $others) {
        $c = [int]$n.Channel
        if ($c -le 14) { continue }
        $b0 = & $blockOf $c
        foreach ($k in $b0, ($b0 + 4), ($b0 + 8), ($b0 + 12)) { if ($l5.ContainsKey($k)) { $l5[$k] += [double]$n.Signal / 100.0 } }
    }
    $mine5 = @($own | Where-Object { [int]$_.Channel -gt 14 } | ForEach-Object { [int]$_.Channel })
    $blocks = @(@{ Start = 36; Name = '36-48'; Dfs = $false }, @{ Start = 52; Name = '52-64 (DFS)'; Dfs = $true }, @{ Start = 100; Name = '100-112 (DFS)'; Dfs = $true }, @{ Start = 116; Name = '116-128 (DFS)'; Dfs = $true }, @{ Start = 132; Name = '132-144 (DFS)'; Dfs = $true }, @{ Start = 149; Name = '149-161'; Dfs = $false })
    $bestBlock = $null
    foreach ($bl in $blocks) {
        $load = [double]$l5[[int]$bl.Start]
        if ($bl.Dfs) { $load += 0.3 }                                     # small penalty: radar checks can move you
        if ($null -eq $bestBlock -or $load -lt $bestBlock.L) { $bestBlock = @{ B = $bl; L = $load } }
    }
    $best5 = @(); if ($null -ne $bestBlock) { $s0 = [int]$bestBlock.B.Start; $best5 = @($s0, ($s0 + 4), ($s0 + 8), ($s0 + 12)) }
    Invoke-NtText $G '5 GHz' 12 $y 'Text' 'B'
    $y = Invoke-NtDrawChannelBars -G $G -Channels $ch5 -Load $l5 -Mine $mine5 -Best $best5 -X 80 -Y $y -W ([Math]::Min(1100, $W - 100))

    # --- advice
    $tips = New-Object System.Collections.ArrayList
    foreach ($o in $own) {
        $c = [int]$o.Channel
        $band = '5 GHz'; if ($c -le 14) { $band = '2.4 GHz' }
        $crowd = 0
        if ($c -le 14) { $crowd = @($others | Where-Object { [int]$_.Channel -ge 1 -and [int]$_.Channel -le 14 -and [Math]::Abs([int]$_.Channel - $c) -le 4 }).Count }
        else { $b0 = & $blockOf $c; $crowd = @($others | Where-Object { [int]$_.Channel -gt 14 -and (& $blockOf ([int]$_.Channel)) -eq $b0 }).Count }
        [void]$tips.Add(('"{0}" ({1}, {2}%) is on {3} channel {4}: {5} other network(s) overlap.' -f $o.SSID, $o.BSSID, $o.Signal, $band, $c, $crowd))
    }
    if ($mine24.Count -gt 0 -and -not ($mine24 -contains $best24)) { [void]$tips.Add(('2.4 GHz: switch to channel {0} (least crowded of 1/6/11). Never use 2-5 or 7-10: they overlap two of the main channels.' -f $best24)) }
    elseif ($mine24.Count -gt 0) { [void]$tips.Add(('2.4 GHz: channel {0} is already the best choice.' -f $best24)) }
    else { [void]$tips.Add(('2.4 GHz: best channel here is {0}.' -f $best24)) }
    if ($null -ne $bestBlock) {
        $in = @($mine5 | Where-Object { (& $blockOf $_) -eq [int]$bestBlock.B.Start }).Count -gt 0
        if ($mine5.Count -gt 0 -and -not $in) { [void]$tips.Add(('5 GHz: move to channels {0} (least crowded 80 MHz block).' -f $bestBlock.B.Name)) }
        elseif ($mine5.Count -gt 0) { [void]$tips.Add(('5 GHz: your block {0} is already the least crowded.' -f $bestBlock.B.Name)) }
        else { [void]$tips.Add(('5 GHz: least crowded 80 MHz block here is {0}.' -f $bestBlock.B.Name)) }
    }
    $sameCh = @($own | Group-Object -Property Channel | Where-Object { $_.Count -gt 1 })
    if ($sameCh.Count -gt 0 -and @($own | Select-Object -ExpandProperty SSID -Unique).Count -gt 1) {
        [void]$tips.Add('Your router and extender share a channel: an extender on one radio halves the speed (it hears and repeats on the same channel). If it allows, link it on 5 GHz and serve devices on the other band, or use a cable/mesh backhaul.')
    }
    [void]$tips.Add('DFS channels (52-144) are often empty but the router must listen for radar first and may jump channel; 36-48 is the safe default in Europe.')
    foreach ($t in $tips) { $y = Invoke-NtPara $G ('- ' + $t) 12 $y ($W - 24) 'Sub' 'S' }
    $y + 8
}

# ---------------------------------------------------------------------------- access point comparison

function Invoke-NtDrawApComparison {
    param([System.Drawing.Graphics]$G, $State, [int]$Top, [int]$W)
    $y = Invoke-NtSection $G 'ACCESS POINT COMPARISON  (router vs extender, from everyday use)' $Top $W
    $list = Get-NtApComparison -State $State
    $list = @($list)
    if ($list.Count -eq 0) {
        $y = Invoke-NtPara $G 'Nothing measured yet. The tool records signal, link rate, ping and loss for every access point you are connected to (and speed tests run there). Use the PC on the router''s Wi-Fi for a while, then on the extender''s, and the table shows which one is really better.' 12 $y ($W - 24) 'Sub'
        return ($y + 8)
    }
    $fmt = { param($v, $f, $u) if ([double]$v -lt 0) { '-' } else { ([double]$v).ToString($f) + $u } }
    $rows = New-Object System.Collections.ArrayList
    foreach ($r in $list) {
        $col = 'Text'
        if ($r.Current) { $col = 'Pc' }
        if ($r.GwLoss -ge 2) { $col = 'Gw' }
        $sp = '-'
        if ($r.Down -ge 0) { $sp = ('{0:N0} / {1:N0} ({2})' -f $r.Down, [Math]::Max(0, $r.Up), $r.Tests) }
        $nm = $r.Ssid
        if ($r.Current) { $nm = '> ' + $nm }
        [void]$rows.Add(@{ Cells = @($nm, $r.Bssid, ('{0} ch{1}' -f $r.Band, $r.Channel), ('{0} min' -f $r.Minutes), (& $fmt $r.Signal 'N0' ' %'), (& $fmt $r.Rx 'N0' ''), (& $fmt $r.GwMs 'N1' ' ms'), (& $fmt $r.GwLoss 'N2' ' %'), (& $fmt $r.NetMs 'N0' ' ms'), (& $fmt $r.NetLoss 'N2' ' %'), $sp); Color = $col })
    }
    $y = Invoke-NtTable $G 12 $y @(@('Network', 150), @('BSSID', 140), @('Band', 100), @('Time', 70), @('Signal', 60), @('Link Mbit', 75), @('Router ms', 80), @('Router loss', 85), @('Inet ms', 70), @('Inet loss', 75), @('Speed down/up (tests)', 170)) $rows.ToArray() $W
    # verdict: compare the two most used access points
    $topTwo = @($list | Where-Object { $_.Minutes -ge 5 } | Sort-Object -Property Minutes -Descending | Select-Object -First 2)
    if ($topTwo.Count -eq 2) {
        $a = $topTwo[0]; $b = $topTwo[1]
        $better = $a; $worse = $b
        $score = { param($r) $s = 0.0; if ($r.GwLoss -ge 0) { $s += $r.GwLoss * 10 }; if ($r.GwMs -ge 0) { $s += $r.GwMs }; if ($r.Down -gt 0) { $s -= $r.Down / 20.0 }; $s }
        if ((& $score $b) -lt (& $score $a)) { $better = $b; $worse = $a }
        $parts = @()
        if ($worse.GwLoss -ge 0 -and $better.GwLoss -ge 0) { $parts += ('{0:N2} vs {1:N2} % loss to the router' -f $worse.GwLoss, $better.GwLoss) }
        if ($worse.GwMs -ge 0 -and $better.GwMs -ge 0) { $parts += ('{0:N1} vs {1:N1} ms router ping' -f $worse.GwMs, $better.GwMs) }
        if ($worse.Down -gt 0 -and $better.Down -gt 0) { $parts += ('{0:N0} vs {1:N0} Mbps download' -f $worse.Down, $better.Down) }
        $txt = ('Verdict: "{0}" ({1}) is better than "{2}" ({3}): {4}.' -f $better.Ssid, $better.Bssid, $worse.Ssid, $worse.Bssid, ($parts -join ', '))
        if ($worse.GwLoss -ge 1 -and $better.GwLoss -lt 0.5) { $txt += ' The loss comes from the weaker link: move the extender closer to the router (where the PC still gets 50-70 % signal from the router) or connect it with a cable.' }
        if ($better.Down -le 0 -or $worse.Down -le 0) { $txt += ' Run a speed test on each to compare speed too.' }
        $y = Invoke-NtPara $G $txt 12 ($y + 4) ($W - 24) 'Text'
    } else {
        $y = Invoke-NtPara $G 'Use each access point for at least 5 minutes (and run a speed test on each) for a verdict.' 12 ($y + 4) ($W - 24) 'Sub' 'S'
    }
    $y + 8
}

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

    # security: encryption, evil twins, weak networks nearby
    $y = Invoke-NtSection $g 'WI-FI SECURITY' $y $W
    $secRows = @()
    foreach ($k in 'wifisec', 'eviltwin', 'weaknear') { if ($m.Checks.Contains($k)) { $secRows += $m.Checks[$k] } }
    if ($secRows.Count -eq 0) {
        Invoke-NtText $g '(waiting for Wi-Fi data and a nearby-network scan)' 12 $y 'Sub'
        $y += 20
    } else {
        $y = Invoke-NtCheckRows -G $g -Checks $secRows -Y $y -Width $W
    }
    $sumNow = Get-NtWifiSummary $wifi.Info
    if ($sumNow.SSID -ne '' -and $null -ne $m.KnownAps -and $m.KnownAps.ContainsKey($sumNow.SSID)) {
        $y = Invoke-NtPara $g ('Known access points for "{0}": {1}' -f $sumNow.SSID, (@($m.KnownAps[$sumNow.SSID]) -join ', ')) 12 $y ($W - 24) 'Sub' 'S'
    }
    $y += 10

    # nearby networks + channel crowding
    $when = 'not scanned yet'
    if ($wifi.NetTime -gt [DateTime]::MinValue) { $when = 'scanned ' + $wifi.NetTime.ToString('HH:mm:ss') + ', every 60 s while this tab is open' }
    $y = Invoke-NtSection $g ('NEARBY NETWORKS  (' + $when + ')') $y $W
    $nets = @($wifi.Networks | Sort-Object -Property Signal -Descending)
    $rows = New-Object System.Collections.ArrayList
    foreach ($n in ($nets | Select-Object -First 18)) {
        $col = 'Text'
        if ($sum.BSSID -ne '' -and [string]$n.BSSID -eq $sum.BSSID.ToLower()) { $col = 'Pc' }
        $sec = Get-NtWifiSecRating -Auth ([string]$n.Auth) -Cipher ([string]$n.Cipher)
        if ($col -eq 'Text' -and $sec.Rank -in 0, 1) { $col = 'Gw' }
        [void]$rows.Add(@{ Cells = @($n.SSID, $n.BSSID, ('{0} %' -f $n.Signal), [string]$n.Channel, $n.Band, $n.Radio, $sec.Label); Color = $col })
    }
    $y = Invoke-NtTable $g 12 $y @(@('SSID', 200), @('BSSID', 150), @('Signal', 70), @('Ch', 40), @('Band', 70), @('Radio', 90), @('Security', 150)) $rows.ToArray() $W
    $y += 12

    $y = Invoke-NtDrawChannelPlanner -G $g -State $State -Nets $nets -Sum $sum -Top $y -W $W
    $y = Invoke-NtDrawApComparison -G $g -State $State -Top $y -W $W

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


# ============================================================================ ISP report

# Returns @{ Bitmap; Text } covering the last $Days days.
function New-NtIspReport {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [int]$Days = 7, [double]$SubDown = 0, [double]$SubUp = 0)
    $since = (Get-Date).Date.AddDays(-($Days - 1))
    $sumDays = @(Get-NtDaySummaries -State $State -Days $Days)
    $outs = @(Get-NtOutagesSince -State $State -Since $since)
    $tests = @(Get-NtSpeedTestsSince -State $State -Since $since)
    $pub = $State.Public

    # ---- numbers
    $mins = 0; $down = 0; $netOk = [long]0; $netLost = [long]0; $netSum = [long]0; $gwOk = [long]0; $gwLost = [long]0; $gwSum = [long]0
    foreach ($k in @($State.Mon.Days.Keys)) {
        $dt = [DateTime]::ParseExact($k, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
        if ($dt -lt $since) { continue }
        $d = $State.Mon.Days[$k]
        $mins += [int]$d.Minutes; $down += [int]$d.DownMin
        $netOk += [long]$d.NetOk; $netLost += [long]$d.NetLost; $netSum += [long]$d.NetSum
        $gwOk += [long]$d.GwOk; $gwLost += [long]$d.GwLost; $gwSum += [long]$d.GwSum
    }
    $avail = '-'; if ($mins -gt 0) { $avail = ('{0:N2} %' -f (100.0 * ($mins - $down) / $mins)) }
    $netLoss = '-'; if (($netOk + $netLost) -gt 0) { $netLoss = ('{0:N2} %' -f (100.0 * $netLost / ($netOk + $netLost))) }
    $gwLoss = '-'; if (($gwOk + $gwLost) -gt 0) { $gwLoss = ('{0:N2} %' -f (100.0 * $gwLost / ($gwOk + $gwLost))) }
    $netAvg = '-'; if ($netOk -gt 0) { $netAvg = ('{0:N1} ms' -f ($netSum / [double]$netOk)) }
    $gwAvg = '-'; if ($gwOk -gt 0) { $gwAvg = ('{0:N1} ms' -f ($gwSum / [double]$gwOk)) }
    $inetOuts = @($outs | Where-Object { $_.Scope -eq 'Internet' })
    $totalOut = 0; $longest = 0
    foreach ($o in $inetOuts) { $totalOut += [int]$o.Seconds; if ([int]$o.Seconds -gt $longest) { $longest = [int]$o.Seconds } }
    $downs = @($tests | ForEach-Object { ConvertTo-NtDouble $_.DownMbps } | Where-Object { $_ -gt 0 })
    $ups = @($tests | ForEach-Object { ConvertTo-NtDouble $_.UpMbps } | Where-Object { $_ -gt 0 })
    $stat = {
        param($vals, $sub)
        if (@($vals).Count -eq 0) { return 'no tests' }
        $a = (@($vals) | Measure-Object -Average -Minimum -Maximum)
        $t = ('avg {0:N0}, min {1:N0}, max {2:N0} Mbps' -f $a.Average, $a.Minimum, $a.Maximum)
        if ($sub -gt 0) {
            $below = @($vals | Where-Object { $_ -lt 0.5 * $sub }).Count
            $t += ('  = {0:N0} % of the {1:N0} Mbps subscription on average; {2} of {3} tests below half' -f (100.0 * $a.Average / $sub), $sub, $below, @($vals).Count)
        }
        $t
    }
    $verdict = 'Not enough data yet for a verdict; leave the tool running for a few days.'
    if ($mins -gt 60) {
        $gwLossV = 0.0; if (($gwOk + $gwLost) -gt 0) { $gwLossV = 100.0 * $gwLost / ($gwOk + $gwLost) }
        $netLossV = 0.0; if (($netOk + $netLost) -gt 0) { $netLossV = 100.0 * $netLost / ($netOk + $netLost) }
        if ($inetOuts.Count -eq 0 -and $netLossV -lt 1) { $verdict = 'The connection was stable in this period: no internet outages and negligible packet loss.' }
        elseif ($gwLossV -lt 0.5 -and ($netLossV -ge 1 -or $inetOuts.Count -gt 0)) { $verdict = ('The fault is on the ISP side: the router answered normally ({0} loss) while the internet had {1} outage(s) and {2} packet loss.' -f $gwLoss, $inetOuts.Count, $netLoss) }
        elseif ($gwLossV -ge 0.5) { $verdict = ('There was also packet loss to the router itself ({0}); local Wi-Fi/cabling should be ruled out before blaming the ISP.' -f $gwLoss) }
    }

    # ---- text version
    $repLines = New-Object System.Collections.ArrayList
    $add = { param($l) [void]$repLines.Add([string]$l) }
    & $add 'NETWORK QUALITY REPORT'
    & $add ('Period: {0} to {1} ({2} days)   Generated: {3}' -f $since.ToString('yyyy-MM-dd'), (Get-Date).ToString('yyyy-MM-dd HH:mm'), $Days, (Get-Date).ToString('yyyy-MM-dd HH:mm'))
    & $add ('Connection: public IP {0}   provider {1}   location {2}' -f $pub.IP, $pub.Org, $pub.Location)
    & $add ('Measured from: {0}, pinging the router {1} and {2} once per second' -f [Environment]::MachineName, $State.GwIP, $State.ProbeHost)
    & $add ''
    & $add 'SUMMARY'
    & $add ('  Internet availability: {0} ({1} minutes down out of {2} monitored)' -f $avail, $down, $mins)
    & $add ('  Internet outages: {0}, total {1}, longest {2}' -f $inetOuts.Count, (Format-NtDuration $totalOut), (Format-NtDuration $longest))
    & $add ('  Packet loss: internet {0}, router {1}' -f $netLoss, $gwLoss)
    & $add ('  Average ping: internet {0}, router {1}' -f $netAvg, $gwAvg)
    & $add ('  Download: {0}' -f (& $stat $downs $SubDown))
    & $add ('  Upload:   {0}' -f (& $stat $ups $SubUp))
    & $add ('  Verdict: {0}' -f $verdict)
    & $add ''
    & $add 'DAILY'
    & $add '  Date        Up %     Down min  Loss %  Avg ms  Router loss %'
    foreach ($d in $sumDays) {
        & $add ('  {0}  {1,7}  {2,8}  {3,6}  {4,6}  {5,6}' -f $d.Date, ('{0:N2}' -f $d.Availability), $d.DownMin, ('{0:N2}' -f $d.LossPct), ('{0:N1}' -f $d.AvgMs), ('{0:N2}' -f $d.GwLossPct))
    }
    & $add ''
    & $add 'OUTAGES'
    if ($outs.Count -eq 0) { & $add '  none recorded' }
    foreach ($o in ($outs | Select-Object -First 40)) {
        $dur = Format-NtDuration ([int]$o.Seconds)
        if ($o.Open) { $dur += ' (ongoing)' }
        & $add ('  {0}  {1,-8}  {2}' -f ([DateTime]$o.Start).ToString('yyyy-MM-dd HH:mm:ss'), $o.Scope, $dur)
    }
    & $add ''
    & $add 'SPEED TESTS'
    if ($tests.Count -eq 0) { & $add '  none in this period' }
    foreach ($t in $tests) { & $add ('  {0}  {1,-9} down {2,7}  up {3,7}  ping {4,6}  loss {5,6} %  bloat {6}' -f $t.Time, $t.Trigger, $t.DownMbps, $t.UpMbps, $t.IdleMs, $t.LossInternet, $t.Bufferbloat) }
    $pathV = ''
    if ($null -ne $State.Mon.Path -and $State.Mon.Path.Hops.Count -gt 0) {
        $pathV = Get-NtPathVerdict -State $State
        & $add ''
        & $add ('PATH TO {0}: {1}' -f $State.Mon.Path.Target, $pathV)
    }
    $text = ($repLines.ToArray() -join "`r`n")

    # ---- picture
    $W = 1100
    $draw = {
        param($g)
        Initialize-NtMG $g
        $y = 12
        $g.DrawString('NETWORK QUALITY REPORT', (New-NtThemeFont 16 $true), (Get-NtMBrush 'Text'), [single]12, [single]$y)
        $y += 34
        for ($i = 1; $i -le 3; $i++) { Invoke-NtText $g $repLines[$i] 12 $y 'Sub'; $y += 17 }
        $y += 6
        $y = Invoke-NtSection $g 'SUMMARY' $y $W
        for ($i = 6; $i -le 11; $i++) { Invoke-NtText $g ($repLines[$i].Trim()) 12 $y 'Text'; $y += 18 }
        $y = Invoke-NtPara $g ('Verdict: ' + $verdict) 12 $y ($W - 24) 'Text' 'B'
        $y += 8
        $y = Invoke-NtSection $g 'DAILY' $y $W
        $y = Invoke-NtTable $g 12 $y $script:DayCols (Get-NtDayRows -State $State -Days $Days -Max 31) $W
        $y += 10
        $y = Invoke-NtSection $g ('HOUR OF DAY  (avg ping to the internet; amber = loss or slow, red = outage)') $y $W
        $y = Invoke-NtDrawHourGrid -G $g -State $State -X 12 -Y $y -Width $W -DayCount ([Math]::Min($Days, 14))
        $y += 8
        $y = Invoke-NtSection $g 'OUTAGES' $y $W
        $rows = New-Object System.Collections.ArrayList
        foreach ($o in ($outs | Select-Object -First 20)) {
            $dur = Format-NtDuration ([int]$o.Seconds)
            if ($o.Open) { $dur += ' (ongoing)' }
            [void]$rows.Add(@{ Cells = @(([DateTime]$o.Start).ToString('yyyy-MM-dd HH:mm:ss'), $o.Scope, $dur); Color = 'Gw' })
        }
        $y = Invoke-NtTable $g 12 $y @(@('Started', 180), @('Scope', 100), @('Duration', 160)) $rows.ToArray() $W
        $y += 10
        $y = Invoke-NtSection $g 'SPEED TESTS' $y $W
        $gw2 = [int](($W - 36) / 2)
        [void](Invoke-NtLineGraph $g 12 $y $gw2 70 $downs ([Math]::Max($SubDown * 1.1, 0)) 'Ok' 'Download' ' Mbps')
        [void](Invoke-NtLineGraph $g (24 + $gw2) $y $gw2 70 $ups ([Math]::Max($SubUp * 1.1, 0)) 'Pc' 'Upload' ' Mbps')
        $y += 80
        $rows = New-Object System.Collections.ArrayList
        foreach ($t in ($tests | Select-Object -Last 15)) { [void]$rows.Add(@{ Cells = @($t.Time, $t.Trigger, $t.DownMbps, $t.UpMbps, $t.IdleMs, $t.LossInternet, $t.Bufferbloat) }) }
        $y = Invoke-NtTable $g 12 $y @(@('Time', 170), @('Trigger', 90), @('Down Mbps', 100), @('Up Mbps', 90), @('Ping ms', 80), @('Loss %', 70), @('Bloat', 60)) $rows.ToArray() $W
        if ($pathV -ne '') {
            $y += 10
            $y = Invoke-NtSection $g ('PATH TO ' + $State.Mon.Path.Target) $y $W
            $y = Invoke-NtPara $g $pathV 12 $y ($W - 24) 'Text'
        }
        $y += 10
        $y = Invoke-NtPara $g ('Measured continuously by Network tool. Pings once per second to the router and to ' + $State.ProbeHost + '; a minute counts as down when no ping to the internet was answered in it.') 12 $y ($W - 24) 'Sub' 'S'
        $y + 12
    }
    $probe = New-Object System.Drawing.Bitmap($W, 6000)
    $g = [System.Drawing.Graphics]::FromImage($probe)
    $h = 800
    try { $h = [int](& $draw $g) } finally { $g.Dispose(); $probe.Dispose() }
    $bmp = New-Object System.Drawing.Bitmap($W, [Math]::Max(400, $h))
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try { [void](& $draw $g) } finally { $g.Dispose() }
    @{ Bitmap = $bmp; Text = $text }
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
    $lbl.Text = 'Target (IP or host name):'
    $lbl.AutoSize = $true
    $lbl.Margin = New-Object System.Windows.Forms.Padding(0, 8, 6, 0)
    # editable drop-down: type any address, or pick a common / recently used one
    $box = New-Object System.Windows.Forms.ComboBox
    $box.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDown
    $box.Width = 260
    $box.Margin = New-Object System.Windows.Forms.Padding(0, 4, 0, 0)
    foreach ($t in @([string]$State.ProbeHost, '1.1.1.1', '8.8.8.8', '9.9.9.9', 'google.com', 'cloudflare.com', 'microsoft.com', 'vg.no', 'nrk.no')) {
        if ($t -ne '' -and -not $box.Items.Contains($t)) { [void]$box.Items.Add($t) }
    }
    $box.Text = [string]$State.ProbeHost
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
    $btnReport = New-NtButton 'ISP report' 100
    $btnChecks = New-NtButton 'Run checks' 100
    $btnWatchSite = New-NtButton 'Watch a website...' 150
    $chkNotify = New-Object System.Windows.Forms.CheckBox
    $chkNotify.Text = 'Desktop notifications'
    $chkNotify.AutoSize = $true
    $chkNotify.Checked = $true
    $chkNotify.Margin = New-Object System.Windows.Forms.Padding(14, 6, 0, 0)
    $bar.Controls.AddRange(@($btnCheck, $btnChecks, $btnWatchSite, $btnEdit, $btnFolder, $btnReport, $chkNotify))
    $sc = New-NtScrollCanvas
    $page.Controls.Add($sc.Scroll)
    $page.Controls.Add($bar)
    $ui.Health = @{ Page = $page; Check = $btnCheck; Edit = $btnEdit; Folder = $btnFolder; Report = $btnReport; RunChecks = $btnChecks; WatchSite = $btnWatchSite; Notify = $chkNotify; Scroll = $sc.Scroll; Canvas = $sc.Canvas; LastVer = -1 }

    # ---- Wi-Fi
    $page = New-Object System.Windows.Forms.TabPage
    $page.Text = 'Wi-Fi'
    $page.BackColor = Get-NtColor 'Back'
    $bar = New-NtToolbar
    $btnScanW = New-NtButton 'Scan networks' 120
    $btnTrust = New-NtButton 'Trust current access points' 200
    $btnApReset = New-NtButton 'Reset AP comparison' 160
    $bar.Controls.AddRange(@($btnScanW, $btnTrust, $btnApReset))
    $sc = New-NtScrollCanvas
    $page.Controls.Add($sc.Scroll)
    $page.Controls.Add($bar)
    $ui.Wifi = @{ Page = $page; ScanNets = $btnScanW; Trust = $btnTrust; ApReset = $btnApReset; Scroll = $sc.Scroll; Canvas = $sc.Canvas; LastVer = -1 }

    $ui
}

# Paints a page canvas and grows it to the height the drawing needed.
function Invoke-NtPaintMonitorCanvas {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Ui, [string]$Which, [System.Drawing.Graphics]$Graphics)
    $canvas = $Ui.Canvas
    $s = Get-NtUiScale
    $wPx = [Math]::Max(400, $Ui.Scroll.ClientSize.Width - [System.Windows.Forms.SystemInformation]::VerticalScrollBarWidth)
    $w = [int][Math]::Max(600, $wPx / $s)              # logical width the page is laid out for
    $Graphics.ScaleTransform([single]$s, [single]$s)
    $h = 0
    switch ($Which) {
        'Path'   { $h = Invoke-NtDrawPath -State $State -Graphics $Graphics -Width $w }
        'Health' { $h = Invoke-NtDrawHealth -State $State -Graphics $Graphics -Width $w }
        'Wifi'   { $h = Invoke-NtDrawWifi -State $State -Graphics $Graphics -Width $w }
    }
    $w = [int]($w * $s)
    $h = [Math]::Max([int]([int]$h * $s), $Ui.Scroll.ClientSize.Height)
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

Export-ModuleMember -Function Invoke-NtCheckRows, New-NtIspReport, Invoke-NtDrawHourGrid, Invoke-NtDrawHealth, Invoke-NtDrawPath, Invoke-NtDrawWifi, New-NtMonitorTabs, Invoke-NtPaintMonitorCanvas,
    New-NtMonitorBitmap, ConvertTo-NtDouble
