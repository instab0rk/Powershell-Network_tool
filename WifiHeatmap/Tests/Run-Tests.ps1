# Checks the calculations and file handling without a window or Wi-Fi adapter:
#   powershell -ExecutionPolicy Bypass -File Tests\Run-Tests.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:Bad = 0
function Check { param([string]$What, [bool]$Ok, $Got = '') if ($Ok) { Write-Output "ok    $What" } else { $script:Bad++; Write-Output "FAIL  $What   got: $Got" } }

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$refs = @('System.Windows.Forms', 'System.Drawing')
if ($PSVersionTable.PSEdition -eq 'Core') { $refs = @(Get-ChildItem -LiteralPath (Join-Path $PSHOME 'ref') -Filter *.dll | ForEach-Object { $_.FullName }) + @('System.Windows.Forms', 'System.Windows.Forms.Primitives', 'System.Drawing.Common' | ForEach-Object { Join-Path $PSHOME ($_ + '.dll') }) }
if (-not ('WifiMap.HeatEngine' -as [type])) { Add-Type -Path @(Get-ChildItem -LiteralPath (Join-Path $root 'src\Native') -Filter *.cs | ForEach-Object { $_.FullName }) -ReferencedAssemblies $refs }
$data = Join-Path ([IO.Path]::GetTempPath()) ('WifiHeatmapTest_' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
[void](New-Item -ItemType Directory -Path $data)
$global:WmApp = @{ DataDir = $data; Settings = @{}; Project = $null; Demo = $false; Rec = $null; LastPos = $null; BestRuns = $null; Errors = (New-Object System.Collections.ArrayList); View = @{ Run = 0 }; Scale = 1.0 }
foreach ($m in 'Core\Settings', 'Core\Project', 'Wifi\Scanner', 'Wifi\Channels', 'Heatmap\Survey', 'Heatmap\Field', 'Planner\Speed', 'Planner\Planner', 'UI\Controls') { Import-Module (Join-Path $root ('src\{0}.psm1' -f $m)) -DisableNameChecking -Global -Force }
try {
    Import-WmSettings; Reset-WmRecorder
    Check 'channel 36' ([WifiMap.WlanScanner]::FreqToChannel(5180) -eq 36)
    Check 'channel 13' ([WifiMap.WlanScanner]::FreqToChannel(2472) -eq 13)
    Check '6 GHz channel 5' ([WifiMap.WlanScanner]::FreqToChannel(5975) -eq 5 -and [WifiMap.WlanScanner]::FreqToBand(5975) -eq '6')
    Check '"3,5" and "3.5 m" are numbers' ((ConvertTo-WmNumber '3,5') -eq 3.5 -and (ConvertTo-WmNumber '3.5 m') -eq 3.5)
    Check 'text is not a number' ($null -eq (ConvertTo-WmNumber 'abc'))

    # 20 x 10 m with a concrete wall across the middle
    $p = New-WmProject 'Test' 20 10; $global:WmApp.Project = $p; $k = 1 / $p.Mpp
    [void]$p.Walls.Add(@{ X1 = 10 * $k; Y1 = 0.0; X2 = 10 * $k; Y2 = 10 * $k; Mat = 'concrete' })
    $w = Get-WmWallSet '5'; $m = Get-WmModel '5'
    $same = $m.Rssi($w, 2 * $k, 5 * $k, 7 * $k, 5 * $k); $through = $m.Rssi($w, 7 * $k, 5 * $k, 12 * $k, 5 * $k)
    Check 'a concrete wall costs 22 dB' ([Math]::Abs(($same - $through) - 22) -lt 0.01) ($same - $through)

    # walking: two clicks 10 s and 10 m apart, readings at 2.5 s and 5 s, one after the last click
    $t0 = [datetime]::UtcNow.AddSeconds(-20)
    function Scan { param([double]$At, [int]$Rssi) $s = New-Object WifiMap.ScanResult; $s.Start = $t0.AddSeconds($At); $s.End = $s.Start; $s.Full = $true; $r = New-Object WifiMap.ApReading; $r.Ssid = 'He said "hi", ' + [char]0xE6; $r.Bssid = 'AA:BB:CC:DD:EE:01'; $r.Rssi = $Rssi; $r.FreqMHz = 5180; $r.Band = '5'; $s.Readings.Add($r); $s }
    Start-WmMeasure 'walk' 0
    Add-WmMeasurePoint 0 (5 * $k) $t0
    [void](Update-WmRecorder @((Scan 2.5 -50), (Scan 5 -60)))
    Check 'readings wait for the next click' ($p.Samples.Count -eq 0)
    Add-WmMeasurePoint (10 * $k) (5 * $k) $t0.AddSeconds(10)
    Check 'placed by time along the line' ($p.Samples.Count -eq 2 -and [Math]::Abs($p.Samples[0].X / $k - 2.5) -lt 0.01 -and [Math]::Abs($p.Samples[1].X / $k - 5) -lt 0.01) $p.Samples.Count
    [void](Update-WmRecorder @((Scan 9 -65)))
    Check 'a late scan still finds its place' ($p.Samples.Count -eq 3 -and [Math]::Abs($p.Samples[2].X / $k - 9) -lt 0.01)
    [void](Undo-WmMeasure 0)
    Check 'undo takes the last line back' ($p.Samples.Count -eq 0)
    Add-WmMeasurePoint 0 (9 * $k) $t0.AddSeconds(10)
    Check 'and the corrected click places it again' ($p.Samples.Count -eq 3 -and [Math]::Abs($p.Samples[1].Y / $k - 7) -lt 0.01)
    Stop-WmMeasure

    # saving and opening
    $p.Name = 'Test'; Save-WmProject $p; $q = Import-WmProject 'Test'
    Check 'project survives saving' ($q.Samples.Count -eq 3 -and $q.Walls.Count -eq 1 -and $q.Samples[0].R[0].Ssid -ceq $p.Samples[0].R[0].Ssid -and [Math]::Abs($q.Mpp - $p.Mpp) -lt 1e-9 -and $q.Samples[0].T -eq $p.Samples[0].T)

    # heat map
    $f = [WifiMap.HeatEngine]::Interpolate([double[]]@(20, 80), [double[]]@(50, 50), [double[]]@(-40, -80), 100, 100, 100, 100, 70, 2)
    Check 'exact at a measured point' ([Math]::Abs($f[50 * 100 + 20] + 40) -lt 1) $f[5020]
    Check 'halfway in the middle' ([Math]::Abs($f[50 * 100 + 50] + 60) -lt 1.5) $f[5050]
    $f = [WifiMap.HeatEngine]::Interpolate([double[]]@(10), [double[]]@(10), [double[]]@(-40), 100, 100, 100, 100, 20, 2)
    Check 'blank far from any measurement' ([single]::IsNaN($f[9999]))

    # placement: both halves behind concrete need their own access point
    $global:WmApp.Settings.UplinkMbps = 700; $global:WmApp.Settings.SpeedPct = 80; $global:WmApp.Settings.CoverPct = 95
    Start-WmPlan; while (-not (Get-WmPlanJob).Done) { Start-Sleep -Milliseconds 20 }
    $c = Complete-WmPlan; $x = @($p.Aps | ForEach-Object { $_.X / $k } | Sort-Object)
    Check 'one access point on each side of the wall' ($p.Aps.Count -eq 2 -and $x[0] -lt 10 -and $x[1] -gt 10 -and $c -ge 0.95) ($x -join ' ')
    Check 'on different channels' ($p.Aps[0].Channel -ne $p.Aps[1].Channel)

    # calibration finds the values the data was made with
    $rng = New-Object System.Random 1; $d = @(); $wl = @(); $v = @()
    foreach ($i in 1..60) { $a = 1 + 14 * $rng.NextDouble(); $b = @(0, 4, 8, 22)[$i % 4]; $d += $a; $wl += $b; $v += -32 - 27 * [Math]::Log10($a) - 1.4 * $b + 4 * ($rng.NextDouble() - 0.5) }
    $r = [WifiMap.HeatEngine]::Calibrate([double[]]$d, [double[]]$wl, [double[]]$v, (New-Object 'int[]' 60), 1, 2.2)
    Check 'calibration' ([Math]::Abs($r[0] - 2.7) -lt 0.25 -and [Math]::Abs($r[1] - 1.4) -lt 0.1) ($r -join ' ')

    # two transmitters of different strength in the same building
    $gr = [int[]]@(0..59 | ForEach-Object { $_ % 2 }); for ($i = 1; $i -lt 60; $i += 2) { $v[$i] -= 12 }
    $r = [WifiMap.HeatEngine]::Calibrate([double[]]$d, [double[]]$wl, [double[]]$v, $gr, 2, 2.2)
    Check 'calibration tells transmitters apart' ([Math]::Abs($r[0] - 2.7) -lt 0.25 -and [Math]::Abs(($r[3] - $r[4]) - 12) -lt 1.5) ($r -join ' ')

    # speed goal
    $sm = Get-WmSpeedModel; $need = Get-WmTargetDbm
    Check 'the needed signal gives the wanted speed' ([Math]::Abs($sm.Mbps($need, 80) - 560) -lt 1) $need
    Check 'more signal is never slower' (@(-95..-20 | Where-Object { $sm.Mbps($_ + 1, 80) -lt $sm.Mbps($_, 80) }).Count -eq 0)
    $global:WmApp.Settings.UplinkMbps = 5000; $msg = ''; try { Start-WmPlan } catch { $msg = $_.Exception.Message }
    Check 'an impossible goal is refused with the reason' ($msg -like 'Not possible*') $msg

    # a locked access point stays, the search adds one on the other side
    $global:WmApp.Settings.UplinkMbps = 700; $p.Aps.Clear(); [void]$p.Aps.Add(@{ X = 3 * $k; Y = 5 * $k; Name = ''; Auto = $false; Channel = 0; Main = $true })
    Start-WmPlan; while (-not (Get-WmPlanJob).Done) { Start-Sleep -Milliseconds 20 }
    [void](Complete-WmPlan)
    Check 'the fixed access point does not move' ($p.Aps[0].Main -and [Math]::Abs($p.Aps[0].X / $k - 3) -lt 0.01 -and $p.Aps.Count -eq 2 -and $p.Aps[1].X / $k -gt 10) $p.Aps.Count
} finally { Remove-Item -LiteralPath $data -Recurse -Force -ErrorAction SilentlyContinue }
Write-Output ''
Write-Output $(if ($script:Bad -eq 0) { 'All tests passed.' } else { "$($script:Bad) test(s) failed." })
