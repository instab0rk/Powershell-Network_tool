# NetTool.InfoTab
# "LAN details" tab: adapter / gateway / DNS / DHCP / Wi-Fi facts on top, a table of every device
# (vendor, type guess, open ports, UPnP model, latency) below. ASCII only.

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Import-Module (Join-Path $PSScriptRoot 'NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Models.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Live.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Intel.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Render.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Theme.psm1') -DisableNameChecking

$script:InfoCols = @(
    @('IP', 110), @('Name', 170), @('Vendor', 130), @('Looks like', 150), @('MAC', 135),
    @('Open ports', 190), @('UPnP / model', 190), @('Ping', 70), @('Loss', 50), @('OS hint', 150)
)

function New-NtInfoTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)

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
    $btnCsv.Text = 'Export CSV'
    $btnCsv.Width = 90
    $btnCsv.FlatStyle = [System.Windows.Forms.FlatStyle]::System
    $lblInfo = New-Object System.Windows.Forms.Label
    $lblInfo.AutoSize = $true
    $lblInfo.ForeColor = (Get-NtColor 'Sub')
    $lblInfo.Margin = New-Object System.Windows.Forms.Padding(12, 8, 0, 0)
    $bar.Controls.AddRange(@($btnRescan, $btnCopy, $btnCsv, $lblInfo))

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
        LastKey   = ''
        LastTick  = [long]-5000
        Rows      = @()
    }
    $page
}

function Get-NtInfoRows {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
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
            $entry = Get-NtNameEntry -Cache $State.Cache -Device $d
            $name = [string](Get-NtProp $entry 'Name' '')
            if ($name -eq '') { $name = '-' }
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
            $type = $intel.Type
            if ($type -eq '') { $type = [string]$d.Role }
            $portText = $intel.PortText
            if ($portText -eq '' -and -not $State.Intel.ContainsKey($ip)) { $portText = '(scanning...)' }

            [void]$rows.Add([pscustomobject]@{
                IP = $ip; Name = $name; Vendor = $intel.Vendor; Type = $type; Mac = [string]$d.Mac
                Ports = $portText; Upnp = $up; Ping = $ping; Loss = $loss; Os = (Get-NtOsHint $ttl)
                Sort = (ConvertTo-NtIPLong $ip)
            })
        }
    }
    @($rows.ToArray() | Sort-Object Sort)
}

function Get-NtInfoNetText {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $L = New-Object System.Collections.ArrayList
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
        [void]$out.Add((@($r.IP, $r.Name, $r.Vendor, $r.Type, $r.Mac, $r.Ports, $r.Upnp, $r.Ping, $r.Loss, $r.Os) -join "`t"))
    }
    ($out.ToArray() -join "`r`n")
}

# Called from the main timer. Rebuilds only when the page is visible and the data changed.
function Update-NtInfoTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [bool]$Visible)
    $info = $State.Info
    if ($null -eq $info -or $info.Count -eq 0) { return }
    if (-not $Visible) { return }
    if (($State.Clock.ElapsedMilliseconds - [long]$info.LastTick) -lt 1500) { return }
    $info.LastTick = [long]$State.Clock.ElapsedMilliseconds

    $rows = @(Get-NtInfoRows -State $State)
    $info.Rows = $rows
    $key = ('{0}|{1}|{2}' -f $State.IntelVer, $State.ScanNo, (@($rows | ForEach-Object { '{0}{1}{2}' -f $_.IP, $_.Name, $_.Ping }) -join ';'))
    if ($key -eq $info.LastKey) { return }
    $info.LastKey = $key

    $list = $info.List
    $list.BeginUpdate()
    try {
        $list.Items.Clear()
        foreach ($r in $rows) {
            $item = New-Object System.Windows.Forms.ListViewItem([string]$r.IP)
            foreach ($v in @($r.Name, $r.Vendor, $r.Type, $r.Mac, $r.Ports, $r.Upnp, $r.Ping, $r.Loss, $r.Os)) {
                [void]$item.SubItems.Add([string]$v)
            }
            [void]$list.Items.Add($item)
        }
    } finally { $list.EndUpdate() }
    $info.Net.Text = Get-NtInfoNetText -State $State
    $when = 'never'
    if ($State.IntelTime -gt [DateTime]::MinValue) { $when = $State.IntelTime.ToString('HH:mm:ss') }
    $info.Label.Text = ('{0} devices | ports/UPnP last scanned {1}' -f $rows.Count, $when)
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
        [void]$cells.Add([string[]]@($r.IP, $r.Name, $r.Vendor, $r.Type, $r.Mac, $r.Ports, $r.Upnp, $r.Ping, $r.Loss, $r.Os))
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

Export-ModuleMember -Function New-NtInfoBitmap, New-NtInfoTab, Get-NtInfoRows, Get-NtInfoNetText, ConvertTo-NtInfoTsv, Update-NtInfoTab
