# NetTool.SpeedTab
# The "Speed + loss test" tab: start/stop, progress, result cards and live speed graphs.
# The tests themselves run in NetTool.Speed inside a background runspace. ASCII only.

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Speed.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Render.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Theme.psm1') -DisableNameChecking

$script:Fonts = @{
    Title = (New-NtThemeFont 9)
    Big   = (New-NtThemeFont 20 $true)
    Sub   = (New-NtThemeFont 8.5)
    Head  = (New-NtThemeFont 9.5 $true)
}
$script:SpSf = New-Object System.Drawing.StringFormat
$script:SpSf.Trimming = [System.Drawing.StringTrimming]::EllipsisCharacter
$script:SpSf.FormatFlags = [System.Drawing.StringFormatFlags]::NoWrap

# ---------------------------------------------------------------------------- state

function New-NtSpeedState {
    [CmdletBinding()]
    param()
    @{
        Sync      = (New-NtSpeedSync)
        Worker    = $null
        Page      = $null
        Canvas    = $null
        BtnStart  = $null
        BtnStop   = $null
        BtnCopy   = $null
        Combo     = $null
        Bar       = $null
        Label     = $null
        CanStart  = $null          # optional scriptblock returning $false while a scan is running
        LastStage = ''
    }
}

function Test-NtSpeedRunning {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $sp = $State.Speed
    ($sp -is [hashtable]) -and ($null -ne $sp.Worker)
}

# ---------------------------------------------------------------------------- reading results

# Walks a path through nested hashtables/objects; returns $Default when any step is missing.
function Get-SpValue {
    param($Root, [string[]]$Path, $Default = $null)
    $cur = $Root
    foreach ($p in $Path) {
        $cur = Get-NtProp $cur $p $null
        if ($null -eq $cur) { return $Default }
    }
    $cur
}

function Format-SpNum {
    param($Value, [string]$Format = 'N1', [string]$Empty = '--')
    if ($null -eq $Value) { return $Empty }
    try { ([double]$Value).ToString($Format) } catch { $Empty }
}

# ---------------------------------------------------------------------------- drawing

function Invoke-NtDrawCard {
    param(
        [System.Drawing.Graphics]$G, [System.Drawing.Rectangle]$Rect,
        [string]$Title, [string]$Big, [string]$Sub, [string]$ColorName, [bool]$Active
    )
    $nodeBrush = New-Object System.Drawing.SolidBrush((Get-NtColor 'Node'))
    $textBrush = New-Object System.Drawing.SolidBrush((Get-NtColor $ColorName))
    $subBrush  = New-Object System.Drawing.SolidBrush((Get-NtColor 'Sub'))
    $penColor = Get-NtColor 'Line'
    if ($Active) { $penColor = Get-NtColor 'Pc' }
    $pen = New-Object System.Drawing.Pen($penColor, 2)
    $path = New-NtRoundPath -Rect $Rect -Radius 8
    try {
        $G.FillPath($nodeBrush, $path)
        $G.DrawPath($pen, $path)
        $tw = $Rect.Width - 24
        $G.DrawString($Title, $script:Fonts['Title'], $subBrush, [System.Drawing.RectangleF]::new([single]($Rect.X + 12), [single]($Rect.Y + 8), [single]$tw, [single]18), $script:SpSf)
        $G.DrawString($Big, $script:Fonts['Big'], $textBrush, [System.Drawing.RectangleF]::new([single]($Rect.X + 12), [single]($Rect.Y + 27), [single]$tw, [single]38), $script:SpSf)
        $G.DrawString($Sub, $script:Fonts['Sub'], $subBrush, [System.Drawing.RectangleF]::new([single]($Rect.X + 12), [single]($Rect.Y + 68), [single]$tw, [single]20), $script:SpSf)
    } finally {
        $path.Dispose(); $pen.Dispose(); $nodeBrush.Dispose(); $textBrush.Dispose(); $subBrush.Dispose()
    }
}

# A "nice" axis top and step for a peak value: steps of 1, 2, 2.5 or 5 x 10^n, 4 - 6 grid lines.
function Get-NtNiceAxis {
    param([double]$Peak)
    if ($Peak -le 0) { $Peak = 1 }
    $raw = $Peak * 1.1 / 5.0
    $pow = [Math]::Pow(10, [Math]::Floor([Math]::Log10($raw)))
    $step = $pow
    foreach ($m in 1, 2, 2.5, 5, 10) { if ($m * $pow -ge $raw) { $step = $m * $pow; break } }
    $top = [Math]::Ceiling(($Peak * 1.05) / $step) * $step
    if ($top -le 0) { $top = $step }
    @{ Top = [double]$top; Step = [double]$step }
}

# Live graph of one transfer: Mbps axis scaled to the fastest sample (nice round steps), time
# axis in seconds, average line, peak marker. $Avg: the test's measured speed (dashed line).
function Invoke-NtDrawSeries {
    param(
        [System.Drawing.Graphics]$G, [System.Drawing.Rectangle]$Rect,
        [string]$Title, $Data, [string]$ColorName, [double]$Avg = -1, [double]$SampleSec = 0.25
    )
    $nodeBrush = New-Object System.Drawing.SolidBrush((Get-NtColor 'Node'))
    $subBrush  = New-Object System.Drawing.SolidBrush((Get-NtColor 'Sub'))
    $textBrush = New-Object System.Drawing.SolidBrush((Get-NtColor 'Text'))
    $lineCol = Get-NtColor $ColorName
    $pen = New-Object System.Drawing.Pen($lineCol, 2)
    $fill = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(45, $lineCol))
    $grid = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(90, (Get-NtColor 'Line')), 1)
    $grid.DashStyle = [System.Drawing.Drawing2D.DashStyle]::Dot
    $avgPen = New-Object System.Drawing.Pen((Get-NtColor 'Hi'), 1.2)
    $avgPen.DashStyle = [System.Drawing.Drawing2D.DashStyle]::Dash
    try {
        $G.FillRectangle($nodeBrush, $Rect)
        $G.DrawString($Title, $script:Fonts['Head'], $textBrush, [single]($Rect.X + 10), [single]($Rect.Y + 6))
        $values = @($Data | ForEach-Object { [double]$_ })
        $n = $values.Count
        if ($n -lt 2) {
            $G.DrawString('no data yet', $script:Fonts['Sub'], $subBrush, [single]($Rect.X + 10), [single]($Rect.Y + 30))
            return
        }
        $peak = ($values | Measure-Object -Maximum).Maximum
        $peakIdx = [Array]::IndexOf($values, $peak)
        $mean = ($values | Measure-Object -Average).Average
        if ($Avg -le 0) { $Avg = $mean }
        $ax = Get-NtNiceAxis $peak
        $top = $ax.Top
        # plot area: room for the axis numbers on the left and the seconds below
        $lw = [int][Math]::Max(46, $G.MeasureString(('{0:N0}' -f $top), $script:Fonts['Sub']).Width + 10)
        $gx = $Rect.X + $lw
        $gy = $Rect.Y + 30
        $gw = $Rect.Width - $lw - 14
        $gh = $Rect.Height - 30 - 24
        if ($gh -lt 30 -or $gw -lt 60) { return }
        # horizontal grid with Mbps numbers
        for ($v = 0.0; $v -le $top + 0.001; $v += $ax.Step) {
            $yy = [single]($gy + $gh - ($v / $top) * $gh)
            $G.DrawLine($grid, [single]$gx, $yy, [single]($gx + $gw), $yy)
            $lbl = $(if ($ax.Step -lt 1) { '{0:N1}' -f $v } else { '{0:N0}' -f $v })
            $sz = $G.MeasureString($lbl, $script:Fonts['Sub'])
            $G.DrawString($lbl, $script:Fonts['Sub'], $subBrush, [single]($gx - $sz.Width - 4), [single]($yy - $sz.Height / 2))
        }
        $G.DrawString('Mbps', $script:Fonts['Sub'], $subBrush, [single]($Rect.X + 6), [single]($gy - 16))
        # time axis: the test runs at least ~10 s; samples every $SampleSec
        $slots = [Math]::Max($n, [int](10 / $SampleSec))
        $totalSec = ($slots - 1) * $SampleSec
        $tStep = 1; foreach ($c in 1, 2, 5, 10, 15, 30, 60) { if ($totalSec / $c -le 10) { $tStep = $c; break } }
        for ($t = 0; $t -le $totalSec + 0.001; $t += $tStep) {
            $xx = [single]($gx + $gw * ($t / $totalSec))
            $G.DrawLine($grid, $xx, [single]$gy, $xx, [single]($gy + $gh))
            $G.DrawString(('{0} s' -f $t), $script:Fonts['Sub'], $subBrush, [single]($xx - 8), [single]($gy + $gh + 4))
        }
        # the curve, filled below
        $pts = New-Object 'System.Collections.Generic.List[System.Drawing.PointF]'
        for ($i = 0; $i -lt $n; $i++) {
            $x = $gx + $gw * ($i / [double]($slots - 1))
            $y = $gy + $gh - ([Math]::Min($top, $values[$i]) / $top) * $gh
            $pts.Add([System.Drawing.PointF]::new([single]$x, [single]$y))
        }
        $poly = New-Object 'System.Collections.Generic.List[System.Drawing.PointF]'
        $poly.AddRange($pts)
        $poly.Add([System.Drawing.PointF]::new($pts[$n - 1].X, [single]($gy + $gh)))
        $poly.Add([System.Drawing.PointF]::new($pts[0].X, [single]($gy + $gh)))
        $G.FillPolygon($fill, $poly.ToArray())
        $G.DrawLines($pen, $pts.ToArray())
        # average (the measured result) as a dashed line
        $ay = [single]($gy + $gh - ([Math]::Min($top, $Avg) / $top) * $gh)
        $G.DrawLine($avgPen, [single]$gx, $ay, [single]($gx + $gw), $ay)
        $albl = ('avg {0}' -f (Format-SpNum $Avg 'N1'))
        $asz = $G.MeasureString($albl, $script:Fonts['Sub'])
        $G.FillRectangle($nodeBrush, [single]($gx + $gw - $asz.Width - 4), [single]($ay - $asz.Height - 1), [single]($asz.Width + 2), [single]$asz.Height)
        $G.DrawString($albl, $script:Fonts['Sub'], $textBrush, [single]($gx + $gw - $asz.Width - 3), [single]($ay - $asz.Height - 1))
        # peak marker
        $pp = $pts[$peakIdx]
        $G.FillEllipse($textBrush, [single]($pp.X - 3.5), [single]($pp.Y - 3.5), 7, 7)
        $plbl = ('peak {0}' -f (Format-SpNum $peak 'N0'))
        $psz = $G.MeasureString($plbl, $script:Fonts['Sub'])
        $px = [Math]::Min([double]($pp.X + 6), [double]($gx + $gw - $psz.Width))
        $py = [Math]::Max([double]$gy, [double]($pp.Y - $psz.Height - 2))
        $G.DrawString($plbl, $script:Fonts['Sub'], $textBrush, [single]$px, [single]$py)
        # summary top right
        $sum = ('avg {0}   peak {1}   low {2} Mbps' -f (Format-SpNum $Avg 'N0'), (Format-SpNum $peak 'N0'), (Format-SpNum (($values | Select-Object -Skip ([Math]::Min(4, $n - 1)) | Measure-Object -Minimum).Minimum) 'N0'))
        $ssz = $G.MeasureString($sum, $script:Fonts['Sub'])
        $G.DrawString($sum, $script:Fonts['Sub'], $subBrush, [single]($Rect.Right - $ssz.Width - 10), [single]($Rect.Y + 8))
    } finally {
        $pen.Dispose(); $nodeBrush.Dispose(); $subBrush.Dispose(); $textBrush.Dispose(); $fill.Dispose(); $grid.Dispose(); $avgPen.Dispose()
    }
}

function Get-SpLossColor {
    param($Pct)
    if ($null -eq $Pct) { return 'Sub' }
    if ($Pct -le 0) { return 'Ok' }
    if ($Pct -lt 1) { return 'Gw' }
    'Bad'
}

function Get-SpJitterColor {
    param($Ms)
    if ($null -eq $Ms) { return 'Sub' }
    if ($Ms -lt 5) { return 'Ok' }
    if ($Ms -lt 20) { return 'Gw' }
    'Bad'
}

# Box with a heading; returns the inner content top.
function Invoke-NtSpBox {
    param([System.Drawing.Graphics]$G, [System.Drawing.Rectangle]$Rect, [string]$Title)
    $nodeBrush = New-Object System.Drawing.SolidBrush((Get-NtColor 'Node'))
    $textBrush = New-Object System.Drawing.SolidBrush((Get-NtColor 'Text'))
    $pen = New-Object System.Drawing.Pen((Get-NtColor 'Line'), 1)
    try {
        $G.FillRectangle($nodeBrush, $Rect)
        $G.DrawRectangle($pen, $Rect)
        $G.DrawString($Title, $script:Fonts['Head'], $textBrush, [single]($Rect.X + 10), [single]($Rect.Y + 6))
    } finally { $nodeBrush.Dispose(); $textBrush.Dispose(); $pen.Dispose() }
    $Rect.Y + 28
}

function Invoke-NtSpText {
    param([System.Drawing.Graphics]$G, [string]$Text, [string]$ColorName, [int]$X, [int]$Y, [int]$W, [bool]$Bold = $false)
    $br = New-Object System.Drawing.SolidBrush((Get-NtColor $ColorName))
    $font = $script:Fonts['Sub']
    if ($Bold) { $font = $script:Fonts['Head'] }
    try { $G.DrawString($Text, $font, $br, [System.Drawing.RectangleF]::new([single]$X, [single]$Y, [single]$W, [single]18), $script:SpSf) } finally { $br.Dispose() }
}

function Get-SpGradeColor {
    param([string]$Grade)
    switch -Regex ($Grade) { '^A' { return 'Ok' } '^B' { return 'Ok' } '^C' { return 'Gw' } '^[DF]' { return 'Bad' } }
    'Sub'
}

# Plan (subscription) check: this test and the saved history (last 30 days).
function Get-NtPlanCheck {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Result)
    $r = @{ Known = $false; Lines = @() }
    $set = $State.Settings
    $pd = 0.0; $pu = 0.0
    if ($null -ne $set) {
        try { $pd = [double]$set['SubscribedDown'] } catch { }
        try { $pu = [double]$set['SubscribedUp'] } catch { }
    }
    if ($pd -le 0 -and $pu -le 0) { $r.Lines = @(@('Set your plan speed under Settings ->', 'Sub'), @('"Subscribed download / upload speed"', 'Sub'), @('to compare every test with it.', 'Sub')); return $r }
    $r.Known = $true
    $lines = @()
    $lines += ,@(('Plan: {0:N0} / {1:N0} Mbps' -f $pd, $pu), 'Text')
    $dm = Get-SpValue $Result @('Down', 'Mbps')
    $um = Get-SpValue $Result @('Up', 'Mbps')
    if ($null -ne $dm -and $pd -gt 0) {
        $pct = 100.0 * [double]$dm / $pd
        $col = 'Ok'; if ($pct -lt 80) { $col = 'Gw' }; if ($pct -lt 50) { $col = 'Bad' }
        $lines += ,@(('This test down: {0:N0} % of plan' -f $pct), $col)
    }
    if ($null -ne $um -and $pu -gt 0) {
        $pct = 100.0 * [double]$um / $pu
        $col = 'Ok'; if ($pct -lt 80) { $col = 'Gw' }; if ($pct -lt 50) { $col = 'Bad' }
        $lines += ,@(('This test up:   {0:N0} % of plan' -f $pct), $col)
    }
    # history: share of tests that reached 80 % of the plan
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $since = (Get-Date).AddDays(-30)
    $n = 0; $okD = 0; $okU = 0; $sumD = 0.0
    foreach ($h in @($State.Mon.SpeedHist)) {
        if ($null -eq $h) { continue }
        $t = [DateTime]::MinValue
        if (-not [DateTime]::TryParseExact([string]$h.Time, 'yyyy-MM-dd HH:mm:ss', $inv, [Globalization.DateTimeStyles]::None, [ref]$t)) { continue }
        if ($t -lt $since) { continue }
        $d = 0.0; $u = 0.0
        [void][double]::TryParse([string]$h.DownMbps, [Globalization.NumberStyles]::Float, $inv, [ref]$d)
        [void][double]::TryParse([string]$h.UpMbps, [Globalization.NumberStyles]::Float, $inv, [ref]$u)
        if ($d -le 0) { continue }
        $n++
        $sumD += $d
        if ($pd -gt 0 -and $d -ge 0.8 * $pd) { $okD++ }
        if ($pu -gt 0 -and $u -ge 0.8 * $pu) { $okU++ }
    }
    if ($n -gt 0) {
        $pctD = 100.0 * $okD / $n
        $col = 'Ok'; if ($pctD -lt 80) { $col = 'Gw' }; if ($pctD -lt 50) { $col = 'Bad' }
        $lines += ,@(('30 days: {0} tests, avg {1:N0} Mbps down' -f $n, ($sumD / $n)), 'Text')
        $txt = ('{0} of {1} reached 80 % of plan (down)' -f $okD, $n)
        if ($pu -gt 0) { $txt += (', {0} (up)' -f $okU) }
        $lines += ,@($txt, $col)
    } else {
        $lines += ,@('No saved tests in the last 30 days yet.', 'Sub')
    }
    $r.Lines = $lines
    $r
}

# Quality verdicts, bufferbloat bars and plan check, in one row of three boxes.
function Invoke-NtDrawSpeedExtras {
    param([System.Drawing.Graphics]$G, $State, $Res, [System.Drawing.Rectangle]$Rect)
    $gap = 12
    $w3 = [int](($Rect.Width - 2 * $gap) / 3)
    $r1 = [System.Drawing.Rectangle]::new($Rect.X, $Rect.Y, $w3, $Rect.Height)
    $r2 = [System.Drawing.Rectangle]::new($Rect.X + $w3 + $gap, $Rect.Y, $w3, $Rect.Height)
    $r3 = [System.Drawing.Rectangle]::new($Rect.X + 2 * ($w3 + $gap), $Rect.Y, $w3, $Rect.Height)

    # 1. good enough for...
    $y = Invoke-NtSpBox $G $r1 'GOOD ENOUGH FOR...'
    $qv = Get-NtQualityVerdicts $Res
    if (@($qv).Count -eq 0) {
        Invoke-NtSpText $G 'Run a test to see what the line is good for.' 'Sub' ($r1.X + 10) $y ($r1.Width - 20)
    } else {
        foreach ($q in @($qv)) {
            if ($y -gt $r1.Bottom - 18) { break }
            $col = 'Ok'; if ($q.Level -eq 'fair') { $col = 'Gw' } elseif ($q.Level -eq 'poor') { $col = 'Bad' }
            Invoke-NtSpText $G ([string]$q.Use) 'Text' ($r1.X + 10) $y 130
            Invoke-NtSpText $G (([string]$q.Level).ToUpper()) $col ($r1.X + 140) $y 50 $true
            Invoke-NtSpText $G ([string]$q.Why) 'Sub' ($r1.X + 192) $y ($r1.Width - 200)
            $y += 18
        }
    }

    # 2. bufferbloat
    $y = Invoke-NtSpBox $G $r2 'BUFFERBLOAT (latency when the line is full)'
    $bl = Get-SpValue $Res @('Bloat')
    if ($null -eq $bl) {
        Invoke-NtSpText $G 'Measured during the download and upload phases.' 'Sub' ($r2.X + 10) $y ($r2.Width - 20)
        Invoke-NtSpText $G 'A/A+ = calls and games stay smooth while someone downloads.' 'Sub' ($r2.X + 10) ($y + 18) ($r2.Width - 20)
    } else {
        $grade = [string]$bl.Grade
        $gb = New-Object System.Drawing.SolidBrush((Get-NtColor (Get-SpGradeColor $grade)))
        try { $G.DrawString($grade, $script:Fonts['Big'], $gb, [single]($r2.Right - 62), [single]($r2.Y + 30)) } finally { $gb.Dispose() }
        $idle = [double](Get-NtProp $bl 'IdleMs' 0)
        $rows = @(@('Idle', $idle, ''), @('Download', [double](Get-NtProp $bl 'DownMs' -1), [string](Get-NtProp $bl 'DownGrade' '')), @('Upload', [double](Get-NtProp $bl 'UpMs' -1), [string](Get-NtProp $bl 'UpGrade' '')))
        $mx = 1.0
        foreach ($rw in $rows) { if ([double]$rw[1] -gt $mx) { $mx = [double]$rw[1] } }
        $barW = $r2.Width - 200
        foreach ($rw in $rows) {
            if ($y -gt $r2.Bottom - 18) { break }
            $ms = [double]$rw[1]
            Invoke-NtSpText $G ([string]$rw[0]) 'Text' ($r2.X + 10) $y 70
            if ($ms -ge 0) {
                $col = 'Ok'
                if ([string]$rw[2] -ne '') { $col = Get-SpGradeColor ([string]$rw[2]) }
                $bw = [int][Math]::Max(2, $barW * $ms / $mx)
                $bb = New-Object System.Drawing.SolidBrush((Get-NtColor $col))
                try { $G.FillRectangle($bb, ($r2.X + 82), ($y + 4), $bw, 9) } finally { $bb.Dispose() }
                $lab = ('{0:N0} ms' -f $ms)
                if ([string]$rw[2] -ne '') { $lab += ('  +{0:N0}  {1}' -f ($ms - $idle), $rw[2]) }
                Invoke-NtSpText $G $lab 'Sub' ($r2.X + 88 + $bw) $y 120
            } else {
                Invoke-NtSpText $G 'not measured' 'Sub' ($r2.X + 82) $y 120
            }
            $y += 20
        }
        $tip = 'Fix for C or worse: enable SQM / Smart Queue (QoS) on the router.'
        if ($grade -match '^A') { $tip = 'Latency stays low under load. Nothing to fix.' }
        if ($y -le $r2.Bottom - 18) { Invoke-NtSpText $G $tip 'Sub' ($r2.X + 10) $y ($r2.Width - 20) }
    }

    # 3. plan
    $y = Invoke-NtSpBox $G $r3 'YOUR PLAN'
    $pc = Get-NtPlanCheck -State $State -Result $Res
    foreach ($l in @($pc.Lines)) {
        if ($y -gt $r3.Bottom - 18) { break }
        Invoke-NtSpText $G ([string]$l[0]) ([string]$l[1]) ($r3.X + 10) $y ($r3.Width - 20)
        $y += 18
    }
}

function Invoke-NtDrawSpeedTab {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$State,
        [Parameter(Mandatory)][System.Drawing.Graphics]$Graphics,
        [int]$Width, [int]$Height
    )
    $g = $Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
    $g.Clear((Get-NtColor 'Back'))

    $sync = $State.Speed.Sync
    $res = $sync.Result
    $stage = [string](Get-NtProp $sync 'Stage' 'idle')

    $margin = 16; $gap = 12; $cardH = 92
    $cardW = [int](($Width - 2 * $margin - 2 * $gap) / 3)
    if ($cardW -lt 150) { $cardW = 150 }
    function Rc([int]$col, [int]$row) {
        [System.Drawing.Rectangle]::new($margin + $col * ($cardW + $gap), $margin + $row * ($cardH + $gap), $cardW, $cardH)
    }

    # download / upload
    $dm = Get-SpValue $res @('Down', 'Mbps')
    $um = Get-SpValue $res @('Up', 'Mbps')
    $dBig = Format-SpNum $dm; $dSub = 'Mbps'
    $uBig = Format-SpNum $um; $uSub = 'Mbps'
    $dErr = [string](Get-SpValue $res @('Down', 'Error') '')
    $uErr = [string](Get-SpValue $res @('Up', 'Error') '')
    if ($stage -eq 'download') { $dBig = Format-SpNum $sync.LiveMbps; $dSub = 'Mbps (live)' }
    if ($stage -eq 'upload')   { $uBig = Format-SpNum $sync.LiveMbps; $uSub = 'Mbps (live)' }
    if ($null -ne $dm) {
        $dl = Get-SpValue $res @('Down', 'Loaded', 'Avg')
        $dSub = 'Mbps   |   {0} ms under load' -f (Format-SpNum $dl 'N0')
        if ($dErr -and [double]$dm -le 0) { $dBig = 'failed'; $dSub = $dErr }
    }
    if ($null -ne $um) {
        $ul = Get-SpValue $res @('Up', 'Loaded', 'Avg')
        $uSub = 'Mbps   |   {0} ms under load' -f (Format-SpNum $ul 'N0')
        if ($uErr -and [double]$um -le 0) { $uBig = 'failed'; $uSub = $uErr }
    }
    Invoke-NtDrawCard $g (Rc 0 0) 'Download' $dBig $dSub 'Ok' ($stage -eq 'download')
    Invoke-NtDrawCard $g (Rc 1 0) 'Upload' $uBig $uSub 'Pc' ($stage -eq 'upload')

    # idle latency + jitter
    $ia = Get-SpValue $res @('Idle', 'Avg')
    $iBig = Format-SpNum $ia; $iSub = 'ms'
    if ($stage -eq 'latency') { $iBig = '...'; $iSub = 'measuring' }
    if ($null -ne $ia) {
        $iSub = 'ms   |   min {0} / max {1}' -f (Format-SpNum (Get-SpValue $res @('Idle', 'Min')) 'N0'), (Format-SpNum (Get-SpValue $res @('Idle', 'Max')) 'N0')
    }
    Invoke-NtDrawCard $g (Rc 2 0) 'Idle latency' $iBig $iSub 'Text' ($stage -eq 'latency')

    # jitter (idle and during the loss test)
    $jIdle = Get-SpValue $res @('Idle', 'Jitter')
    $jLoss = Get-SpValue $res @('Loss', 'Internet', 'Jitter')
    $jShow = $jLoss
    if ($null -eq $jShow) { $jShow = $jIdle }
    $jSub = 'ms   |   idle {0}' -f (Format-SpNum $jIdle 'N1')
    if ($null -ne $jLoss) { $jSub = 'ms   |   idle {0}   loss test {1}' -f (Format-SpNum $jIdle 'N1'), (Format-SpNum $jLoss 'N1') }
    Invoke-NtDrawCard $g (Rc 0 1) 'Jitter' (Format-SpNum $jShow) $jSub (Get-SpJitterColor $jShow) ($stage -eq 'loss')

    # packet loss: internet and gateway
    $li = Get-SpValue $res @('Loss', 'Internet')
    $lg = Get-SpValue $res @('Loss', 'Gateway')
    $probe = [string](Get-SpValue $res @('Target') '')
    $gwip  = [string](Get-SpValue $res @('Gateway') '')
    $liBig = '--'; $liSub = $probe
    if ($stage -eq 'loss' -and $null -eq $li) { $liBig = '...'; $liSub = 'measuring' }
    if ($null -ne $li) {
        $liBig = '{0} %' -f (Format-SpNum $li.LossPct 'N1')
        $liSub = '{0} of {1} lost   |   worst burst {2}   |   {3} ({4} ms avg)' -f $li.Lost, $li.Sent, $li.MaxBurst, $probe, (Format-SpNum $li.Avg 'N0')
    }
    Invoke-NtDrawCard $g (Rc 1 1) 'Packet loss: internet' $liBig $liSub (Get-SpLossColor (Get-SpValue $li @('LossPct'))) ($stage -eq 'loss')

    $lgBig = '--'; $lgSub = 'no gateway found'
    if ($gwip) { $lgSub = $gwip }
    if ($null -ne $lg) {
        $lgBig = '{0} %' -f (Format-SpNum $lg.LossPct 'N1')
        $lgSub = '{0} of {1} lost   |   worst burst {2}   |   {3} ({4} ms avg)' -f $lg.Lost, $lg.Sent, $lg.MaxBurst, $gwip, (Format-SpNum $lg.Avg 'N1')
    }
    Invoke-NtDrawCard $g (Rc 2 1) 'Packet loss: gateway (your LAN/router)' $lgBig $lgSub (Get-SpLossColor (Get-SpValue $lg @('LossPct'))) ($stage -eq 'loss')

    # verdict line
    $y = $margin + 2 * ($cardH + $gap) + 2
    $subBrush = New-Object System.Drawing.SolidBrush((Get-NtColor 'Sub'))
    $textBrush = New-Object System.Drawing.SolidBrush((Get-NtColor 'Text'))
    try {
        $bloat = Get-SpValue $res @('Bloat')
        $line = ''
        if ($null -ne $bloat) {
            $line = 'Bufferbloat grade {0}: latency rises by {1} ms when the line is full.   ' -f $bloat.Grade, (Format-SpNum $bloat.IncreaseMs 'N0')
        }
        if ($null -ne $li -and $null -ne $lg) {
            if ($li.LossPct -gt 0 -and $lg.LossPct -le 0) { $line += 'Loss only to the internet: the problem is beyond your router.' }
            elseif ($lg.LossPct -gt 0) { $line += 'Loss already to your gateway: check Wi-Fi signal, cabling or the router.' }
            elseif ($li.LossPct -le 0) { $line += 'No packet loss seen.' }
        }
        if ($line) { $g.DrawString($line, $script:Fonts['Sub'], $textBrush, [single]$margin, [single]$y) }
        elseif ($stage -eq 'idle') { $g.DrawString('Press "Start test": speed first, then packet loss and jitter.', $script:Fonts['Sub'], $subBrush, [single]$margin, [single]$y) }
    } finally { $subBrush.Dispose(); $textBrush.Dispose() }

    # quality / bufferbloat / plan
    $ey = $y + 26
    $eh = 150
    Invoke-NtDrawSpeedExtras $g $State $res ([System.Drawing.Rectangle]::new($margin, $ey, ($Width - 2 * $margin), $eh))

    # live graphs
    $gy = $ey + $eh + $gap
    $gh = $Height - $gy - $margin
    if ($gh -ge 90) {
        $half = [int](($Width - 2 * $margin - $gap) / 2)
        $rd = [System.Drawing.Rectangle]::new($margin, $gy, $half, $gh)
        $ru = [System.Drawing.Rectangle]::new($margin + $half + $gap, $gy, $half, $gh)
        $dSrv = [string](Get-SpValue $res @('Down', 'Server') '')
        $uSrv = [string](Get-SpValue $res @('Up', 'Server') '')
        $dTitle = 'Download speed over time'
        $uTitle = 'Upload speed over time'
        if ($dSrv) { $dTitle += '  -  ' + $dSrv }
        if ($uSrv) { $uTitle += '  -  ' + $uSrv }
        $dAvg = -1.0; $uAvg = -1.0
        try { $v = Get-SpValue $res @('Down', 'Mbps') $null; if ($null -ne $v) { $dAvg = [double]$v } } catch { }
        try { $v = Get-SpValue $res @('Up', 'Mbps') $null; if ($null -ne $v) { $uAvg = [double]$v } } catch { }
        Invoke-NtDrawSeries $g $rd $dTitle $sync.Down.ToArray() 'Ok' $dAvg
        Invoke-NtDrawSeries $g $ru $uTitle $sync.Up.ToArray() 'Pc' $uAvg
    }
}

# ---------------------------------------------------------------------------- text export

function ConvertTo-NtSpeedText {
    [CmdletBinding()]
    param($Result)
    if ($null -eq $Result) { return 'No results yet.' }
    $L = New-Object System.Collections.ArrayList
    [void]$L.Add(('Network test {0}' -f (Get-SpValue $Result @('Time') '')))
    [void]$L.Add(('Ping target: {0}   Gateway: {1}' -f (Get-SpValue $Result @('Target') ''), (Get-SpValue $Result @('Gateway') '-')))
    [void]$L.Add(('Download: {0} Mbps via {1}   (latency under load {2} ms)' -f (Format-SpNum (Get-SpValue $Result @('Down', 'Mbps'))), (Get-SpValue $Result @('Down', 'Server') '-'), (Format-SpNum (Get-SpValue $Result @('Down', 'Loaded', 'Avg')) 'N0')))
    [void]$L.Add(('Upload:   {0} Mbps via {1}   (latency under load {2} ms)' -f (Format-SpNum (Get-SpValue $Result @('Up', 'Mbps'))), (Get-SpValue $Result @('Up', 'Server') '-'), (Format-SpNum (Get-SpValue $Result @('Up', 'Loaded', 'Avg')) 'N0')))
    [void]$L.Add(('Idle latency: {0} ms avg, {1} min, {2} max, jitter {3} ms' -f (Format-SpNum (Get-SpValue $Result @('Idle', 'Avg'))), (Format-SpNum (Get-SpValue $Result @('Idle', 'Min')) 'N0'), (Format-SpNum (Get-SpValue $Result @('Idle', 'Max')) 'N0'), (Format-SpNum (Get-SpValue $Result @('Idle', 'Jitter')))))
    foreach ($which in 'Internet', 'Gateway') {
        $s = Get-SpValue $Result @('Loss', $which)
        if ($null -ne $s) {
            [void]$L.Add(('Loss to {0}: {1} % ({2} of {3}), worst burst {4}, avg {5} ms, jitter {6} ms' -f $which.ToLower(), (Format-SpNum $s.LossPct 'N1'), $s.Lost, $s.Sent, $s.MaxBurst, (Format-SpNum $s.Avg), (Format-SpNum $s.Jitter)))
        }
    }
    $b = Get-SpValue $Result @('Bloat')
    if ($null -ne $b) {
        [void]$L.Add(('Bufferbloat: grade {0} (+{1} ms under load)' -f $b.Grade, (Format-SpNum $b.IncreaseMs 'N0')))
        if ($null -ne (Get-NtProp $b 'DownGrade' $null)) {
            [void]$L.Add(('  download: {0} ({1} ms loaded)   upload: {2} ({3} ms loaded)' -f (Get-NtProp $b 'DownGrade' '-'), (Format-SpNum (Get-NtProp $b 'DownMs' $null) 'N0'), (Get-NtProp $b 'UpGrade' '-'), (Format-SpNum (Get-NtProp $b 'UpMs' $null) 'N0')))
        }
    }
    $qv = Get-NtQualityVerdicts $Result
    if (@($qv).Count -gt 0) {
        [void]$L.Add('Good enough for:')
        foreach ($q in @($qv)) { [void]$L.Add(('  {0,-17} {1,-5} {2}' -f $q.Use, ([string]$q.Level).ToUpper(), $q.Why)) }
    }
    ($L.ToArray() -join "`r`n")
}

# ---------------------------------------------------------------------------- run control

function Start-NtSpeedRun {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $sp = $State.Speed
    if (Test-NtSpeedRunning $State) { return }

    if ($null -ne $sp.CanStart) {
        $ok = $true
        try { $ok = [bool](& $sp.CanStart) } catch { $ok = $true }
        if (-not $ok) {
            $sp.Label.Text = 'A network scan is still running. Try again in a few seconds.'
            return
        }
    }

    $choice = [string]$sp.Combo.SelectedItem
    $o = @{ DownSecs = 10; UpSecs = 10; IdleCount = 20; LossCount = 100; LossIntervalMs = 100 }
    if ($choice -like 'Quick*') { $o = @{ DownSecs = 5; UpSecs = 5; IdleCount = 10; LossCount = 50; LossIntervalMs = 100 } }
    if ($choice -like 'Long*')  { $o = @{ DownSecs = 15; UpSecs = 15; IdleCount = 30; LossCount = 300; LossIntervalMs = 100 } }
    $o.ProbeHost = [string]$State.ProbeHost
    $o.GwIP = [string]$State.GwIP
    $o.DownStreams = 6
    $o.UpStreams = 4

    $sync = New-NtSpeedSync
    $sync.Message = 'Starting ...'
    $sp.Sync = $sync
    $sp.LastStage = ''
    $sp.Worker = Start-NtWorker -Runspace $State.Runspaces.Speed -Modules @((Get-NtCoreModulePath), (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Speed.psm1')) `
        -Command 'Invoke-NtSpeedSuite' -Arguments @{ Sync = $sync; Options = $o }
    if ($null -eq $sp.Worker) {
        $sync.Stage = 'error'
        $sync.Message = 'Could not start the test (see Log tab).'
    }
    $State.Paused = $true      # no scans or background pings while measuring
}

function Stop-NtSpeedRun {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $State.Speed.Sync.Cancel = $true
}

# Call from the GUI timer.
function Update-NtSpeedTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $sp = $State.Speed
    if (-not ($sp -is [hashtable]) -or $null -eq $sp.Page) { return }
    $sync = $sp.Sync

    if ($null -ne $sp.Worker -and (Test-NtWorkerDone $sp.Worker)) {
        [void](Complete-NtWorker $sp.Worker)
        $sp.Worker = $null
        if ($sync.Stage -notin 'done', 'cancelled', 'error') {
            $sync.Stage = 'error'
            $sync.Message = 'The test stopped unexpectedly (see Log tab).'
        }
    }
    $running = ($null -ne $sp.Worker)
    $sp.BtnStart.Enabled = (-not $running)
    $sp.BtnStop.Enabled = $running
    $sp.Combo.Enabled = (-not $running)
    $sp.BtnCopy.Enabled = ($null -ne $sync.Result)

    $pct = ConvertTo-NtInt $sync.Progress 0
    $sp.Bar.Value = [Math]::Max(0, [Math]::Min(100, $pct))
    $sp.Label.Text = [string]$sync.Message

    if ($running -or $sp.LastStage -ne [string]$sync.Stage) {
        $sp.LastStage = [string]$sync.Stage
        $sp.Canvas.Invalidate()
    }
}

function Remove-NtSpeedTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $sp = $State.Speed
    if (-not ($sp -is [hashtable])) { return }
    try { $sp.Sync.Cancel = $true } catch { }
    Stop-NtWorker $sp.Worker
}

# ---------------------------------------------------------------------------- tab

function New-NtSpeedTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $sp = $State.Speed
    $back = Get-NtColor 'Back'
    $nodeC = Get-NtColor 'Node'

    $page = New-Object System.Windows.Forms.TabPage
    $page.Text = 'Speed + loss test'
    $page.BackColor = $back

    $bar = New-Object System.Windows.Forms.FlowLayoutPanel
    $bar.Dock = [System.Windows.Forms.DockStyle]::Top
    $bar.Height = 38
    $bar.Padding = New-Object System.Windows.Forms.Padding(6, 6, 6, 0)
    $bar.BackColor = $nodeC

    $btnStart = New-Object System.Windows.Forms.Button
    $btnStart.Text = 'Start test'
    $btnStart.Width = 90
    $btnStart.FlatStyle = [System.Windows.Forms.FlatStyle]::System
    $btnStop = New-Object System.Windows.Forms.Button
    $btnStop.Text = 'Stop'
    $btnStop.Width = 70
    $btnStop.Enabled = $false
    $btnStop.FlatStyle = [System.Windows.Forms.FlatStyle]::System
    $combo = New-Object System.Windows.Forms.ComboBox
    $combo.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    [void]$combo.Items.AddRange(@('Quick (~20 s)', 'Standard (~40 s)', 'Long (~70 s)'))
    $combo.SelectedIndex = 1
    $combo.Width = 130
    $combo.Margin = New-Object System.Windows.Forms.Padding(12, 2, 0, 0)
    $btnCopy = New-Object System.Windows.Forms.Button
    $btnCopy.Text = 'Copy results'
    $btnCopy.Width = 100
    $btnCopy.Enabled = $false
    $btnCopy.FlatStyle = [System.Windows.Forms.FlatStyle]::System
    $btnCopy.Margin = New-Object System.Windows.Forms.Padding(12, 3, 0, 0)
    $bar.Controls.AddRange(@($btnStart, $btnStop, $combo, $btnCopy))

    $label = New-Object System.Windows.Forms.Label
    $label.Dock = [System.Windows.Forms.DockStyle]::Top
    $label.Height = 22
    $label.ForeColor = Get-NtColor 'Sub'
    $label.BackColor = $back
    $label.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $label.Padding = New-Object System.Windows.Forms.Padding(8, 0, 0, 0)
    $label.Text = 'Ready'

    $progress = New-Object System.Windows.Forms.ProgressBar
    $progress.Dock = [System.Windows.Forms.DockStyle]::Top
    $progress.Height = 8
    $progress.Minimum = 0
    $progress.Maximum = 100

    $canvas = New-Object System.Windows.Forms.Panel
    $canvas.Dock = [System.Windows.Forms.DockStyle]::Fill
    $canvas.BackColor = $back
    $canvas.GetType().GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance,NonPublic').SetValue($canvas, $true, $null)

    # Fill first, then the Top controls (last added is laid out first, so: progress, label, bar from top)
    $page.Controls.Add($canvas)
    $page.Controls.Add($label)
    $page.Controls.Add($progress)
    $page.Controls.Add($bar)

    $sp.Page = $page
    $sp.Canvas = $canvas
    $sp.BtnStart = $btnStart
    $sp.BtnStop = $btnStop
    $sp.BtnCopy = $btnCopy
    $sp.Combo = $combo
    $sp.Bar = $progress
    $sp.Label = $label

    $canvas.Add_Paint({
        param($sender, $e)
        try {
            [void](Invoke-NtCachedPaint $sender $e {
                param($g)
                $s = Get-NtUiScale
                $g.ScaleTransform([single]$s, [single]$s)
                Invoke-NtDrawSpeedTab -State $State -Graphics $g -Width ([int]($canvas.ClientSize.Width / $s)) -Height ([int]($canvas.ClientSize.Height / $s))
            })
        } catch { Write-NtLog -Level Error -Message ('Paint (speed tab): {0}' -f $_.Exception.Message) }
    }.GetNewClosure())
    $canvas.Add_Resize({ try { $canvas.Invalidate() } catch { } }.GetNewClosure())

    $btnStart.Add_Click({
        try { Start-NtSpeedRun -State $State } catch { Write-NtLog -Level Error -Message ('Start test: {0}' -f $_.Exception.Message) }
    }.GetNewClosure())
    $btnStop.Add_Click({
        try { Stop-NtSpeedRun -State $State } catch { Write-NtLog -Level Error -Message ('Stop test: {0}' -f $_.Exception.Message) }
    }.GetNewClosure())
    $btnCopy.Add_Click({
        try {
            [System.Windows.Forms.Clipboard]::SetText((ConvertTo-NtSpeedText -Result $State.Speed.Sync.Result))
            $State.Speed.Label.Text = 'Results copied to the clipboard.'
        } catch { Write-NtLog -Level Error -Message ('Copy results: {0}' -f $_.Exception.Message) }
    }.GetNewClosure())

    $page
}

Export-ModuleMember -Function New-NtSpeedState, Test-NtSpeedRunning, ConvertTo-NtSpeedText, Start-NtSpeedRun,
    Stop-NtSpeedRun, Update-NtSpeedTab, Remove-NtSpeedTab, New-NtSpeedTab, Invoke-NtDrawSpeedTab
