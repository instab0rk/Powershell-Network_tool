# NetTool.Assistant
# AIKO.EXE: an anime assistant in a fixed box (top right). Pure decoration. The character is drawn
# with anti-aliased vector shapes into an off-screen bitmap, then run through a CRT filter
# (glow, ordered dithering, green phosphor, scanlines, a rolling jitter band) so she looks like
# she lives inside an 80s monitor. She blinks, bobs, changes expression and talks with a
# typewriter speech bubble that reacts to what the tool is doing. ASCII only.

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Render.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Theme.psm1') -DisableNameChecking

$script:CrtSource = @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

public static class NtCrtV2
{
    static readonly int[] Bayer = { 0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5 };

    static void Blur(float[] src, float[] dst, int w, int h, int r, bool horizontal)
    {
        int len = 2 * r + 1;
        for (int y = 0; y < h; y++)
        {
            for (int x = 0; x < w; x++)
            {
                float sum = 0f;
                for (int k = -r; k <= r; k++)
                {
                    int sx = x; int sy = y;
                    if (horizontal) { sx = x + k; if (sx < 0) sx = 0; if (sx >= w) sx = w - 1; }
                    else { sy = y + k; if (sy < 0) sy = 0; if (sy >= h) sy = h - 1; }
                    sum += src[sy * w + sx];
                }
                dst[y * w + x] = sum / len;
            }
        }
    }

    // src: gray picture (any colour channel is used as brightness). dst: same size, 32bpp.
    public static void Process(Bitmap src, Bitmap dst, int frame, int levels, float tr, float tg, float tb)
    {
        int w = src.Width; int h = src.Height;
        Rectangle rect = new Rectangle(0, 0, w, h);
        BitmapData sd = src.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        int n = sd.Stride * h;
        byte[] sb = new byte[n];
        Marshal.Copy(sd.Scan0, sb, 0, n);
        int sstride = sd.Stride;
        src.UnlockBits(sd);

        float[] lum = new float[w * h];
        for (int y = 0; y < h; y++)
            for (int x = 0; x < w; x++)
                lum[y * w + x] = sb[y * sstride + x * 4 + 1] / 255f;

        float[] tmp = new float[w * h];
        float[] glow = new float[w * h];
        Blur(lum, tmp, w, h, 3, true);
        Blur(tmp, glow, w, h, 3, false);

        BitmapData dd = dst.LockBits(rect, ImageLockMode.WriteOnly, PixelFormat.Format32bppArgb);
        byte[] db = new byte[dd.Stride * h];
        float flick = 1f + 0.035f * (float)Math.Sin(frame * 1.3);
        int band = (frame * 7) % (h + 60) - 30;
        for (int y = 0; y < h; y++)
        {
            int shift = 0;
            if (y >= band && y < band + 3) shift = ((frame & 1) == 0) ? 1 : -1;
            float rowGain = 1f;
            if (y >= band && y < band + 14) rowGain = 1.12f;
            float scan = (y % 3 == 2) ? 0.78f : 1f;
            for (int x = 0; x < w; x++)
            {
                int sx = x + shift; if (sx < 0) sx = 0; if (sx >= w) sx = w - 1;
                float l = lum[y * w + sx] + 0.45f * glow[y * w + sx];
                if (l > 1f) l = 1f;
                float q = (float)Math.Floor(l * levels + Bayer[(y & 3) * 4 + (x & 3)] / 16f) / levels;
                if (q > 1f) q = 1f;
                q = q * scan * flick * rowGain;
                if (q > 1f) q = 1f;
                int i = y * dd.Stride + x * 4;
                // phosphor colour = the theme's text colour (tr/tg/tb 0..1), plus a faint glow floor
                float vr = q * tr * 255f + 6f * tr; if (vr > 255f) vr = 255f;
                float vg = q * tg * 255f + 6f * tg; if (vg > 255f) vg = 255f;
                float vb = q * tb * 255f + 6f * tb; if (vb > 255f) vb = 255f;
                db[i] = (byte)vb;
                db[i + 1] = (byte)vg;
                db[i + 2] = (byte)vr;
                db[i + 3] = 255;
            }
        }
        Marshal.Copy(db, 0, dd.Scan0, db.Length);
        dst.UnlockBits(dd);
    }
}
'@

function Initialize-NtCrt {
    [CmdletBinding()]
    param()
    if ('NtCrtV2' -as [type]) { return $true }
    try {
        Add-NtType -Source $script:CrtSource -References @('System.Drawing')
        return $true
    } catch {
        Write-NtLog -Level Error -Message ('Could not compile the CRT filter: {0}' -f $_.Exception.Message)
        return $false
    }
}

$script:CharW = 150
$script:CharH = 136

$script:Quips = @{
    Hello = @(
        'Hi {HOST}! I am AIKO, your totally unnecessary assistant. I do nothing, but beautifully.'
    )
    Idle = @(
        'Jacking in... just kidding. I live here.',
        '{HOST}, your network is my network now. Relax, I only look.',
        'Your firewall is cute. I could still pick it with a hairpin.',
        'Chrome is not a color. It is a lifestyle.',
        'Stay frosty, choom. The packets are watching.',
        'Your LAN looks fine today. Unlike your cable management.',
        'Fun fact: 90% of network problems are DNS. The other 10% are also DNS.',
        'I would hack the Pentagon for you, but I am just a ping tool. >_<',
        'Have you tried turning the router off and on? I will wait.',
        'Your smart fridge has a hostname. Your fridge has more friends than you.',
        'Reminder: password123 is not a personality.',
        'Ping is life. Packet loss is pain.',
        'Sudo make me a sandwich~',
        'Drink some water, hacker! Hydration improves throughput.',
        'I am not judging your subnet mask. (I am totally judging your subnet mask.)',
        'If the Wi-Fi is slow, it is the microwave. It is always the microwave.',
        'Every device on this network is a suspect. Even the printer. ESPECIALLY the printer.',
        'Beep boop. That is how I say I like you.',
        'My favorite port is 443. It is so secure and reliable. Unlike some people.',
        'Pro tip: blame DNS first, apologize later.',
        'Did you know? The cloud is just a computer you do not own. Spooky!'
    )
    # idle lines when the network is shaky (warnings, lag spikes) or down
    IdleWorried = @(
        'Something feels laggy today. I am watching the pings very closely.',
        'Little hiccups on the line... the spike hunter in Tools is taking notes.',
        'Not panicking. Just... monitoring with intensity.',
        'The packets are a bit grumpy today. Same, packets. Same.',
        'If a game stutters now, it was not your aim. Probably.'
    )
    IdleDown = @(
        'Still offline... I am refreshing in my head. Over and over.',
        'No internet. I have started talking to the router. It is not a great listener.',
        'Outage in progress. The Events tab is writing it all down for your ISP complaint.',
        'Is the router blinking? Tell it I said "please".'
    )
    IdleHappy = @(
        'Pings are smooth as butter today. I love it here.',
        'Zero loss, low jitter. This is the good life.',
        'Everything is green. Well, amber. You know what I mean.'
    )
    Scan = @(
        'Sweeping the subnet! Everybody act natural!',
        'Knock knock. Who is there? ARP. ARP who? ARP-solutely everybody.',
        'Scanning... please do not sneeze on the switch.',
        'Rounding up the devices. Yes, even the suspicious smart bulb.'
    )
    Test = @(
        'Speed test! Nobody touch Netflix for a minute!',
        'Packets, run faster! Do your best! Ganbatte!',
        'Measuring jitter... please do not wiggle the cable.',
        'Let us find out whether your ISP has been lying~'
    )
    TestDone = @(
        'All done! Screenshot it and send it to your ISP with a sad face.',
        'Test finished! If it is bad, blame the neighbours.'
    )
    NewDev = @(
        'Ooh, a new device joined! Do you know them? Are they cute?',
        'Intruder alert! ...or a lightbulb. Probably a lightbulb.',
        'New friend detected! Please feed it an IP address.'
    )
    GoneDev = @(
        'Someone left the network. Goodbye, little packet.',
        'A device went offline. Press F to pay respects.'
    )
    NoData = @(
        'Booting up... warming the antennas.'
    )
    Tab = @{
        'Topology'          = @('Back to the map! Ooh, so many little dots.', 'The topology! I drew all the lines myself. (I did not.)')
        'LAN details'       = @('Ports, vendors, UPnP... nerd stuff. My favorite!', 'Ooh, the details tab. Let us find out what your devices are hiding.')
        'Speed + loss test' = @('Time to see if the internet is really "up to" that speed.', 'Speed and jitter! Press start and think fast thoughts.')
        'Security'          = @('Security audit time. I promise not to judge your router. Much.', 'Let us find the weak spots before someone else does.')
        'Browser'           = @('A whole browser in here! Edge is doing the heavy lifting.', 'Surfing inside the network tool. Very meta.')
        'Terminal'          = @('PowerShell time. Type carefully!', 'The terminal! Now we are real hackers. The good kind.')
        'Log'               = @('The log! Where all the secrets are kept.', 'Reading logs is basically gossip for engineers.')
    }
    TabAny = @('A new tab! Exciting!', 'Tab swap! I did not even blink. (I did.)')
}


# ---------------------------------------------------------------------------- the character

# The character is data: aiko.json (next to this module) holds grouped vector primitives (closed curves, polygons,
# ellipses, strokes) in grey levels, some with gradients. Get-NtCharLayers picks the groups for the
# current expression; Invoke-NtDrawCharLayers draws them anti-aliased.
$script:CharData = $null
$script:LayerCache = @{}
try {
    $jsonPath = Join-Path $PSScriptRoot 'aiko.json'
    $script:CharData = (Get-Content -Raw -LiteralPath $jsonPath) | ConvertFrom-Json
} catch {
    Write-NtLog -Level Error -Message ('Could not load aiko.json: {0}' -f $_.Exception.Message)
}

# Mood: normal | happy | dizzy | star. Mouth: smile | open | happy.
function Get-NtCharLayers {
    [CmdletBinding()]
    param([string]$Mood = 'normal', [string]$Mouth = 'smile', [bool]$Blink = $false)
    if ($null -eq $script:CharData) { return @() }
    $eye = 'open'
    if ($Blink) { $eye = 'blink' }
    elseif ($Mood -eq 'happy') { $eye = 'happy' }
    elseif ($Mood -eq 'dizzy') { $eye = 'dizzy' }
    elseif ($Mood -eq 'star') { $eye = 'star' }
    $key = '{0}|{1}' -f $eye, $Mouth
    if ($script:LayerCache.ContainsKey($key)) { return , $script:LayerCache[$key] }
    $out = New-Object System.Collections.ArrayList
    foreach ($name in @($script:CharData.order)) {
        $n = ([string]$name).Replace('{E}', $eye).Replace('{M}', $Mouth)
        $grp = $script:CharData.groups.PSObject.Properties[$n]
        if ($null -ne $grp) { foreach ($pr in @($grp.Value)) { [void]$out.Add($pr) } }
    }
    $arr = $out.ToArray()
    $script:LayerCache[$key] = $arr
    , $arr
}

# Falling code behind the character (netrunner flavour).
$script:RainFont = $null
function Invoke-NtDrawRain {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Drawing.Graphics]$G, [int]$Frame)
    if ($null -eq $script:RainFont) { $script:RainFont = New-NtThemeFont 6.5 }
    $G.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::SingleBitPerPixelGridFit
    $glyphs = '0123456789ABCDEF'
    foreach ($col in 0..9) {
        $x = 2 + $col * 15
        $speed = 1 + ($col % 3)
        $head = (($Frame * $speed + $col * 37) % 170) - 20
        foreach ($row in 0..8) {
            $y = $head - $row * 9
            if ($y -lt -8 -or $y -gt 136) { continue }
            $level = [int](150 - $row * 16)
            if ($level -lt 24) { continue }
            $ch = $glyphs[(($col * 131 + $row * 31 + [int]($Frame / 2) * 17) % 16)]
            $G.DrawString([string]$ch, $script:RainFont, (Get-NtGrayBrush $level), [single]$x, [single]$y)
        }
    }
}

$script:GrayBrush = @{}
$script:GrayPen = @{}

function Get-NtGrayBrush {
    param([int]$G)
    if (-not $script:GrayBrush.ContainsKey($G)) { $script:GrayBrush[$G] = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb($G, $G, $G)) }
    $script:GrayBrush[$G]
}

function Get-NtGrayPen {
    param([int]$G, [double]$W)
    $key = '{0}_{1}' -f $G, $W
    if (-not $script:GrayPen.ContainsKey($key)) {
        $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb($G, $G, $G), [single]$W)
        $pen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
        $pen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
        $pen.LineJoin = [System.Drawing.Drawing2D.LineJoin]::Round
        $script:GrayPen[$key] = $pen
    }
    $script:GrayPen[$key]
}

function ConvertTo-NtPointF {
    param([double[]]$P, [double]$Dy)
    $n = [int]($P.Count / 2)
    $pts = New-Object 'System.Drawing.PointF[]' $n
    for ($i = 0; $i -lt $n; $i++) { $pts[$i] = [System.Drawing.PointF]::new([single]$P[2 * $i], [single]($P[2 * $i + 1] + $Dy)) }
    , $pts
}

function Invoke-NtDrawCharLayers {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Drawing.Graphics]$G, [AllowNull()][AllowEmptyCollection()]$Layers, [double]$Dy = 0, [double]$Sway = 0, [int]$Glow = 255)
    foreach ($pr in $Layers) {
        $p = [double[]]$pr.p
        if ($null -ne $pr.sw -and $Sway -ne 0) {
            $q = New-Object 'double[]' $p.Count
            for ($i = 0; $i -lt $p.Count; $i++) {
                if (($i % 2) -eq 0) { $q[$i] = $p[$i] + $Sway * [double]$pr.sw } else { $q[$i] = $p[$i] }
            }
            $p = $q
        }
        $kind = [string]$pr.k
        $fill = [int]$pr.f
        if ($null -ne $pr.pulse) { $fill = $Glow }
        $stroke = [int]$pr.s
        $width = [double]$pr.w
        $hasFill = ($fill -ge 0)
        $hasStroke = ($stroke -ge 0 -and $width -gt 0)

        $brush = $null
        $ownBrush = $false
        if ($hasFill) {
            if ($null -ne $pr.g2) {
                # gradient: bounds of the shape
                if ($kind -eq 'ell' -or $kind -eq 'rect') {
                    $x0 = $p[0]; $y0 = $p[1] + $Dy; $x1 = $p[0] + $p[2]; $y1 = $p[1] + $p[3] + $Dy
                } else {
                    $x0 = [double]::MaxValue; $y0 = [double]::MaxValue; $x1 = [double]::MinValue; $y1 = [double]::MinValue
                    for ($i = 0; $i -lt $p.Count; $i += 2) {
                        if ($p[$i] -lt $x0) { $x0 = $p[$i] }
                        if ($p[$i] -gt $x1) { $x1 = $p[$i] }
                        if (($p[$i + 1] + $Dy) -lt $y0) { $y0 = $p[$i + 1] + $Dy }
                        if (($p[$i + 1] + $Dy) -gt $y1) { $y1 = $p[$i + 1] + $Dy }
                    }
                }
                $rf = [System.Drawing.RectangleF]::new([single]$x0, [single]$y0, [single]([Math]::Max(1.0, $x1 - $x0)), [single]([Math]::Max(1.0, $y1 - $y0)))
                $mode = [System.Drawing.Drawing2D.LinearGradientMode]::Vertical
                if ([string]$pr.gd -eq 'h') { $mode = [System.Drawing.Drawing2D.LinearGradientMode]::Horizontal }
                elseif ([string]$pr.gd -eq 'd') { $mode = [System.Drawing.Drawing2D.LinearGradientMode]::ForwardDiagonal }
                $g1 = [int]$fill; $g2 = [int]$pr.g2
                $brush = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rf, [System.Drawing.Color]::FromArgb($g1, $g1, $g1), [System.Drawing.Color]::FromArgb($g2, $g2, $g2), $mode)
                $ownBrush = $true
            } else {
                $brush = Get-NtGrayBrush $fill
            }
        }
        try {
            switch ($kind) {
                'cur' {
                    $pts = ConvertTo-NtPointF $p $Dy
                    if ($hasFill) { $G.FillClosedCurve($brush, $pts, [System.Drawing.Drawing2D.FillMode]::Alternate, [single]0.5) }
                    if ($hasStroke) { $G.DrawClosedCurve((Get-NtGrayPen $stroke $width), $pts, [single]0.5, [System.Drawing.Drawing2D.FillMode]::Alternate) }
                }
                'poly' {
                    $pts = ConvertTo-NtPointF $p $Dy
                    if ($hasFill) { $G.FillPolygon($brush, $pts) }
                    if ($hasStroke) { $G.DrawPolygon((Get-NtGrayPen $stroke $width), $pts) }
                }
                'rect' {
                    if ($hasFill) { $G.FillRectangle($brush, [single]$p[0], [single]($p[1] + $Dy), [single]$p[2], [single]$p[3]) }
                }
                'ell' {
                    if ($hasFill) { $G.FillEllipse($brush, [single]$p[0], [single]($p[1] + $Dy), [single]$p[2], [single]$p[3]) }
                    if ($hasStroke) { $G.DrawEllipse((Get-NtGrayPen $stroke $width), [single]$p[0], [single]($p[1] + $Dy), [single]$p[2], [single]$p[3]) }
                }
                'arc' {
                    if ($stroke -ge 0) { $G.DrawCurve((Get-NtGrayPen $stroke $width), (ConvertTo-NtPointF $p $Dy), [single]0.5) }
                }
                'pline' {
                    if ($stroke -ge 0) { $G.DrawLines((Get-NtGrayPen $stroke $width), (ConvertTo-NtPointF $p $Dy)) }
                }
                'line' {
                    if ($stroke -ge 0) { $G.DrawLine((Get-NtGrayPen $stroke $width), [single]$p[0], [single]($p[1] + $Dy), [single]$p[2], [single]($p[3] + $Dy)) }
                }
            }
        } finally {
            if ($ownBrush -and $null -ne $brush) { $brush.Dispose() }
        }
    }
}

function New-NtAssistantState {
    [CmdletBinding()]
    param()
    @{
        Panel      = $null
        Gray       = $null          # off-screen drawing
        Frame      = $null          # after the CRT filter
        Crt        = $false
        Say        = ''
        Shown      = 0
        ScrollY    = 0.0
        ScrollFor  = ''
        Mood       = 'normal'      # normal | happy | dizzy | star
        NextQuip   = [long]6000
        QuietUntil = [long]0
        WaveUntil  = [long]0
        LastTab    = ''
        LastScanNo = 0
        LastScan   = $false
        LastTest   = $false
        LastSay    = ''
        LastSig    = ''
        LastScanSay = [long]-999999
        LastAlertT = (Get-Date)       # react only to alerts raised after start-up
        Eye        = 'o'
        Mouth      = 'smile'
        Blink      = $false
        FrameNo    = 0
        Painted    = $false
        Error      = ''
    }
}

function Select-NtQuip {
    [CmdletBinding()]
    param([string[]]$Pool, [string]$Avoid = '')
    $list = @($Pool)
    if ($list.Count -eq 0) { return '' }
    $pick = $list[0]
    for ($i = 0; $i -lt 4; $i++) {
        $pick = [string](Get-Random -InputObject $list)
        if ($pick -ne $Avoid) { break }
    }
    $pick
}

function Set-NtAssistantSay {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [string]$Text, [string]$Mood = 'normal', [int]$HoldMs = 9000)
    $a = $State.Assistant
    if ($Text -eq '') { return }
    $hostName = [string][Environment]::MachineName
    $Text = $Text.Replace('{HOST}', ('<{0}>' -f $hostName))
    $now = [long]$State.Clock.ElapsedMilliseconds
    $a.Say = $Text
    $a.Shown = 0
    $a.ScrollY = 0.0
    $a.ScrollFor = $Text
    $a.Mood = $Mood
    $a.LastSay = $Text
    $a.NextQuip = $now + [long](($Text.Length / 3.0) * 250) + $HoldMs + 6000
    $a.QuietUntil = $now + 4000
}

# What AIKO says about an alert (new device, outage, cable pulled ...). $null = stay quiet.
function Get-NtAikoReaction {
    [CmdletBinding()]
    param([string]$Text, [string]$Level)
    $pick = { param([string[]]$opts) [string](Get-Random -InputObject $opts) }
    $short = $Text
    if ($short.Length -gt 300) { $short = $short.Substring(0, 297) + '...' }
    switch -Regex ($Text) {
        '^New device joined: (.+?) at (\S+)' { return @{ Text = (& $pick @(('Fresh face on the LAN: {0} ({1}). Friend or foe, {{HOST}}?' -f $Matches[1], $Matches[2]), ('Ooh, {0} just plugged into our grid. Should I be jealous?' -f $Matches[1]), ('New signal detected: {0}. I am keeping an eye on it. Both eyes, actually.' -f $Matches[1]))); Mood = 'star' } }
        '^Device left: (.+?) \(' { return @{ Text = (& $pick @(('{0} logged off. Bye bye~' -f $Matches[1]), ('{0} left without saying goodbye. Rude.' -f $Matches[1]))); Mood = 'normal' } }
        '^Watched device (.+?) came online' { return @{ Text = ('Psst {{HOST}}! {0} just showed up. You asked me to tell you!' -f $Matches[1]); Mood = 'star' } }
        '^Watched device (.+?) went offline' { return @{ Text = ('{0} went dark. Want me to send a search party? (I cannot. But I would.)' -f $Matches[1]); Mood = 'dizzy' } }
        'Internet unreachable' { return @{ Text = (& $pick @('The internet just vanished! Not my fault. Probably.', 'Connection to the outside world: LOST. Panic level: moderate.', 'We are offline! Quick, act natural.')); Mood = 'dizzy' } }
        'Router \(gateway\) stopped answering' { return @{ Text = 'The router stopped talking to me. Did someone unplug it? Again?'; Mood = 'dizzy' } }
        'DNS lookups failing' { return @{ Text = 'DNS is down. Told you: it is always DNS.'; Mood = 'dizzy' } }
        'back after' { return @{ Text = (& $pick @(('We are back online! {0}' -f $short), 'And we are back. I totally did not cry.', 'Connection restored. The packets are flowing again~')); Mood = 'happy' } }
        'cable unplugged' { return @{ Text = 'Hey! Who pulled my cable?!'; Mood = 'dizzy' } }
        'Wi-Fi turned off' { return @{ Text = 'Lights out... Wi-Fi is off. It is very dark in here.'; Mood = 'dizzy' } }
        '(Ethernet|Wi-Fi) connected' { return @{ Text = 'Link up! I can breathe again.'; Mood = 'happy' } }
        '^Network changed' { return @{ Text = 'New network, new neighbours. Rescanning everything!'; Mood = 'star' } }
        'Wi-Fi changed from' { return @{ Text = 'We hopped to another Wi-Fi. Same LAN though, I checked.'; Mood = 'normal' } }
        'roamed' { return @{ Text = 'Wheee, we just roamed to another access point.'; Mood = 'happy' } }
        'Weak Wi-Fi' { return @{ Text = 'My signal bars are shrinking... move closer to the router, {HOST}?'; Mood = 'dizzy' } }
        '^Bluetooth: .*(spam|pop-up)' { return @{ Text = 'Someone nearby is spamming Bluetooth pop-ups. Probably a Flipper Zero. Just tap Cancel, {HOST}.'; Mood = 'dizzy' } }
        '^Bluetooth: .*(tracker|AirTag|Tile|SmartTag)' { return @{ Text = ('A tracker is hanging around us. Is it yours? {0}' -f $short); Mood = 'dizzy' } }
        '^Bluetooth: ' { return @{ Text = ('Bluetooth weirdness: {0}' -f $short); Mood = 'dizzy' } }
        'ARP|spoof|Evil twin|hijack|interception|Rogue|MAC address changed' { return @{ Text = ('RED ALERT! Something smells like a hack: {0}' -f $short); Mood = 'dizzy' } }
        'Duplicate IP' { return @{ Text = 'Two devices are fighting over one address. Grab popcorn.'; Mood = 'dizzy' } }
        'IoT' { return @{ Text = 'Your smart gadgets are gossiping on the main network. I do not trust that kettle.'; Mood = 'normal' } }
        '^Service (.+?) is down' { return @{ Text = ('{0} is down. Was it something I said?' -f $Matches[1]); Mood = 'dizzy' } }
        '^Service (.+?) is back up' { return @{ Text = ('{0} is back. All is forgiven.' -f $Matches[1]); Mood = 'happy' } }
        '^Service (.+?): certificate' { return @{ Text = ('Certificate drama: {0}' -f $short); Mood = 'dizzy' } }
        '^Service (.+?): domain' { return @{ Text = ('Domain renewal reminder: {0}' -f $short); Mood = 'normal' } }
        'WAN connection restarted' { return @{ Text = 'The router just rebooted its internet connection. Sneaky.'; Mood = 'dizzy' } }
        '^Router log \(.*?(emergency|alert|critical)' { return @{ Text = ('The router itself is complaining loudly: {0}' -f $short); Mood = 'dizzy' } }
        '^Router log' { return @{ Text = (& $pick @(('The router wrote something grumpy in its diary: {0}' -f $short), 'Router log says something is off. Details in Tools -> Router logs.')); Mood = 'dizzy' } }
        '^Latency spikes' { return @{ Text = (& $pick @('Lag spikes, lots of them! I noted the suspects in Tools -> Latency spike hunter.', 'Ping went boing boing boing. The spike hunter has a theory.')); Mood = 'dizzy' } }
        '^Scheduled: ' { return @{ Text = (& $pick @('Scheduled chore done! I like routines.', 'Did my scheduled homework. The results log has the details.')); Mood = 'happy' } }
    }
    if ($Level -eq 'bad' -or $Level -eq 'warn') { return @{ Text = ('Alert! {0}' -f $short); Mood = 'dizzy' } }
    $null
}

# "Speed test done" line with the real numbers.
function Get-NtAikoSpeedLine {
    param($State)
    try {
        $res = $State.Speed.Sync.Result
        $down = [double](Get-NtProp (Get-NtProp $res 'Down' $null) 'Mbps' -1)
        $up = [double](Get-NtProp (Get-NtProp $res 'Up' $null) 'Mbps' -1)
        if ($down -le 0) { return '' }
        $grade = [string](Get-NtProp (Get-NtProp $res 'Bloat' $null) 'Grade' '-')
        $c = 'Not bad.'
        if ($down -ge 500) { $c = 'ZOOM ZOOM!' } elseif ($down -ge 100) { $c = 'Smooth.' } elseif ($down -lt 20) { $c = 'That is... cozy.' }
        if ($grade -match '^[DF]') { $c += ' But the lag under load is awful, fix that bufferbloat!' }
        ('Speed test done: {0:N0} down, {1:N0} up, bufferbloat {2}. {3}' -f $down, $up, $grade, $c)
    } catch { '' }
}

# Fixed-size box. The caller places it (Location) and keeps it at the top right.
function New-NtAssistantPanel {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $panel = New-Object System.Windows.Forms.Panel
    $panel.Size = New-Object System.Drawing.Size(380, 158)
    $panel.BackColor = Get-NtColor 'Back'
    $panel.GetType().GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance,NonPublic').SetValue($panel, $true, $null)

    $a = New-NtAssistantState
    $a.Panel = $panel
    $a.Crt = (Initialize-NtCrt)
    $a.Gray = New-Object System.Drawing.Bitmap($script:CharW, $script:CharH, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $a.Frame = New-Object System.Drawing.Bitmap($script:CharW, $script:CharH, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $State.Assistant = $a

    $panel.Add_Paint({
        param($sender, $e)
        try {
            # the box is designed at 380 x 158 and zoomed with the rest of the window
            $s = [double]$sender.Width / 380.0
            $e.Graphics.ScaleTransform([single]$s, [single]$s)
            Invoke-NtDrawAssistant -State $State -Graphics $e.Graphics -Width 380 -Height 158
            if (-not $State.Assistant.Painted) {
                $State.Assistant.Painted = $true
                Write-NtLog -Message 'Assistant: first paint ok'
            }
        } catch {
            $State.Assistant.Error = [string]$_.Exception.Message
            try {
                $e.Graphics.Clear([System.Drawing.Color]::Black)
                $e.Graphics.DrawString(('AIKO.EXE crashed: ' + $State.Assistant.Error), $sender.Font, [System.Drawing.Brushes]::Red, ([System.Drawing.RectangleF]::new(4, 4, ($sender.Width - 8), ($sender.Height - 8))))
            } catch { }
            Write-NtLog -Level Error -Message ('Assistant paint: {0}' -f $_.Exception.Message)
        }
    }.GetNewClosure())
    $panel.Add_Disposed({
        try { $State.Assistant.Gray.Dispose(); $State.Assistant.Frame.Dispose() } catch { }
    }.GetNewClosure())

    Write-NtLog -Message ('Assistant ready (CRT filter: {0})' -f $a.Crt)
    Set-NtAssistantSay -State $State -Text ([string](Select-NtQuip $script:Quips.Hello)) -Mood 'happy'
    Update-NtAssistantFrame -State $State
    $panel
}

# Draws the character into the grey bitmap and runs the CRT filter into the frame bitmap.
function Update-NtAssistantFrame {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $a = $State.Assistant
    $g = [System.Drawing.Graphics]::FromImage($a.Gray)
    try {
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.Clear([System.Drawing.Color]::Black)
        $t = [double]$State.Clock.ElapsedMilliseconds / 1000.0
        $mood = [string]$a.Mood
        Invoke-NtDrawRain -G $g -Frame ([int]$a.FrameNo)
        $pulse = 0.5 + 0.5 * [Math]::Sin($t * 2.2)
        $glow = [int](170 + 70 * $pulse)
        $sway = [Math]::Sin($t * 1.7) * 1.6
        $layers = Get-NtCharLayers -Mood $mood -Mouth ([string]$a.Mouth) -Blink ([bool]$a.Blink)
        $bob = [Math]::Sin($t * 2.1) * 0.8
        Invoke-NtDrawCharLayers -G $g -Layers $layers -Dy $bob -Sway $sway -Glow $glow
    } finally { $g.Dispose() }
    if ($a.Crt) {
        $tc = Get-NtColor 'Text'
        [NtCrtV2]::Process($a.Gray, $a.Frame, [int]$a.FrameNo, 7, [single]($tc.R / 255.0), [single]($tc.G / 255.0), [single]($tc.B / 255.0))
    } else {
        $gf = [System.Drawing.Graphics]::FromImage($a.Frame)
        try { $gf.DrawImage($a.Gray, 0, 0) } finally { $gf.Dispose() }
    }
}

function Invoke-NtDrawAssistant {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][System.Drawing.Graphics]$Graphics, [int]$Width, [int]$Height)
    $a = $State.Assistant
    $g = $Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::None
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::SingleBitPerPixelGridFit
    $g.Clear((Get-NtColor 'Back'))

    $fontTxt = New-NtThemeFont 8.5
    $fontBold = New-NtThemeFont 8 $true
    $linePen = New-Object System.Drawing.Pen((Get-NtColor 'Line'), 1)
    $bText = New-Object System.Drawing.SolidBrush((Get-NtColor 'Text'))
    $bLine = New-Object System.Drawing.SolidBrush((Get-NtColor 'Line'))
    $bBack = New-Object System.Drawing.SolidBrush((Get-NtColor 'Back'))
    try {
        $g.DrawRectangle($linePen, 0, 0, ($Width - 1), ($Height - 1))
        $g.FillRectangle($bLine, 1, 1, ($Width - 2), 16)
        $g.DrawString('[ AIKO.EXE :: netrunner assistant ]', $fontBold, $bBack, 6, 2)

        $px = $Width - $script:CharW - 6
        $py = 20

        $bx = 8; $by = 26
        $bw = [int]($px - 22)
        $bh = $Height - 40
        $g.DrawRectangle($linePen, $bx, $by, $bw, $bh)
        $tipY = $by + [int]($bh / 2)
        $pts = @(
            [System.Drawing.Point]::new(($bx + $bw), ($tipY - 6)),
            [System.Drawing.Point]::new(($bx + $bw + 8), $tipY),
            [System.Drawing.Point]::new(($bx + $bw), ($tipY + 6))
        )
        $g.FillPolygon($bLine, [System.Drawing.Point[]]$pts)
        $shown = [string]$a.Say
        if ($a.Shown -lt $shown.Length) { $shown = $shown.Substring(0, [int]$a.Shown) + '_' }
        $rect = [System.Drawing.RectangleF]::new([single]($bx + 6), [single]($by + 5), [single]($bw - 10), [single]($bh - 8))
        # long messages scroll like a terminal: the newest typed line stays in view
        $txt = 'AIKO> ' + $shown
        $need = $g.MeasureString($txt, $fontTxt, [int]$rect.Width).Height
        $target = [Math]::Max(0.0, [double]$need - [double]$rect.Height + 2)
        if ($null -eq $a.ScrollY -or [string]$a.ScrollFor -ne [string]$a.Say) { $a.ScrollY = 0.0; $a.ScrollFor = [string]$a.Say }
        $sy = [double]$a.ScrollY
        if ($sy -lt $target) { $sy = [Math]::Min($target, $sy + [Math]::Max(1.0, ($target - $sy) * 0.25)) }
        elseif ($sy -gt $target) { $sy = $target }
        $a.ScrollY = $sy
        $clip = $g.Clip
        $g.SetClip($rect)
        $g.DrawString($txt, $fontTxt, $bText, [System.Drawing.RectangleF]::new($rect.X, [single]($rect.Y - $sy), $rect.Width, [single]([Math]::Max([double]$rect.Height, $need + 4))))
        $g.Clip = $clip
        if ($sy -gt 0.5) {
            # small marker: there is more above
            $g.FillRectangle($bText, [single]($rect.Right - 3), $rect.Y, [single]2, [single]([Math]::Max(6.0, $rect.Height * $rect.Height / ($need + 1))))
        }
        Invoke-NtDrawScanlines -Graphics $g

        # the CRT picture goes on last so its own scanlines are not doubled
        $g.DrawImage($a.Frame, $px, $py)
        $g.DrawRectangle($linePen, ($px - 1), ($py - 1), $script:CharW, $script:CharH)
    } finally {
        $fontTxt.Dispose(); $fontBold.Dispose(); $linePen.Dispose()
        $bText.Dispose(); $bLine.Dispose(); $bBack.Dispose()
    }
}

# Called from the main timer (250 ms). Context keys: Scanning, Testing, Tab (all optional).
function Update-NtAssistant {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Context = @{})
    $a = $State.Assistant
    if ($null -eq $a -or $null -eq $a.Panel) { return }
    $now = [long]$State.Clock.ElapsedMilliseconds
    $typing = ($a.Shown -lt ([string]$a.Say).Length)

    $tab = [string](Get-NtProp $Context 'Tab' '')
    $scanning = [bool](Get-NtProp $Context 'Scanning' $false)
    $testing = [bool](Get-NtProp $Context 'Testing' $false)
    $quiet = [bool](Get-NtProp $Context 'Quiet' $false)
    $health = [string](Get-NtProp $Context 'Health' 'good')
    $greet = [string](Get-NtProp $Context 'Greeting' '')

    # live events first: the newest alert, if it is new
    $reaction = $null
    try {
        $al = $State.Mon.Alerts
        if ($null -ne $al -and $al.Count -gt 0 -and [DateTime]$al[0].Time -gt [DateTime]$a.LastAlertT) {
            $a.LastAlertT = [DateTime]$al[0].Time
            $reaction = Get-NtAikoReaction -Text ([string]$al[0].Text) -Level ([string]$al[0].Level)
            if ($quiet -and [string]$al[0].Level -eq 'info') { $reaction = $null }
        }
    } catch { }
    if ($null -eq $reaction -and $greet -ne '') {
        $gm = 'happy'
        if ($greet -match '^(\w+)\|(.*)$') { $gm = $Matches[1]; $greet = $Matches[2] }
        $reaction = @{ Text = $greet; Mood = $gm }
    }

    if ($null -ne $reaction) {
        Set-NtAssistantSay -State $State -Text ([string]$reaction.Text) -Mood ([string]$reaction.Mood) -HoldMs 10000
        if ($tab -ne $a.LastTab) { $a.LastTab = $tab }
    } elseif ($tab -ne $a.LastTab) {
        $first = ($a.LastTab -eq '')
        $a.LastTab = $tab
        if (-not $first -and -not $quiet) {
            $pool = $script:Quips.TabAny
            if ($script:Quips.Tab.ContainsKey($tab)) { $pool = $script:Quips.Tab[$tab] }
            Set-NtAssistantSay -State $State -Text (Select-NtQuip $pool $a.LastSay) -Mood 'happy' -HoldMs 6000
        }
    } elseif ($testing -and -not $a.LastTest) {
        Set-NtAssistantSay -State $State -Text (Select-NtQuip $script:Quips.Test $a.LastSay) -Mood 'star'
    } elseif ((-not $testing) -and $a.LastTest) {
        $line = Get-NtAikoSpeedLine $State
        if ($line -eq '') { $line = Select-NtQuip $script:Quips.TestDone $a.LastSay }
        Set-NtAssistantSay -State $State -Text $line -Mood 'happy'
    } elseif ($State.ScanNo -ne $a.LastScanNo -and $State.ScanNo -gt 0) {
        $a.LastScanNo = [int]$State.ScanNo
        $sum = [string]$State.Summary
        if ($quiet) { }
        elseif ($sum -match '\+\d+ new') {
            Set-NtAssistantSay -State $State -Text (Select-NtQuip $script:Quips.NewDev $a.LastSay) -Mood 'star'
        } elseif ($sum -match '-\d+ gone') {
            Set-NtAssistantSay -State $State -Text (Select-NtQuip $script:Quips.GoneDev $a.LastSay) -Mood 'dizzy'
        }
    } elseif (-not $quiet -and $scanning -and -not $a.LastScan -and (($now - $a.LastScanSay) -gt 150000) -and -not $typing) {
        $a.LastScanSay = $now
        Set-NtAssistantSay -State $State -Text (Select-NtQuip $script:Quips.Scan $a.LastSay) -Mood 'dizzy' -HoldMs 5000
    } elseif ($now -ge $a.NextQuip -and -not $typing -and $now -ge $a.QuietUntil) {
        if ($quiet) {
            # quiet mode: only a word now and then when something is wrong
            $a.NextQuip = $now + 600000
            if ($health -eq 'bad') { Set-NtAssistantSay -State $State -Text (Select-NtQuip $script:Quips.IdleDown $a.LastSay) -Mood 'dizzy' }
        } else {
            $pool = $script:Quips.Idle
            $md = 'normal'
            if ($health -eq 'bad') { $pool = $script:Quips.IdleDown; $md = 'dizzy' }
            elseif ($health -eq 'warn') { $pool = $script:Quips.IdleWorried; $md = 'dizzy' }
            elseif ((Get-Random -Maximum 4) -eq 0) { $pool = $script:Quips.IdleHappy; $md = 'happy' }
            if (-not $State.HasData) { $pool = $script:Quips.NoData; $md = 'normal' }
            Set-NtAssistantSay -State $State -Text (Select-NtQuip $pool $a.LastSay) -Mood $md
        }
    }
    $a.LastScan = $scanning
    $a.LastTest = $testing

    if ($a.Shown -lt ([string]$a.Say).Length) {
        $a.Shown = [Math]::Min(([string]$a.Say).Length, [int]$a.Shown + 3)
    }
    $typing = ($a.Shown -lt ([string]$a.Say).Length)

    # expression
    $a.Blink = ((($now % 4300) -lt 230) -and ([string]$a.Mood -eq 'normal' -or [string]$a.Mood -eq 'star'))
    $mouth = 'smile'
    if ([string]$a.Mood -eq 'happy' -or [string]$a.Mood -eq 'star') { $mouth = 'happy' }
    if ($typing -and ((($now / 250) % 2) -lt 1)) { $mouth = 'open' }
    $a.Mouth = $mouth

    $a.FrameNo = [int]$a.FrameNo + 1
    Update-NtAssistantFrame -State $State
    $a.Panel.Invalidate()
}

function Remove-NtAssistant {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $a = $State.Assistant
    if ($null -eq $a) { return }
    foreach ($k in 'Gray', 'Frame') { try { $a[$k].Dispose() } catch { } }
}

Export-ModuleMember -Function New-NtAssistantState, New-NtAssistantPanel, Invoke-NtDrawAssistant, Update-NtAssistant, Set-NtAssistantSay, Remove-NtAssistant
