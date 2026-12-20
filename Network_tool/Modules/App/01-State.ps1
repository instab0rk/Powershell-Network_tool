# Network_tool.ps1, part 01 - State: settings, runspaces, history, theme colours and the app icon.
# Dot-sourced in order by Network_tool.ps1: it runs in the script's own scope, so its variables
# and functions are shared with every other part. Not meant to be run on its own. ASCII only.

# ------------------------------------------------------------------ state
Set-SplashText 'reading settings and history...'
$State = New-NtState -Interval $Interval -ProbeHost $ProbeHost
$State.Runspaces = @{
    Scan    = (New-NtRunspace)
    Resolve = (New-NtRunspace)
    Misc    = (New-NtRunspace)
    Speed   = (New-NtRunspace)
    Intel   = (New-NtRunspace)
    Health  = (New-NtRunspace)
    Wifi    = (New-NtRunspace)
    History = (New-NtRunspace)
    Checks  = (New-NtRunspace)
    Security = (New-NtRunspace)
    SecIntel = (New-NtRunspace)
    SecWatch = (New-NtRunspace)
    Mdns    = (New-NtRunspace)
    Route   = (New-NtRunspace)
    Bt      = (New-NtRunspace)
    Poe     = (New-NtRunspace)
    Guard   = (New-NtRunspace)
}
$State.Mdns = @{}

# monitoring: Data folder holds devices.json, services.json, speed-history.csv, outages.csv, alerts.log
$dataDir = Join-Path $root 'Data'
Initialize-NtMonitor -State $State -DataDir $dataDir

# settings: Data\settings.json over defaults; launch parameters given explicitly win for this session
$overrides = @{}
if ($PSBoundParameters.ContainsKey('Interval')) { $overrides['ScanInterval'] = $Interval }
if ($PSBoundParameters.ContainsKey('ProbeHost')) { $overrides['ProbeHost'] = $ProbeHost }
if ($PSBoundParameters.ContainsKey('SpeedTestHours')) { $overrides['SpeedTestHours'] = $SpeedTestHours }
[void](Initialize-NtAppSettings -State $State -Overrides $overrides)
if ([double]$State.Settings.SpeedTestHours -le 0) { $State.Settings.SpeedTestHours = 24 }
if ([int]$State.Settings.ScanInterval -lt 10) { $State.Settings.ScanInterval = 30 }
$State.ProbeHost = [string]$State.Settings.ProbeHost
try { Initialize-NtPresence -State $State } catch { Write-NtLog -Level Warn -Message ('Device timeline: {0}' -f $_.Exception.Message) }
$State.Hooks = @{}
$State.Sched = @{ NextAutoSpeed = (Get-Date).AddHours([double]$State.Settings.SpeedTestHours); AppliedHours = [double]$State.Settings.SpeedTestHours }
$libDir = $WebView2Dir
if (-not $libDir) { $libDir = Join-Path $root 'Libs\WebView2' }
$userData = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'NetworkTool\WebView2'
$State.Web = New-NtWebState -LibDir $libDir -UserDataFolder $userData
$State.Web.Runspace = $State.Runspaces.Misc

$script:ScanJob = $null
$script:ResJob = $null
$script:IntelJob = $null
$script:MdnsJob = $null
$script:RouteJob = $null
$script:NextRoute = (Get-Date).AddMinutes(2)
$script:BtJob = $null
$script:NextBt = (Get-Date).AddMinutes(1)
$script:NextPoe = (Get-Date).AddMinutes(1)
$script:PoeJob = $null
$script:LastArpGuard = [DateTime]::MinValue
$script:LocTold = $false
$script:NetIdNext = (Get-Date).AddSeconds(20)
$script:NetIdForce = $false
$script:NetIdPending = $false
$script:HistStale = $false
$script:LastBookmark = [DateTime]::MinValue
$script:LastMdns = [DateTime]::MinValue
$script:FirstDataAt = [DateTime]::MinValue
$script:LastIntel = [DateTime]::MinValue
$script:LogShown = -1
$script:HealthJob = $null
$script:WifiJob = $null
$script:LastHealth = [DateTime]::MinValue
$script:LastWifi = [DateTime]::MinValue
$script:LastNets = [DateTime]::MinValue
$script:SpeedTrigger = 'Manual'
$script:SpeedWasRunning = $false
$script:LastSecondBit = 0
$script:HistJob = $null
$script:ChecksJob = $null
$script:LastChecks = (Get-Date).AddSeconds(-240)       # first network checks about a minute after start
$script:LastMtu = [DateTime]::MinValue
$script:TrayHintShown = $false
$script:NetSigInit = $false
$script:NetSig = ''              # adapters / IPs / gateways last seen (network-change detection)
$script:NetSigPending = '<none>'
$script:NetSigSince = [DateTime]::MinValue
$script:NetSigTick = [DateTime]::MinValue
$script:LastSsid = ''
$script:RescanNow = $false
$script:LinkErrShown = $false
$script:ReallyExit = $false

# vendor lookup: Data\oui.tsv (downloaded IEEE list, refreshed every 60 days), else oui.txt next to
# the script, else the small built-in table
$ouiTsv = Join-Path $dataDir 'oui.tsv'
if (Test-Path -LiteralPath $ouiTsv) { [void](Get-NtVendor -Mac '' -OuiPath $ouiTsv) }
else { [void](Get-NtVendor -Mac '' -OuiPath (Join-Path $root 'oui.txt')) }
$script:OuiJob = $null
$script:OuiRs = $null
$script:OuiTried = $false

Write-NtLog ('Network tool started (PowerShell {0}, root {1})' -f $PSVersionTable.PSVersion, $root)
