# NetTool.EventsTab
# "Events" tab: one zoomable timeline with everything that happened, lane by lane - outages
# (internet / router / DNS), PC asleep, network and adapter changes, Wi-Fi, devices, speed tests,
# security and service alerts. Read from Data\alerts.log, outages.csv, sleep.csv and the speed
# history, so it covers earlier sessions too (last 7 days). Hover a mark for details; mouse wheel
# zooms around the pointer. ASCII only.

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Render.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Theme.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Monitor.psm1') -DisableNameChecking

$script:EvState = $null
$script:EvF = @{ H = (New-NtThemeFont 10 $true); N = (New-NtThemeFont 9); S = (New-NtThemeFont 8) }
$script:Lanes = @(
    @{ Key = 'Internet'; Label = 'Internet down' },
    @{ Key = 'Gateway'; Label = 'Router down' },
    @{ Key = 'Dns'; Label = 'DNS failing' },
    @{ Key = 'Sleep'; Label = 'PC asleep' },
    @{ Key = 'Network'; Label = 'Network / cable' },
    @{ Key = 'Wifi'; Label = 'Wi-Fi' },
    @{ Key = 'Devices'; Label = 'Devices' },
    @{ Key = 'Speed'; Label = 'Speed tests' },
    @{ Key = 'Spikes'; Label = 'Lag spikes' },
    @{ Key = 'Router'; Label = 'Router log' },
    @{ Key = 'Security'; Label = 'Security' },
    @{ Key = 'Other'; Label = 'Services / route' }
)
$script:Inv = [Globalization.CultureInfo]::InvariantCulture
$script:EvBrushes = @{}
function Get-NtEvBrush {
    param([string]$Name)
    if (-not $script:EvBrushes.ContainsKey($Name)) { $script:EvBrushes[$Name] = New-Object System.Drawing.SolidBrush((Get-NtColor $Name)) }
    $script:EvBrushes[$Name]
}

function ConvertTo-NtEvTime {
    param([string]$Text)
    $t = [DateTime]::MinValue
    if ([DateTime]::TryParseExact($Text, 'yyyy-MM-dd HH:mm:ss', $script:Inv, [Globalization.DateTimeStyles]::None, [ref]$t)) { return $t }
    $null
}

function Get-NtEvLane {
    param([string]$Text)
    if ($Text -match '^Router log') { return '' }          # read from syslog.log directly
    if ($Text -match '^Latency spikes') { return '' }      # read from spikes.csv directly
    $cat = Get-NtAlertCategory $Text
    switch ($cat) {
        'Outages'  { if ($Text -match '^Route to') { return 'Other' }; return '' }      # outages come from outages.csv as spans
        'Devices'  { return 'Devices' }
        'Adapters' { return 'Network' }
        'Wifi'     { return 'Wifi' }
        'Services' { return 'Other' }
        'Changes'  { return 'Network' }
    }
    'Security'
}

# (Re)loads the last 7 days from the data files. Cheap enough to run once a minute.
function Update-NtEventData {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [switch]$Force)
    $ev = $State.EvTl
    $now = Get-Date
    if (-not $Force -and ($now - [DateTime]$ev.Loaded).TotalSeconds -lt 60 -and [int]$ev.MonVer -eq [int]$State.Mon.Ver -and [string]$ev.Dir -eq [string]$State.Mon.DataDir) { return }
    $ev.Loaded = $now
    $ev.Dir = [string]$State.Mon.DataDir
    $ev.MonVer = [int]$State.Mon.Ver
    $since = $now.AddDays(-7)
    $marks = New-Object System.Collections.ArrayList
    $spans = New-Object System.Collections.ArrayList
    # alerts.log: "yyyy-MM-dd HH:mm:ss [LEVEL] text" (only the last 2 MB are read)
    try {
        $f = Get-NtDataFile -State $State -Name 'alerts.log'
        if ($f -and (Test-Path -LiteralPath $f)) {
            $fs = New-Object System.IO.FileStream($f, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
            try {
                if ($fs.Length -gt 2MB) { [void]$fs.Seek(-2MB, [System.IO.SeekOrigin]::End) }
                $rd = New-Object System.IO.StreamReader($fs)
                $text = $rd.ReadToEnd()
            } finally { $fs.Dispose() }
            foreach ($line in ($text -split "`r?`n")) {
                if ($line -notmatch '^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d) \[(\w+)\] (.*)$') { continue }
                $t = ConvertTo-NtEvTime $Matches[1]
                if ($null -eq $t -or $t -lt $since) { continue }
                $txt = $Matches[3]
                $lane = Get-NtEvLane $txt
                if ($lane -eq '') { continue }
                [void]$marks.Add([pscustomobject]@{ T = $t; Lane = $lane; Level = $Matches[2].ToLower(); Text = $txt })
            }
        }
    } catch { Write-NtLog -Level Warn -Message ('Events: alerts.log: {0}' -f $_.Exception.Message) }
    # outages.csv: Scope,Start,End,Seconds
    try {
        $f = Get-NtDataFile -State $State -Name 'outages.csv'
        if ($f -and (Test-Path -LiteralPath $f)) {
            foreach ($line in [System.IO.File]::ReadAllLines($f)) {
                $p = $line.Split(',')
                if ($p.Count -lt 3) { continue }
                $a = ConvertTo-NtEvTime $p[1]; $b = ConvertTo-NtEvTime $p[2]
                if ($null -eq $a -or $null -eq $b -or $b -lt $since) { continue }
                [void]$spans.Add([pscustomobject]@{ From = $a; To = $b; Lane = $p[0]; Text = ('{0} down {1} - {2} ({3})' -f $p[0], $a.ToString('dd.MM HH:mm:ss'), $b.ToString('HH:mm:ss'), (Format-NtSpanText ($b - $a).TotalSeconds)) })
            }
        }
    } catch { }
    # outages still going on
    foreach ($k in @($State.Mon.Open.Keys)) {
        $o = $State.Mon.Open[$k]
        [void]$spans.Add([pscustomobject]@{ From = [DateTime]$o.Start; To = $now; Lane = [string]$k; Text = ('{0} DOWN since {1}' -f $k, ([DateTime]$o.Start).ToString('dd.MM HH:mm:ss')) })
    }
    foreach ($s in @($State.Mon.Sleeps)) {
        if ($null -eq $s -or [DateTime]$s.End -lt $since) { continue }
        [void]$spans.Add([pscustomobject]@{ From = [DateTime]$s.Start; To = [DateTime]$s.End; Lane = 'Sleep'; Text = ('PC asleep {0} - {1}' -f ([DateTime]$s.Start).ToString('dd.MM HH:mm'), ([DateTime]$s.End).ToString('dd.MM HH:mm')) })
    }
    foreach ($h in @($State.Mon.SpeedHist)) {
        if ($null -eq $h) { continue }
        $t = ConvertTo-NtEvTime ([string]$h.Time)
        if ($null -eq $t -or $t -lt $since) { continue }
        [void]$marks.Add([pscustomobject]@{ T = $t; Lane = 'Speed'; Level = 'info'; Text = ('Speed test: {0} down / {1} up Mbps, ping {2} ms, loss {3} %, bufferbloat {4}' -f $h.DownMbps, $h.UpMbps, $h.IdleMs, $h.LossInternet, $h.Bufferbloat) })
    }
    # lag spikes (spikes.csv)
    try {
        $f = Get-NtDataFile -State $State -Name 'spikes.csv'
        if ($f -and (Test-Path -LiteralPath $f)) {
            foreach ($r in @(Import-Csv -LiteralPath $f)) {
                $t = ConvertTo-NtEvTime ([string]$r.Time)
                if ($null -eq $t -or $t -lt $since) { continue }
                $lv = 'info'; if ([int]$r.PeakMs -ge 300) { $lv = 'warn' }
                [void]$marks.Add([pscustomobject]@{ T = $t; Lane = 'Spikes'; Level = $lv; Text = ('Lag spike {0} ms (normal {1}), {2} s: {3}' -f $r.PeakMs, $r.NormalMs, $r.Seconds, $r.Cause) })
            }
        }
    } catch { }
    # router log (syslog.log, warnings and worse; last 2 MB)
    try {
        $f = Get-NtDataFile -State $State -Name 'syslog.log'
        if ($f -and (Test-Path -LiteralPath $f)) {
            $fs = New-Object System.IO.FileStream($f, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
            $text = ''
            try {
                if ($fs.Length -gt 2MB) { [void]$fs.Seek(-2MB, [System.IO.SeekOrigin]::End) }
                $text = (New-Object System.IO.StreamReader($fs)).ReadToEnd()
            } finally { $fs.Dispose() }
            foreach ($line in ($text -split "`r?`n")) {
                if ($line -notmatch '^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d) \[(emergency|alert|critical|error|warning)\] (.*)$') { continue }
                $t = ConvertTo-NtEvTime $Matches[1]
                if ($null -eq $t -or $t -lt $since) { continue }
                $lv = 'warn'; if ($Matches[2] -in 'emergency', 'alert', 'critical') { $lv = 'bad' }
                [void]$marks.Add([pscustomobject]@{ T = $t; Lane = 'Router'; Level = $lv; Text = ('Router log [{0}] {1}' -f $Matches[2], $Matches[3]) })
            }
        }
    } catch { }
    $ev.Marks = @($marks.ToArray() | Sort-Object T)
    $ev.Spans = $spans.ToArray()
}

function Format-NtSpanText {
    param([double]$Seconds)
    if ($Seconds -lt 60) { return ('{0:N0} s' -f $Seconds) }
    if ($Seconds -lt 3600) { return ('{0:N0} min' -f ($Seconds / 60)) }
    ('{0:N1} h' -f ($Seconds / 3600))
}

# ---------------------------------------------------------------------------- drawing

function Invoke-NtDrawEvents {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][System.Drawing.Graphics]$Graphics, [int]$Width = 1100)
    $g = $Graphics
    $ev = $State.EvTl
    $g.Clear((Get-NtColor 'Back'))
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
    $text = New-Object System.Drawing.SolidBrush((Get-NtColor 'Text'))
    $sub = New-Object System.Drawing.SolidBrush((Get-NtColor 'Sub'))
    $node = New-Object System.Drawing.SolidBrush((Get-NtColor 'Node'))
    $grid = New-Object System.Drawing.Pen((Get-NtColor 'Line'), 1)
    $hits = New-Object System.Collections.ArrayList
    try {
        $end = [DateTime]$ev.End
        if ($ev.Follow) { $end = Get-Date; $ev.End = $end }
        $span = [double]$ev.SpanMin
        $start = $end.AddMinutes(-$span)
        $g.DrawString(('EVENT TIMELINE   {0}  ->  {1}' -f $start.ToString('ddd dd.MM HH:mm'), $end.ToString('ddd dd.MM HH:mm')), $script:EvF.H, $text, 12, 8)
        $g.DrawString('Hover a mark for details. Mouse wheel zooms around the pointer; the buttons pan and pick a range.', $script:EvF.S, $sub, 12, 28)
        $left = 140; $right = $Width - 16
        $tw = [double]($right - $left)
        $xOf = { param([DateTime]$t) $left + $tw * (($t - $start).TotalMinutes / $span) }
        $y0 = 56
        # time axis
        $stepMin = 60
        foreach ($c in 5, 10, 15, 30, 60, 120, 180, 360, 720, 1440) { if ($span / $c -le 12) { $stepMin = $c; break } }
        $tick = $start.Date.AddMinutes([Math]::Ceiling(($start - $start.Date).TotalMinutes / $stepMin) * $stepMin)
        $laneH = 24
        $lanesBottom = $y0 + 18 + $script:Lanes.Count * $laneH
        while ($tick -le $end) {
            $x = [single](& $xOf $tick)
            $g.DrawLine($grid, $x, [single]($y0 + 14), $x, [single]$lanesBottom)
            $fmt = 'HH:mm'
            if ($stepMin -ge 1440 -or $tick.Hour -eq 0 -and $tick.Minute -eq 0) { $fmt = 'ddd dd.MM' }
            $g.DrawString($tick.ToString($fmt), $script:EvF.S, $sub, ($x - 14), [single]$y0)
            $tick = $tick.AddMinutes($stepMin)
        }
        # lanes
        $y = $y0 + 18
        $laneY = @{}
        foreach ($ln in $script:Lanes) {
            $laneY[$ln.Key] = $y
            $g.DrawString($ln.Label, $script:EvF.N, $text, 12, [single]($y + 4))
            $g.FillRectangle($node, $left, ($y + 3), [int]$tw, ($laneH - 6))
            $y += $laneH
        }
        # spans (outages, sleep)
        foreach ($s in @($ev.Spans)) {
            if (-not $laneY.ContainsKey([string]$s.Lane)) { continue }
            if ([DateTime]$s.To -lt $start -or [DateTime]$s.From -gt $end) { continue }
            $x1 = [Math]::Max($left, (& $xOf ([DateTime]$s.From)))
            $x2 = [Math]::Min($right, (& $xOf ([DateTime]$s.To)))
            $wd = [Math]::Max(2.0, $x2 - $x1)
            $col = 'Bad'
            if ([string]$s.Lane -eq 'Sleep') { $col = 'Pc' }
            $ly = $laneY[[string]$s.Lane]
            $g.FillRectangle((Get-NtEvBrush $col), [single]$x1, [single]($ly + 5), [single]$wd, [single]($laneH - 10))
            [void]$hits.Add(@{ X1 = $x1 - 2; X2 = $x1 + $wd + 2; Y1 = $ly; Y2 = $ly + $laneH; Text = [string]$s.Text })
        }
        # marks (alerts, speed tests)
        $visible = New-Object System.Collections.ArrayList
        foreach ($mk in @($ev.Marks)) {
            $t = [DateTime]$mk.T
            if ($t -lt $start -or $t -gt $end) { continue }
            [void]$visible.Add($mk)
            if (-not $laneY.ContainsKey([string]$mk.Lane)) { continue }
            $x = & $xOf $t
            $ly = $laneY[[string]$mk.Lane]
            $col = 'Ok'
            if ($mk.Level -eq 'warn') { $col = 'Gw' } elseif ($mk.Level -eq 'bad' -or $mk.Level -eq 'error') { $col = 'Bad' }
            if ([string]$mk.Lane -eq 'Speed') { $col = 'Pc' }
            $cy = $ly + $laneH / 2.0
            $pts = [System.Drawing.PointF[]]@([System.Drawing.PointF]::new([single]$x, [single]($cy - 6)), [System.Drawing.PointF]::new([single]($x + 5), [single]$cy), [System.Drawing.PointF]::new([single]$x, [single]($cy + 6)), [System.Drawing.PointF]::new([single]($x - 5), [single]$cy))
            $g.FillPolygon((Get-NtEvBrush $col), $pts)
            [void]$hits.Add(@{ X1 = $x - 6; X2 = $x + 6; Y1 = $ly; Y2 = $ly + $laneH; Text = ('{0}  {1}' -f $t.ToString('ddd dd.MM HH:mm:ss'), $mk.Text) })
        }
        # "now" line
        if ((Get-Date) -le $end -and (Get-Date) -ge $start) {
            $xn = [single](& $xOf (Get-Date))
            $pn = New-Object System.Drawing.Pen((Get-NtColor 'Hi'), 1)
            try { $g.DrawLine($pn, $xn, [single]($y0 + 14), $xn, [single]$lanesBottom) } finally { $pn.Dispose() }
        }
        $ev.Hits = $hits.ToArray()

        # list of what is in view
        $y = $lanesBottom + 16
        $g.DrawString(('IN VIEW ({0} events, newest first)' -f $visible.Count), $script:EvF.H, $text, 12, [single]$y)
        $y += 22
        $listed = 0
        foreach ($mk in @($visible.ToArray() | Sort-Object T -Descending)) {
            if ($listed -ge 60) { $g.DrawString('...', $script:EvF.S, $sub, 12, [single]$y); $y += 16; break }
            $br = $sub
            if ($mk.Level -eq 'warn' -or $mk.Level -eq 'bad' -or $mk.Level -eq 'error') { $br = $text }
            $g.DrawString(('{0}  {1,-15} {2}' -f ([DateTime]$mk.T).ToString('dd.MM HH:mm:ss'), $mk.Lane, $mk.Text), $script:EvF.S, $br, [System.Drawing.RectangleF]::new(12, [single]$y, [single]($Width - 24), 16))
            $y += 16
            $listed++
        }
        Invoke-NtDrawScanlines -Graphics $g
        return ($y + 20)
    } finally { $text.Dispose(); $sub.Dispose(); $node.Dispose(); $grid.Dispose() }
}

# ---------------------------------------------------------------------------- tab

function New-NtEventsTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $script:EvState = $State
    $State.EvTl = @{ Marks = @(); Spans = @(); Hits = @(); Loaded = [DateTime]::MinValue; MonVer = -1; End = (Get-Date); SpanMin = 1440.0; Follow = $true }
    $page = New-Object System.Windows.Forms.TabPage
    $page.Text = 'Events'
    $page.BackColor = Get-NtColor 'Back'
    $bar = New-Object System.Windows.Forms.FlowLayoutPanel
    $bar.Dock = [System.Windows.Forms.DockStyle]::Top
    $bar.Height = 38
    $bar.Padding = New-Object System.Windows.Forms.Padding(6, 6, 6, 0)
    $bar.BackColor = Get-NtColor 'Node'
    $mk = {
        param([string]$Text, [string]$Tag)
        $b = New-Object System.Windows.Forms.Button
        $b.Text = $Text
        $b.AutoSize = $true
        $b.Tag = $Tag
        $b.Add_Click({ param($sender, $e) try { Invoke-NtEventsAction ([string]$sender.Tag) } catch { } })
        $b
    }
    $bar.Controls.AddRange(@((& $mk '1 h' '60'), (& $mk '6 h' '360'), (& $mk '24 h' '1440'), (& $mk '3 days' '4320'), (& $mk '7 days' '10080'), (& $mk '<< earlier' 'back'), (& $mk 'later >>' 'fwd'), (& $mk 'Now' 'now')))
    $scroll = New-Object System.Windows.Forms.Panel
    $scroll.Dock = [System.Windows.Forms.DockStyle]::Fill
    $scroll.AutoScroll = $true
    $scroll.BackColor = Get-NtColor 'Back'
    $canvas = New-Object System.Windows.Forms.Panel
    $canvas.Location = New-Object System.Drawing.Point(0, 0)
    $canvas.Size = New-Object System.Drawing.Size(800, 400)
    $canvas.BackColor = Get-NtColor 'Back'
    $canvas.GetType().GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance,NonPublic').SetValue($canvas, $true, $null)
    $scroll.Controls.Add($canvas)
    $page.Controls.Add($scroll)
    $page.Controls.Add($bar)
    $tip = New-Object System.Windows.Forms.ToolTip
    $tip.InitialDelay = 100
    $tip.ReshowDelay = 50
    $canvas.Add_Paint({
        param($sender, $e)
        try {
            [void](Invoke-NtCachedPaint $sender $e {
                param($g)
                $st = Resolve-NtViewState $script:EvState
                $sc = $st.EvUi.Scroll
                $s = Get-NtUiScale
                $wPx = [Math]::Max(400, $sc.ClientSize.Width - [System.Windows.Forms.SystemInformation]::VerticalScrollBarWidth)
                $wl = [int][Math]::Max(700, $wPx / $s)
                $g.ScaleTransform([single]$s, [single]$s)
                $h = Invoke-NtDrawEvents -State $st -Graphics $g -Width $wl
                $w = [int]($wl * $s)
                $h = [Math]::Max([int]([int]$h * $s), $sc.ClientSize.Height)
                if ($sender.Width -ne $w -or $sender.Height -ne $h) { $sender.Size = New-Object System.Drawing.Size($w, $h) }
            })
        } catch { Write-NtLog -Level Error -Message ('Paint (events): {0}' -f $_.Exception.Message) }
    })
    $canvas.Add_MouseMove({
        param($sender, $e)
        try {
            $s = Get-NtUiScale
            $x = $e.X / $s; $y = $e.Y / $s
            $txt = ''
            foreach ($h in @($script:EvState.EvTl.Hits)) { if ($x -ge $h.X1 -and $x -le $h.X2 -and $y -ge $h.Y1 -and $y -le $h.Y2) { $txt = [string]$h.Text; break } }
            if ($txt -ne [string]$script:EvState.EvUi.TipText) { $script:EvState.EvUi.TipText = $txt; $script:EvState.EvUi.Tip.SetToolTip($sender, $txt) }
        } catch { }
    })
    $canvas.Add_MouseEnter({ param($sender, $e) try { [void]$sender.Focus() } catch { } })
    $canvas.Add_MouseWheel({
        param($sender, $e)
        try {
            $st = Resolve-NtViewState $script:EvState; $ev = $st.EvTl
            $s = Get-NtUiScale
            $wl = [Math]::Max(700, ($sender.Width / $s))
            $frac = [Math]::Max(0.0, [Math]::Min(1.0, (($e.X / $s) - 140) / ($wl - 156)))
            $end = [DateTime]$ev.End
            $start = $end.AddMinutes(-[double]$ev.SpanMin)
            $at = $start.AddMinutes([double]$ev.SpanMin * $frac)
            $f = 0.8; if ($e.Delta -lt 0) { $f = 1.25 }
            $newSpan = [Math]::Max(15.0, [Math]::Min(10080.0, [double]$ev.SpanMin * $f))
            $newStart = $at.AddMinutes(-$newSpan * $frac)
            $newEnd = $newStart.AddMinutes($newSpan)
            if ($newEnd -gt (Get-Date)) { $newEnd = Get-Date }
            $ev.SpanMin = $newSpan
            $ev.End = $newEnd
            $ev.Follow = ((Get-Date) - $newEnd).TotalMinutes -lt 1
            $sender.Invalidate()
            if ($e -is [System.Windows.Forms.HandledMouseEventArgs]) { $e.Handled = $true }     # zoom, do not scroll
        } catch { }
    })
    $scroll.Add_Resize({ param($sender, $e) try { $sender.Controls[0].Invalidate() } catch { } })
    $State.EvUi = @{ Page = $page; Scroll = $scroll; Canvas = $canvas; Tip = $tip; TipText = '' }
    $page
}

function Invoke-NtEventsAction {
    param([string]$Action)
    $st = Resolve-NtViewState $script:EvState; $ev = $st.EvTl
    switch ($Action) {
        'back' { $ev.End = ([DateTime]$ev.End).AddMinutes(-[double]$ev.SpanMin / 2); $ev.Follow = $false }
        'fwd'  { $ev.End = ([DateTime]$ev.End).AddMinutes([double]$ev.SpanMin / 2); if ($ev.End -ge (Get-Date)) { $ev.End = Get-Date; $ev.Follow = $true } }
        'now'  { $ev.End = Get-Date; $ev.Follow = $true }
        default { $ev.SpanMin = [double]$Action; if ($ev.Follow) { $ev.End = Get-Date } }
    }
    Update-NtEventData -State $st -Force
    $st.EvUi.Canvas.Invalidate()
}

# Timer: reload the data and redraw when the tab is visible.
function Update-NtEventsTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [bool]$Visible)
    $State = Resolve-NtViewState $State
    if (-not $Visible -or $null -eq $State.EvTl) { return }
    $before = [DateTime]$State.EvTl.Loaded
    Update-NtEventData -State $State
    if ([DateTime]$State.EvTl.Loaded -ne $before) { $State.EvUi.Canvas.Invalidate() }
}

function New-NtEventsBitmap {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [int]$Width = 1200)
    Update-NtEventData -State $State -Force
    $probe = New-Object System.Drawing.Bitmap($Width, 200)
    $g = [System.Drawing.Graphics]::FromImage($probe)
    $h = 600
    try { $h = [int](Invoke-NtDrawEvents -State $State -Graphics $g -Width $Width) } finally { $g.Dispose(); $probe.Dispose() }
    $bmp = New-Object System.Drawing.Bitmap($Width, [Math]::Max(200, $h))
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try { [void](Invoke-NtDrawEvents -State $State -Graphics $g -Width $Width) } finally { $g.Dispose() }
    $bmp
}

Export-ModuleMember -Function Update-NtEventData, Invoke-NtDrawEvents, New-NtEventsTab, Invoke-NtEventsAction, Update-NtEventsTab, New-NtEventsBitmap
