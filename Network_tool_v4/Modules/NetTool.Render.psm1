# NetTool.Render
# GDI+ drawing for the topology canvas and the live-stats panel. Brushes, fonts and string
# formats are created once per process, not on every paint. ASCII only.

Add-Type -AssemblyName System.Drawing

Import-Module (Join-Path $PSScriptRoot 'NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Models.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Live.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Theme.psm1') -DisableNameChecking

function ConvertFrom-NtHex {
    param([string]$Hex)
    [System.Drawing.ColorTranslator]::FromHtml($Hex)
}

$script:Col = Get-NtPalette

$script:Font = @{
    Bold  = (New-NtThemeFont 9 $true)
    Norm  = (New-NtThemeFont 8.5)
    Small = (New-NtThemeFont 8)
    Badge = (New-NtThemeFont 7 $true)
}

$script:Brush = @{}
foreach ($k in @($script:Col.Keys)) { $script:Brush[$k] = New-Object System.Drawing.SolidBrush($script:Col[$k]) }

$script:SfLeft = New-Object System.Drawing.StringFormat
$script:SfLeft.Trimming = [System.Drawing.StringTrimming]::EllipsisCharacter
$script:SfLeft.FormatFlags = [System.Drawing.StringFormatFlags]::NoWrap
$script:SfCenter = New-Object System.Drawing.StringFormat($script:SfLeft)
$script:SfCenter.Alignment = [System.Drawing.StringAlignment]::Center
$script:SfRight = New-Object System.Drawing.StringFormat($script:SfLeft)
$script:SfRight.Alignment = [System.Drawing.StringAlignment]::Far

function Get-NtColor {
    [CmdletBinding()]
    param([string]$Name)
    if ($script:Col.ContainsKey($Name)) { return $script:Col[$Name] }
    $script:Col['Unk']
}

# Retro look: boxes are square. The Radius parameter is kept so callers do not change.
function New-NtRoundPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Drawing.Rectangle]$Rect, [int]$Radius = 0)
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $p.AddRectangle($Rect)
    $p
}

function New-NtRectF {
    param([double]$X, [double]$Y, [double]$W, [double]$H)
    [System.Drawing.RectangleF]::new([single]$X, [single]$Y, [single]$W, [single]$H)
}

# ---------------------------------------------------------------------------- topology

# Text for the topology banner, plus an overall level: ok | warn | bad | none
function Get-NtLinkSummary {
    [CmdletBinding()]
    param($Links)
    $r = @{ Level = 'none'; Parts = @(); Headline = ''; Lines = @() }
    $all = @($Links | Where-Object { $null -ne $_ })
    if ($all.Count -eq 0) { return $r }
    $up = @($all | Where-Object { $_.State -eq 'connected' })
    # show what matters: every connected link; for a type with nothing connected, one line saying why.
    # Unused extras (a second Wi-Fi radio, an idle mobile-broadband modem) are left out.
    $list = @()
    foreach ($kind in 'Ethernet', 'Wi-Fi', 'Mobile', 'Network') {
        $ofKind = @($all | Where-Object { [string]$_.Kind -eq $kind })
        if ($ofKind.Count -eq 0) { continue }
        $con = @($ofKind | Where-Object { $_.State -eq 'connected' })
        if ($con.Count -gt 0) { $list += $con }
        elseif ($kind -ne 'Mobile') { $list += $ofKind[0] }
    }
    $parts = @()
    $lines = @()
    foreach ($l in $list) {
        $label = [string]$l.Kind
        if (@($list | Where-Object { [string]$_.Kind -eq [string]$l.Kind }).Count -gt 1) { $label = ('{0} ({1})' -f $l.Kind, $l.Name) }
        $txt = ''
        switch ([string]$l.State) {
            'connected'     { $txt = 'connected'; if ([string]$l.Speed -ne '') { $txt = ('connected {0}' -f $l.Speed) } }
            'unplugged'     { $txt = 'cable not connected' }
            'radio off'     { $txt = 'turned off' }
            'disabled'      { $txt = 'adapter disabled' }
            default         { $txt = 'not connected' }
        }
        if ([string]$l.Kind -eq 'Network') { $label = 'Adapters'; $txt = 'no Wi-Fi or Ethernet adapter is enabled' }
        $lvl = 'ok'
        if ([string]$l.State -ne 'connected') { $lvl = 'warn' }
        $parts += ,@(('{0}: {1}' -f $label, $txt), $lvl)
        $lines += ('{0}: {1}' -f $label, $txt)
    }
    $r.Parts = $parts
    $r.Lines = $lines
    if ($up.Count -gt 0) { $r.Level = 'ok' } else { $r.Level = 'bad'; $r.Headline = 'NO NETWORK CONNECTION' }
    $r
}

# Cable / Wi-Fi state, top right of the topology; a big warning box when nothing is connected.
function Invoke-NtDrawLinkBanner {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][System.Drawing.Graphics]$Graphics, [int]$Y = 3, [int]$BoxY = 150)
    $g = $Graphics
    $links = @()
    if ($null -ne $State.Mon -and $State.Mon -is [hashtable] -and $State.Mon.ContainsKey('Links')) { $links = @($State.Mon.Links) }
    if ($links.Count -eq 0) {
        # checked, and Windows reports no enabled Wi-Fi / Ethernet adapter at all
        if ($null -ne $State.Mon -and $State.Mon -is [hashtable] -and $State.Mon.ContainsKey('LinksTick') -and @($State.Topology.Subnets).Count -eq 0) {
            $links = @([pscustomobject]@{ Kind = 'Network'; Name = ''; Desc = ''; State = 'disabled'; Speed = '' })
        } else { return }
    }
    $sum = Get-NtLinkSummary $links
    $w = [single]$g.VisibleClipBounds.Width
    if ($null -ne $State.LayoutWidth -and [int]$State.LayoutWidth -gt 0) { $w = [single]$State.LayoutWidth }
    $x = $w - 8
    $parts = @($sum.Parts)
    if ($parts.Count -eq 0) { return }
    for ($i = $parts.Count - 1; $i -ge 0; $i--) {
        $txt = [string]$parts[$i][0]
        $br = $script:Brush['Ok']
        if ([string]$parts[$i][1] -ne 'ok') { $br = $script:Brush['Gw'] }
        if ($sum.Level -eq 'bad') { $br = $script:Brush['Bad'] }
        $sz = $g.MeasureString(('[{0}]' -f $txt), $script:Font['Small'])
        $x -= $sz.Width
        $g.DrawString(('[{0}]' -f $txt), $script:Font['Small'], $br, $x, [single]$Y)
        $x -= 4
    }
    $g.DrawString('LINK', $script:Font['Small'], $script:Brush['Sub'], ($x - 34), [single]$Y)

    if ($sum.Level -eq 'bad') {
        $bw = [int][Math]::Min(560, $w - 40)
        $lines = @($sum.Lines)
        $bh = 70 + 20 * $lines.Count
        $bx = [int](($w - $bw) / 2)
        $by = $BoxY
        $rect = [System.Drawing.Rectangle]::new($bx, $by, $bw, $bh)
        $g.FillRectangle($script:Brush['Back'], $rect)
        $pen = New-Object System.Drawing.Pen($script:Col['Bad'], 2)
        try {
            $g.DrawRectangle($pen, $rect)
            $g.DrawRectangle($pen, ($bx + 4), ($by + 4), ($bw - 8), ($bh - 8))
        } finally { $pen.Dispose() }
        $g.DrawString('!! NO NETWORK CONNECTION !!', $script:Font['Bold'], $script:Brush['Bad'], (New-NtRectF $bx ($by + 14) $bw 20), $script:SfCenter)
        $yy = $by + 40
        foreach ($l in $lines) {
            $g.DrawString(('> ' + [string]$l), $script:Font['Norm'], $script:Brush['Text'], (New-NtRectF $bx $yy $bw 18), $script:SfCenter)
            $yy += 20
        }
        $hint = 'Plug in the network cable or turn Wi-Fi on (Windows: Win+A, or the Wi-Fi key / airplane mode).'
        $g.DrawString($hint, $script:Font['Small'], $script:Brush['Sub'], (New-NtRectF ($bx + 8) ($yy + 4) ($bw - 16) 18), $script:SfCenter)
    }
}

function Invoke-NtDrawTopology {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][System.Drawing.Graphics]$Graphics)

    $g = $Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::None
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::SingleBitPerPixelGridFit
    $g.Clear($script:Col['Back'])

    if (-not $State.HasData) {
        $y0 = 20
        $stat = [string]$State.Sync.Status
        if ($stat -eq '') { $stat = 'waiting for the first scan' }
        foreach ($t in @('NETWORK TOOL // LAN RECON TERMINAL', '', '> INITIALIZING PROBE ........ OK', ('> SCAN ...................... ' + $stat.ToUpper()), '> AWAITING ARP TABLE ...... _')) {
            $g.DrawString($t, $script:Font['Bold'], $script:Brush['Text'], 20, $y0)
            $y0 += 20
        }
        # show the newest error, if any, so a stuck start explains itself
        $errs = @(Get-NtLog | Where-Object { $_ -like '*`[ERROR`]*' -or $_ -like '*`[WARN`]*' })
        if ($errs.Count -gt 0) {
            $y0 += 12
            $g.DrawString('> LAST PROBLEM (see the Log tab for all):', $script:Font['Bold'], $script:Brush['Gw'], 20, $y0)
            $y0 += 20
            foreach ($e in @($errs | Select-Object -Last 3)) {
                $g.DrawString([string]$e, $script:Font['Norm'], $script:Brush['Bad'], 20, $y0)
                $y0 += 18
            }
        }
        try { Invoke-NtDrawLinkBanner -State $State -Graphics $g -Y 3 -BoxY ([int]$y0 + 20) } catch { }
        Invoke-NtDrawScanlines -Graphics $g
        return
    }
    $g.DrawString(('root@lan:~# nettool --topology   [scan #{0}]' -f $State.ScanNo), $script:Font['Small'], $script:Brush['Sub'], 8, 3)

    $linePen = New-Object System.Drawing.Pen($script:Col['Line'], 2)
    try {
        foreach ($l in $State.Lines) {
            $g.DrawLine($linePen, [single]$l[0], [single]$l[1], [single]$l[2], [single]$l[3])
        }
        foreach ($c in $State.Captions) {
            $g.DrawString([string]$c.Text, $script:Font['Small'], $script:Brush['Sub'], [single]$c.X, [single]$c.Y)
        }

        foreach ($n in $State.Nodes) {
            $r = $n.Rect
            $selected = ($null -ne $State.Selected) -and [object]::ReferenceEquals($n, $State.Selected)
            $alive = Test-NtNodeAlive -State $State -Node $n

            $penColor = Get-NtColor ([string]$n.ColorName)
            $penWidth = 2
            if ($selected) { $penColor = $script:Col['Hi']; $penWidth = 3 }
            $pen = New-Object System.Drawing.Pen($penColor, $penWidth)
            try {
                if (-not $alive) { $pen.DashStyle = [System.Drawing.Drawing2D.DashStyle]::Dash }

                if ($n.Kind -eq 'Internet') {
                    $g.FillRectangle($script:Brush['Node'], $r)
                    $g.DrawRectangle($pen, $r)
                    $innerPen = New-Object System.Drawing.Pen($penColor, 1)
                    try { $g.DrawRectangle($innerPen, ($r.X + 4), ($r.Y + 4), ($r.Width - 8), ($r.Height - 8)) } finally { $innerPen.Dispose() }
                    $tx = $r.X + 10
                    $tw = $r.Width - 20
                    $g.DrawString([string]$n.Title, $script:Font['Bold'], $script:Brush['Text'], (New-NtRectF $tx ($r.Y + 10) $tw 18), $script:SfCenter)
                    $g.DrawString([string]$n.Sub1, $script:Font['Norm'], $script:Brush['Text'], (New-NtRectF $tx ($r.Y + 28) $tw 16), $script:SfCenter)
                    $g.DrawString([string]$n.Sub2, $script:Font['Small'], $script:Brush['Sub'], (New-NtRectF $tx ($r.Y + 46) $tw 16), $script:SfCenter)
                    continue
                }

                $path = New-NtRoundPath -Rect $r -Radius 8
                try {
                    $g.FillPath($script:Brush['Node'], $path)
                    $g.DrawPath($pen, $path)
                } finally { $path.Dispose() }

                $tx = $r.X + 10
                $tw = $r.Width - 16
                $titleBrush = $script:Brush['Text']
                if ($n.Dim -or -not $alive) { $titleBrush = $script:Brush['Sub'] }
                $mainBrush = $script:Brush['Text']
                if (-not $alive) { $mainBrush = $script:Brush['Sub'] }

                $g.DrawString([string]$n.Title, $script:Font['Bold'], $titleBrush, (New-NtRectF $tx ($r.Y + 6) $tw 18), $script:SfLeft)
                $g.DrawString([string]$n.Sub1, $script:Font['Norm'], $mainBrush, (New-NtRectF $tx ($r.Y + 24) ($tw - 62) 16), $script:SfLeft)

                $stat = $null
                if ($State.Stats.ContainsKey([string]$n.Key)) { $stat = $State.Stats[[string]$n.Key] }
                $lab = Get-NtRttLabel $stat
                if ($lab.Text) {
                    $labName = 'Sub'
                    if ($lab.Level -eq 'good') { $labName = 'Ok' } elseif ($lab.Level -eq 'warn') { $labName = 'Gw' } elseif ($lab.Level -eq 'bad') { $labName = 'Bad' }
                    $g.DrawString([string]$lab.Text, $script:Font['Small'], $script:Brush[$labName], (New-NtRectF ($r.Right - 70) ($r.Y + 25) 62 16), $script:SfRight)
                }
                $g.DrawString([string]$n.Sub2, $script:Font['Small'], $script:Brush['Sub'], (New-NtRectF $tx ($r.Y + 40) $tw 14), $script:SfLeft)

                if ($n.IsNew) {
                    $badge = [System.Drawing.Rectangle]::new([int]($r.Right - 40), [int]($r.Y - 8), 36, 15)
                    $bp = New-NtRoundPath -Rect $badge -Radius 6
                    try { $g.FillPath($script:Brush['Ok'], $bp) } finally { $bp.Dispose() }
                    $g.DrawString('NEW', $script:Font['Badge'], $script:Brush['Back'], (New-NtRectF $badge.X ($badge.Y + 1) $badge.Width 14), $script:SfCenter)
                }
            } finally { $pen.Dispose() }
        }
    } finally { $linePen.Dispose() }
    try { Invoke-NtDrawLinkBanner -State $State -Graphics $g -Y 3 } catch {
        if (-not $script:BannerErr) { $script:BannerErr = $true; Write-NtLog -Level Error -Message ('Link banner: {0}' -f $_.Exception.Message) }
    }
    Invoke-NtDrawScanlines -Graphics $g
}

# ---------------------------------------------------------------------------- live stats panel

function Invoke-NtDrawSpark {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Drawing.Graphics]$Graphics,
        [double]$X, [double]$Y, [double]$W, [double]$H,
        $Data, [string]$ColorName, [double]$Max = 1.0, [bool]$IsRtt = $false
    )
    $count = 0
    if ($null -ne $Data) { $count = $Data.Count }
    if ($count -lt 2) { return }
    if ($Max -le 0) { $Max = 1.0 }

    $pen = New-Object System.Drawing.Pen((Get-NtColor $ColorName), 1.6)
    $red = New-Object System.Drawing.Pen($script:Col['Bad'], 1.5)
    try {
        $step = $W / 59.0
        $off = 60 - $count
        for ($i = 1; $i -lt $count; $i++) {
            $a = [double]$Data[$i - 1]
            $b = [double]$Data[$i]
            $x1 = [single]($X + ($off + $i - 1) * $step)
            $x2 = [single]($X + ($off + $i) * $step)
            if ($IsRtt) {
                if ($b -lt 0) {
                    $Graphics.DrawLine($red, $x2, [single]($Y + $H), $x2, [single]($Y + $H * 0.35))
                    continue
                }
                if ($a -lt 0) { continue }
            }
            $y1 = [single]($Y + $H - 2 - ($a / $Max) * ($H - 4))
            $y2 = [single]($Y + $H - 2 - ($b / $Max) * ($H - 4))
            $Graphics.DrawLine($pen, $x1, $y1, $x2, $y2)
        }
    } finally { $pen.Dispose(); $red.Dispose() }
}

# One latency block (title, numbers, graph). Returns the Y position for the next block.
function Invoke-NtDrawRttBlock {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Drawing.Graphics]$Graphics,
        [int]$Y, [int]$Width, [string]$Title, $Stat
    )
    $g = $Graphics
    $sum = Get-NtStatSummary $Stat
    $g.DrawString($Title, $script:Font['Bold'], $script:Brush['Text'], [single]10, [single]$Y)
    if ($sum.Sent -gt 0) {
        $nowText = 'no reply'
        if ($sum.Last -ge 0) { $nowText = '{0} ms' -f $sum.Last }
        $line = 'now {0}   avg {1}   max {2}   loss {3}%' -f $nowText, $sum.Avg, $sum.Max, $sum.LossPct
        $g.DrawString($line, $script:Font['Small'], $script:Brush['Sub'], [single]10, [single]($Y + 17))
    } else {
        $g.DrawString('waiting for replies...', $script:Font['Small'], $script:Brush['Sub'], [single]10, [single]($Y + 17))
    }
    $g.FillRectangle($script:Brush['Node'], 10, ($Y + 34), ($Width - 20), 30)
    if ($Stat -is [hashtable]) {
        $hist = $null
        if ($Stat.ContainsKey('Hist')) { $hist = $Stat['Hist'] }   # read directly: functions would unroll the list
        if ($null -ne $hist) {
            $mx = 20.0
            foreach ($v in $hist) { if ([double]$v -gt $mx) { $mx = [double]$v } }
            Invoke-NtDrawSpark -Graphics $g -X 10 -Y ($Y + 34) -W ($Width - 20) -H 30 -Data $hist -ColorName 'Ok' -Max $mx -IsRtt $true
        }
    }
    $Y + 72
}

function Invoke-NtDrawStats {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$State,
        [Parameter(Mandatory)][System.Drawing.Graphics]$Graphics,
        [Parameter(Mandatory)][int]$Width
    )
    $g = $Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::None
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::SingleBitPerPixelGridFit
    $g.Clear($script:Col['Back'])

    $y = 8
    $g.DrawString('> LIVE_STATS', $script:Font['Bold'], $script:Brush['Text'], [single]10, [single]$y)
    $y += 22

    $online = 0
    $total = 0
    foreach ($n in $State.Nodes) {
        if ($n.Kind -eq 'Host') {
            $total++
            if (Test-NtNodeAlive -State $State -Node $n) { $online++ }
        }
    }
    $g.DrawString(('{0} of {1} devices online' -f $online, $total), $script:Font['Norm'], $script:Brush['Text'], [single]10, [single]$y)
    $y += 24

    # throughput
    $alias = '-'
    if ($State.LiveAlias) { $alias = [string]$State.LiveAlias }
    $dn = 0.0
    $upv = 0.0
    if ($State.Down.Count -gt 0) { $dn = [double]$State.Down[$State.Down.Count - 1] }
    if ($State.Up.Count -gt 0) { $upv = [double]$State.Up[$State.Up.Count - 1] }
    $g.DrawString(('This PC ({0})' -f $alias), $script:Font['Bold'], $script:Brush['Text'], [single]10, [single]$y)
    $g.DrawString(('Down {0}    Up {1}' -f (Format-NtRate $dn), (Format-NtRate $upv)), $script:Font['Small'], $script:Brush['Sub'], [single]10, [single]($y + 17))
    $g.FillRectangle($script:Brush['Node'], 10, ($y + 34), ($Width - 20), 44)
    $mx = 4096.0
    foreach ($v in $State.Down) { if ([double]$v -gt $mx) { $mx = [double]$v } }
    foreach ($v in $State.Up)   { if ([double]$v -gt $mx) { $mx = [double]$v } }
    Invoke-NtDrawSpark -Graphics $g -X 10 -Y ($y + 34) -W ($Width - 20) -H 44 -Data $State.Down -ColorName 'Ok' -Max $mx
    Invoke-NtDrawSpark -Graphics $g -X 10 -Y ($y + 34) -W ($Width - 20) -H 44 -Data $State.Up -ColorName 'Pc' -Max $mx
    $y += 86

    $gwTitle = 'Gateway (none)'
    $gwStat = $null
    if ($State.GwIP) {
        $gwTitle = 'Gateway {0}' -f $State.GwIP
        if ($State.Stats.ContainsKey([string]$State.GwIP)) { $gwStat = $State.Stats[[string]$State.GwIP] }
    }
    $y = Invoke-NtDrawRttBlock -Graphics $g -Y $y -Width $Width -Title $gwTitle -Stat $gwStat

    $probeStat = $null
    if ($State.Stats.ContainsKey([string]$State.ProbeHost)) { $probeStat = $State.Stats[[string]$State.ProbeHost] }
    $y = Invoke-NtDrawRttBlock -Graphics $g -Y $y -Width $Width -Title ('Internet {0}' -f $State.ProbeHost) -Stat $probeStat

    $sel = $State.Selected
    if ($null -ne $sel -and $sel.Kind -eq 'Host') {
        $selStat = $null
        if ($State.Stats.ContainsKey([string]$sel.Key)) { $selStat = $State.Stats[[string]$sel.Key] }
        $y = Invoke-NtDrawRttBlock -Graphics $g -Y $y -Width $Width -Title ('{0} ({1})' -f $sel.Title, $sel.Key) -Stat $selStat
    } else {
        $g.DrawString('> click a device for live latency_', $script:Font['Small'], $script:Brush['Sub'], [single]10, [single]$y)
    }
    Invoke-NtDrawScanlines -Graphics $g
}

Export-ModuleMember -Function Get-NtLinkSummary, Invoke-NtDrawLinkBanner, Get-NtColor, New-NtRoundPath, Invoke-NtDrawTopology, Invoke-NtDrawSpark,
    Invoke-NtDrawRttBlock, Invoke-NtDrawStats
