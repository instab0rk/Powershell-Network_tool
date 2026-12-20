# NetTool.PingGraph
# "Ping graph" tab: pings several targets once per second side by side (like PingPlotter) so you
# can see which link gets slow or lossy, and whether problems line up in time. Keeps one hour of
# per-second samples and 24 hours of per-minute averages per target. Pings are asynchronous and
# harvested from the GUI timer. ASCII only.

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Render.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Theme.psm1') -DisableNameChecking

$script:PF = @{ H = (New-NtThemeFont 10 $true); N = (New-NtThemeFont 9); S = (New-NtThemeFont 8) }
$script:PB = @{}
function Get-NtPBrush {
    param([string]$Name)
    if (-not $script:PB.ContainsKey($Name)) { $script:PB[$Name] = New-Object System.Drawing.SolidBrush((Get-NtColor $Name)) }
    $script:PB[$Name]
}

function New-NtPgTarget {
    param([string]$Label, [string]$Address)
    @{
        Label = $Label; Address = $Address; Ping = (New-Object System.Net.NetworkInformation.Ping); Task = $null; LastSend = [long]-100000
        Sec = (New-Object System.Collections.ArrayList)          # @{ T = DateTime; Ms = int (-1 lost) }, last 3600
        Min = (New-Object System.Collections.ArrayList)          # @{ T = minute; Ok; Lost; Sum; Max }, last 1440
    }
}

# Spec: comma-separated; "router" = the current gateway.
function Set-NtPingTargets {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [string]$Spec)
    if ($null -eq $State.PG) { $State.PG = @{ Targets = (New-Object System.Collections.ArrayList); Window = 300; Paused = $false; Spec = '' } }
    $pg = $State.PG
    $pg.Spec = $Spec
    $old = @{}
    foreach ($t in $pg.Targets) { $old[[string]$t.Label] = $t }
    $new = New-Object System.Collections.ArrayList
    foreach ($raw in ([string]$Spec).Split(',')) {
        $name = $raw.Trim()
        if ($name -eq '') { continue }
        $addr = $name
        if ($name -eq 'router') { $addr = [string]$State.GwIP }
        if ($old.ContainsKey($name)) { $t = $old[$name]; $t.Address = $addr; [void]$new.Add($t); $old.Remove($name) }
        else { [void]$new.Add((New-NtPgTarget $name $addr)) }
        if ($new.Count -ge 8) { break }
    }
    foreach ($t in $old.Values) { try { $t.Ping.Dispose() } catch { } }
    $pg.Targets = $new
}

# Main timer: harvest answers, send the next ping to each target once per second.
function Update-NtPingGraph {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $pg = $State.PG
    if ($null -eq $pg) { return $false }
    $now = [long]$State.Clock.ElapsedMilliseconds
    $changed = $false
    foreach ($t in $pg.Targets) {
        if ([string]$t.Label -eq 'router' -and [string]$t.Address -ne [string]$State.GwIP) { $t.Address = [string]$State.GwIP }
        if ($null -ne $t.Task -and $t.Task.IsCompleted) {
            $ms = -1
            try { if ([string]$t.Task.Status -eq 'RanToCompletion' -and [string]$t.Task.Result.Status -eq 'Success') { $ms = [int]$t.Task.Result.RoundtripTime } } catch { }
            $t.Task = $null
            Add-NtPgSample $t $ms
            $changed = $true
        }
        if ($pg.Paused -or $State.Paused -or [string]$t.Address -eq '') { continue }
        if ($null -eq $t.Task -and ($now - [long]$t.LastSend) -ge 1000) {
            $t.LastSend = $now
            try { $t.Task = $t.Ping.SendPingAsync([string]$t.Address, 1000) } catch { $t.Task = $null; Add-NtPgSample $t -1 }
        }
    }
    $changed
}

function Add-NtPgSample {
    param($T, [int]$Ms)
    $now = Get-Date
    [void]$T.Sec.Add(@{ T = $now; Ms = $Ms })
    while ($T.Sec.Count -gt 3600) { $T.Sec.RemoveAt(0) }
    $minute = New-Object DateTime($now.Year, $now.Month, $now.Day, $now.Hour, $now.Minute, 0)
    $last = $null
    if ($T.Min.Count -gt 0) { $last = $T.Min[$T.Min.Count - 1] }
    if ($null -eq $last -or $last.T -ne $minute) {
        $last = @{ T = $minute; Ok = 0; Lost = 0; Sum = [long]0; Max = 0 }
        [void]$T.Min.Add($last)
        while ($T.Min.Count -gt 1440) { $T.Min.RemoveAt(0) }
    }
    if ($Ms -ge 0) {
        $last.Ok = [int]$last.Ok + 1
        $last.Sum = [long]$last.Sum + $Ms
        if ($Ms -gt [int]$last.Max) { $last.Max = $Ms }
    } else { $last.Lost = [int]$last.Lost + 1 }
}

# Buckets for drawing: returns per-column @{ Avg; Max; Loss; N } over the window ending now.
function Get-NtPgBuckets {
    param($T, [int]$WindowSec, [int]$Columns)
    $cols = New-Object 'object[]' $Columns
    $now = Get-Date
    $start = $now.AddSeconds(-$WindowSec)
    $per = $WindowSec / [double]$Columns
    $src = $T.Sec
    $useMin = ($WindowSec -gt 3600)
    if ($useMin) { $src = $T.Min }
    foreach ($s in $src) {
        $dt = [DateTime]$s.T
        if ($dt -lt $start) { continue }
        $i = [int][Math]::Floor((($dt - $start).TotalSeconds) / $per)
        if ($i -lt 0 -or $i -ge $Columns) { continue }
        if ($null -eq $cols[$i]) { $cols[$i] = @{ Ok = 0; Lost = 0; Sum = [long]0; Max = 0 } }
        $c = $cols[$i]
        if ($useMin) {
            $c.Ok += [int]$s.Ok; $c.Lost += [int]$s.Lost; $c.Sum += [long]$s.Sum
            if ([int]$s.Max -gt $c.Max) { $c.Max = [int]$s.Max }
        } elseif ([int]$s.Ms -ge 0) {
            $c.Ok++; $c.Sum += [int]$s.Ms
            if ([int]$s.Ms -gt $c.Max) { $c.Max = [int]$s.Ms }
        } else { $c.Lost++ }
    }
    , $cols
}

function Get-NtPgStats {
    param($T, [int]$WindowSec)
    $start = (Get-Date).AddSeconds(-$WindowSec)
    $vals = New-Object System.Collections.ArrayList
    $lost = 0; $n = 0
    if ($WindowSec -gt 3600) {
        $ok = 0; $sum = [long]0; $max = 0
        foreach ($s in $T.Min) {
            if ([DateTime]$s.T -lt $start) { continue }
            $ok += [int]$s.Ok; $lost += [int]$s.Lost; $sum += [long]$s.Sum
            if ([int]$s.Max -gt $max) { $max = [int]$s.Max }
        }
        $n = $ok + $lost
        $avg = -1.0; if ($ok -gt 0) { $avg = $sum / [double]$ok }
        $loss = 0.0; if ($n -gt 0) { $loss = 100.0 * $lost / $n }
        return @{ Cur = -2; Avg = $avg; Min = -1; Max = $max; Jit = -1.0; Loss = $loss; N = $n }
    }
    $prev = -1; $jit = 0.0; $jn = 0; $cur = -2
    foreach ($s in $T.Sec) {
        if ([DateTime]$s.T -lt $start) { continue }
        $n++
        $ms = [int]$s.Ms
        $cur = $ms
        if ($ms -lt 0) { $lost++; continue }
        [void]$vals.Add($ms)
        if ($prev -ge 0) { $jit += [Math]::Abs($ms - $prev); $jn++ }
        $prev = $ms
    }
    $avg = -1.0; $min = -1; $max = 0
    if ($vals.Count -gt 0) {
        $m = $vals | Measure-Object -Average -Minimum -Maximum
        $avg = $m.Average; $min = [int]$m.Minimum; $max = [int]$m.Maximum
    }
    $loss = 0.0; if ($n -gt 0) { $loss = 100.0 * $lost / $n }
    $j = -1.0; if ($jn -gt 0) { $j = $jit / $jn }
    @{ Cur = $cur; Avg = $avg; Min = $min; Max = $max; Jit = $j; Loss = $loss; N = $n }
}

# ============================================================================ drawing

function Invoke-NtDrawPingGraph {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][System.Drawing.Graphics]$Graphics, [int]$Width, [int]$Height)
    $g = $Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::SingleBitPerPixelGridFit
    $g.Clear((Get-NtColor 'Back'))
    $pg = $State.PG
    $W = [Math]::Max(600, $Width)
    if ($null -eq $pg -or $pg.Targets.Count -eq 0) {
        $g.DrawString('No targets. Enter some above (e.g. router, 1.1.1.1, 8.8.8.8, vg.no) and press Apply.', $script:PF.N, (Get-NtPBrush 'Sub'), 12, 12)
        return 60
    }
    $win = [int]$pg.Window
    $winText = @{ 300 = '5 MIN'; 1800 = '30 MIN'; 3600 = '1 HOUR'; 86400 = '24 HOURS' }[$win]
    $g.DrawString(('> LATENCY AND LOSS, LAST {0}   (one ping per second per target; red = no answer)' -f $winText), $script:PF.H, (Get-NtPBrush 'Text'), 12, 8)
    $statW = 330
    $gx = 12 + $statW
    $gw = $W - $gx - 16
    $rowH = 66
    $y = 34
    # one column per sample at most (1 per second, or 1 per minute for the 24-hour view): with more
    # columns than samples most columns are empty and the line falls apart into dots
    $maxCols = $(if ($win -gt 3600) { [int]($win / 60) } else { $win })
    $cols = [Math]::Max(30, [Math]::Min([int]($gw / 2), $maxCols))
    $colW = $gw / [double]$cols
    $linePen = New-Object System.Drawing.Pen((Get-NtColor 'Ok'), 1.4)
    $gridPen = New-Object System.Drawing.Pen((Get-NtColor 'Line'), 1)
    try {
        foreach ($t in $pg.Targets) {
            $st = Get-NtPgStats $t $win
            $b = Get-NtPgBuckets $t $win $cols
            # stats block
            $name = [string]$t.Label
            if ([string]$t.Address -ne $name -and [string]$t.Address -ne '') { $name = ('{0} ({1})' -f $t.Label, $t.Address) }
            $col = 'Text'
            if ($st.Loss -ge 5) { $col = 'Bad' } elseif ($st.Loss -ge 1) { $col = 'Gw' }
            $g.DrawString($name, $script:PF.H, (Get-NtPBrush $col), 12, $y)
            $cur = '-'
            if ($st.Cur -ge 0) { $cur = ('{0} ms' -f $st.Cur) } elseif ($st.Cur -eq -1) { $cur = 'timeout' }
            $l1 = ('now {0}   avg {1:N0}   min {2}   max {3}' -f $cur, $st.Avg, $st.Min, $st.Max)
            if ($st.Avg -lt 0) { $l1 = ('now {0}' -f $cur) }
            $l2 = ('loss {0:N1} %   jitter {1:N1} ms   {2} samples' -f $st.Loss, $st.Jit, $st.N)
            if ($st.Jit -lt 0) { $l2 = ('loss {0:N1} %   {1} samples' -f $st.Loss, $st.N) }
            $g.DrawString($l1, $script:PF.N, (Get-NtPBrush 'Sub'), 12, ($y + 20))
            $g.DrawString($l2, $script:PF.N, (Get-NtPBrush $col), 12, ($y + 38))
            # graph box: scale to 1.3 x the 95th percentile of column averages (min 20 ms)
            $g.FillRectangle((Get-NtPBrush 'Node'), $gx, $y, $gw, ($rowH - 8))
            $g.DrawRectangle($gridPen, $gx, $y, $gw, ($rowH - 8))
            $avgs = @($b | Where-Object { $null -ne $_ -and $_.Ok -gt 0 } | ForEach-Object { $_.Sum / [double]$_.Ok } | Sort-Object)
            $scale = 20.0
            if ($avgs.Count -gt 0) { $scale = [Math]::Max(20.0, 1.3 * [double]$avgs[[int][Math]::Floor(0.95 * ($avgs.Count - 1))]) }
            $gh = $rowH - 12
            $prev = $null
            $gap = 0
            for ($i = 0; $i -lt $cols; $i++) {
                $c = $b[$i]
                $x = [single]($gx + $i * $colW + $colW / 2)
                # a missing sample or two (a late reply) keeps the line; a longer gap breaks it
                if ($null -eq $c) { $gap++; if ($gap -gt 2) { $prev = $null }; continue }
                $gap = 0
                if ($c.Lost -gt 0) {
                    $frac = $c.Lost / [double]($c.Ok + $c.Lost)
                    $hh = [single][Math]::Max(3, $gh * $frac)
                    $g.FillRectangle((Get-NtPBrush 'Bad'), [single]($x - $colW / 2), [single]($y + $gh + 2 - $hh), [single][Math]::Max(1.5, $colW), $hh)
                }
                if ($c.Ok -gt 0) {
                    $avg = $c.Sum / [double]$c.Ok
                    $py = [single]($y + $gh + 2 - $gh * [Math]::Min(1.0, $avg / $scale))
                    if ($null -ne $prev) { $g.DrawLine($linePen, $prev[0], $prev[1], $x, $py) }
                    $prev = @($x, $py)
                } else { $prev = $null }
            }
            $g.DrawString(('{0:N0} ms' -f $scale), $script:PF.S, (Get-NtPBrush 'Sub'), [single]($gx + $gw - 46), [single]($y + 2))
            $y += $rowH
        }
        # time axis
        foreach ($k in 0..5) {
            $x = $gx + $gw * $k / 5.0
            $sec = $win * (1 - $k / 5.0)
            $lbl = 'now'
            if ($sec -ge 3600) { $lbl = ('-{0:N0} h' -f ($sec / 3600)) } elseif ($sec -ge 60) { $lbl = ('-{0:N0} min' -f ($sec / 60)) } elseif ($sec -gt 0) { $lbl = ('-{0:N0} s' -f $sec) }
            $g.DrawString($lbl, $script:PF.S, (Get-NtPBrush 'Sub'), [single]([Math]::Min($x, $gx + $gw - 30) - 10), [single]$y)
        }
        $y += 22
        $hint = 'Reading it: if the router row shows loss at the same moments as the internet rows, the problem is local (Wi-Fi/extender/cable). If only the internet rows show it, it is the ISP or beyond.'
        $rect = [System.Drawing.RectangleF]::new([single]12, [single]$y, [single]($W - 24), [single]60)
        $g.DrawString($hint, $script:PF.S, (Get-NtPBrush 'Sub'), $rect)
        $y += 40
    } finally { $linePen.Dispose(); $gridPen.Dispose() }
    Invoke-NtDrawScanlines -Graphics $g
    $y
}

# ============================================================================ tab

$script:PGState = $null

function New-NtPingGraphTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [string]$Spec = 'router, 1.1.1.1, 8.8.8.8, google.com')
    $script:PGState = $State
    Set-NtPingTargets -State $State -Spec $Spec
    $page = New-Object System.Windows.Forms.TabPage
    $page.Text = 'Ping graph'
    $page.BackColor = Get-NtColor 'Back'
    $bar = New-Object System.Windows.Forms.FlowLayoutPanel
    $bar.Dock = [System.Windows.Forms.DockStyle]::Top
    $bar.Height = 38
    $bar.Padding = New-Object System.Windows.Forms.Padding(6, 6, 6, 0)
    $bar.BackColor = Get-NtColor 'Node'
    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = 'Targets:'
    $lbl.AutoSize = $true
    $lbl.Margin = New-Object System.Windows.Forms.Padding(0, 6, 4, 0)
    $box = New-Object System.Windows.Forms.TextBox
    $box.Width = 420
    $box.Text = $Spec
    $box.Margin = New-Object System.Windows.Forms.Padding(0, 3, 0, 0)
    $apply = New-Object System.Windows.Forms.Button
    $apply.Text = 'Apply'
    $apply.AutoSize = $true
    $apply.Margin = New-Object System.Windows.Forms.Padding(6, 1, 0, 0)
    $hop = New-Object System.Windows.Forms.Button
    $hop.Text = 'Add first ISP hop'
    $hop.AutoSize = $true
    $hop.Margin = New-Object System.Windows.Forms.Padding(6, 1, 0, 0)
    $win = New-Object System.Windows.Forms.ComboBox
    $win.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    [void]$win.Items.AddRange(@('5 minutes', '30 minutes', '1 hour', '24 hours'))
    $win.SelectedIndex = 0
    $win.Width = 110
    $win.Margin = New-Object System.Windows.Forms.Padding(14, 3, 0, 0)
    $pause = New-Object System.Windows.Forms.Button
    $pause.Text = 'Pause'
    $pause.AutoSize = $true
    $pause.Margin = New-Object System.Windows.Forms.Padding(6, 1, 0, 0)
    $bar.Controls.AddRange(@($lbl, $box, $apply, $hop, $win, $pause))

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

    $canvas.Add_Paint({
        param($sender, $e)
        try {
            [void](Invoke-NtCachedPaint $sender $e {
                param($g)
                $st = $script:PGState
                $ui = $st.PGUi
                $s = Get-NtUiScale
                $wPx = [Math]::Max(400, $ui.Scroll.ClientSize.Width - [System.Windows.Forms.SystemInformation]::VerticalScrollBarWidth)
                $wl = [int][Math]::Max(600, $wPx / $s)
                $g.ScaleTransform([single]$s, [single]$s)
                $h = Invoke-NtDrawPingGraph -State $st -Graphics $g -Width $wl -Height ([int]($ui.Scroll.ClientSize.Height / $s))
                $w = [int]($wl * $s)
                $h = [Math]::Max([int]([int]$h * $s), $ui.Scroll.ClientSize.Height)
                if ($sender.Width -ne $w -or $sender.Height -ne $h) { $sender.Size = New-Object System.Drawing.Size($w, $h) }
            })
        } catch { Write-NtLog -Level Error -Message ('Paint (ping graph): {0}' -f $_.Exception.Message) }
    })
    $scroll.Add_Resize({ param($sender, $e) try { $sender.Controls[0].Invalidate() } catch { } })
    $apply.Add_Click({ try { Invoke-NtPgAction 'apply' } catch { Write-NtLog -Level Error -Message $_.Exception.Message } })
    $hop.Add_Click({ try { Invoke-NtPgAction 'hop' } catch { Write-NtLog -Level Error -Message $_.Exception.Message } })
    $pause.Add_Click({ try { Invoke-NtPgAction 'pause' } catch { } })
    $win.Add_SelectedIndexChanged({ try { Invoke-NtPgAction 'window' } catch { } })
    $box.Add_KeyDown({
        param($sender, $e)
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter) { $e.SuppressKeyPress = $true; try { Invoke-NtPgAction 'apply' } catch { } }
    })
    $State.PGUi = @{ Page = $page; Box = $box; Window = $win; Pause = $pause; Scroll = $scroll; Canvas = $canvas; Inputs = @($box, $win) }
    $page
}

function Invoke-NtPgAction {
    param([string]$Action)
    $st = $script:PGState
    $ui = $st.PGUi
    switch ($Action) {
        'apply' {
            Set-NtPingTargets -State $st -Spec ([string]$ui.Box.Text)
            if ($null -ne $st.Settings) { $st.Settings['PingTargets'] = [string]$ui.Box.Text }
            if ($null -ne $st.Hooks -and $null -ne $st.Hooks.SaveSettings) { & $st.Hooks.SaveSettings }
        }
        'hop' {
            # first public hop after the router from the Path tab, if a trace has run
            $hopIp = ''
            if ($null -ne $st.Mon -and $null -ne $st.Mon.Path) {
                foreach ($h in $st.Mon.Path.Hops) {
                    if ([string]$h.IP -eq '' -or [string]$h.IP -eq [string]$st.GwIP) { continue }
                    if ([string]$h.IP -match '^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)') { continue }
                    $hopIp = [string]$h.IP; break
                }
            }
            if ($hopIp -eq '') {
                [void][System.Windows.Forms.MessageBox]::Show('Run a trace on the Path tab first (to 1.1.1.1, for example); the first hop after your router is then added here.', 'Ping graph')
                return
            }
            if ([string]$ui.Box.Text -notmatch [regex]::Escape($hopIp)) {
                $ui.Box.Text = (([string]$ui.Box.Text).TrimEnd(', ') + ', ' + $hopIp)
                Invoke-NtPgAction 'apply'
            }
        }
        'pause' {
            $st.PG.Paused = -not [bool]$st.PG.Paused
            if ($st.PG.Paused) { $ui.Pause.Text = 'Resume' } else { $ui.Pause.Text = 'Pause' }
        }
        'window' {
            $st.PG.Window = @(300, 1800, 3600, 86400)[[int]$ui.Window.SelectedIndex]
        }
    }
    $ui.Canvas.Invalidate()
}

# For PNG export.
function New-NtPingGraphBitmap {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [int]$Width = 1200)
    $probe = New-Object System.Drawing.Bitmap($Width, 2000)
    $g = [System.Drawing.Graphics]::FromImage($probe)
    $h = 400
    try { $h = [int](Invoke-NtDrawPingGraph -State $State -Graphics $g -Width $Width -Height 2000) } finally { $g.Dispose(); $probe.Dispose() }
    $bmp = New-Object System.Drawing.Bitmap($Width, [Math]::Max(200, $h))
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try { [void](Invoke-NtDrawPingGraph -State $State -Graphics $g -Width $Width -Height $h) } finally { $g.Dispose() }
    $bmp
}

function Stop-NtPingGraph {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    if ($null -eq $State.PG) { return }
    foreach ($t in $State.PG.Targets) { try { $t.Ping.Dispose() } catch { } }
}

Export-ModuleMember -Function Set-NtPingTargets, Update-NtPingGraph, Invoke-NtDrawPingGraph, New-NtPingGraphTab, New-NtPingGraphBitmap, Stop-NtPingGraph
