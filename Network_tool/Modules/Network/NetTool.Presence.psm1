# NetTool.Presence
# "Device timeline" tab: when each device was on the network, per minute, for the last 24 hours
# or 7 days. A device counts as online in a minute when it was found by the scan and (if it
# normally answers ping) still answered. Minutes when the tool was not running are left blank.
# Saved per day in Data\presence\yyyy-MM-dd.txt (one line per device: key<TAB>name<TAB>1440 chars,
# '1' online, '0' offline, '.' unknown). ASCII only.

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Models.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Intel.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Render.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Theme.psm1') -DisableNameChecking

$script:PrF = @{ H = (New-NtThemeFont 10 $true); N = (New-NtThemeFont 9); S = (New-NtThemeFont 8) }
$script:PrState = $null
$script:Blank = ('.' * 1440)

function Get-NtPresenceDir {
    param($State)
    $dir = [string]$State.Mon.DataDir
    if ($dir -eq '') { return '' }
    Join-Path $dir 'presence'
}

function Initialize-NtPresence {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $State.Pres = @{ Days = @{}; Names = @{}; Tick = [DateTime]::MinValue; SaveTick = (Get-Date); Mode = '24h'; Dirty = $false }
    $dir = Get-NtPresenceDir $State
    if ($dir -eq '' -or -not (Test-Path -LiteralPath $dir)) { return }
    for ($i = 0; $i -lt 8; $i++) {
        $day = (Get-Date).Date.AddDays(-$i).ToString('yyyy-MM-dd')
        $f = Join-Path $dir ($day + '.txt')
        if (-not (Test-Path -LiteralPath $f)) { continue }
        $map = @{}
        try {
            foreach ($line in [System.IO.File]::ReadAllLines($f)) {
                $p = $line.Split("`t")
                if ($p.Count -lt 3 -or $p[2].Length -ne 1440) { continue }
                $map[$p[0]] = $p[2]
                if (-not $State.Pres.Names.ContainsKey($p[0])) { $State.Pres.Names[$p[0]] = $p[1] }
            }
        } catch { Write-NtLog -Level Warn -Message ('Presence file {0}: {1}' -f $f, $_.Exception.Message) }
        $State.Pres.Days[$day] = $map
    }
    # old files: keep 31 days on disk
    try {
        foreach ($old in @(Get-ChildItem -LiteralPath $dir -Filter '*.txt' -ErrorAction Stop | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-31) })) { Remove-Item -LiteralPath $old.FullName -Force }
    } catch { }
}

function Save-NtPresence {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $pr = $State.Pres
    if ($null -eq $pr) { return }
    $dir = Get-NtPresenceDir $State
    if ($dir -eq '') { return }
    try {
        if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
        foreach ($day in @((Get-Date).Date.ToString('yyyy-MM-dd'), (Get-Date).Date.AddDays(-1).ToString('yyyy-MM-dd'))) {
            if (-not $pr.Days.ContainsKey($day)) { continue }
            $lines = New-Object System.Collections.ArrayList
            foreach ($k in @($pr.Days[$day].Keys)) {
                $nm = ([string]$pr.Names[$k]) -replace "[`t`r`n]", ' '
                [void]$lines.Add(('{0}{1}{2}{1}{3}' -f $k, "`t", $nm, $pr.Days[$day][$k]))
            }
            [System.IO.File]::WriteAllLines((Join-Path $dir ($day + '.txt')), [string[]]$lines.ToArray())
        }
    } catch { Write-NtLog -Level Warn -Message ('Could not save the device timeline: {0}' -f $_.Exception.Message) }
    $pr.SaveTick = Get-Date
}

function Set-NtPresenceChar {
    param([string]$Text, [int]$Index, [string]$Char)
    if ($Text.Length -ne 1440) { $Text = $script:Blank }
    $Text.Substring(0, $Index) + $Char + $Text.Substring($Index + 1)
}

# Timer (every 20 s): mark the current minute for every device.
function Update-NtPresence {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $pr = $State.Pres
    if ($null -eq $pr -or -not $State.HasData) { return $false }
    $now = Get-Date
    if (($now - [DateTime]$pr.Tick).TotalSeconds -lt 20) { return $false }
    $pr.Tick = $now
    $day = $now.ToString('yyyy-MM-dd')
    $min = $now.Hour * 60 + $now.Minute
    if (-not $pr.Days.ContainsKey($day)) { $pr.Days[$day] = @{} }
    $today = $pr.Days[$day]

    $online = @{}
    foreach ($s in @($State.Topology.Subnets)) {
        foreach ($d in (@($s.Hosts) + $s.Hub)) {
            if ($null -eq $d -or [string]$d.Role -eq 'This PC' -or [string]$d.IP -eq '') { continue }
            $key = Get-NtInventoryKey $d
            if ($online.ContainsKey($key)) { continue }
            $on = $true
            $ip = [string]$d.IP
            if ($State.Stats.ContainsKey($ip)) {
                $st = $State.Stats[$ip]
                # answers ping normally, but has stopped: gone (the ARP cache can linger for minutes)
                if ([int]$st.Ok -gt 0 -and [int]$st.Consec -ge 3) { $on = $false }
            }
            $online[$key] = $on
            $name = Get-NtDeviceLabel -State $State -Device $d
            if ($name -eq '') { $name = [string](Get-NtDisplayName -State $State -Device $d -NoLabel).Name }
            if ($name -eq '') { $v = [string](Get-NtHostIntel -State $State -Device $d).Vendor; if ($v -ne '') { $name = $v + ' device' } }
            if ($name -eq '') { $name = $ip }
            $pr.Names[$key] = ('{0}  ({1})' -f $name, $ip)
        }
    }
    foreach ($k in @(@($today.Keys) + @($online.Keys) | Select-Object -Unique)) {
        $cur = $script:Blank
        if ($today.ContainsKey($k)) { $cur = [string]$today[$k] }
        $c = $cur.Substring($min, 1)
        if ($online.ContainsKey($k) -and $online[$k]) { if ($c -ne '1') { $cur = Set-NtPresenceChar $cur $min '1' } }
        elseif ($c -eq '.') { $cur = Set-NtPresenceChar $cur $min '0' }
        $today[$k] = $cur
    }
    if (($now - [DateTime]$pr.SaveTick).TotalMinutes -ge 5) { Save-NtPresence -State $State }
    # forget days older than 8 in memory
    foreach ($dk in @($pr.Days.Keys)) {
        try { if (([DateTime]::ParseExact($dk, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)) -lt $now.Date.AddDays(-8)) { $pr.Days.Remove($dk) } } catch { }
    }
    $true
}

# ============================================================================ uptime leaderboard

if (-not ('NtUptimeV1' -as [type])) {
    Add-NtType -Source @'
public static class NtUptimeV1 {
    // '1' where any line has a value ('0' or '1'), '.' elsewhere: the minutes the tool was running.
    public static string RunMask(string[] lines) {
        char[] m = new string('.', 1440).ToCharArray();
        foreach (string s in lines) { if (s == null || s.Length != 1440) continue; for (int i = 0; i < 1440; i++) if (s[i] != '.') m[i] = '1'; }
        return new string(m);
    }
    // { on, off, drops, longest off streak, last online minute (-1 = none) } over the running minutes.
    public static int[] Scan(string s, string run) {
        int on = 0, off = 0, drops = 0, longest = 0, cur = 0, last = -1; char prev = ' ';
        bool has = s != null && s.Length == 1440;
        for (int i = 0; i < 1440; i++) {
            if (run[i] != '1') { prev = ' '; cur = 0; continue; }
            if (has && s[i] == '1') { on++; last = i; prev = '1'; cur = 0; }
            else { off++; if (prev == '1') drops++; prev = '0'; cur++; if (cur > longest) longest = cur; }
        }
        return new int[] { on, off, drops, longest, last };
    }
}
'@
}

# Online share per device over the last $Days days, from the device timeline. Only minutes when the
# tool was running count (any device has a value then); a known device that was not seen in such a
# minute counts as offline. Drops = online -> offline changes. Returns the report text.
function Get-NtUptimeBoard {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [int]$Days = 7, [ValidateSet('least', 'drops', 'most')][string]$Sort = 'least')
    $pr = $State.Pres
    $dir = Get-NtPresenceDir $State
    $stats = @{}
    $runTotal = 0
    for ($i = $Days - 1; $i -ge 0; $i--) {
        $day = (Get-Date).Date.AddDays(-$i).ToString('yyyy-MM-dd')
        $map = $null
        if ($null -ne $pr -and $pr.Days.ContainsKey($day)) { $map = $pr.Days[$day] }
        elseif ($dir -ne '') {
            $f = Join-Path $dir ($day + '.txt')
            if (Test-Path -LiteralPath $f) {
                $map = @{}
                try {
                    foreach ($line in [System.IO.File]::ReadAllLines($f)) {
                        $p = $line.Split("`t")
                        if ($p.Count -ge 3 -and $p[2].Length -eq 1440) { $map[$p[0]] = $p[2]; if ($null -ne $pr -and -not $pr.Names.ContainsKey($p[0])) { $pr.Names[$p[0]] = $p[1] } }
                    }
                } catch { }
            }
        }
        if ($null -eq $map -or $map.Count -eq 0) { continue }
        # minutes when the tool was running
        $run = [NtUptimeV1]::RunMask([string[]]@($map.Values))
        $runTotal += ($run.Length - $run.Replace('1', '').Length)
        foreach ($k in @($map.Keys)) {
            if (-not $stats.ContainsKey($k)) { $stats[$k] = @{ On = 0; Off = 0; Drops = 0; Longest = 0; Last = $null } }
        }
        foreach ($k in @($stats.Keys)) {
            $st = $stats[$k]
            $sv = $null
            if ($map.ContainsKey($k)) { $sv = [string]$map[$k] }
            $r = [NtUptimeV1]::Scan($sv, $run)
            $st.On += $r[0]; $st.Off += $r[1]; $st.Drops += $r[2]
            if ($r[3] -gt $st.Longest) { $st.Longest = $r[3] }
            if ($r[4] -ge 0) { $st.Last = (Get-Date).Date.AddDays(-$i).AddMinutes($r[4]) }
        }
    }
    $L = New-Object System.Collections.ArrayList
    [void]$L.Add(('DEVICE UPTIME, LAST {0} DAYS   (measured while the tool was running: {1:N1} h)' -f $Days, ($runTotal / 60.0)))
    [void]$L.Add('Online % = share of the measured time the device was on the network. Drops = times it went from online to offline.')
    [void]$L.Add('')
    if ($stats.Count -eq 0) { [void]$L.Add('No device timeline data yet - it builds up while the tool runs.'); return (($L.ToArray()) -join "`r`n") }
    $rows = @()
    foreach ($k in @($stats.Keys)) {
        $st = $stats[$k]
        $tot = $st.On + $st.Off
        if ($tot -lt 30 -or $st.On -eq 0) { continue }
        $nm = [string]$k
        if ($null -ne $pr -and $pr.Names.ContainsKey($k)) { $nm = [string]$pr.Names[$k] }
        if ($null -ne $State.Mon -and $State.Mon.Inventory.ContainsKey($k)) {
            $e = $State.Mon.Inventory[$k]
            $lab = [string]$e.Label
            if ($lab -ne '') { $nm = ('{0}  ({1})' -f $lab, $e.IP) }
        }
        $rows += [pscustomobject]@{ Name = $nm; Pct = (100.0 * $st.On / $tot); On = $st.On; Drops = $st.Drops; Longest = $st.Longest; Last = $st.Last }
    }
    switch ($Sort) {
        'least' { $rows = @($rows | Sort-Object Pct, @{ Expression = 'Drops'; Descending = $true }) }
        'drops' { $rows = @($rows | Sort-Object @{ Expression = 'Drops'; Descending = $true }, Pct) }
        'most'  { $rows = @($rows | Sort-Object @{ Expression = 'Pct'; Descending = $true }, Drops) }
    }
    $fmt = { param([int]$min) if ($min -ge 1440) { '{0:N1} d' -f ($min / 1440.0) } elseif ($min -ge 60) { '{0:N1} h' -f ($min / 60.0) } else { '{0} min' -f $min } }
    [void]$L.Add(('{0,3}  {1,-42} {2,7}  {3,-20} {4,8} {5,6}  {6,-14} {7}' -f '#', 'DEVICE', 'ONLINE', '', 'TIME ON', 'DROPS', 'LONGEST OFF', 'LAST SEEN'))
    $n = 0
    foreach ($r in $rows) {
        $n++
        $nm = [string]$r.Name; if ($nm.Length -gt 42) { $nm = $nm.Substring(0, 41) + '~' }
        $bar = ('#' * [int][Math]::Round($r.Pct / 5)).PadRight(20, '.')
        $last = '-'; if ($null -ne $r.Last) { $last = ([DateTime]$r.Last).ToString('dd.MM HH:mm') }
        $flag = ''
        if ($r.Drops -ge 10 * [Math]::Max(1, $Days / 7)) { $flag = '  <- flaky' }
        [void]$L.Add(('{0,3}  {1,-42} {2,6:N1}%  {3}  {4,8} {5,6}  {6,-14} {7}{8}' -f $n, $nm, $r.Pct, $bar, (& $fmt $r.On), $r.Drops, (& $fmt $r.Longest), $last, $flag))
    }
    [void]$L.Add('')
    [void]$L.Add('Reading it: phones and laptops come and go - that is normal. Always-on things (cameras, smart plugs, NAS, access points, printers) with many drops or a low % have a weak Wi-Fi link, power problems or a failing device.')
    (($L.ToArray()) -join "`r`n")
}

# ============================================================================ drawing

# Presence string for one device over the shown window (1440 chars for 24 h, 7 x 1440 for 7 days).
function Get-NtPresenceSpan {
    param($State, [string]$Key, [int]$DaysBack)
    $pr = $State.Pres
    $now = Get-Date
    $sb = New-Object System.Text.StringBuilder
    if ($DaysBack -le 1) {
        # rolling 24 h: yesterday from this minute on, then today up to now
        $min = $now.Hour * 60 + $now.Minute
        $y = $now.Date.AddDays(-1).ToString('yyyy-MM-dd')
        $t = $now.Date.ToString('yyyy-MM-dd')
        $ys = $script:Blank; $ts = $script:Blank
        if ($pr.Days.ContainsKey($y) -and $pr.Days[$y].ContainsKey($Key)) { $ys = [string]$pr.Days[$y][$Key] }
        if ($pr.Days.ContainsKey($t) -and $pr.Days[$t].ContainsKey($Key)) { $ts = [string]$pr.Days[$t][$Key] }
        [void]$sb.Append($ys.Substring($min + 1))
        [void]$sb.Append($ts.Substring(0, $min + 1))
        return $sb.ToString()
    }
    for ($i = $DaysBack - 1; $i -ge 0; $i--) {
        $dk = $now.Date.AddDays(-$i).ToString('yyyy-MM-dd')
        $s = $script:Blank
        if ($pr.Days.ContainsKey($dk) -and $pr.Days[$dk].ContainsKey($Key)) { $s = [string]$pr.Days[$dk][$Key] }
        [void]$sb.Append($s)
    }
    $sb.ToString()
}

function Invoke-NtDrawPresence {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][System.Drawing.Graphics]$Graphics, [int]$Width = 1000, [int]$Height = 600)
    $g = $Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::None
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
    $g.Clear((Get-NtColor 'Back'))
    $pr = $State.Pres
    $text = New-Object System.Drawing.SolidBrush((Get-NtColor 'Text'))
    $sub = New-Object System.Drawing.SolidBrush((Get-NtColor 'Sub'))
    $okB = New-Object System.Drawing.SolidBrush((Get-NtColor 'Ok'))
    $offB = New-Object System.Drawing.SolidBrush((Get-NtColor 'Line'))
    $nodeB = New-Object System.Drawing.SolidBrush((Get-NtColor 'Node'))
    $gridP = New-Object System.Drawing.Pen((Get-NtColor 'Line'), 1)
    try {
        $days = 1
        if ($null -ne $pr -and [string]$pr.Mode -eq '7d') { $days = 7 }
        $title = 'DEVICE TIMELINE - LAST 24 HOURS'
        if ($days -eq 7) { $title = 'DEVICE TIMELINE - LAST 7 DAYS' }
        $g.DrawString($title, $script:PrF.H, $text, 12, 10)
        $g.DrawString('bright = online   dim = offline   empty = the tool was not running', $script:PrF.S, $sub, 12, 30)
        if ($null -eq $pr -or $pr.Days.Count -eq 0) {
            $g.DrawString('Collecting... the first minutes appear after the first scan.', $script:PrF.N, $sub, 12, 60)
            return 120
        }
        $keys = New-Object System.Collections.ArrayList
        foreach ($dk in @($pr.Days.Keys)) { foreach ($k in @($pr.Days[$dk].Keys)) { if (-not $keys.Contains($k)) { [void]$keys.Add($k) } } }

        $labelW = 300; $rightW = 110
        $bx = 12 + $labelW
        $bw = [Math]::Max(200, $Width - $bx - $rightW - 12)
        $y = 54
        # time axis
        $span = 1440 * $days
        $now = Get-Date
        $start = $now.AddMinutes(-($span - 1))
        if ($days -eq 7) { $start = $now.Date.AddDays(-6) }
        if ($days -eq 1) {
            for ($h = 0; $h -le 24; $h += 3) {
                $t = $start.AddHours($h)
                $x = $bx + [int]($bw * ($h * 60) / $span)
                $g.DrawLine($gridP, $x, $y + 14, $x, $y + 18)
                $g.DrawString($t.ToString('HH:mm'), $script:PrF.S, $sub, ($x - 14), $y)
            }
        } else {
            for ($i = 0; $i -lt 7; $i++) {
                $x = $bx + [int]($bw * $i / 7)
                $g.DrawLine($gridP, $x, $y + 14, $x, $y + 18)
                $g.DrawString($start.AddDays($i).ToString('ddd dd.MM'), $script:PrF.S, $sub, ($x + 4), $y)
            }
        }
        $y += 24

        $rows = New-Object System.Collections.ArrayList
        foreach ($k in $keys) {
            $s = Get-NtPresenceSpan -State $State -Key $k -DaysBack $days
            $onCount = ([regex]::Matches($s, '1')).Count
            if ($onCount -eq 0 -and $s.IndexOf('0') -lt 0) { continue }
            $last = $s.LastIndexOf('1')
            $nowOn = $false
            $tk = $now.ToString('yyyy-MM-dd')
            if ($pr.Days.ContainsKey($tk) -and $pr.Days[$tk].ContainsKey($k)) {
                $ts = [string]$pr.Days[$tk][$k]
                $cm = $now.Hour * 60 + $now.Minute
                $c0 = $ts.Substring($cm, 1)
                $c1 = '.'
                if ($cm -gt 0) { $c1 = $ts.Substring($cm - 1, 1) }
                $nowOn = ($c0 -eq '1' -or ($c0 -eq '.' -and $c1 -eq '1'))
            }
            [void]$rows.Add(@{ Key = $k; S = $s; On = $onCount; Last = $last; NowOn = $nowOn })
        }
        $sorted = @($rows | Sort-Object @{ Expression = { if ($_.NowOn) { 0 } else { 1 } } }, @{ Expression = { -[int]$_.On } })
        $rowH = 20
        foreach ($r in $sorted) {
            $nm = [string]$pr.Names[$r.Key]
            if ($nm -eq '') { $nm = [string]$r.Key }
            $g.DrawString($nm, $script:PrF.N, $text, [System.Drawing.RectangleF]::new(12, [single]($y + 2), [single]($labelW - 10), 16))
            $g.FillRectangle($nodeB, $bx, ($y + 3), $bw, ($rowH - 6))
            $len = $r.S.Length
            foreach ($m in [regex]::Matches($r.S, '1+|0+')) {
                $x1 = $bx + [int]([double]$bw * $m.Index / $len)
                $x2 = $bx + [int]([double]$bw * ($m.Index + $m.Length) / $len)
                $wd = [Math]::Max(1, $x2 - $x1)
                if ($m.Value[0] -eq [char]'1') { $g.FillRectangle($okB, $x1, ($y + 3), $wd, ($rowH - 6)) }
                else { $g.FillRectangle($offB, $x1, ($y + 7), $wd, ($rowH - 14)) }
            }
            $info = 'not seen'
            if ($r.NowOn) { $info = 'online now' }
            elseif ($r.Last -ge 0) {
                $t = $start.AddMinutes($r.Last)
                if ($days -eq 7) { $info = 'last ' + $t.ToString('ddd HH:mm') } else { $info = 'last ' + $t.ToString('HH:mm') }
            }
            $hours = [Math]::Round($r.On / 60.0, 1)
            $g.DrawString(('{0}  {1}h' -f $info, $hours), $script:PrF.S, $sub, [single]($bx + $bw + 8), [single]($y + 3))
            $y += $rowH
        }
        if ($sorted.Count -eq 0) { $g.DrawString('No devices recorded in this period yet.', $script:PrF.N, $sub, 12, $y) ; $y += 20 }
        Invoke-NtDrawScanlines -Graphics $g
        return ($y + 20)
    } finally {
        $text.Dispose(); $sub.Dispose(); $okB.Dispose(); $offB.Dispose(); $nodeB.Dispose(); $gridP.Dispose()
    }
}

# ============================================================================ tab

function New-NtPresenceTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $script:PrState = $State
    $page = New-Object System.Windows.Forms.TabPage
    $page.Text = 'Device timeline'
    $page.BackColor = Get-NtColor 'Back'
    $bar = New-Object System.Windows.Forms.FlowLayoutPanel
    $bar.Dock = [System.Windows.Forms.DockStyle]::Top
    $bar.Height = 38
    $bar.Padding = New-Object System.Windows.Forms.Padding(6, 6, 6, 0)
    $bar.BackColor = Get-NtColor 'Node'
    $b24 = New-Object System.Windows.Forms.Button
    $b24.Text = 'Last 24 hours'
    $b24.AutoSize = $true
    $b7 = New-Object System.Windows.Forms.Button
    $b7.Text = 'Last 7 days'
    $b7.AutoSize = $true
    $bar.Controls.AddRange(@($b24, $b7))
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
            $st = Resolve-NtViewState $script:PrState
            $sc = $st.PresUi.Scroll
            [void](Invoke-NtCachedPaint $sender $e {
                param($g)
                $s = Get-NtUiScale
                $wPx = [Math]::Max(400, $sc.ClientSize.Width - [System.Windows.Forms.SystemInformation]::VerticalScrollBarWidth)
                $wl = [int][Math]::Max(700, $wPx / $s)
                $g.ScaleTransform([single]$s, [single]$s)
                $h = Invoke-NtDrawPresence -State $st -Graphics $g -Width $wl -Height ([int]($sc.ClientSize.Height / $s))
                $w = [int]($wl * $s)
                $h = [Math]::Max([int]([int]$h * $s), $sc.ClientSize.Height)
                if ($sender.Width -ne $w -or $sender.Height -ne $h) { $sender.Size = New-Object System.Drawing.Size($w, $h) }
            })
        } catch { Write-NtLog -Level Error -Message ('Paint (device timeline): {0}' -f $_.Exception.Message) }
    })
    $scroll.Add_Resize({ param($sender, $e) try { $sender.Controls[0].Invalidate() } catch { } })
    $b24.Add_Click({ try { (Resolve-NtViewState $script:PrState).Pres.Mode = '24h'; $script:PrState.PresUi.Canvas.Invalidate() } catch { } })
    $b7.Add_Click({ try { (Resolve-NtViewState $script:PrState).Pres.Mode = '7d'; $script:PrState.PresUi.Canvas.Invalidate() } catch { } })
    $State.PresUi = @{ Page = $page; Scroll = $scroll; Canvas = $canvas }
    $page
}

function New-NtPresenceBitmap {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [int]$Width = 1200)
    $probe = New-Object System.Drawing.Bitmap($Width, 200)
    $g = [System.Drawing.Graphics]::FromImage($probe)
    $h = 400
    try { $h = [int](Invoke-NtDrawPresence -State $State -Graphics $g -Width $Width -Height 200) } finally { $g.Dispose(); $probe.Dispose() }
    $bmp = New-Object System.Drawing.Bitmap($Width, [Math]::Max(200, $h))
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try { [void](Invoke-NtDrawPresence -State $State -Graphics $g -Width $Width -Height $h) } finally { $g.Dispose() }
    $bmp
}

Export-ModuleMember -Function Get-NtUptimeBoard, Initialize-NtPresence, Save-NtPresence, Update-NtPresence, Invoke-NtDrawPresence, New-NtPresenceTab, New-NtPresenceBitmap
