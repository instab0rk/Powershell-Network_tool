# Settings: defaults, loading and saving (Data\settings.json), and the error log.

$script:Defaults = [ordered]@{
    Theme        = 'amber'
    Colours      = 'classic'     # heat map colours: classic (red-green) or viridis (colour-blind safe)
    Opacity      = 60            # heat map strength, percent
    RadiusM      = 6.0           # a measurement colours the map this many metres around it
    TintPlan     = $true         # recolour the floor plan to the theme on screen
    Beep         = $true         # sound when a standing measurement is done
    UplinkMbps   = 500           # speed of the internet line
    UplinkSet    = $false        # $true once you have typed it
    SpeedPct     = 80            # wanted everywhere, percent of the uplink
    CoverPct     = 98            # placement search stops when this share of the floor reaches the goal
    WidthMHz     = 80            # channel width on 5 and 6 GHz
    WifiGen      = 6             # Wi-Fi 5, 6 or 7
    Streams      = 2             # antennas in phones and laptops
    ColourBy     = 'speed'       # speed (share of the uplink) or signal (dBm)
    AutoSuggest  = $true         # suggest places as soon as a walk is finished
    MaxAps       = 6
    PlanBand     = '5'
    Power24      = 20            # transmit power (EIRP) of the access points you plan to buy, dBm
    Power5       = 23
    Power6       = 23
    TestOffset   = 0             # how many dB stronger the real access point is than the test device
    Adapter      = ''
    LastProject  = ''
    FullScreen   = $false
}

function Get-WmSettingsPath { Join-Path $global:WmApp.DataDir 'settings.json' }

function Import-WmSettings {
    $s = @{}
    foreach ($k in $script:Defaults.Keys) { $s[$k] = $script:Defaults[$k] }
    $f = Get-WmSettingsPath
    if (Test-Path -LiteralPath $f) {
        try {
            $o = Get-Content -Raw -LiteralPath $f -Encoding UTF8 | ConvertFrom-Json
            foreach ($q in $o.PSObject.Properties) {
                if (-not $s.ContainsKey($q.Name) -or $null -eq $q.Value) { continue }
                try { $s[$q.Name] = [System.Management.Automation.LanguagePrimitives]::ConvertTo($q.Value, $script:Defaults[$q.Name].GetType()) } catch { }
            }
        } catch { Write-WmLog ('settings.json could not be read, using defaults: ' + $_.Exception.Message) }
    }
    $global:WmApp.Settings = $s
}

function Export-WmSettings {
    try {
        $o = [ordered]@{}
        foreach ($k in $script:Defaults.Keys) { $o[$k] = $global:WmApp.Settings[$k] }
        $o | ConvertTo-Json | Set-Content -LiteralPath (Get-WmSettingsPath) -Encoding UTF8
    } catch { Write-WmLog ('settings.json could not be saved: ' + $_.Exception.Message) }
}

function Get-WmSettingDefault { param([string]$Name) $script:Defaults[$Name] }

function Write-WmLog {
    param([string]$Text)
    try {
        $f = Join-Path $global:WmApp.DataDir 'log.txt'
        if ((Test-Path -LiteralPath $f) -and (Get-Item -LiteralPath $f).Length -gt 1MB) { Remove-Item -LiteralPath $f -Force }
        Add-Content -LiteralPath $f -Value ('{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Text) -Encoding UTF8
    } catch { }
}

# Used in every event handler: an error is logged and shown in the status line, never swallowed.
function Write-WmError {
    param([string]$Where, $ErrorRecord)
    $m = '{0}: {1}' -f $Where, $ErrorRecord.Exception.Message
    Write-WmLog ($m + ' | ' + ([string]$ErrorRecord.InvocationInfo.PositionMessage -replace '\s+', ' '))
    [void]$global:WmApp.Errors.Add($m)
    if ($global:WmApp.SetStatus) { & $global:WmApp.SetStatus $m 'Bad' }
}

Export-ModuleMember -Function *-Wm*
