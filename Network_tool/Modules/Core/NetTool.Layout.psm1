# NetTool.Layout
# Turns the discovery result into drawable nodes, connector lines and captions, and builds the
# detail text for a selected node. No drawing happens here, only data. ASCII only.

Add-Type -AssemblyName System.Drawing

Import-Module (Join-Path $PSScriptRoot 'NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Models.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Live.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Intel.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Uptime.psm1') -DisableNameChecking

function New-NtRect {
    [CmdletBinding()]
    param([double]$X, [double]$Y, [double]$W, [double]$H)
    [System.Drawing.Rectangle]::new([int]$X, [int]$Y, [int]$W, [int]$H)
}

# Your own details for a device (Edit details): @{ Label; Group; Room; Note } - empty strings when not set.
function Get-NtUserDetails {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Device)
    $r = @{ Label = ''; Group = ''; Room = ''; Note = '' }
    if ($null -eq $Device) { return $r }
    try { $r.Label = [string](Get-NtDeviceLabel -State $State -Device $Device) } catch { }
    try {
        $ik = Get-NtInventoryKey $Device
        if ($null -ne $State.Mon -and $null -ne $State.Mon.Inventory -and $State.Mon.Inventory.ContainsKey($ik)) {
            $ie = $State.Mon.Inventory[$ik]
            $r.Group = [string]$ie['Group']; $r.Room = [string]$ie['Room']; $r.Note = [string]$ie['Note']
        }
    } catch { }
    $r
}

# Node = hashtable: Kind, Key, Rect, Title, Dim, Sub1, Sub2, ColorName, Alive, IsNew, Device, Tip
function New-NtHostNode {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Device, [Parameter(Mandatory)]$Rect)

    $entry  = Get-NtNameEntry -Cache $State.Cache -Device $Device
    $method = [string](Get-NtProp $entry 'Method' 'pending')
    $intel = Get-NtHostIntel -State $State -Device $Device
    $dim = $false
    $title = ''
    switch ($method) {
        'pending' {
            $title = 'resolving...'
            $dim = $true
            if ($intel.UpnpName -ne '') { $title = $intel.UpnpName; $dim = $false }
        }
        'none' {
            $title = 'Unknown device'
            if (Test-NtPrivateMac ([string]$Device.Mac)) { $title = 'Private-MAC device' }
            $dim = $true
            if ($intel.UpnpName -ne '') {
                $title = $intel.UpnpName
                $dim = $false
            } elseif ($intel.Vendor -ne '') {
                $title = ('{0} device' -f $intel.Vendor)
            }
        }
        default {
            $title = [string](Get-NtDisplayName -State $State -Device $Device -NoLabel).Name
            if ($title -eq '') { $title = [string]$Device.IP }
        }
    }

    $userLabel = Get-NtDeviceLabel -State $State -Device $Device
    if ($userLabel -ne '') { $title = $userLabel; $dim = $false }

    $colorName = 'Ok'
    switch ([string]$Device.Role) {
        'Gateway' { $colorName = 'Gw' }
        'This PC' { $colorName = 'Pc' }
        default   { if ($dim) { $colorName = 'Unk' } }
    }

    $sub2 = [string]$Device.Mac
    if ($intel.Type -ne '') { $sub2 = [string]$intel.Type }
    elseif ($intel.Vendor -ne '') { $sub2 = [string]$intel.Vendor }
    if ($Device.Role -ne 'Host' -and $intel.Type -eq '') { $sub2 = ('{0} | {1}' -f $Device.Role, $Device.Mac).TrimEnd([char[]]' |') }

    # hover text: name, IP, vendor / type, then your own label, group, room and note
    $tip = New-Object System.Collections.ArrayList
    [void]$tip.Add($title)
    [void]$tip.Add(([string]$Device.IP + $(if ([string]$Device.Mac -ne '') { '   ' + [string]$Device.Mac } else { '' })))
    $vt = ('{0} {1}' -f $intel.Vendor, $intel.Type).Trim()
    if ($vt -ne '') { [void]$tip.Add($vt) }
    $ud = Get-NtUserDetails -State $State -Device $Device
    $mine = @()
    if ($ud.Label -ne '' -and $ud.Label -ne $title) { $mine += ('Label: ' + $ud.Label) }
    if ($ud.Group -ne '') { $mine += ('Group: ' + $ud.Group) }
    if ($ud.Room -ne '') { $mine += ('Room:  ' + $ud.Room) }
    if ($ud.Note -ne '') {
        $nt = $ud.Note; if ($nt.Length -gt 200) { $nt = $nt.Substring(0, 199) + '...' }
        $mine += ('Note:  ' + (($nt -replace "`r", '') -replace "`n", "`n       "))
    }
    if ($mine.Count -gt 0) { [void]$tip.Add(''); foreach ($m in $mine) { [void]$tip.Add($m) } }
    [void]$tip.Add('')
    [void]$tip.Add('Click for details, right-click for actions')

    @{
        Kind      = 'Host'
        Key       = [string]$Device.IP
        Rect      = $Rect
        Title     = $title
        Dim       = $dim
        Sub1      = [string]$Device.IP
        Sub2      = $sub2
        ColorName = $colorName
        Alive     = [bool]$Device.Alive
        IsNew     = [bool]$Device.IsNew
        Icon      = $(try { Get-NtDeviceIcon -State $State -Device $Device -Intel $intel } catch { '' })
        Device    = $Device
        Tip       = (@($tip) -join "`n")
    }
}

# Side-panel text for a node. Safe with $null.
function Get-NtNodeDetail {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Node)
    if ($null -eq $Node) { return '' }

    if ((Get-NtProp $Node 'Kind' '') -eq 'Internet') {
        $p = $State.Public
        $lines = @(
            ('Public IP: {0}' -f $(if ($p.Found) { $p.IP } else { '(unknown)' })),
            ('ISP / org: {0}' -f $p.Org),
            ('Location:  {0}' -f $p.Location),
            ('Probe:     {0}' -f $State.ProbeHost),
            ('DNS:       {0}' -f ((@($State.DnsServers) -join ', ')))
        )
        return ($lines -join "`r`n")
    }

    $d = Get-NtProp $Node 'Device' $null
    if ($null -eq $d) { return '' }

    $entry = Get-NtNameEntry -Cache $State.Cache -Device $d
    $method = [string](Get-NtProp $entry 'Method' 'pending')
    $via = $method
    if ($method -eq 'pending') { $via = 'in progress...' }
    if ($method -eq 'none') { $via = 'not found (tried {0}x)' -f (ConvertTo-NtInt (Get-NtProp $entry 'Tried' 0) 0) }
    $disp = Get-NtDisplayName -State $State -Device $d -NoLabel
    $name = [string]$disp.Name
    if ($name -eq '') { $name = '-' }
    if ($disp.Source -ne '' -and $disp.Source -ne $method) { $via = $disp.Source }

    $stat = $null
    if ($State.Stats.ContainsKey([string]$d.IP)) { $stat = $State.Stats[[string]$d.IP] }
    $sum = Get-NtStatSummary $stat
    $ttl = $sum.Ttl
    if ($ttl -le 0) { $ttl = [int]$d.Ttl }

    $macNote = ''
    if (Test-NtPrivateMac ([string]$d.Mac)) { $macNote = '  (randomized)' }
    $intel = Get-NtHostIntel -State $State -Device $d

    $lines = New-Object System.Collections.ArrayList
    # your own details first (right-click -> Edit details)
    $ud = Get-NtUserDetails -State $State -Device $d
    [void]$lines.Add('MY DETAILS (right-click the device -> Edit details)')
    [void]$lines.Add(('Label:      {0}' -f $(if ($ud.Label -ne '') { $ud.Label } else { '-' })))
    [void]$lines.Add(('Group:      {0}' -f $(if ($ud.Group -ne '') { $ud.Group } else { '-' })))
    [void]$lines.Add(('Room:       {0}' -f $(if ($ud.Room -ne '') { $ud.Room } else { '-' })))
    if ($ud.Note -ne '') {
        $first = $true
        foreach ($nl in ($ud.Note -split "`r?`n")) { [void]$lines.Add(('{0}{1}' -f $(if ($first) { 'Note:       ' } else { '            ' }), $nl)); $first = $false }
    } else { [void]$lines.Add('Note:       -') }
    [void]$lines.Add('')
    [void]$lines.Add(('Role:       {0}' -f $d.Role))
    [void]$lines.Add(('Name:       {0}' -f $name))
    if ([string]$disp.Note -ne '') { [void]$lines.Add(('Note:       {0}' -f $disp.Note)) }
    $others = [string](Get-NtProp $entry 'Others' '')
    if ($others -ne '') { [void]$lines.Add(('Also seen:  {0}' -f $others)) }
    [void]$lines.Add(('IP:         {0}' -f $d.IP))
    [void]$lines.Add(('MAC:        {0}{1}' -f $d.Mac, $macNote))
    $vendor = $intel.Vendor
    if ($vendor -eq '') { $vendor = '-' }
    [void]$lines.Add(('Vendor:     {0}' -f $vendor))
    if ($intel.Type -ne '') { [void]$lines.Add(('Looks like: {0}' -f $intel.Type)) }
    [void]$lines.Add(('Resolved:   {0}' -f $via))
    [void]$lines.Add(('ARP state:  {0}' -f $d.ArpState))
    [void]$lines.Add(('OS hint:    {0}' -f (Get-NtOsHint $ttl)))
    $invKey = Get-NtInventoryKey $d
    if ($null -ne $State.Mon -and $null -ne $State.Mon.Inventory -and $State.Mon.Inventory.ContainsKey($invKey)) {
        [void]$lines.Add(('First seen: {0} (ever)' -f ([DateTime]$State.Mon.Inventory[$invKey].FirstSeen).ToString('yyyy-MM-dd HH:mm')))
    } else {
        [void]$lines.Add(('First seen: {0}' -f $d.FirstSeen))
    }

    # services found by the port probe and UPnP
    [void]$lines.Add('')
    if ($State.Intel.ContainsKey([string]$d.IP)) {
        if ($intel.PortText -ne '') { [void]$lines.Add(('Open ports: {0}' -f $intel.PortText)) }
        $flags = Get-NtExposure -Ports $intel.Ports -Role ([string]$d.Role)
        if (@($flags).Count -gt 0) { [void]$lines.Add(('Risk:       {0}' -f (@($flags) -join ', '))) }
        else { [void]$lines.Add('Open ports: none found') }
    } else {
        [void]$lines.Add('Open ports: scanning...')
    }
    if ([string]$intel.MdnsServices -ne '' -or [string]$intel.MdnsName -ne '') {
        [void]$lines.Add('Announces (mDNS):')
        if ([string]$intel.MdnsName -ne '')  { [void]$lines.Add(('  name:     {0}' -f $intel.MdnsName)) }
        if ([string]$intel.MdnsModel -ne '') { [void]$lines.Add(('  model:    {0}' -f $intel.MdnsModel)) }
        if ([string]$intel.MdnsServices -ne '') { [void]$lines.Add(('  services: {0}' -f $intel.MdnsServices)) }
    }
    if ($intel.UpnpName -ne '' -or $intel.UpnpModel -ne '' -or $intel.UpnpServer -ne '') {
        [void]$lines.Add('UPnP:')
        if ($intel.UpnpName -ne '')   { [void]$lines.Add(('  name:  {0}' -f $intel.UpnpName)) }
        if ($intel.UpnpMaker -ne '')  { [void]$lines.Add(('  maker: {0}' -f $intel.UpnpMaker)) }
        if ($intel.UpnpModel -ne '')  { [void]$lines.Add(('  model: {0}' -f $intel.UpnpModel)) }
        if ($intel.UpnpServer -ne '') { [void]$lines.Add(('  stack: {0}' -f $intel.UpnpServer)) }
    }

    if ($sum.Sent -gt 0) {
        $last = 'no reply'
        if ($sum.Last -ge 0) { $last = ('{0} ms' -f $sum.Last) }
        $min = '-'
        if ($sum.Min -ge 0) { $min = [string]$sum.Min }
        [void]$lines.Add('')
        [void]$lines.Add(('Live ping ({0} sent)' -f $sum.Sent))
        [void]$lines.Add(('  last: {0}' -f $last))
        [void]$lines.Add(('  avg:  {0} ms  min: {1}  max: {2}' -f $sum.Avg, $min, $sum.Max))
        [void]$lines.Add(('  loss: {0} %' -f $sum.LossPct))
    }
    try {
        $ul = Get-NtUptimeLines -State $State -Device $d -Stat $stat     # direct assignment (returns , array)
        foreach ($u in @($ul)) { [void]$lines.Add([string]$u) }
    } catch { }
    ($lines.ToArray() -join "`r`n")
}

# Rebuilds State.Nodes / Lines / Captions for the given canvas width and returns the needed height.
function Update-NtLayout {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][int]$Width)

    $State.LayoutWidth = $Width
    $State.Nodes.Clear()
    $State.Lines.Clear()
    $State.Captions.Clear()
    if (-not $State.HasData) { return 120 }

    $nw = 190; $nh = 58; $gx = 14; $pitch = $nh + 34
    $cx = [int]($Width / 2)
    $y = 20
    if ($State -is [hashtable] -and $State.ContainsKey('HeadX') -and [int]$State['HeadX'] -gt 0) { $y = 42 }   # below the saved-networks drop-down

    # internet node
    $pub = $State.Public
    $sub1 = '(public IP unknown)'
    if ($pub.Found) { $sub1 = [string]$pub.IP }
    $sub2 = (@([string]$pub.Org, [string]$pub.Location) | Where-Object { $_ }) -join ' | '
    $inetRect = New-NtRect ($cx - 130) $y 260 74
    $inet = @{
        Kind = 'Internet'; Key = 'internet'; Rect = $inetRect; Title = 'Internet'; Dim = $false
        Sub1 = $sub1; Sub2 = $sub2; ColorName = 'Inet'; Alive = $true; IsNew = $false
        Device = $null; Tip = ('Public IP: {0}' -f $sub1)
    }
    [void]$State.Nodes.Add($inet)
    $inetBottom = $y + 74
    $y = $inetBottom + 46

    $idx = 0
    foreach ($s in @($State.Topology.Subnets)) {
        $hubRect = New-NtRect ($cx - $nw / 2) $y $nw $nh
        [void]$State.Nodes.Add((New-NtHostNode -State $State -Device $s.Hub -Rect $hubRect))

        if ($s.HasGateway) {
            if ($idx -eq 0) {
                [void]$State.Lines.Add(@($cx, $inetBottom, $cx, $y))
            } else {
                $tx = 10 + 8 * ($idx - 1)
                $my = $inetRect.Y + 37
                $hy = $y + [int]($nh / 2)
                [void]$State.Lines.Add(@($inetRect.X, $my, $tx, $my))
                [void]$State.Lines.Add(@($tx, $my, $tx, $hy))
                [void]$State.Lines.Add(@($tx, $hy, $hubRect.X, $hy))
            }
        }

        $list = @($s.Hosts)
        $count = $list.Count
        [void]$State.Captions.Add(@{
            X = $hubRect.Right + 12
            Y = $y + [int]($nh / 2) - 8
            Text = ('{0} | {1} | {2} devices' -f $s.Interface, $s.Cidr, ($count + 1))
        })

        if ($count -gt 0) {
            $railBase = $y + $nh + 26
            $cols = [Math]::Max(1, [int][Math]::Floor(($Width - 96 + $gx) / ($nw + $gx)))
            $rows = [int][Math]::Ceiling($count / $cols)
            $lastRail = $railBase + ($rows - 1) * $pitch
            [void]$State.Lines.Add(@($cx, ($y + $nh), $cx, $lastRail))

            for ($r = 0; $r -lt $rows; $r++) {
                $first = $r * $cols
                $last = [Math]::Min($count, ($r + 1) * $cols) - 1
                $slice = @($list[$first..$last])
                $n = $slice.Count
                $totalW = $n * $nw + ($n - 1) * $gx
                $x0 = [int]($cx - $totalW / 2)
                $rail = $railBase + $r * $pitch
                $fc = $x0 + [int]($nw / 2)
                $lc = $x0 + ($n - 1) * ($nw + $gx) + [int]($nw / 2)
                [void]$State.Lines.Add(@([Math]::Min($fc, $cx), $rail, [Math]::Max($lc, $cx), $rail))
                for ($k = 0; $k -lt $n; $k++) {
                    $hx = $x0 + $k * ($nw + $gx)
                    $hc = $hx + [int]($nw / 2)
                    [void]$State.Lines.Add(@($hc, $rail, $hc, ($rail + 18)))
                    $rect = New-NtRect $hx ($rail + 18) $nw $nh
                    [void]$State.Nodes.Add((New-NtHostNode -State $State -Device $slice[$k] -Rect $rect))
                }
            }
            $y = $lastRail + 18 + $nh + 40
        } else {
            $y = $y + $nh + 40
        }
        $idx++
    }
    [int]$y
}

# Topmost node under a point, or $null.
function Find-NtNode {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][System.Drawing.Point]$Point)
    for ($i = $State.Nodes.Count - 1; $i -ge 0; $i--) {
        $n = $State.Nodes[$i]
        if ($n.Rect.Contains($Point)) { return $n }
    }
    $null
}

Export-ModuleMember -Function Get-NtUserDetails, New-NtRect, New-NtHostNode, Get-NtNodeDetail, Update-NtLayout, Find-NtNode
