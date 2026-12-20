# NetTool.InfoTab
# "LAN details" tab: adapter / gateway / DNS / DHCP / Wi-Fi facts on top, a table of every device
# (vendor, type guess, open ports, UPnP model, latency) below. ASCII only.

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Models.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Live.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Intel.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Render.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Theme.psm1') -DisableNameChecking

$script:InfoCols = @(
    @('IP', 110), @('Label', 140), @('Group', 90), @('Room', 90), @('Name', 170), @('Vendor', 130), @('Looks like', 150), @('MAC', 135),
    @('Open ports', 190), @('Risk', 170), @('UPnP / model', 190), @('Services (mDNS)', 220), @('Ping', 70), @('Loss', 50), @('OS hint', 150), @('First seen', 130), @('Note', 200)
)

# Values of a row in column order (keep in step with $script:InfoCols).
function Get-NtInfoCells {
    param($Row)
    [string[]]@($Row.IP, $Row.Label, $Row.Group, $Row.Room, $Row.Name, $Row.Vendor, $Row.Type, $Row.Mac, $Row.Ports, $Row.Risk, $Row.Upnp, $Row.Services, $Row.Ping, $Row.Loss, $Row.Os, $Row.FirstSeen, $Row.Note)
}

function New-NtInfoTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $script:InfoState = $State

    $back = (Get-NtColor 'Back')
    $node = (Get-NtColor 'Node')
    $text = (Get-NtColor 'Text')

    $page = New-Object System.Windows.Forms.TabPage
    $page.Text = 'LAN details'
    $page.BackColor = $back

    $net = New-Object System.Windows.Forms.TextBox
    $net.Dock = [System.Windows.Forms.DockStyle]::Top
    $net.Height = 190
    $net.Multiline = $true
    $net.ReadOnly = $true
    $net.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
    $net.BackColor = $node
    $net.ForeColor = $text
    $net.BorderStyle = [System.Windows.Forms.BorderStyle]::None
    $net.Font = New-Object System.Drawing.Font('Consolas', 9)

    $bar = New-Object System.Windows.Forms.FlowLayoutPanel
    $bar.Dock = [System.Windows.Forms.DockStyle]::Bottom
    $bar.Height = 34
    $bar.BackColor = $node
    $btnRescan = New-Object System.Windows.Forms.Button
    $btnRescan.Text = 'Rescan ports + UPnP'
    $btnRescan.Width = 140
    $btnRescan.FlatStyle = [System.Windows.Forms.FlatStyle]::System
    $btnCopy = New-Object System.Windows.Forms.Button
    $btnCopy.Text = 'Copy table'
    $btnCopy.Width = 90
    $btnCopy.FlatStyle = [System.Windows.Forms.FlatStyle]::System
    $btnCsv = New-Object System.Windows.Forms.Button
    $btnCsv.Text = 'Export inventory...'
    $btnCsv.Width = 140
    $btnCsv.FlatStyle = [System.Windows.Forms.FlatStyle]::System
    $lblInfo = New-Object System.Windows.Forms.Label
    $lblInfo.AutoSize = $true
    $lblInfo.ForeColor = (Get-NtColor 'Sub')
    $lblInfo.Margin = New-Object System.Windows.Forms.Padding(12, 8, 0, 0)
    $lblFind = New-Object System.Windows.Forms.Label
    $lblFind.Text = 'Search'
    $lblFind.AutoSize = $true
    $lblFind.ForeColor = (Get-NtColor 'Sub')
    $lblFind.Margin = New-Object System.Windows.Forms.Padding(12, 8, 0, 0)
    $txtFind = New-Object System.Windows.Forms.TextBox
    $txtFind.Width = 220
    $txtFind.Margin = New-Object System.Windows.Forms.Padding(4, 5, 0, 0)
    $txtFind.BackColor = (Get-NtColor 'Input')
    $txtFind.ForeColor = (Get-NtColor 'Text')
    $txtFind.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $txtFind.Add_TextChanged({ try { $script:InfoState.Info.Force = [int]$script:InfoState.Info.Force + 1; $script:InfoState.Info.LastTick = 0; Update-NtInfoTab -State $script:InfoState -Visible $true } catch { } })
    $txtFind.Add_KeyDown({ param($sender, $e) if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Escape) { $sender.Text = ''; $e.SuppressKeyPress = $true } })
    $bar.Controls.AddRange(@($btnRescan, $btnCopy, $btnCsv, $lblFind, $txtFind, $lblInfo))

    $list = New-Object System.Windows.Forms.ListView
    $list.Dock = [System.Windows.Forms.DockStyle]::Fill
    $list.View = [System.Windows.Forms.View]::Details
    $list.FullRowSelect = $true
    $list.GridLines = $true
    $list.HideSelection = $false
    $list.BackColor = $node
    $list.ForeColor = $text
    $list.BorderStyle = [System.Windows.Forms.BorderStyle]::None
    $list.Font = New-Object System.Drawing.Font('Consolas', 9)
    foreach ($c in $script:InfoCols) { [void]$list.Columns.Add([string]$c[0], [int]$c[1]) }
    $list.Tag = 'AutoCols'          # the UI scaler leaves the column widths to Update-NtInfoColumns
    $list.ShowItemToolTips = $true

    Enable-NtThemeList -List $list
    $page.Controls.AddRange(@($list, $bar, $net))        # Fill control first

    $State.Info = @{
        Page      = $page
        Net       = $net
        List      = $list
        Label     = $lblInfo
        Rescan    = $btnRescan
        Copy      = $btnCopy
        Csv       = $btnCsv
        Find      = $txtFind
        LastKey   = ''
        FitKey    = ''
        Force     = 0
        LastTick  = [long]-5000
        Rows      = @()
    }
    $page
}

# Widens every column to its longest value (and header), so nothing is cut off; the table scrolls
# sideways when it is wider than the window. Only the longest text of each column is measured.
function Update-NtInfoColumns {
    param($Info, $Rows)
    $list = $Info.List
    $font = $list.Font
    $n = $script:InfoCols.Count
    $longest = New-Object 'string[]' $n
    for ($i = 0; $i -lt $n; $i++) { $longest[$i] = ([string]$script:InfoCols[$i][0]).ToUpper() }
    $lens = New-Object 'int[]' $n
    for ($i = 0; $i -lt $n; $i++) { $lens[$i] = $longest[$i].Length }
    foreach ($r in $Rows) {
        $cells = Get-NtInfoCells $r
        for ($i = 0; $i -lt $n -and $i -lt $cells.Count; $i++) {
            $t = [string]$cells[$i]
            if ($t.Length -gt $lens[$i]) { $lens[$i] = $t.Length; $longest[$i] = $t }
        }
    }
    $key = ('{0}|{1}' -f $font.Size, ($lens -join ','))
    if ($key -eq [string]$Info.FitKey) { return }
    $Info.FitKey = $key
    $pad = [int][Math]::Ceiling($font.Size * 2.2) + 8
    $iconW = [int][Math]::Ceiling($font.GetHeight()) + 4        # first column also holds the device icon
    $cap = 1400
    $flags = [System.Windows.Forms.TextFormatFlags]::NoPrefix -bor [System.Windows.Forms.TextFormatFlags]::SingleLine
    $list.BeginUpdate()
    try {
        for ($i = 0; $i -lt $n -and $i -lt $list.Columns.Count; $i++) {
            $w = [System.Windows.Forms.TextRenderer]::MeasureText($longest[$i], $font, (New-Object System.Drawing.Size(4000, 100)), $flags).Width + $pad
            if ($i -eq 0) { $w += $iconW }
            if ($w -gt $cap) { $w = $cap }
            if ($list.Columns[$i].Width -ne $w) { $list.Columns[$i].Width = $w }
        }
    } finally { $list.EndUpdate() }
}

# Hover text of a row: every column on its own line (handy for long port / service lists).
function Get-NtInfoTip {
    param([string[]]$Cells)
    $lines = @()
    for ($i = 0; $i -lt $script:InfoCols.Count -and $i -lt $Cells.Count; $i++) {
        $v = [string]$Cells[$i]
        if ($v -eq '' -or $v -eq '-') { continue }
        $lines += ('{0}: {1}' -f $script:InfoCols[$i][0], $v)
    }
    ($lines -join "`r`n")
}

function Get-NtInfoRows {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $State = Resolve-NtViewState $State          # a saved network picked in the address bar
    $rows = New-Object System.Collections.ArrayList
    foreach ($s in @($State.Topology.Subnets)) {
        $all = @($s.Hosts)
        $all += $s.Hub
        if ($s.HasGateway) { $all += $s.Self }
        $seen = @{}
        foreach ($d in $all) {
            $ip = [string]$d.IP
            if ($ip -eq '' -or $seen.ContainsKey($ip)) { continue }
            $seen[$ip] = $true
            $disp = Get-NtDisplayName -State $State -Device $d -NoLabel
            $name = [string]$disp.Name
            if ($name -eq '') { $name = '-' }
            elseif ([string]$disp.Note -ne '') { $name = ('{0} (DNS name stale)' -f $name) }
            $intel = Get-NtHostIntel -State $State -Device $d
            $stat = $null
            if ($State.Stats.ContainsKey($ip)) { $stat = $State.Stats[$ip] }
            $sum = Get-NtStatSummary $stat
            $ping = '-'
            if ($sum.Sent -gt 0) {
                if ($sum.Last -ge 0) { $ping = ('{0} ms' -f $sum.Last) } else { $ping = 'timeout' }
            }
            $loss = '-'
            if ($sum.Sent -gt 0) { $loss = ('{0}%' -f $sum.LossPct) }
            $ttl = $sum.Ttl
            if ($ttl -le 0) { $ttl = [int]$d.Ttl }
            $up = ''
            if ($intel.UpnpName -ne '' -or $intel.UpnpModel -ne '') { $up = ('{0} {1}' -f $intel.UpnpName, $intel.UpnpModel).Trim() }
            if ($up -eq '' -and [string]$intel.MdnsModel -ne '') { $up = [string]$intel.MdnsModel }
            $svc = [string]$intel.MdnsServices
            $type = $intel.Type
            if ($type -eq '') { $type = [string]$d.Role }
            $portText = $intel.PortText
            if ($portText -eq '' -and -not $State.Intel.ContainsKey($ip)) { $portText = '(scanning...)' }
            $risk = Get-NtExposure -Ports $intel.Ports -Role ([string]$d.Role)      # returns , array: assign directly
            $risk = @($risk)
            $fl = Get-NtDefaultLoginHint -Vendor ([string]$intel.Vendor) -Model ('{0} {1} {2}' -f $up, $intel.UpnpMaker, $intel.MdnsModel) -Ports $intel.Ports -Role ([string]$d.Role)
            if ($fl -ne '') { $risk += $fl }
            $label = Get-NtDeviceLabel -State $State -Device $d
            $first = ''; $grp = ''; $room = ''; $note = ''
            $invKey = Get-NtInventoryKey $d
            if ($null -ne $State.Mon -and $null -ne $State.Mon.Inventory -and $State.Mon.Inventory.ContainsKey($invKey)) {
                $ie = $State.Mon.Inventory[$invKey]
                $first = ([DateTime]$ie.FirstSeen).ToString('yyyy-MM-dd HH:mm')
                $grp = [string]$ie['Group']; $room = [string]$ie['Room']; $note = [string]$ie['Note']
            }

            [void]$rows.Add([pscustomobject]@{
                Icon = $(try { Get-NtDeviceIcon -State $State -Device $d -Intel $intel } catch { '' })
                IP = $ip; Label = $label; Group = $grp; Room = $room; Note = $note; Name = $name; Vendor = $intel.Vendor; Type = $type; Mac = [string]$d.Mac
                Ports = $portText; Risk = (@($risk) -join ', '); Upnp = $up; Services = $svc; Ping = $ping; Loss = $loss; Os = (Get-NtOsHint $ttl)
                FirstSeen = $first; Device = $d
                Sort = (ConvertTo-NtIPLong $ip)
            })
        }
    }
    @($rows.ToArray() | Sort-Object Sort)
}

# ---------------------------------------------------------------------------- inventory export

# Every device the tool knows: online now (full details) plus offline ones from devices.json.
function Get-NtInventoryRows {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $out = New-Object System.Collections.ArrayList
    $seen = @{}
    foreach ($r in @(Get-NtInfoRows -State $State)) {
        $key = Get-NtInventoryKey $r.Device
        $seen[$key] = $true
        $last = ''
        $watch = ''
        if ($null -ne $State.Mon -and $State.Mon.Inventory.ContainsKey($key)) {
            $e = $State.Mon.Inventory[$key]
            $last = ([DateTime]$e.LastSeen).ToString('yyyy-MM-dd HH:mm')
            $w = @(); if ([bool]$e['WatchOn']) { $w += 'online' }; if ([bool]$e['WatchOff']) { $w += 'offline' }
            $watch = $w -join '+'
        }
        [void]$out.Add([pscustomobject]@{
            Status = 'online'; Label = $r.Label; Group = $r.Group; Room = $r.Room; Note = $r.Note; Name = $r.Name; IP = $r.IP; MAC = $r.Mac; Vendor = $r.Vendor; Type = $r.Type
            OpenPorts = $r.Ports; Risk = $r.Risk; Services = $r.Services; Model = $r.Upnp; OsHint = $r.Os; Ping = $r.Ping; Loss = $r.Loss
            FirstSeen = $r.FirstSeen; LastSeen = $last; Alerts = $watch; Sort = (ConvertTo-NtIPLong $r.IP)
        })
    }
    if ($null -ne $State.Mon -and $null -ne $State.Mon.Inventory) {
        foreach ($e in @($State.Mon.Inventory.Values)) {
            if ($seen.ContainsKey([string]$e.Key)) { continue }
            $w = @(); if ([bool]$e['WatchOn']) { $w += 'online' }; if ([bool]$e['WatchOff']) { $w += 'offline' }
            $sort = [long]0
            try { $sort = ConvertTo-NtIPLong ([string]$e.IP) } catch { }
            [void]$out.Add([pscustomobject]@{
                Status = 'offline'; Icon = [string]$e['Icon']; Label = [string]$e.Label; Group = [string]$e['Group']; Room = [string]$e['Room']; Note = [string]$e['Note']; Name = [string]$e.Name; IP = [string]$e.IP; MAC = [string]$e.Mac; Vendor = [string]$e.Vendor; Type = ''
                OpenPorts = ''; Risk = ''; Services = ''; Model = ''; OsHint = ''; Ping = ''; Loss = ''
                FirstSeen = ([DateTime]$e.FirstSeen).ToString('yyyy-MM-dd HH:mm'); LastSeen = ([DateTime]$e.LastSeen).ToString('yyyy-MM-dd HH:mm'); Alerts = ($w -join '+'); Sort = $sort
            })
        }
    }
    @($out.ToArray() | Sort-Object @{ Expression = { if ($_.Status -eq 'online') { 0 } else { 1 } } }, Sort)
}

function Export-NtInventory {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][string]$Path)
    $rows = @(Get-NtInventoryRows -State $State)
    $cols = 'Status', 'Label', 'Group', 'Room', 'Name', 'IP', 'MAC', 'Vendor', 'Type', 'OpenPorts', 'Risk', 'Services', 'Model', 'OsHint', 'Ping', 'Loss', 'FirstSeen', 'LastSeen', 'Alerts', 'Note'
    if ($Path -match '\.csv$') {
        # device names / notes come from the network: never let Excel run them as formulas
        $safe = foreach ($r in $rows) { $o = [ordered]@{}; foreach ($c in $cols) { $o[$c] = ConvertTo-NtCsvSafe (Get-NtProp $r $c '') }; [pscustomobject]$o }
        @($safe) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
        return $rows.Count
    }
    $E = { param($t) [System.Net.WebUtility]::HtmlEncode([string]$t) }
    $hex = { param($n) $c = Get-NtColor $n; ('#{0:x2}{1:x2}{2:x2}' -f $c.R, $c.G, $c.B) }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">')
    [void]$sb.Append(('<title>Network map - {0}</title><style>' -f (& $E ([Environment]::MachineName))))
    [void]$sb.Append(('body{{margin:0;padding:18px;background:{0};color:{1};font:13px/1.45 Consolas,Menlo,monospace}}h1{{font-size:18px;margin:0}}h2{{font-size:14px;border-bottom:1px solid {2};padding-bottom:3px;margin-top:22px}}.s{{color:{3}}}.off{{color:{3}}}.bad{{color:{4}}}table{{border-collapse:collapse;width:100%}}th{{background:{2};color:{0};text-align:left;padding:4px 6px;cursor:pointer;white-space:nowrap}}td{{padding:3px 6px;border-bottom:1px solid {2};vertical-align:top}}.tree{{background:{5};border:1px solid {2};padding:10px 14px;white-space:pre;overflow-x:auto}}' -f (& $hex 'Back'), (& $hex 'Text'), (& $hex 'Line'), (& $hex 'Sub'), (& $hex 'Gw'), (& $hex 'Node')))
    [void]$sb.Append('</style></head><body>')
    $pub = $State.Public
    [void]$sb.Append(('<h1>&gt; NETWORK MAP</h1><div class="s">{0} - exported {1} from {2}</div>' -f (& $E ('{0} devices, {1} online' -f $rows.Count, @($rows | Where-Object { $_.Status -eq 'online' }).Count)), (Get-Date).ToString('yyyy-MM-dd HH:mm'), (& $E ([Environment]::MachineName))))
    # tree: internet -> router -> devices grouped by type
    $tree = New-Object System.Text.StringBuilder
    $pubTxt = '(unknown)'
    if ($null -ne $pub -and $pub.Found) { $pubTxt = ('{0}  {1}  {2}' -f $pub.IP, $pub.Org, $pub.Location) }
    [void]$tree.AppendLine(('[INTERNET] {0}' -f $pubTxt))
    foreach ($s in @($State.Topology.Subnets)) {
        $gw = '-'
        if ($s.HasGateway) { $gw = [string]$s.Gateway.IP }
        [void]$tree.AppendLine(('  |'))
        [void]$tree.AppendLine(('  +-- [ROUTER] {0}   network {1} ({2})' -f $gw, $s.Cidr, $s.Interface))
        $groups = @($rows | Where-Object { $_.Status -eq 'online' -and [string]$_.IP -ne $gw } | Group-Object -Property Type | Sort-Object -Property Name)
        foreach ($grp in $groups) {
            $gn = [string]$grp.Name; if ($gn -eq '') { $gn = 'Other' }
            [void]$tree.AppendLine(('        |'))
            [void]$tree.AppendLine(('        +-- {0} ({1})' -f $gn, $grp.Count))
            foreach ($r in $grp.Group) {
                $nm = [string]$r.Label; if ($nm -eq '') { $nm = [string]$r.Name }; if ($nm -eq '' -or $nm -eq '-') { $nm = [string]$r.Vendor }
                [void]$tree.AppendLine(('        |     {0,-15} {1}' -f $r.IP, $nm))
            }
        }
    }
    $off = @($rows | Where-Object { $_.Status -eq 'offline' })
    if ($off.Count -gt 0) { [void]$tree.AppendLine(''); [void]$tree.AppendLine(('  (+ {0} known devices offline - see the table)' -f $off.Count)) }
    [void]$sb.Append('<h2>TOPOLOGY</h2><div class="tree">' + (& $E $tree.ToString()) + '</div>')
    # network facts
    [void]$sb.Append('<h2>NETWORK</h2><div class="tree">')
    foreach ($n in @($State.IntelNets)) {
        [void]$sb.Append((& $E ('{0} ({1})  IP {2}/{3}  gateway {4}  DNS {5}' -f $n.Alias, $n.Type, $n.IP, $n.Prefix, (@($n.Gateways) -join ', '), (@($n.Dns) -join ', '))) + "`n")
    }
    [void]$sb.Append('</div>')
    # table
    [void]$sb.Append('<h2>DEVICES <span class="s">(click a column to sort)</span></h2><table id="t"><thead><tr>')
    foreach ($c in $cols) { [void]$sb.Append(('<th>{0}</th>' -f $c)) }
    [void]$sb.Append('</tr></thead><tbody>')
    foreach ($r in $rows) {
        $cls = ''
        if ($r.Status -eq 'offline') { $cls = ' class="off"' } elseif ([string]$r.Risk -ne '') { $cls = ' class="bad"' }
        [void]$sb.Append(('<tr{0}>' -f $cls))
        foreach ($c in $cols) { [void]$sb.Append(('<td>{0}</td>' -f (& $E $r.$c))) }
        [void]$sb.Append('</tr>')
    }
    [void]$sb.Append('</tbody></table>')
    [void]$sb.Append('<script>document.querySelectorAll("#t th").forEach(function(th,i){var asc=true;th.onclick=function(){var tb=document.querySelector("#t tbody");var rs=Array.prototype.slice.call(tb.rows);rs.sort(function(a,b){var x=a.cells[i].innerText,y=b.cells[i].innerText;var ip=/^\d+\.\d+\.\d+\.\d+$/;if(ip.test(x)&&ip.test(y)){x=x.split(".").map(function(p){return ("00"+p).slice(-3)}).join(".");y=y.split(".").map(function(p){return ("00"+p).slice(-3)}).join(".")}return (asc?1:-1)*x.localeCompare(y,undefined,{numeric:true})});asc=!asc;rs.forEach(function(r){tb.appendChild(r)})}})</script>')
    [void]$sb.Append('<p class="s">Exported by Network tool. Contains MAC addresses and device names: share with care.</p></body></html>')
    [System.IO.File]::WriteAllText($Path, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))
    $rows.Count
}

function Get-NtInfoNetText {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $L = New-Object System.Collections.ArrayList
    if ($State -is [hashtable] -and $State.ContainsKey('ViewLabel')) {
        # a saved network picked in the address bar
        [void]$L.Add(('SAVED NETWORK (not connected): {0}' -f $State.ViewLabel))
        [void]$L.Add(('  {0}   folder {1}' -f $State.ViewNote, $State.ViewDir))
        $gwTxt = '-'
        foreach ($s in @($State.Topology.Subnets)) { if ($s.HasGateway) { $gwTxt = ('{0}  {1}' -f $s.Gateway.IP, $s.Gateway.Mac).Trim() } }
        [void]$L.Add(('  Router {0}   {1}' -f $gwTxt, [string]$State.Public.Org))
        [void]$L.Add(('  {0} known devices (offline: not pinged or scanned now). Labels, groups, rooms, notes and icons can still be edited.' -f $State.Mon.Inventory.Count))
        return (($L.ToArray()) -join "`r`n")
    }
    $nets = @($State.IntelNets)
    if ($nets.Count -eq 0) {
        [void]$L.Add('Collecting adapter details...')
    }
    foreach ($n in $nets) {
        $gw = (@($n.Gateways) -join ', '); if ($gw -eq '') { $gw = '-' }
        $dns = (@($n.Dns) -join ', ');     if ($dns -eq '') { $dns = '-' }
        $dh = (@($n.DhcpServers) -join ', ')
        if ($dh -eq '') { $dh = '-' }
        $speed = '-'
        if ($n.SpeedMbps -gt 0) { $speed = ('{0} Mbit/s link' -f $n.SpeedMbps) }
        [void]$L.Add(('{0}  ({1}, {2})' -f $n.Alias, $n.Type, $speed))
        [void]$L.Add(('  {0}' -f $n.Description))
        [void]$L.Add(('  IP {0}/{1}   MAC {2}   MTU {3}' -f $n.IP, $n.Prefix, $n.Mac, $n.Mtu))
        [void]$L.Add(('  Gateway {0}   DHCP {1} (server {2})' -f $gw, $(if ($n.DhcpEnabled) { 'on' } else { 'off/static' }), $dh))
        $suffix = [string]$n.DnsSuffix
        if ($suffix -eq '') { $suffix = '-' }
        [void]$L.Add(('  DNS {0}   suffix {1}' -f $dns, $suffix))
    }
    $w = $State.IntelWifi
    if ($null -ne $w -and $w.Count -gt 0) {
        $parts = New-Object System.Collections.ArrayList
        foreach ($k in 'SSID', 'BSSID', 'Radio type', 'Channel', 'Authentication', 'Receive rate (Mbps)', 'Transmit rate (Mbps)', 'Signal') {
            if ($w.ContainsKey($k)) { [void]$parts.Add(('{0}: {1}' -f $k, $w[$k])) }
        }
        [void]$L.Add('')
        [void]$L.Add('Wi-Fi  ' + ($parts.ToArray() -join '   '))
    }
    $p = $State.Public
    [void]$L.Add('')
    if ($p.Found) { [void]$L.Add(('Public {0}   {1}   {2}' -f $p.IP, $p.Org, $p.Location)) }
    else { [void]$L.Add('Public IP not known (yet)') }

    # router port forwards (UPnP) and risky services
    $pm = $State.IntelPortMaps
    [void]$L.Add('')
    if ($null -ne $pm -and [bool]$pm.Found) {
        $maps = @($pm.Maps)
        if ($maps.Count -eq 0) { [void]$L.Add(('Router UPnP ({0}): on, no port forwards open' -f $pm.Router)) }
        else {
            [void]$L.Add(('Router UPnP ({0}): {1} port forward(s) open to the internet:' -f $pm.Router, $maps.Count))
            foreach ($mp in ($maps | Select-Object -First 12)) {
                [void]$L.Add(('  {0}/{1} -> {2}:{3}  {4}' -f $mp.External, $mp.Protocol, $mp.Client, $mp.Internal, $mp.Description))
            }
        }
    } else {
        $why = 'not found'
        if ($null -ne $pm -and [string]$pm.Error -ne '') { $why = [string]$pm.Error }
        [void]$L.Add(('Router UPnP port forwards: unknown ({0}); UPnP may be off, which is safer' -f $why))
    }
    $riskyHosts = New-Object System.Collections.ArrayList
    foreach ($ip in @($State.Intel.Keys)) {
        $flags = Get-NtExposure -Ports @($State.Intel[$ip].Ports)
        if (@($flags).Count -gt 0) { [void]$riskyHosts.Add(('{0} ({1})' -f $ip, (@($flags) -join ', '))) }
    }
    if ($riskyHosts.Count -gt 0) { [void]$L.Add(('Risky services on the LAN: ' + ($riskyHosts.ToArray() -join '; '))) }
    else { [void]$L.Add('Risky services on the LAN: none found by the port probe') }
    $subs = @($State.Topology.Subnets)
    foreach ($s in $subs) {
        [void]$L.Add(('Subnet {0} on {1}   {2} devices' -f $s.Cidr, $s.Interface, (@($s.Hosts).Count + 1)))
    }
    ($L.ToArray() -join "`r`n")
}

function ConvertTo-NtInfoTsv {
    [CmdletBinding()]
    param($Rows)
    $out = New-Object System.Collections.ArrayList
    [void]$out.Add((@($script:InfoCols | ForEach-Object { $_[0] }) -join "`t"))
    foreach ($r in @($Rows)) {
        [void]$out.Add(((Get-NtInfoCells $r) -join "`t"))
    }
    ($out.ToArray() -join "`r`n")
}

# Called from the main timer. Rebuilds only when the page is visible and the data changed.
function Update-NtInfoTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [bool]$Visible)
    $State = Resolve-NtViewState $State          # a saved network picked in the address bar
    $info = $State.Info
    if ($null -eq $info -or $info.Count -eq 0) { return }
    if (-not $Visible) { return }
    if (($State.Clock.ElapsedMilliseconds - [long]$info.LastTick) -lt 1500) { return }
    $info.LastTick = [long]$State.Clock.ElapsedMilliseconds

    $rows = @(Get-NtInfoRows -State $State)
    $total = $rows.Count
    # search: every word must appear somewhere in the row (name, IP, MAC, vendor, type, ports ...)
    $q = ''
    if ($null -ne $info.Find) { $q = ([string]$info.Find.Text).Trim().ToLower() }
    if ($q -ne '') {
        $words = @($q -split '\s+' | Where-Object { $_ -ne '' })
        $rows = @($rows | Where-Object {
            $hay = ((Get-NtInfoCells $_) -join ' ').ToLower()
            $all = $true
            foreach ($w in $words) { if ($hay.IndexOf($w) -lt 0) { $all = $false; break } }
            $all
        })
    }
    $info.Rows = $rows
    $monVer = 0
    if ($null -ne $State.Mon -and $null -ne $State.Mon.Ver) { $monVer = [int]$State.Mon.Ver }
    $key = ('{0}|{1}|{2}|{3}|{4}' -f $State.IntelVer, $State.ScanNo, $monVer, $info.Force, (@($rows | ForEach-Object { '{0}{1}{2}' -f $_.IP, $_.Name, $_.Ping }) -join ';'))
    if ($key -eq $info.LastKey) {
        # same rows, but the UI scale (font) may have changed
        try { Update-NtInfoColumns $info $rows } catch { }
        return
    }
    $info.LastKey = $key

    $list = $info.List
    # Same devices in the same order: only changed cells are rewritten, so scroll position and
    # selection stay. Otherwise rebuild and put the view back where it was.
    $same = ($list.Items.Count -eq $rows.Count)
    if ($same) { for ($i = 0; $i -lt $rows.Count; $i++) { if ([string]$list.Items[$i].Tag -ne [string]$rows[$i].IP) { $same = $false; break } } }
    if ($same) {
        for ($i = 0; $i -lt $rows.Count; $i++) {
            $cells = Get-NtInfoCells $rows[$i]
            $item = $list.Items[$i]
            for ($ci = 0; $ci -lt $cells.Count -and $ci -lt $item.SubItems.Count; $ci++) {
                if ($item.SubItems[$ci].Text -ne [string]$cells[$ci]) { $item.SubItems[$ci].Text = [string]$cells[$ci] }
            }
            $tip = Get-NtInfoTip $cells
            if ($item.ToolTipText -ne $tip) { $item.ToolTipText = $tip }
            if ($item.ImageKey -ne [string]$rows[$i].Icon) { $item.ImageKey = [string]$rows[$i].Icon; $list.Invalidate($item.Bounds) }
        }
    } else {
        $topIdx = -1
        try { if ($null -ne $list.TopItem) { $topIdx = $list.TopItem.Index } } catch { }
        $selTags = @($list.SelectedItems | ForEach-Object { [string]$_.Tag })
        $list.BeginUpdate()
        try {
            $list.Items.Clear()
            foreach ($r in $rows) {
                $cells = Get-NtInfoCells $r
                $item = New-Object System.Windows.Forms.ListViewItem([string]$cells[0])
                for ($ci = 1; $ci -lt $cells.Count; $ci++) { [void]$item.SubItems.Add([string]$cells[$ci]) }
                $item.Tag = [string]$r.IP
                $item.ToolTipText = (Get-NtInfoTip $cells)
                $item.ImageKey = [string]$r.Icon
                if ($selTags -contains [string]$r.IP) { $item.Selected = $true }
                [void]$list.Items.Add($item)
            }
        } finally { $list.EndUpdate() }
        try { if ($topIdx -gt 0 -and $list.Items.Count -gt 0) { $list.TopItem = $list.Items[[Math]::Min($topIdx, $list.Items.Count - 1)] } } catch { }
    }
    try { Update-NtInfoColumns $info $rows } catch { }
    if ($info.Net -is [System.Windows.Forms.TextBoxBase]) { Set-NtTextKeepScroll $info.Net (Get-NtInfoNetText -State $State) } else { $info.Net.Text = Get-NtInfoNetText -State $State }
    $when = 'never'
    if ($State.IntelTime -gt [DateTime]::MinValue) { $when = $State.IntelTime.ToString('HH:mm:ss') }
    $shown = ('{0} devices' -f $total)
    if ($q -ne '') { $shown = ('{0} of {1} devices match' -f $rows.Count, $total) }
    $info.Label.Text = ('{0} | ports/UPnP last scanned {1}' -f $shown, $when)
}


# A terminal-style picture of the LAN details tab: adapter facts on top, then the device table.
function New-NtInfoBitmap {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $rows = @(Get-NtInfoRows -State $State)
    $netLines = @((Get-NtInfoNetText -State $State) -split "`r?`n")
    $cells = New-Object System.Collections.ArrayList
    [void]$cells.Add([string[]]@($script:InfoCols | ForEach-Object { ([string]$_[0]).ToUpper() }))
    foreach ($r in $rows) {
        [void]$cells.Add((Get-NtInfoCells $r))
    }
    $nCols = $script:InfoCols.Count
    $widths = New-Object 'int[]' $nCols
    foreach ($c in $cells) {
        for ($i = 0; $i -lt $nCols; $i++) {
            $len = ([string]$c[$i]).Length
            if ($len -gt 40) { $len = 40 }
            if ($len -gt $widths[$i]) { $widths[$i] = $len }
        }
    }

    $font = New-NtThemeFont 9
    $fontBold = New-NtThemeFont 9 $true
    $probe = New-Object System.Drawing.Bitmap(1, 1)
    $pg = [System.Drawing.Graphics]::FromImage($probe)
    $sfT = [System.Drawing.StringFormat]::GenericTypographic
    $cw = $pg.MeasureString('MMMMMMMMMM', $font, 1000, $sfT).Width / 10.0
    $pg.Dispose(); $probe.Dispose()
    $lh = [int][Math]::Ceiling($font.GetHeight()) + 2

    $totalChars = 0
    foreach ($w in $widths) { $totalChars += $w + 2 }
    $maxNet = 0
    foreach ($l in $netLines) { if ($l.Length -gt $maxNet) { $maxNet = $l.Length } }
    $imgW = [int]([Math]::Max($totalChars, $maxNet + 2) * $cw) + 24
    $imgH = 16 + ($netLines.Count + 2) * $lh + ($cells.Count + 1) * $lh + 16

    $bmp = New-Object System.Drawing.Bitmap($imgW, $imgH)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $bText = New-Object System.Drawing.SolidBrush((Get-NtColor 'Text'))
    $bSub = New-Object System.Drawing.SolidBrush((Get-NtColor 'Sub'))
    $bHead = New-Object System.Drawing.SolidBrush((Get-NtColor 'Line'))
    $bBack = New-Object System.Drawing.SolidBrush((Get-NtColor 'Back'))
    try {
        $g.Clear((Get-NtColor 'Back'))
        $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::SingleBitPerPixelGridFit
        $y = 12
        $g.DrawString(('root@lan:~# nettool --lan-details   [{0}]' -f (Get-Date).ToString('yyyy-MM-dd HH:mm')), $fontBold, $bSub, 12, $y)
        $y += $lh + 4
        foreach ($l in $netLines) { $g.DrawString($l, $font, $bText, 12, $y); $y += $lh }
        $y += $lh
        $first = $true
        foreach ($c in $cells) {
            $x = 12.0
            if ($first) { $g.FillRectangle($bHead, 8, ($y - 1), ($imgW - 16), $lh) }
            for ($i = 0; $i -lt $nCols; $i++) {
                $txt = [string]$c[$i]
                if ($txt.Length -gt 40) { $txt = $txt.Substring(0, 39) + '~' }
                $brush = $bText
                if ($first) { $brush = $bBack }
                $g.DrawString($txt, $font, $brush, [single]$x, [single]$y, $sfT)
                $x += ($widths[$i] + 2) * $cw
            }
            $y += $lh
            $first = $false
        }
    } finally {
        $g.Dispose(); $font.Dispose(); $fontBold.Dispose()
        $bText.Dispose(); $bSub.Dispose(); $bHead.Dispose(); $bBack.Dispose()
    }
    $bmp
}

Export-ModuleMember -Function Get-NtInventoryRows, Export-NtInventory, Get-NtInfoCells, New-NtInfoBitmap, New-NtInfoTab, Get-NtInfoRows, Get-NtInfoNetText, ConvertTo-NtInfoTsv, Update-NtInfoTab
