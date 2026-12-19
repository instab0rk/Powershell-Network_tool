# NetTool.Models
# Data shapes. Every object is built by a factory with non-null defaults, so the rest of the
# tool can read properties without null checks. ASCII only.

Import-Module (Join-Path $PSScriptRoot 'NetTool.Core.psm1') -DisableNameChecking

function New-NtDevice {
    [CmdletBinding()]
    param(
        [string]$Role = 'Host',        # Host | Gateway | This PC
        [string]$IP = '',
        [string]$Mac = '',
        [string]$Name = '',
        [string]$ArpState = '',
        [bool]$Alive = $false,
        [int]$Ttl = 0
    )
    [pscustomobject]@{
        Role      = $Role
        IP        = $IP
        Mac       = $Mac
        Name      = $Name
        ArpState  = $ArpState
        Alive     = $Alive
        Ttl       = $Ttl
        IsNew     = $false
        FirstSeen = ''
        Key       = ('{0}|{1}' -f $IP, $Mac)
    }
}

function New-NtPublicInfo {
    [CmdletBinding()]
    param([string]$IP = '', [string]$Org = '', [string]$Location = '')
    [pscustomobject]@{
        IP       = $IP
        Org      = $Org
        Location = $Location
        Found    = (-not [string]::IsNullOrEmpty($IP))
    }
}

# Hub is always set: the gateway when there is one, otherwise this PC.
function New-NtSubnet {
    [CmdletBinding()]
    param(
        [string]$Interface = '',
        [string]$Cidr = '',
        $Gateway = $null,
        [Parameter(Mandatory)]$Self,
        [object[]]$Hosts = @()
    )
    $hub = if ($null -ne $Gateway) { $Gateway } else { $Self }
    [pscustomobject]@{
        Interface  = $Interface
        Cidr       = $Cidr
        Gateway    = $Gateway
        HasGateway = ($null -ne $Gateway)
        Self       = $Self
        Hub        = $hub
        Hosts      = @($Hosts | Where-Object { $null -ne $_ })
    }
}

function New-NtTopology {
    [CmdletBinding()]
    param(
        [object[]]$Subnets = @(),
        $Public = $null,
        [bool]$PublicLooked = $false,
        [string[]]$DnsServers = @()
    )
    if ($null -eq $Public) { $Public = New-NtPublicInfo }
    [pscustomobject]@{
        Subnets      = @($Subnets | Where-Object { $null -ne $_ })
        Public       = $Public
        PublicLooked = $PublicLooked
        DnsServers   = @($DnsServers | Where-Object { -not [string]::IsNullOrEmpty($_) })
    }
}

# ---- name cache --------------------------------------------------------------------------
# Method is one of: pending | none | local | <resolution method name>

function New-NtNameEntry {
    [CmdletBinding()]
    param([string]$Name = '', [string]$Method = 'pending', [int]$Tried = 0, [string]$Others = '')
    @{ Name = $Name; Method = $Method; Tried = $Tried; Last = [DateTime]::UtcNow; Others = $Others }
}

# Always returns an entry, never $null.
function Get-NtNameEntry {
    [CmdletBinding()]
    param($Cache, $Device)
    if ($null -eq $Device) { return (New-NtNameEntry -Method 'none') }
    if ((Get-NtProp $Device 'Role' '') -eq 'This PC') {
        return (New-NtNameEntry -Name ([string](Get-NtProp $Device 'Name' '')) -Method 'local')
    }
    $key = [string](Get-NtProp $Device 'Key' '')
    if ($null -ne $Cache -and $key -ne '' -and $Cache.ContainsKey($key)) {
        $e = $Cache[$key]
        if ($null -ne $e) { return $e }
    }
    New-NtNameEntry -Method 'pending'
}

# ---- shared GUI state --------------------------------------------------------------------
# One hashtable holds everything the GUI, the layout and the renderer share. Every key exists
# from the start. Keys that may be $null by design: Selected, Hover, LiveNic.

function New-NtState {
    [CmdletBinding()]
    param([int]$Interval = 30, [string]$ProbeHost = '1.1.1.1')
    @{
        Interval     = $Interval
        ProbeHost    = $ProbeHost
        Clock        = [System.Diagnostics.Stopwatch]::StartNew()
        Sync         = [hashtable]::Synchronized(@{ Status = ''; CacheVer = 0 })
        Cache        = [hashtable]::Synchronized(@{})

        # discovery results
        Topology     = (New-NtTopology)
        HasData      = $false
        Public       = (New-NtPublicInfo)
        PubTime      = [DateTime]::MinValue
        DnsServers   = [string[]]@()
        ScanNo       = 0
        ScanStart    = (Get-Date)
        NextScan     = [DateTime]::MaxValue
        Summary      = 'Starting...'
        Known        = @{}
        RenderedVer  = 0
        LastResCheck = [long]0

        # layout output
        Nodes        = (New-Object System.Collections.ArrayList)
        Lines        = (New-Object System.Collections.ArrayList)
        Captions     = (New-Object System.Collections.ArrayList)
        Selected     = $null
        SelKey       = ''
        Hover        = $null
        LastDetail   = ''

        # live stats
        Stats        = @{}
        TargetIPs    = [string[]]@()
        GwIP         = ''
        Dirty        = $false
        Paused       = $false
        LiveNic      = $null
        LiveAlias    = ''
        LastThru     = [long]-5000
        LastRx       = [long]-1
        LastTx       = [long]-1
        Down         = (New-Object System.Collections.ArrayList)
        Up           = (New-Object System.Collections.ArrayList)

        # extra LAN knowledge (vendor lookup is local; ports/UPnP come from the Intel worker)
        Intel        = @{}
        IntelNets    = @()
        IntelWifi    = @{}
        IntelPortMaps = @{ Found = $false; Maps = @(); Error = 'not scanned yet'; Router = '' }
        Mon          = @{}
        IntelVer     = 0
        IntelTime    = [DateTime]::MinValue

        # filled in by the main script
        Web          = @{}
        Speed        = @{}
        Runspaces    = @{}
        Info         = @{}
        Assistant    = @{}
    }
}


# ---------------------------------------------------------------------------- device inventory keys / labels

# Stable key for a device: its MAC when known, else its IP.
function Get-NtInventoryKey {
    [CmdletBinding()]
    param($Device)
    $mac = ([string](Get-NtProp $Device 'Mac' '')).ToUpper()
    if ($mac -match '^([0-9A-F]{2}[-:]){5}[0-9A-F]{2}$' -and $mac -notmatch '^(00[-:]){5}00$') { return $mac.Replace(':', '-') }
    'IP:' + [string](Get-NtProp $Device 'IP' '')
}

# The user's own name for a device ('' when none).
function Get-NtDeviceLabel {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Device)
    if ($null -eq $Device -or $null -eq $State.Mon -or $null -eq $State.Mon.Inventory) { return '' }
    $key = Get-NtInventoryKey $Device
    if ($State.Mon.Inventory.ContainsKey($key)) { return [string]$State.Mon.Inventory[$key].Label }
    ''
}

Export-ModuleMember -Function Get-NtInventoryKey, Get-NtDeviceLabel, New-NtDevice, New-NtPublicInfo, New-NtSubnet, New-NtTopology,
    New-NtNameEntry, Get-NtNameEntry, New-NtState
