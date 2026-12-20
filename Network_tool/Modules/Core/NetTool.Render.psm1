# NetTool.Render
# GDI+ drawing for the topology canvas and the live-stats panel. Brushes, fonts and string
# formats are created once per process, not on every paint. ASCII only.

Add-Type -AssemblyName System.Drawing

Import-Module (Join-Path $PSScriptRoot 'NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Models.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Live.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Theme.psm1') -DisableNameChecking

if (-not ('NtGlyphV1' -as [type])) {
    Add-NtType -References @('System.Drawing') -Source @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
// Small line icons for device types, drawn on a 16 x 16 grid and scaled to any size.
public static class NtGlyphV1 {
    public static void Draw(Graphics g, string kind, float x, float y, float size, Color color) {
        if (string.IsNullOrEmpty(kind)) return;
        float k = size / 16f;
        SmoothingMode old = g.SmoothingMode;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        using (Pen p = new Pen(color, Math.Max(1f, 1.25f * k)))
        using (SolidBrush b = new SolidBrush(color)) {
            p.LineJoin = LineJoin.Round; p.StartCap = LineCap.Round; p.EndCap = LineCap.Round;
            Func<float, float> X = v => x + v * k;
            Func<float, float> Y = v => y + v * k;
            Action<float, float, float, float> R = (a, c, w, h) => g.DrawRectangle(p, X(a), Y(c), w * k, h * k);
            Action<float, float, float, float> L = (a, c, d, e) => g.DrawLine(p, X(a), Y(c), X(d), Y(e));
            Action<float, float, float> D = (a, c, r) => g.FillEllipse(b, X(a) - r * k, Y(c) - r * k, 2 * r * k, 2 * r * k);
            Action<float, float, float> O = (a, c, r) => g.DrawEllipse(p, X(a) - r * k, Y(c) - r * k, 2 * r * k, 2 * r * k);
            Action<float, float, float, float, float> RR = (a, c, w, h, rad) => {
                using (GraphicsPath gp = new GraphicsPath()) {
                    float d = 2 * rad * k, l = X(a), t = Y(c), wi = w * k, he = h * k;
                    gp.AddArc(l, t, d, d, 180, 90); gp.AddArc(l + wi - d, t, d, d, 270, 90);
                    gp.AddArc(l + wi - d, t + he - d, d, d, 0, 90); gp.AddArc(l, t + he - d, d, d, 90, 90);
                    gp.CloseFigure(); g.DrawPath(p, gp);
                }
            };
            switch (kind) {
                case "pc": R(1, 2, 14, 9); L(8, 11, 8, 13.5f); L(4.5f, 14.5f, 11.5f, 14.5f); break;
                case "laptop": R(3, 3, 10, 7); L(1, 13, 15, 13); L(3, 10, 1, 13); L(13, 10, 15, 13); break;
                case "phone": RR(4.5f, 1, 7, 14, 1.5f); D(8, 12.3f, 0.8f); break;
                case "tablet": RR(2.5f, 1.5f, 11, 13, 1.5f); D(8, 12.3f, 0.8f); break;
                case "watch": RR(4, 4, 8, 8, 2); R(5.5f, 1, 5, 3); R(5.5f, 12, 5, 3); L(8, 8, 8, 6.3f); L(8, 8, 9.5f, 8); break;
                case "tv": R(1, 4, 14, 8.5f); L(4.5f, 14.5f, 11.5f, 14.5f); L(5.5f, 0.8f, 8, 3.5f); L(10.5f, 0.8f, 8, 3.5f); break;
                case "speaker": RR(3.5f, 1, 9, 14, 1.5f); O(8, 9.5f, 2.8f); D(8, 4, 1); break;
                case "console": RR(1, 4.5f, 14, 7.5f, 3); L(4.5f, 6.8f, 4.5f, 9.8f); L(3, 8.3f, 6, 8.3f); D(11, 7.4f, 0.9f); D(12.6f, 9.2f, 0.9f); break;
                case "printer": R(4, 1, 8, 4); R(1, 5, 14, 6); R(4, 9, 8, 5.5f); D(12.5f, 7, 0.7f); break;
                case "camera": RR(1, 4, 10, 8, 1.5f); O(6, 8, 2); g.DrawPolygon(p, new PointF[] { new PointF(X(11), Y(7)), new PointF(X(15), Y(4.5f)), new PointF(X(15), Y(11.5f)), new PointF(X(11), Y(9)) }); break;
                case "nas": R(2, 1.5f, 12, 6); R(2, 8.5f, 12, 6); D(4.7f, 4.5f, 0.8f); D(4.7f, 11.5f, 0.8f); L(8, 4.5f, 12, 4.5f); L(8, 11.5f, 12, 11.5f); break;
                case "server": R(2, 1, 12, 4); R(2, 6, 12, 4); R(2, 11, 12, 4); D(4.5f, 3, 0.7f); D(4.5f, 8, 0.7f); D(4.5f, 13, 0.7f); break;
                case "router": R(1, 8.5f, 14, 5.5f); L(4, 8.5f, 3, 2); L(12, 8.5f, 13, 2); D(4.5f, 11.2f, 0.8f); D(7.5f, 11.2f, 0.8f); D(10.5f, 11.2f, 0.8f); break;
                case "ap":
                    D(8, 12.5f, 1.4f);
                    g.DrawArc(p, X(4), Y(6.5f), 8 * k, 8 * k, 225, 90);
                    g.DrawArc(p, X(1), Y(3.5f), 14 * k, 14 * k, 225, 90);
                    break;
                case "switch": R(1, 4.5f, 14, 7); for (int i = 0; i < 4; i++) g.FillRectangle(b, X(3 + i * 3), Y(7.2f), 1.8f * k, 1.8f * k); break;
                case "light": O(8, 6.5f, 5); L(6, 12, 10, 12); L(6.5f, 14, 9.5f, 14); L(8, 6.5f, 8, 11.5f); break;
                case "plug": RR(3, 5, 10, 9.5f, 2.5f); L(6, 1.5f, 6, 5); L(10, 1.5f, 10, 5); D(8, 10, 0.9f); break;
                case "thermostat": O(8, 8, 6.5f); L(8, 8, 11, 5); D(8, 8, 1.1f); break;
                case "live":
                    // connected network: Wi-Fi arcs over a router, with a filled "active" dot
                    g.DrawArc(p, X(4.5f), Y(3.5f), 7 * k, 7 * k, 220, 100);
                    g.DrawArc(p, X(2), Y(1), 12 * k, 12 * k, 220, 100);
                    R(2, 9.5f, 12, 5);
                    D(5, 12, 0.8f); D(8, 12, 0.8f);
                    D(12.5f, 3, 2.2f);
                    break;
                case "iot": R(4, 4, 8, 8); R(6.5f, 6.5f, 3, 3); for (int i = 0; i < 2; i++) { float v = 6 + i * 4; L(v, 1.5f, v, 4); L(v, 12, v, 14.5f); L(1.5f, v, 4, v); L(12, v, 14.5f, v); } break;
                default: O(8, 8, 6.5f); D(8, 8, 1.6f); break;
            }
        }
        g.SmoothingMode = old;
    }

    // A transparent bitmap of one icon (for lists).
    public static Bitmap Bitmap(string kind, int size, Color color) {
        Bitmap bm = new Bitmap(size, size, System.Drawing.Imaging.PixelFormat.Format32bppArgb);
        using (Graphics g = Graphics.FromImage(bm)) { g.Clear(Color.Transparent); float m = Math.Max(1f, size / 16f); Draw(g, kind, m * 0.5f, m * 0.5f, size - m, color); }
        return bm;
    }
}
'@
}

# A device-type icon (see Get-NtDeviceIconList) at X, Y with the given size, in a theme colour.
function Invoke-NtDrawDeviceIcon {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Drawing.Graphics]$Graphics, [string]$Kind, [single]$X, [single]$Y, [single]$Size, [string]$ColorName = 'Text')
    if ($Kind -eq '') { return }
    [NtGlyphV1]::Draw($Graphics, $Kind, $X, $Y, $Size, (Get-NtColor $ColorName))
}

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

# after a live theme switch: the colour copy and the brushes follow the new palette
function Update-NtRenderPalette {
    [CmdletBinding()]
    param()
    $script:Col = Get-NtPalette
    $old = $script:Brush
    $script:Brush = @{}
    foreach ($k in @($script:Col.Keys)) { $script:Brush[$k] = New-Object System.Drawing.SolidBrush($script:Col[$k]) }
    foreach ($b in @($old.Values)) { try { $b.Dispose() } catch { } }
}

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
    # leave room for the saved-networks drop-down in the top left corner
    $hx = 8
    if ($State -is [hashtable] -and $State.ContainsKey('HeadX') -and [int]$State['HeadX'] -gt 0) { $hx = [int]$State['HeadX'] }
    if ($State -is [hashtable] -and $State.ContainsKey('ViewLabel')) {
        $g.DrawString(('root@lan:~# nettool --saved "{0}"   [NOT CONNECTED - {1}]' -f $State.ViewLabel, $State.ViewNote), $script:Font['Small'], $script:Brush['Gw'], $hx, 3)
    } else {
        $g.DrawString(('root@lan:~# nettool --topology   [scan #{0}]' -f $State.ScanNo), $script:Font['Small'], $script:Brush['Sub'], $hx, 3)
    }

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

                $icon = [string]$n.Icon
                $titleW = $tw
                if ($icon -ne '') {
                    $iconC = 'Text'
                    if ($n.Dim -or -not $alive) { $iconC = 'Sub' }
                    Invoke-NtDrawDeviceIcon -Graphics $g -Kind $icon -X ([single]($r.Right - 25)) -Y ([single]($r.Y + 7)) -Size 17 -ColorName $iconC
                    $titleW = $tw - 24
                }
                $g.DrawString([string]$n.Title, $script:Font['Bold'], $titleBrush, (New-NtRectF $tx ($r.Y + 6) $titleW 18), $script:SfLeft)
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

# ============================================================================ app usage box (top right)

# What this tool itself uses: network traffic (socket traffic, which Windows counts as "other" I/O
# of the process; the speed-test web views are child processes and counted separately), CPU, RAM
# and open TCP connections. Sampled once a second from the GUI timer.
if (-not ('NtSelfStatsV4' -as [type])) {
    Add-NtType -Source @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;

public class NtSelfStatsV4 {
    [StructLayout(LayoutKind.Sequential)]
    struct IO_COUNTERS { public ulong ReadOps, WriteOps, OtherOps, ReadBytes, WriteBytes, OtherBytes; }
    [StructLayout(LayoutKind.Sequential)]
    struct PMC { public uint cb, PageFaultCount; public UIntPtr PeakWorkingSetSize, WorkingSetSize, QuotaPeakPagedPoolUsage, QuotaPagedPoolUsage, QuotaPeakNonPagedPoolUsage, QuotaNonPagedPoolUsage, PagefileUsage, PeakPagefileUsage; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct PE32 { public uint dwSize, cntUsage, th32ProcessID; public UIntPtr th32DefaultHeapID; public uint th32ModuleID, cntThreads, th32ParentProcessID; public int pcPriClassBase; public uint dwFlags; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string szExeFile; }

    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll")] static extern bool GetProcessIoCounters(IntPtr h, out IO_COUNTERS c);
    [DllImport("kernel32.dll")] static extern bool GetProcessTimes(IntPtr h, out long create, out long exit, out long kernel, out long user);
    [DllImport("kernel32.dll", EntryPoint = "K32GetProcessMemoryInfo")] static extern bool GetProcessMemoryInfo(IntPtr h, out PMC c, uint cb);
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr CreateToolhelp32Snapshot(uint flags, uint pid);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool Process32FirstW(IntPtr snap, ref PE32 e);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool Process32NextW(IntPtr snap, ref PE32 e);
    [DllImport("iphlpapi.dll")] static extern uint GetExtendedTcpTable(IntPtr table, ref int size, bool sort, int af, int cls, uint reserved);
    [DllImport("iphlpapi.dll")] static extern uint SetPerTcpConnectionEStats(IntPtr row, int type, IntPtr rw, uint rwVer, uint rwSize, uint offset);
    [DllImport("iphlpapi.dll")] static extern uint GetPerTcpConnectionEStats(IntPtr row, int type, IntPtr rw, uint rwVer, uint rwSize, IntPtr ros, uint rosVer, uint rosSize, IntPtr rod, uint rodVer, uint rodSize);
    [DllImport("iphlpapi.dll")] static extern uint SetPerTcp6ConnectionEStats(IntPtr row, int type, IntPtr rw, uint rwVer, uint rwSize, uint offset);
    [DllImport("iphlpapi.dll")] static extern uint GetPerTcp6ConnectionEStats(IntPtr row, int type, IntPtr rw, uint rwVer, uint rwSize, IntPtr ros, uint rosVer, uint rosSize, IntPtr rod, uint rodVer, uint rodSize);

    class Prev { public ulong Io; public long Cpu; }
    Dictionary<int, Prev> prev = new Dictionary<int, Prev>();
    class Conn { public ulong In, Out; public int Seen; }
    Dictionary<string, Conn> conns = new Dictionary<string, Conn>();
    bool denied = false;
    double tcpIn, tcpOut;
    List<int> kids = new List<int>();
    int self;
    int tick;
    DateTime last = DateTime.MinValue;
    bool first = true;

    public double Down;          // bytes/s received (this process + children)
    public double Up;            // bytes/s sent
    public bool Exact;           // true: TCP split measured per connection (needs administrator)
    public double NetSelf;       // bytes/s, this process (socket traffic is counted as "other" I/O)
    public double NetKids;       // bytes/s, child processes (web views of the speed tests)
    public double SessionBytes;  // since the tool started
    public double CpuPercent;
    public double RamMB;
    public int Children;
    public int TcpOpen;
    public string Error = "";

    public NtSelfStatsV4() { self = Process.GetCurrentProcess().Id; Current = this; }

    // Windows counts every device query of the process (network adapter lists, the TCP table, ...)
    // as "other" I/O too. Local queries are fenced with MuteBegin / MuteEnd and taken off again,
    // so only real traffic is left. Safe to call from any thread; nesting is counted.
    public static NtSelfStatsV4 Current;
    [ThreadStatic] static int depth;
    [ThreadStatic] static ulong startIo;
    static readonly object muteLock = new object();
    double muted;
    ulong SelfOther() {
        IO_COUNTERS c;
        if (GetProcessIoCounters(GetCurrentProcess(), out c)) return c.OtherBytes;
        return 0;
    }
    public static void MuteBegin() {
        NtSelfStatsV4 s = Current;
        if (s == null) return;
        if (depth++ == 0) startIo = s.SelfOther();
    }
    public static void MuteEnd() {
        NtSelfStatsV4 s = Current;
        if (s == null || depth <= 0) return;
        if (--depth == 0) {
            ulong now = s.SelfOther();
            if (now >= startIo) { lock (muteLock) { s.muted += (double)(now - startIo); } }
        }
    }

    void RefreshKids() {
        var parent = new Dictionary<int, int>();
        IntPtr snap = CreateToolhelp32Snapshot(2, 0);
        if (snap == IntPtr.Zero || snap == new IntPtr(-1)) return;
        try {
            PE32 e = new PE32(); e.dwSize = (uint)Marshal.SizeOf(typeof(PE32));
            if (Process32FirstW(snap, ref e)) {
                do { parent[(int)e.th32ProcessID] = (int)e.th32ParentProcessID; } while (Process32NextW(snap, ref e));
            }
        } finally { CloseHandle(snap); }
        var set = new HashSet<int>(); set.Add(self);
        bool grew = true;
        while (grew) {
            grew = false;
            foreach (var kv in parent) {
                if (!set.Contains(kv.Key) && set.Contains(kv.Value) && kv.Key != kv.Value && kv.Key != 0) { set.Add(kv.Key); grew = true; }
            }
        }
        set.Remove(self);
        kids = new List<int>(set);
    }

    bool Read(int pid, out ulong io, out long cpu, out double ws) {
        io = 0; cpu = 0; ws = 0;
        IntPtr h = OpenProcess(0x1000, false, pid);
        if (h == IntPtr.Zero) return false;
        try {
            IO_COUNTERS c;
            if (GetProcessIoCounters(h, out c)) io = c.OtherBytes;
            long cr, ex, k, u;
            if (GetProcessTimes(h, out cr, out ex, out k, out u)) cpu = k + u;
            PMC m;
            if (GetProcessMemoryInfo(h, out m, (uint)Marshal.SizeOf(typeof(PMC)))) ws = (double)m.WorkingSetSize.ToUInt64();
            return true;
        } finally { CloseHandle(h); }
    }

    // ESTABLISHED connections of these processes; with administrator rights also the bytes in / out
    // of each one (TCP extended statistics, switched on per connection).
    int CountTcp(HashSet<int> pids) {
        int n = 0;
        tcpIn = 0; tcpOut = 0;
        int[] afs = new int[] { 2, 23 };
        IntPtr rw = Marshal.AllocHGlobal(8);
        IntPtr rod = Marshal.AllocHGlobal(256);
        IntPtr row = Marshal.AllocHGlobal(64);
        try {
            Marshal.WriteByte(rw, 1);
            foreach (int af in afs) {
                int size = 0;
                GetExtendedTcpTable(IntPtr.Zero, ref size, false, af, 5, 0);
                if (size <= 0) continue;
                size += 4096;
                IntPtr buf = Marshal.AllocHGlobal(size);
                try {
                    if (GetExtendedTcpTable(buf, ref size, false, af, 5, 0) != 0) continue;
                    int count = Marshal.ReadInt32(buf);
                    int rowSize = (af == 2) ? 24 : 56;
                    int pidOff = (af == 2) ? 20 : 52;
                    int stateOff = (af == 2) ? 0 : 48;
                    for (int i = 0; i < count; i++) {
                        IntPtr r = new IntPtr(buf.ToInt64() + 4 + (long)i * rowSize);
                        int state = Marshal.ReadInt32(r, stateOff);
                        int pid = Marshal.ReadInt32(r, pidOff);
                        if (state != 5 || !pids.Contains(pid)) continue;
                        n++;
                        if (denied) continue;
                        // MIB_TCPROW (v4: the owner row without the pid) / MIB_TCP6ROW (state first, then the addresses)
                        string key;
                        uint rc;
                        if (af == 2) {
                            byte[] b = new byte[20]; Marshal.Copy(r, b, 0, 20); Marshal.Copy(b, 0, row, 20);
                            key = "4:" + BitConverter.ToString(b, 4);
                            rc = SetPerTcpConnectionEStats(row, 1, rw, 0, 1, 0);
                        } else {
                            // owner row: local addr 16, scope 4, port 4, remote addr 16, scope 4, port 4, state 4, pid 4
                            byte[] b = new byte[48]; Marshal.Copy(r, b, 0, 48);
                            byte[] t = new byte[52];
                            BitConverter.GetBytes(5).CopyTo(t, 0);
                            Array.Copy(b, 0, t, 4, 48);
                            Marshal.Copy(t, 0, row, 52);
                            key = "6:" + BitConverter.ToString(b);
                            rc = SetPerTcp6ConnectionEStats(row, 1, rw, 0, 1, 0);
                        }
                        if (rc == 5) { denied = true; continue; }
                        if (rc != 0) continue;
                        for (int z = 0; z < 128; z++) Marshal.WriteByte(rod, z, 0);
                        rc = (af == 2) ? GetPerTcpConnectionEStats(row, 1, IntPtr.Zero, 0, 0, IntPtr.Zero, 0, 0, rod, 0, 128)
                                       : GetPerTcp6ConnectionEStats(row, 1, IntPtr.Zero, 0, 0, IntPtr.Zero, 0, 0, rod, 0, 128);
                        if (rc != 0) continue;
                        ulong o = (ulong)Marshal.ReadInt64(rod, 0);
                        ulong inb = (ulong)Marshal.ReadInt64(rod, 16);
                        Conn c;
                        if (conns.TryGetValue(key, out c)) {
                            if (inb >= c.In) tcpIn += inb - c.In;
                            if (o >= c.Out) tcpOut += o - c.Out;
                            c.In = inb; c.Out = o; c.Seen = tick;
                        } else {
                            // collection starts when it is switched on: what comes after counts
                            conns[key] = new Conn { In = inb, Out = o, Seen = tick };
                            tcpIn += inb; tcpOut += o;
                        }
                    }
                } finally { Marshal.FreeHGlobal(buf); }
            }
        } finally { Marshal.FreeHGlobal(rw); Marshal.FreeHGlobal(rod); Marshal.FreeHGlobal(row); }
        if (conns.Count > 0) {
            var old = new List<string>();
            foreach (var kv in conns) if (kv.Value.Seen < tick - 3) old.Add(kv.Key);
            foreach (string k in old) conns.Remove(k);
        }
        return n;
    }

    // Process ids of this tool: itself and its child processes (web views).
    public int[] Pids() { var l = new List<int>(); l.Add(self); l.AddRange(kids); return l.ToArray(); }

    static string V4(int raw) { return new System.Net.IPAddress((long)(uint)raw).ToString(); }
    static int Port(int raw) { return ((raw & 0xFF) << 8) | ((raw >> 8) & 0xFF); }
    static string V6(IntPtr p, int off) { byte[] b = new byte[16]; Marshal.Copy(new IntPtr(p.ToInt64() + off), b, 0, 16); return new System.Net.IPAddress(b).ToString(); }
    [DllImport("iphlpapi.dll")] static extern uint GetExtendedUdpTable(IntPtr table, ref int size, bool sort, int af, int cls, uint reserved);

    // Every socket of the tool's processes: proto, local addr, local port, remote addr, remote port,
    // state, pid, bytes in, bytes out ("" when not measured; needs administrator rights).
    public List<string[]> Sockets() {
        var rows = new List<string[]>();
        MuteBegin();
        try {
            var pids = new HashSet<int>(Pids());
            string[] st = { "", "CLOSED", "LISTEN", "SYN_SENT", "SYN_RCVD", "ESTABLISHED", "FIN_WAIT1", "FIN_WAIT2", "CLOSE_WAIT", "CLOSING", "LAST_ACK", "TIME_WAIT", "DELETE_TCB" };
            int[] afs = { 2, 23 };
            foreach (int af in afs) {
                // TCP (all states)
                int size = 0;
                GetExtendedTcpTable(IntPtr.Zero, ref size, false, af, 5, 0);
                if (size > 0) {
                    size += 4096;
                    IntPtr buf = Marshal.AllocHGlobal(size);
                    try {
                        if (GetExtendedTcpTable(buf, ref size, false, af, 5, 0) == 0) {
                            int count = Marshal.ReadInt32(buf);
                            int rs = (af == 2) ? 24 : 56;
                            for (int i = 0; i < count; i++) {
                                IntPtr r = new IntPtr(buf.ToInt64() + 4 + (long)i * rs);
                                int pid = Marshal.ReadInt32(r, (af == 2) ? 20 : 52);
                                if (!pids.Contains(pid)) continue;
                                int state = Marshal.ReadInt32(r, (af == 2) ? 0 : 48);
                                string la, ra, key; int lp, rp;
                                if (af == 2) {
                                    la = V4(Marshal.ReadInt32(r, 4)); lp = Port(Marshal.ReadInt32(r, 8));
                                    ra = V4(Marshal.ReadInt32(r, 12)); rp = Port(Marshal.ReadInt32(r, 16));
                                    byte[] b = new byte[20]; Marshal.Copy(r, b, 0, 20); key = "4:" + BitConverter.ToString(b, 4);
                                } else {
                                    la = V6(r, 0); lp = Port(Marshal.ReadInt32(r, 20));
                                    ra = V6(r, 24); rp = Port(Marshal.ReadInt32(r, 44));
                                    byte[] b = new byte[48]; Marshal.Copy(r, b, 0, 48); key = "6:" + BitConverter.ToString(b);
                                }
                                string inb = "", outb = "";
                                Conn c;
                                if (conns.TryGetValue(key, out c)) { inb = c.In.ToString(); outb = c.Out.ToString(); }
                                rows.Add(new string[] { af == 2 ? "TCP" : "TCPv6", la, lp.ToString(), ra, rp.ToString(), (state > 0 && state < st.Length) ? st[state] : state.ToString(), pid.ToString(), inb, outb });
                            }
                        }
                    } finally { Marshal.FreeHGlobal(buf); }
                }
                // UDP (bound endpoints; UDP has no connections)
                size = 0;
                GetExtendedUdpTable(IntPtr.Zero, ref size, false, af, 1, 0);
                if (size > 0) {
                    size += 4096;
                    IntPtr buf = Marshal.AllocHGlobal(size);
                    try {
                        if (GetExtendedUdpTable(buf, ref size, false, af, 1, 0) == 0) {
                            int count = Marshal.ReadInt32(buf);
                            int rs = (af == 2) ? 12 : 28;
                            for (int i = 0; i < count; i++) {
                                IntPtr r = new IntPtr(buf.ToInt64() + 4 + (long)i * rs);
                                int pid = Marshal.ReadInt32(r, (af == 2) ? 8 : 24);
                                if (!pids.Contains(pid)) continue;
                                string la = (af == 2) ? V4(Marshal.ReadInt32(r, 0)) : V6(r, 0);
                                int lp = Port(Marshal.ReadInt32(r, (af == 2) ? 4 : 20));
                                rows.Add(new string[] { af == 2 ? "UDP" : "UDPv6", la, lp.ToString(), "", "", "BOUND", pid.ToString(), "", "" });
                            }
                        }
                    } finally { Marshal.FreeHGlobal(buf); }
                }
            }
        } finally { MuteEnd(); }
        return rows;
    }

    public bool Admin { get { return !denied; } }

    // pcDown / pcUp: the PC's adapter traffic now, used to split the tool's traffic when the exact
    // per-connection numbers are not available (no administrator rights).
    public void Sample() { Sample(0, 0); }
    public void Sample(double pcDown, double pcUp) {
        try {
            DateTime now = DateTime.UtcNow;
            if (tick % 5 == 0) { MuteBegin(); try { RefreshKids(); } finally { MuteEnd(); } }
            tick++;
            double dt = (last == DateTime.MinValue) ? 1.0 : Math.Max(0.05, (now - last).TotalSeconds);
            last = now;
            var all = new List<int>(); all.Add(self); all.AddRange(kids);
            var seen = new Dictionary<int, Prev>();
            double dSelf = 0, dKids = 0, ram = 0; long dCpu = 0; int alive = 0;
            foreach (int pid in all) {
                ulong io; long cpu; double ws;
                if (!Read(pid, out io, out cpu, out ws)) continue;
                if (pid != self) alive++;
                ram += ws;
                Prev p;
                if (prev.TryGetValue(pid, out p)) {
                    double d = (io >= p.Io) ? (double)(io - p.Io) : 0;
                    if (pid == self) dSelf += d; else dKids += d;
                    if (cpu >= p.Cpu) dCpu += cpu - p.Cpu;
                } else if (!first && pid != self) {
                    dKids += (double)io;             // a new child: what it did since it started
                }
                seen[pid] = new Prev { Io = io, Cpu = cpu };
            }
            prev = seen;
            lock (muteLock) { dSelf = Math.Max(0, dSelf - muted); muted = 0; }
            if (first) { first = false; dSelf = 0; dKids = 0; dCpu = 0; }
            NetSelf = dSelf / dt;
            NetKids = dKids / dt;
            SessionBytes += dSelf + dKids;
            CpuPercent = (dCpu / 1e7) / dt / Environment.ProcessorCount * 100.0;
            RamMB = ram / 1048576.0;
            Children = alive;
            var set = new HashSet<int>(all);
            MuteBegin();
            try { TcpOpen = CountTcp(set); } finally { MuteEnd(); }
            double total = (dSelf + dKids) / dt;
            if (!denied) {
                // exact TCP; the rest (pings, DNS, discovery) goes both ways about equally
                Exact = true;
                double tIn = tcpIn / dt, tOut = tcpOut / dt;
                double rest = Math.Max(0, total - tIn - tOut);
                Down = tIn + rest / 2; Up = tOut + rest / 2;
            } else {
                Exact = false;
                double share = 0.5;
                if (pcDown + pcUp > 2048) share = pcDown / (pcDown + pcUp);
                Down = total * share; Up = total - Down;
            }
            Error = "";
        } catch (Exception ex) { Error = ex.Message; }
    }
}
'@
}

$script:AppUse = $null
$script:AppUseFonts = $null
$script:AppUsePaused = $false
$script:AppUseToggle = $null
$script:AppUseBtn = New-Object System.Drawing.Rectangle(158, 8, 22, 18)    # pause / resume button, design coordinates

function Set-NtAppUsageToggle {
    param([scriptblock]$Action, [bool]$Paused = $false)
    if ($null -ne $Action) { $script:AppUseToggle = $Action }
    $script:AppUsePaused = $Paused
}

function Update-NtAppUsage {
    [CmdletBinding()]
    param([double]$PcDown = 0, [double]$PcUp = 0)
    if ($null -eq $script:AppUse) { $script:AppUse = @{ S = (New-Object NtSelfStatsV4); Down = (New-Object System.Collections.ArrayList); Up = (New-Object System.Collections.ArrayList) } }
    $u = $script:AppUse
    $u.S.Sample($PcDown, $PcUp)
    [void]$u.Down.Add([double]$u.S.Down)
    [void]$u.Up.Add([double]$u.S.Up)
    while ($u.Down.Count -gt 60) { $u.Down.RemoveAt(0) }
    while ($u.Up.Count -gt 60) { $u.Up.RemoveAt(0) }
    $u
}

# The tool's own sockets (see NtSelfStatsV4.Sockets): a list of string arrays.
function Get-NtAppSockets {
    [CmdletBinding()]
    param()
    if ($null -eq $script:AppUse) { [void](Update-NtAppUsage) }
    $script:AppUse.S.Sockets()
}

function Get-NtAppIsAdminStats { try { [bool]$script:AppUse.S.Admin -and [bool]$script:AppUse.S.Exact } catch { $false } }

# Fence for local device queries (adapter lists, statistics) so they are not counted as traffic.
function Enter-NtLocalIo { try { [NtSelfStatsV4]::MuteBegin() } catch { } }
function Exit-NtLocalIo { try { [NtSelfStatsV4]::MuteEnd() } catch { } }

function Format-NtUseBytes {
    param([double]$B)
    if ($B -ge 1GB) { return ('{0:N2} GB' -f ($B / 1GB)) }
    if ($B -ge 1MB) { return ('{0:N1} MB' -f ($B / 1MB)) }
    if ($B -ge 1KB) { return ('{0:N0} KB' -f ($B / 1KB)) }
    ('{0:N0} B' -f $B)
}

function Format-NtUseRate {
    param([double]$Bps)
    if ($Bps -ge 1MB) { return ('{0:N1} MB/s' -f ($Bps / 1MB)) }
    if ($Bps -ge 1KB) { return ('{0:N1} KB/s' -f ($Bps / 1KB)) }
    ('{0:N0} B/s' -f $Bps)
}

# Draws the box at its design size 190 x 158 (the caller scales).
function Invoke-NtDrawAppUsage {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Drawing.Graphics]$Graphics, [int]$Width = 190, [int]$Height = 158, [bool]$BtnHover = $false)
    $g = $Graphics
    $g.Clear((Get-NtColor 'Back'))
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
    $pen = New-Object System.Drawing.Pen((Get-NtColor 'Line'), 1)
    $penT = New-Object System.Drawing.Pen((Get-NtColor 'Text'), 1)
    $bT = New-Object System.Drawing.SolidBrush((Get-NtColor 'Text'))
    $bS = New-Object System.Drawing.SolidBrush((Get-NtColor 'Sub'))
    $bN = New-Object System.Drawing.SolidBrush((Get-NtColor 'Node'))
    $bUp = New-Object System.Drawing.SolidBrush((Get-NtColor 'Gw'))
    $bBad = New-Object System.Drawing.SolidBrush((Get-NtColor 'Bad'))
    if ($null -eq $script:AppUseFonts -or [string]$script:AppUseFonts.Name -ne [string](Get-NtFontName)) { $script:AppUseFonts = @{ Name = [string](Get-NtFontName); F = (New-NtThemeFont 8.5); B = (New-NtThemeFont 8 $true) } }
    $f = $script:AppUseFonts.F
    $fb = $script:AppUseFonts.B
    try {
        $g.FillRectangle($bN, 4, 6, ($Width - 10), ($Height - 14))
        $g.DrawRectangle($pen, 4, 6, ($Width - 10), ($Height - 14))
        $paused = [bool]$script:AppUsePaused
        $g.DrawString('APP USAGE', $fb, $bT, 10, 10)
        if ($paused) { $g.DrawString('PAUSED', $fb, $bBad, 92, 10) }
        # pause / resume button
        $r = $script:AppUseBtn
        if ($BtnHover) { $g.FillRectangle($bS, $r) }
        $g.DrawRectangle($penT, $r)
        $fg = $bT; if ($BtnHover) { $fg = $bN }
        $cx = $r.X + $r.Width / 2.0; $cy = $r.Y + $r.Height / 2.0
        if ($paused) {
            $pts = [System.Drawing.PointF[]]@((New-Object System.Drawing.PointF(($cx - 4), ($cy - 5))), (New-Object System.Drawing.PointF(($cx - 4), ($cy + 5))), (New-Object System.Drawing.PointF(($cx + 5), $cy)))
            $g.FillPolygon($fg, $pts)
        } else {
            $g.FillRectangle($fg, [single]($cx - 5), [single]($cy - 5), [single]3.5, [single]10)
            $g.FillRectangle($fg, [single]($cx + 1.5), [single]($cy - 5), [single]3.5, [single]10)
        }
        $u = $script:AppUse
        if ($null -eq $u) { $g.DrawString('measuring...', $f, $bS, 10, 30); return }
        $st = $u.S
        if ([string]$st.Error -ne '') { $g.DrawString(('n/a: ' + $st.Error), $f, $bS, ([System.Drawing.RectangleF]::new(10, 30, ($Width - 20), 60))); return }
        $est = $(if ([bool]$st.Exact) { '' } else { ' ~' })
        $g.DrawString('DOWN', $f, $bS, 10, 27)
        $g.DrawString((Format-NtUseRate ([double]$st.Down)) + $est, $f, $bT, 52, 27)
        $mx = 1024.0; foreach ($v in $u.Down) { if ([double]$v -gt $mx) { $mx = [double]$v } }
        Invoke-NtDrawSpark -Graphics $g -X 10 -Y 42 -W ($Width - 22) -H 16 -Data $u.Down -ColorName 'Ok' -Max ($mx * 1.15)
        $g.DrawString('UP', $f, $bS, 10, 60)
        $g.DrawString((Format-NtUseRate ([double]$st.Up)) + $est, $f, $bUp, 52, 60)
        $mx = 1024.0; foreach ($v in $u.Up) { if ([double]$v -gt $mx) { $mx = [double]$v } }
        Invoke-NtDrawSpark -Graphics $g -X 10 -Y 75 -W ($Width - 22) -H 16 -Data $u.Up -ColorName 'Gw' -Max ($mx * 1.15)
        $g.DrawString('SUM', $f, $bS, 10, 94); $g.DrawString((Format-NtUseBytes ([double]$st.SessionBytes)) + ' this session', $f, $bT, 52, 94)
        $g.DrawString('CPU', $f, $bS, 10, 108); $g.DrawString(('{0:N1} %' -f [double]$st.CpuPercent), $f, $bT, 52, 108)
        $g.DrawString('RAM', $f, $bS, 108, 108); $g.DrawString(('{0:N0} MB' -f [double]$st.RamMB), $f, $bT, 136, 108)
        $tcp = ('{0} open' -f [int]$st.TcpOpen)
        if ([int]$st.Children -gt 0 -and [double]$st.NetKids -ge 1KB) { $tcp += ('  web ' + (Format-NtUseRate ([double]$st.NetKids))) }
        $g.DrawString('TCP', $f, $bS, 10, 122); $g.DrawString($tcp, $f, $bT, 52, 122)
    } finally { $pen.Dispose(); $penT.Dispose(); $bT.Dispose(); $bS.Dispose(); $bN.Dispose(); $bUp.Dispose(); $bBad.Dispose() }
}

function New-NtAppUsagePanel {
    [CmdletBinding()]
    param()
    $p = New-Object System.Windows.Forms.Panel
    $p.Size = New-Object System.Drawing.Size(190, 158)
    $p.BackColor = Get-NtColor 'Back'
    $p.Tag = @{ Hover = $false }
    $p.GetType().GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance,NonPublic').SetValue($p, $true, $null)
    $p.Add_Paint({
        param($sender, $e)
        try {
            $sc = [double]$sender.Width / 190.0
            $e.Graphics.ScaleTransform([single]$sc, [single]$sc)
            Invoke-NtDrawAppUsage -Graphics $e.Graphics -Width 190 -Height ([int]($sender.Height / $sc)) -BtnHover ([bool]$sender.Tag.Hover)
        } catch { }
    })
    $p.Add_MouseMove({
        param($sender, $e)
        try {
            $sc = [double]$sender.Width / 190.0
            $on = (Get-NtAppUsageBtn).Contains([int]($e.X / $sc), [int]($e.Y / $sc))
            if ($on -ne [bool]$sender.Tag.Hover) {
                $sender.Tag.Hover = $on
                $sender.Cursor = $(if ($on) { [System.Windows.Forms.Cursors]::Hand } else { [System.Windows.Forms.Cursors]::Default })
                $sender.Invalidate()
            }
        } catch { }
    })
    $p.Add_MouseLeave({ param($sender, $e) try { if ([bool]$sender.Tag.Hover) { $sender.Tag.Hover = $false; $sender.Cursor = [System.Windows.Forms.Cursors]::Default; $sender.Invalidate() } } catch { } })
    $p.Add_MouseClick({
        param($sender, $e)
        try {
            if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
            $sc = [double]$sender.Width / 190.0
            if ((Get-NtAppUsageBtn).Contains([int]($e.X / $sc), [int]($e.Y / $sc))) { Invoke-NtAppUsageToggle; $sender.Invalidate() }
        } catch { }
    })
    $p
}

function Get-NtAppUsageBtn { $script:AppUseBtn }
function Invoke-NtAppUsageToggle { if ($null -ne $script:AppUseToggle) { & $script:AppUseToggle } }

Export-ModuleMember -Function Update-NtRenderPalette, Get-NtAppSockets, Get-NtAppIsAdminStats, Enter-NtLocalIo, Exit-NtLocalIo, Set-NtAppUsageToggle, Get-NtAppUsageBtn, Invoke-NtAppUsageToggle, Format-NtUseRate, Update-NtAppUsage, Format-NtUseBytes, Invoke-NtDrawAppUsage, New-NtAppUsagePanel, Invoke-NtDrawDeviceIcon, Get-NtLinkSummary, Invoke-NtDrawLinkBanner, Get-NtColor, New-NtRoundPath, Invoke-NtDrawTopology, Invoke-NtDrawSpark,
    Invoke-NtDrawRttBlock, Invoke-NtDrawStats
