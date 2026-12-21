# Live Wi-Fi readings for the window: starts the background scanner, or the simulator in demo mode.

$script:Scanner = $null
$script:DemoNext = [datetime]::MinValue
$script:Rng = New-Object System.Random 7

function Start-WmScanner {
    if ($global:WmApp.Demo) { return }
    if ($null -eq $script:Scanner) { $script:Scanner = New-Object WifiMap.WlanScanner }
    $a = [string]$global:WmApp.Settings.Adapter
    if ($a -ne '') { try { $script:Scanner.WantedAdapter = [Guid]$a } catch { } }
    $script:Scanner.Start()
}

function Stop-WmScanner { if ($null -ne $script:Scanner) { try { $script:Scanner.Dispose() } catch { }; $script:Scanner = $null } }

function Get-WmAdapters {
    if ($null -eq $script:Scanner) { return @() }
    @($script:Scanner.GetAdapters())
}

# Everything that arrived since the last call.
function Receive-WmScans {
    if ($global:WmApp.Demo) { return @(New-WmDemoScans) }
    $out = New-Object System.Collections.ArrayList
    if ($null -ne $script:Scanner) {
        $r = $null
        while ($script:Scanner.Results.TryDequeue([ref]$r)) { [void]$out.Add($r) }
    }
    $out.ToArray()
}

# What to show about the adapter: Text, Colour, Help (longer, what to do), Kind.
function Get-WmWifiState {
    if ($global:WmApp.Demo) { return @{ Kind = 'demo'; Text = 'DEMO - simulated signals'; Colour = 'Gw'; Help = 'Simulated signals: nothing here is measured. Turn demo mode off in the project menu.' } }
    if ($null -eq $script:Scanner) { return @{ Kind = 'stopped'; Text = 'Wi-Fi scanner stopped'; Colour = 'Sub'; Help = '' } }
    $e = [string]$script:Scanner.Error
    switch ($e) {
        'none' { return @{ Kind = $e; Text = 'no Wi-Fi adapter found'; Colour = 'Bad'; Help = 'This PC has no Wi-Fi adapter that Windows can use. A USB Wi-Fi adapter works too.' } }
        'denied' { return @{ Kind = $e; Text = 'Windows blocks Wi-Fi scans - click for help'; Colour = 'Bad'; Help = "Windows only lets programs read Wi-Fi signals when location access is on.`n`nSettings > Privacy & security > Location: turn on 'Location services' and 'Let desktop apps access your location'.`n`nOpen that page now?" } }
        'off' { return @{ Kind = $e; Text = 'Wi-Fi is turned off'; Colour = 'Bad'; Help = 'Turn Wi-Fi on in Windows. You do not need to be connected to a network.' } }
        'service' { return @{ Kind = $e; Text = 'the Windows WLAN service is not running'; Colour = 'Bad'; Help = "Start the service 'WLAN AutoConfig' (wlansvc)." } }
    }
    if ($e -ne '') { return @{ Kind = 'other'; Text = $e; Colour = 'Bad'; Help = $e } }
    $k = $script:Scanner.Link
    if ($k.Connected) { return @{ Kind = 'ok'; Text = ('{0}  {1} dBm' -f $k.Ssid, $k.Rssi); Colour = 'Ok'; Help = ''; Link = $k } }
    @{ Kind = 'ok'; Text = 'scanning (not connected)'; Colour = 'Sub'; Help = '' }
}

function Get-WmLastScan {
    if ($global:WmApp.Demo) { return $script:DemoLast }
    if ($null -eq $script:Scanner) { return $null }
    $script:Scanner.LastScan
}

# ---------------------------------------------------------------- simulator
# Signals come from the same distance-and-walls model as the planner, plus random noise. The
# simulator does not know where you are until you click, so the values are filled in at that point.

$script:DemoLast = $null

function New-WmDemoScans {
    $now = [datetime]::UtcNow
    if ($now -lt $script:DemoNext) { return }
    $script:DemoNext = $now.AddMilliseconds(900)
    $s = New-Object WifiMap.ScanResult
    $s.Start = $now.AddMilliseconds(-800); $s.End = $now; $s.Full = $true
    $p = $global:WmApp.Project
    $x = $p.Width * 0.5; $y = $p.Height * 0.5
    if ($null -ne $global:WmApp.LastPos) { $x = $global:WmApp.LastPos.X; $y = $global:WmApp.LastPos.Y }
    $seen = New-Object WifiMap.ScanResult
    $seen.Start = $s.Start; $seen.End = $s.End; $seen.Full = $true
    foreach ($r in (Get-WmDemoReadings $x $y 0)) { $seen.Readings.Add($r) }
    $script:DemoLast = $seen
    $s
}

function Get-WmDemoNoise { param([double]$Db) $Db * ($script:Rng.NextDouble() + $script:Rng.NextDouble() + $script:Rng.NextDouble() - 1.5) }

function Get-WmDemoReadings {
    param([double]$X, [double]$Y, [int]$Run)
    $p = $global:WmApp.Project
    $w = $p.Width; $h = $p.Height
    $src = New-Object System.Collections.ArrayList
    if ($Run -gt 0) {
        $t = @($p.Runs | Where-Object { $_.Id -eq $Run })[0]
        if ($null -ne $t) { $ssid = [string]$t.Ssid; if ($ssid -eq '') { $ssid = 'TestHotspot' }; [void]$src.Add(@($ssid, '02:00:00:00:00:99', $t.X, $t.Y, 5180, -4)) }
    } else {
        [void]$src.Add(@('DemoNet', '02:00:00:00:01:24', ($w * 0.2), ($h * 0.25), 2437, 0))
        [void]$src.Add(@('DemoNet', '02:00:00:00:01:50', ($w * 0.2), ($h * 0.25), 5180, 0))
        [void]$src.Add(@('DemoNet', '02:00:00:00:02:24', ($w * 0.8), ($h * 0.7), 2462, 0))
        [void]$src.Add(@('DemoNet', '02:00:00:00:02:50', ($w * 0.8), ($h * 0.7), 5500, 0))
    }
    [void]$src.Add(@('Neighbour-1', '02:00:00:00:0A:01', (-0.35 * $w), ($h * 0.4), 2412, 0))
    [void]$src.Add(@('Neighbour-2', '02:00:00:00:0A:02', (1.3 * $w), ($h * 0.1), 5260, 2))
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($a in $src) {
        $band = [WifiMap.WlanScanner]::FreqToBand($a[4])
        $m = Get-WmModel $band -Plain
        $v = $m.Rssi((Get-WmWallSet $band), $a[2], $a[3], $X, $Y) + $a[5] + (Get-WmDemoNoise 3)
        if ($v -lt -92) { continue }
        $r = New-Object WifiMap.ApReading
        $r.Ssid = $a[0]; $r.Bssid = $a[1]; $r.FreqMHz = $a[4]; $r.Band = $band
        $r.Channel = [WifiMap.WlanScanner]::FreqToChannel($a[4]); $r.Security = 'WPA2'
        $r.Rssi = [int][Math]::Max(-92.0, [Math]::Min(-20.0, $v))
        $r.WidthMHz = $(if ($band -eq '2.4') { 20 } else { 80 })
        $out.Add($r)
    }
    $out.ToArray()
}

Export-ModuleMember -Function *-Wm*
