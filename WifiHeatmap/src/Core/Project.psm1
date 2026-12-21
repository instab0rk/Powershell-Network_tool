# A project is one floor: the plan, walls, measurements, test positions and planned access points.
# Stored in Data\Projects\<name>\ as project.json, plan.png and samples.csv.

$script:Inv = [System.Globalization.CultureInfo]::InvariantCulture

function Get-WmProjectsDir {
    $d = Join-Path $global:WmApp.DataDir 'Projects'
    if (-not (Test-Path -LiteralPath $d)) { [void](New-Item -ItemType Directory -Path $d -Force) }
    $d
}

function ConvertTo-WmFileName {
    param([string]$Name)
    $n = $Name
    foreach ($c in [IO.Path]::GetInvalidFileNameChars()) { $n = $n.Replace([string]$c, '_') }
    $n.Trim().TrimEnd('.')
}

function Get-WmProjectNames {
    @(Get-ChildItem -LiteralPath (Get-WmProjectsDir) -Directory -ErrorAction SilentlyContinue |
        Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'project.json') } |
        Sort-Object Name | ForEach-Object { $_.Name })
}

function New-WmProject {
    param([string]$Name = 'My floor', [double]$WidthM = 20, [double]$HeightM = 14)
    $base = ConvertTo-WmFileName $Name
    if ($base -eq '') { $base = 'My floor' }
    $n = $base; $i = 2
    while (Test-Path -LiteralPath (Join-Path (Get-WmProjectsDir) $n)) { $n = '{0} {1}' -f $base, $i; $i++ }
    $p = @{
        Name = $n; Width = 1000; Height = 700; Mpp = 0.0; Image = $null; Blank = $true
        Walls   = New-Object System.Collections.ArrayList      # X1 Y1 X2 Y2 Mat
        Areas   = New-Object System.Collections.ArrayList      # X Y W H
        Samples = New-Object System.Collections.ArrayList      # X Y T Run Full Grp R
        Runs    = New-Object System.Collections.ArrayList      # Id Name X Y Ssid
        Aps     = New-Object System.Collections.ArrayList      # X Y Name Auto Channel Main
        Model   = $null                                        # calibration: N K Err Points, and MainA .. of the locked access point
        Demo    = $false; NextGrp = 1; Version = 0
    }
    Set-WmBlankPlan $p $WidthM $HeightM
    $p
}

# An empty sheet of a known size, for buildings without a drawing.
function Set-WmBlankPlan {
    param($Project, [double]$WidthM, [double]$HeightM)
    $px = 1400.0 / [Math]::Max($WidthM, $HeightM)
    $Project.Width = [int]($WidthM * $px); $Project.Height = [int]($HeightM * $px)
    $Project.Mpp = 1.0 / $px
    if ($null -ne $Project.Image) { $Project.Image.Dispose() }
    $Project.Image = $null; $Project.Blank = $true
}

# Takes over a picture as floor plan. Very large pictures are scaled down (faster, same result).
function Set-WmPlanImage {
    param($Project, [System.Drawing.Image]$Image)
    $k = [Math]::Min(1.0, 2200.0 / [Math]::Max($Image.Width, $Image.Height))
    $w = [Math]::Max(1, [int]($Image.Width * $k)); $h = [Math]::Max(1, [int]($Image.Height * $k))
    $b = New-Object System.Drawing.Bitmap $w, $h, ([System.Drawing.Imaging.PixelFormat]::Format32bppPArgb)
    $g = [System.Drawing.Graphics]::FromImage($b)
    try {
        $g.Clear([System.Drawing.Color]::White)
        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g.DrawImage($Image, 0, 0, $w, $h)
    } finally { $g.Dispose() }
    if ($null -ne $Project.Image) { $Project.Image.Dispose() }
    $Project.Image = $b; $Project.Width = $w; $Project.Height = $h; $Project.Mpp = 0.0; $Project.Blank = $false
}

function Clear-WmProjectMarks {
    param($Project)
    foreach ($k in 'Walls', 'Areas', 'Samples', 'Runs', 'Aps') { $Project[$k].Clear() }
    $Project.Model = $null
}

function Get-WmProjectDir { param($Project) Join-Path (Get-WmProjectsDir) $Project.Name }

function ConvertTo-WmCsvField {
    param([string]$Text)
    if ($Text -match '[",\r\n]') { return '"' + $Text.Replace('"', '""') + '"' }
    $Text
}

# One line per access point heard, so the file can also be opened in Excel.
function Export-WmSamples {
    param($Project, [string]$Path)
    $sw = New-Object System.IO.StreamWriter($Path, $false, (New-Object System.Text.UTF8Encoding $true))
    try {
        $sw.WriteLine('Sample,TimeUtc,X,Y,XMetres,YMetres,Run,FullScan,Group,Bssid,Ssid,Rssi,FreqMHz,WidthMHz')
        $n = 0
        foreach ($s in $Project.Samples) {
            $n++
            $xm = ''; $ym = ''
            if ($Project.Mpp -gt 0) { $xm = ($s.X * $Project.Mpp).ToString('F2', $script:Inv); $ym = ($s.Y * $Project.Mpp).ToString('F2', $script:Inv) }
            $head = '{0},{1},{2},{3},{4},{5},{6},{7},{8},' -f $n, $s.T.ToString('o', $script:Inv), $s.X.ToString('F1', $script:Inv), $s.Y.ToString('F1', $script:Inv), $xm, $ym, $s.Run, [int]$s.Full, $s.Grp
            if (@($s.R).Count -eq 0) { $sw.WriteLine($head + ',,,,'); continue }
            foreach ($r in $s.R) { $sw.WriteLine($head + $r.Bssid + ',' + (ConvertTo-WmCsvField $r.Ssid) + ',' + $r.Rssi + ',' + $r.FreqMHz + ',' + $r.WidthMHz) }
        }
    } finally { $sw.Dispose() }
}

function Import-WmSamples {
    param($Project, [string]$Path)
    $Project.Samples.Clear()
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $cur = $null; $id = ''; $list = $null
    foreach ($q in (Import-Csv -LiteralPath $Path -Encoding UTF8)) {
        if ($q.Sample -ne $id) {
            if ($null -ne $cur) { $cur.R = $list.ToArray() }
            $id = $q.Sample
            $list = New-Object System.Collections.Generic.List[object]
            $cur = @{
                X = [double]::Parse($q.X, $script:Inv); Y = [double]::Parse($q.Y, $script:Inv)
                T = [datetime]::Parse($q.TimeUtc, $script:Inv, [System.Globalization.DateTimeStyles]::RoundtripKind)
                Run = [int]$q.Run; Full = ($q.FullScan -eq '1'); Grp = [int]$q.Group; R = @()
            }
            [void]$Project.Samples.Add($cur)
            if ($cur.Grp -ge $Project.NextGrp) { $Project.NextGrp = $cur.Grp + 1 }
        }
        if ($q.Bssid -ne '') {
            $r = New-Object WifiMap.ApReading
            $r.Bssid = $q.Bssid; $r.Ssid = $q.Ssid; $r.Rssi = [int]$q.Rssi; $r.FreqMHz = [int]$q.FreqMHz; $r.WidthMHz = [int]$q.WidthMHz      # 0 in files from before the speed goal
            $r.Band = [WifiMap.WlanScanner]::FreqToBand($r.FreqMHz); $r.Channel = [WifiMap.WlanScanner]::FreqToChannel($r.FreqMHz)
            $list.Add($r)
        }
    }
    if ($null -ne $cur) { $cur.R = $list.ToArray() }
}

function Save-WmProject {
    param($Project)
    $dir = Get-WmProjectDir $Project
    if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
    $o = [ordered]@{
        Format = 1; Name = $Project.Name; Width = $Project.Width; Height = $Project.Height; MetresPerPixel = $Project.Mpp
        Demo = $Project.Demo; Blank = $Project.Blank
        Walls = [object[]]$Project.Walls.ToArray(); Areas = [object[]]$Project.Areas.ToArray(); Runs = [object[]]$Project.Runs.ToArray(); Aps = [object[]]$Project.Aps.ToArray(); Model = $Project.Model
    }
    # write to a temporary file first: a crash in the middle cannot damage the old project
    $f = Join-Path $dir 'project.json'
    $o | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath ($f + '.tmp') -Encoding UTF8
    Move-Item -LiteralPath ($f + '.tmp') -Destination $f -Force
    $c = Join-Path $dir 'samples.csv'
    Export-WmSamples $Project ($c + '.tmp')
    Move-Item -LiteralPath ($c + '.tmp') -Destination $c -Force
    $img = Join-Path $dir 'plan.png'
    if ($null -ne $Project.Image) { $Project.Image.Save($img, [System.Drawing.Imaging.ImageFormat]::Png) }
    elseif (Test-Path -LiteralPath $img) { Remove-Item -LiteralPath $img -Force }
    $global:WmApp.Settings.LastProject = $Project.Name
}

function Import-WmProject {
    param([string]$Name)
    $dir = Join-Path (Get-WmProjectsDir) $Name
    $o = Get-Content -Raw -LiteralPath (Join-Path $dir 'project.json') -Encoding UTF8 | ConvertFrom-Json
    $p = New-WmProject 'x'
    $p.Name = $Name; $p.Demo = [bool]$o.Demo
    $img = Join-Path $dir 'plan.png'
    if (Test-Path -LiteralPath $img) {
        $ms = New-Object System.IO.MemoryStream(, [IO.File]::ReadAllBytes($img))
        $i = [System.Drawing.Image]::FromStream($ms)
        try { Set-WmPlanImage $p $i } finally { $i.Dispose(); $ms.Dispose() }
    }
    $p.Width = [int]$o.Width; $p.Height = [int]$o.Height; $p.Mpp = [double]$o.MetresPerPixel; $p.Blank = [bool]$o.Blank
    foreach ($k in 'Walls', 'Areas', 'Runs', 'Aps') {
        foreach ($e in @($o.$k)) {
            if ($null -eq $e) { continue }
            $h = @{}
            foreach ($q in $e.PSObject.Properties) { $h[$q.Name] = $q.Value }
            foreach ($n in 'X', 'Y', 'W', 'H', 'X1', 'Y1', 'X2', 'Y2') { if ($h.ContainsKey($n)) { $h[$n] = [double]$h[$n] } }
            [void]$p[$k].Add($h)
        }
    }
    if ($null -ne $o.Model) {
        $p.Model = @{ N = [double]$o.Model.N; K = [double]$o.Model.K; Err = [double]$o.Model.Err; Points = [int]$o.Model.Points }
        if ([string]$o.Model.MainBssid -ne '') { foreach ($k in 'MainBssid', 'MainSsid', 'MainBand') { $p.Model[$k] = [string]$o.Model.$k }; $p.Model.MainA = [double]$o.Model.MainA; $p.Model.MainChannel = [int]$o.Model.MainChannel }
    }
    Import-WmSamples $p (Join-Path $dir 'samples.csv')
    $p
}

Export-ModuleMember -Function *-Wm*
