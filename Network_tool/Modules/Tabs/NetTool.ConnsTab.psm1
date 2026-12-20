# NetTool.ConnsTab
# "App connections" tab: every socket the tool itself has open right now (TCP connections and
# listeners, UDP endpoints, also those of the Browser tab's web views), plus the ICMP pings it sends
# (ICMP has no sockets to list, so they come from the tool's own ping lists). Read-only. ASCII only.

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Theme.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Render.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Tools\NetTool.Extras2.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Speed.psm1') -DisableNameChecking

$script:CnState = $null
$script:CnRdns = @{}          # public IP -> @{ Task; Name }
$script:CnProc = @{}          # pid -> short name
$script:CnCols = @(@('Scope', 120), @('Proto', 70), @('Local', 200), @('Remote', 230), @('Who', 230), @('State', 105), @('What for', 210), @('Process', 110), @('In', 80), @('Out', 80), @('Description', 700))
$script:CnKnown = @{}         # IP -> @{ Host; Short; Long } for the tool's own internet services
# where the other end is: this PC, the local network, or the internet
$script:CnScopes = [ordered]@{
    local = @('This PC', 'THIS PC  -  local sockets, listeners and connections inside this computer')
    lan   = @('Local network', 'LOCAL NETWORK  -  your router and the devices at home (nothing leaves the house)')
    inet  = @('Internet', 'INTERNET  -  external servers outside your network')
}
$script:CnKnownTasks = New-Object System.Collections.ArrayList
$script:CnKnownAt = [DateTime]::MinValue
$script:CnOwn6 = @{ At = [DateTime]::MinValue; Addr = @{}; Pre = @{} }

# The internet services the tool itself talks to, with a plain description of why.
function Get-NtCnCatalog {
    param($State)
    $c = New-Object System.Collections.ArrayList
    $add = { param($h, $short, $long) if ([string]$h -ne '') { [void]$c.Add(@([string]$h, $short, $long)) } }
    foreach ($h in 'www.msftconnecttest.com', 'connectivitycheck.gstatic.com') { & $add $h 'captive-portal check' 'Asks a "are we really online?" test page whether this network shows a login page or intercepts web traffic (hotel / cafe Wi-Fi). Plain HTTP on purpose, because that is what a login page intercepts; nothing personal is sent. Used by public Wi-Fi mode and the network checks.' }
    foreach ($h in 'api.ipify.org', 'api6.ipify.org', 'api64.ipify.org', 'icanhazip.com') { & $add $h 'public IP lookup' 'Asks which public IP address the internet sees for you (scans, ISP report, VPN leak test, What the internet sees).' }
    & $add 'ipinfo.io' 'IP location lookup' 'Looks up the country, city and provider of your public IP (VPN status in the status bar, ISP info).'
    & $add 'internetdb.shodan.io' 'exposure lookup' 'Tools -> What the internet sees: asks Shodan''s public database what it has seen open on your public IP.'
    & $add 'rdap.org' 'owner lookup (RDAP)' 'Looks up who owns a domain or IP address (IP / domain info, certificate and domain checks).'
    & $add 'cloudflare-dns.com' 'DNS-over-HTTPS test' 'DNS filtering test: checks whether encrypted DNS (DoH) gets through.'
    foreach ($h in 'standards-oui.ieee.org', 'www.wireshark.org') { & $add $h 'vendor list download' 'Downloads the list of network card makers (to name devices by their MAC address). Once every 60 days.' }
    foreach ($h in 'www.nuget.org', 'api.nuget.org', 'globalcdn.nuget.org') { & $add $h 'component download' 'Downloads the WebView2 components for the speed-test tabs (once).' }
    foreach ($h in 'discord.com', 'ntfy.sh') { & $add $h 'alert to your phone' 'Sends an alert to Discord / ntfy (Settings -> PHONE / REMOTE ALERTS).' }
    foreach ($u in @([string]$State.Settings['DiscordWebhook'], [string]$State.Settings['NtfyUrl'])) { try { if ($u -ne '') { & $add ([Uri]$u).Host 'alert to your phone' 'Sends an alert to Discord / ntfy (Settings -> PHONE / REMOTE ALERTS).' } } catch { } }
    & $add ([string]$State.Settings['MqttHost']) 'MQTT (Home Assistant)' 'Publishes the tool''s sensors to your MQTT broker (Settings -> HOME ASSISTANT / MQTT).'
    try {
        foreach ($sv in @($State.Mon.Services)) {
            $u = [string](Get-NtProp $sv 'Url' ''); $h = ''
            if ($u -ne '') { try { $h = ([Uri]$u).Host } catch { } } else { $h = [string](Get-NtProp $sv 'Target' '') }
            if ($h -ne '' -and $h -ne '{GATEWAY}') { & $add $h ('health check: ' + [string](Get-NtProp $sv 'Name' $h)) ('Health tab: checks every minute that {0} answers, to tell your connection''s problems from theirs.' -f [string](Get-NtProp $sv 'Name' $h)) }
        }
    } catch { }
    try {
        foreach ($sv in @(Get-NtSpeedServers)) { foreach ($u in @([string]$sv.Down, [string]$sv.Up)) { if ($u -ne '') { try { & $add ([Uri]$u).Host ('speed test: ' + [string]$sv.Name) 'Speed + loss test: downloads / uploads test data to measure your connection (only while a test runs).' } catch { } } } }
    } catch { }
    try { foreach ($x in @(Get-NtServiceBoardList)) { & $add $x[1] ('service board: ' + $x[0]) ('Tools -> Service board: checks that {0} answers (name lookup, connection, HTTPS answer) - "is it me or them?".' -f $x[0]) } } catch { }
    $c
}

# Fixed addresses: public DNS services (pings, DNS benchmark, DNS checks).
$script:CnFixed = @{
    '1.1.1.1' = 'Cloudflare DNS'; '1.0.0.1' = 'Cloudflare DNS'; '2606:4700:4700::1111' = 'Cloudflare DNS'; '2606:4700:4700::1001' = 'Cloudflare DNS'
    '8.8.8.8' = 'Google DNS'; '8.8.4.4' = 'Google DNS'; '2001:4860:4860::8888' = 'Google DNS'; '2001:4860:4860::8844' = 'Google DNS'
    '9.9.9.9' = 'Quad9 DNS'; '149.112.112.112' = 'Quad9 DNS'; '208.67.222.222' = 'OpenDNS'; '208.67.220.220' = 'OpenDNS'; '94.140.14.14' = 'AdGuard DNS'
}

# Reverse DNS names -> the company behind them.
$script:CnOrgs = @(
    @('1e100\.net$|google|gstatic', 'Google'), @('akamai', 'Akamai (CDN)'), @('cloudfront\.net$', 'Amazon CloudFront (CDN)'), @('amazonaws\.com$', 'Amazon AWS'),
    @('msedge\.net$|azure|microsoft|windows\.net$|live\.com$', 'Microsoft'), @('fastly', 'Fastly (CDN)'), @('cloudflare', 'Cloudflare'), @('telenor', 'Telenor'),
    @('hetzner', 'Hetzner'), @('ovh', 'OVH'), @('vultr', 'Vultr'), @('tele2', 'Tele2'), @('fbcdn|facebook', 'Meta'), @('apple\.com$|aaplimg', 'Apple'), @('telia', 'Telia')
)

# Resolves the catalogue's names in the background (every 5 minutes while the tab is shown), so
# the addresses the tool talks to can be named.
function Update-NtCnKnown {
    param($State)
    foreach ($t in @($script:CnKnownTasks)) {
        if (-not $t.Task.IsCompleted) { continue }
        try { if ([string]$t.Task.Status -eq 'RanToCompletion') { foreach ($a in $t.Task.Result) { $script:CnKnown[$a.ToString()] = @{ Host = $t.Entry[0]; Short = $t.Entry[1]; Long = $t.Entry[2] } } } } catch { }
        $script:CnKnownTasks.Remove($t)
    }
    if (((Get-Date) - $script:CnKnownAt).TotalMinutes -lt 5 -or [bool]$State.MonPaused) { return }
    $script:CnKnownAt = Get-Date
    foreach ($e in @(Get-NtCnCatalog $State)) {
        try { [void]$script:CnKnownTasks.Add(@{ Task = [System.Net.Dns]::GetHostAddressesAsync([string]$e[0]); Entry = $e }) } catch { }
    }
}

# This PC's own IPv6 addresses and their /64 networks (refreshed every minute).
function Get-NtCnOwn6 {
    $o = $script:CnOwn6
    if (((Get-Date) - [DateTime]$o.At).TotalSeconds -lt 60) { return $o }
    $o.At = Get-Date; $o.Addr = @{}; $o.Pre = @{}
    try {
        foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
            if ([string]$nic.OperationalStatus -ne 'Up') { continue }
            foreach ($u in $nic.GetIPProperties().UnicastAddresses) {
                $a = $u.Address
                if ($a.AddressFamily -ne 'InterNetworkV6') { continue }
                $o.Addr[($a.ToString() -replace '%\d+$', '')] = $true
                if (-not $a.IsIPv6LinkLocal) { $o.Pre[(Get-NtCnPrefix64 $a)] = $true }
            }
        }
    } catch { }
    $o
}

function Get-NtCnPrefix64 {
    param([System.Net.IPAddress]$A)
    $b = $A.GetAddressBytes()
    (($b[0..7] | ForEach-Object { '{0:x2}' -f $_ }) -join '')
}

$script:CnPorts = @{
    53 = 'DNS lookups'; 80 = 'web (HTTP)'; 443 = 'web (HTTPS)'; 123 = 'time (NTP)'; 161 = 'SNMP (switch / printer)'; 162 = 'SNMP traps'
    514 = 'router logs (syslog)'; 1883 = 'MQTT (Home Assistant)'; 8883 = 'MQTT over TLS'; 5353 = 'mDNS (device names)'; 5355 = 'LLMNR (names)'
    137 = 'NetBIOS names'; 138 = 'NetBIOS'; 1900 = 'UPnP / SSDP (discovery)'; 3702 = 'WS-Discovery'; 67 = 'DHCP'; 68 = 'DHCP'
    22 = 'SSH'; 3389 = 'Remote Desktop'; 445 = 'file sharing (SMB)'; 5201 = 'LAN speed test (iperf)'
}

function New-NtConnsTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $script:CnState = $State
    $page = New-Object System.Windows.Forms.TabPage
    $page.Text = 'App connections'
    $page.BackColor = Get-NtColor 'Back'
    $bar = New-Object System.Windows.Forms.FlowLayoutPanel
    $bar.Dock = [System.Windows.Forms.DockStyle]::Top
    $bar.Height = 38
    $bar.Padding = New-Object System.Windows.Forms.Padding(6, 6, 6, 0)
    $bar.BackColor = Get-NtColor 'Node'
    $btnRefresh = New-Object System.Windows.Forms.Button
    $btnRefresh.Text = 'Refresh'
    $btnRefresh.AutoSize = $true
    $btnRefresh.Add_Click({ try { $script:CnState.Conns.Last = [DateTime]::MinValue; Update-NtConnsTab -State $script:CnState -Visible $true } catch { } })
    $btnCopy = New-Object System.Windows.Forms.Button
    $btnCopy.Text = 'Copy list'
    $btnCopy.AutoSize = $true
    $btnCopy.Add_Click({ try { [System.Windows.Forms.Clipboard]::SetText((Get-NtConnsText)) } catch { } })
    $btnExp = New-Object System.Windows.Forms.Button
    $btnExp.Text = 'Export...'
    $btnExp.AutoSize = $true
    $btnExp.Add_Click({ try { Show-NtConnsExport } catch { } })
    $chkWeb = New-Object System.Windows.Forms.CheckBox
    $chkWeb.Text = 'Include web views (Browser tab)'
    $chkWeb.AutoSize = $true
    $chkWeb.Checked = $true
    $chkWeb.Margin = New-Object System.Windows.Forms.Padding(12, 5, 0, 0)
    $chkWeb.Add_CheckedChanged({ try { $script:CnState.Conns.Last = [DateTime]::MinValue } catch { } })
    $chkClosed = New-Object System.Windows.Forms.CheckBox
    $chkClosed.Text = 'Show closing (TIME_WAIT ...)'
    $chkClosed.AutoSize = $true
    $chkClosed.Checked = $false
    $chkClosed.Margin = New-Object System.Windows.Forms.Padding(12, 5, 0, 0)
    $chkClosed.Add_CheckedChanged({ try { $script:CnState.Conns.Last = [DateTime]::MinValue } catch { } })
    $lblShow = New-Object System.Windows.Forms.Label
    $lblShow.Text = 'Show'
    $lblShow.AutoSize = $true
    $lblShow.Margin = New-Object System.Windows.Forms.Padding(14, 8, 0, 0)
    $cmbShow = New-Object System.Windows.Forms.ComboBox
    $cmbShow.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $cmbShow.Width = 190
    [void]$cmbShow.Items.AddRange(@('All', 'This PC only', 'Local network only', 'Internet only', 'Local network + Internet'))
    $cmbShow.SelectedIndex = 0
    $cmbShow.Add_SelectedIndexChanged({ try { $script:CnState.Conns.Last = [DateTime]::MinValue; Update-NtConnsTab -State $script:CnState -Visible $true } catch { } })
    $lbl = New-Object System.Windows.Forms.Label
    $lbl.AutoSize = $true
    $lbl.Margin = New-Object System.Windows.Forms.Padding(14, 8, 0, 0)
    $bar.Controls.AddRange(@($btnRefresh, $btnCopy, $btnExp, $lblShow, $cmbShow, $chkWeb, $chkClosed, $lbl))

    $list = New-Object System.Windows.Forms.ListView
    $list.Dock = [System.Windows.Forms.DockStyle]::Fill
    $list.View = [System.Windows.Forms.View]::Details
    $list.FullRowSelect = $true
    $list.GridLines = $true
    $list.HideSelection = $false
    $list.BorderStyle = [System.Windows.Forms.BorderStyle]::None
    $list.Font = New-Object System.Drawing.Font('Consolas', 9)
    $list.ShowItemToolTips = $true
    foreach ($c in $script:CnCols) { [void]$list.Columns.Add([string]$c[0], [int]$c[1]) }
    $groups = @{}
    foreach ($k in $script:CnScopes.Keys) { $g = New-Object System.Windows.Forms.ListViewGroup($k, [string]$script:CnScopes[$k][1]); [void]$list.Groups.Add($g); $groups[$k] = $g }
    $list.ShowGroups = $true
    Enable-NtThemeList -List $list
    $page.Controls.AddRange(@($list, $bar))
    $State.Conns = @{ Page = $page; List = $list; Label = $lbl; Web = $chkWeb; Closed = $chkClosed; Show = $cmbShow; Groups = $groups; Last = [DateTime]::MinValue; Rows = @() }
    $page
}

function Get-NtCnProcName {
    param([int]$ProcId)
    if ($ProcId -eq $PID) { return 'tool' }
    if (-not $script:CnProc.ContainsKey($ProcId)) {
        $n = ''
        try { $n = [string](Get-Process -Id $ProcId -ErrorAction Stop).ProcessName } catch { }
        if ($n -match '(?i)webview') { $n = 'web view' }
        $script:CnProc[$ProcId] = $n
    }
    ('{0} ({1})' -f $script:CnProc[$ProcId], $ProcId)
}

function Test-NtCnPrivate {
    param([string]$Ip)
    ($Ip -match '^(10\.|127\.|192\.168\.|169\.254\.|172\.(1[6-9]|2\d|3[01])\.|0\.0\.0\.0|::$|::1$|fe80:|fd|fc)')
}

# Who is at the other end: the router, a DNS server, a known device, or the reverse DNS name.
function Get-NtCnWho {
    param($State, [string]$Ip)
    if ($Ip -eq '' -or $Ip -eq '0.0.0.0' -or $Ip -eq '::') { return '' }
    if ($Ip -eq '127.0.0.1' -or $Ip -eq '::1') { return 'this PC' }
    if ($Ip -eq [string]$State.GwIP) { return 'router' }
    if (@($State.DnsServers) -contains $Ip) { return 'DNS server' }
    if ($script:CnFixed.ContainsKey($Ip)) { return [string]$script:CnFixed[$Ip] }
    if ($script:CnKnown.ContainsKey($Ip)) { return [string]$script:CnKnown[$Ip].Host }
    if ($Ip -match ':') {
        $o6 = Get-NtCnOwn6
        if ($o6.Addr.ContainsKey($Ip)) { return 'this PC (IPv6)' }
        if ($Ip -match '^fe80:') { return 'device on your network (IPv6 link-local)' }
        try { if ($o6.Pre.ContainsKey((Get-NtCnPrefix64 ([System.Net.IPAddress]::Parse($Ip))))) { return 'device on your network (IPv6)' } } catch { }
    }
    try {
        foreach ($e in @($State.Mon.Inventory.Values)) {
            if ([string]$e.IP -eq $Ip) { $n = [string]$e.Label; if ($n -eq '') { $n = [string]$e.Name }; if ($n -eq '') { $n = [string]$e.Vendor }; if ($n -ne '') { return $n } }
        }
    } catch { }
    if (Test-NtCnPrivate $Ip) { return '' }
    if (-not $script:CnRdns.ContainsKey($Ip)) {
        if ([bool]$State.MonPaused) { return '' }
        $t = $null
        try { $t = [System.Net.Dns]::GetHostEntryAsync($Ip) } catch { }
        $script:CnRdns[$Ip] = @{ Task = $t; Name = '' }
        return ''
    }
    $r = $script:CnRdns[$Ip]
    if ($null -ne $r.Task -and $r.Task.IsCompleted) {
        try { if ([string]$r.Task.Status -eq 'RanToCompletion') { $r.Name = [string]$r.Task.Result.HostName } } catch { }
        if ($r.Name -eq $Ip) { $r.Name = '' }
        $r.Task = $null
    }
    $n = [string]$r.Name
    if ($n -ne '') { foreach ($org in $script:CnOrgs) { if ($n -match $org[0]) { return ('{0} ({1})' -f $org[1], $n) } } }
    $n
}

# 'local' (this PC), 'lan' (router / home devices) or 'inet' (internet) for one row.
function Get-NtCnScope {
    param($State, [string]$Proto, [string]$Ip, [string]$StateText, [string]$Who)
    if ($Ip -eq '' -or $StateText -eq 'LISTEN' -or $StateText -eq 'BOUND') { return 'local' }
    if ($Ip -match '^(127\.|0\.0\.0\.0$)' -or $Ip -eq '::1' -or $Ip -eq '::' -or $Who -like 'this PC*') { return 'local' }
    if (Test-NtCnLan $State $Ip $Who) { return 'lan' }
    if ($Ip -match '^(fe80:|fd|fc)') { return 'lan' }
    'inet'
}

function Test-NtCnLan {
    param($State, [string]$Ip, [string]$Who)
    if ($Ip -eq '') { return $false }
    if ($Who -like 'device on your network*' -or $Who -eq 'router') { return $true }
    if ($Ip -match '^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|169\.254\.)') { return $true }
    $false
}

# Plain-language description of one row.
function Get-NtCnDescription {
    param($State, [string]$Proto, [string]$Ip, [int]$LocalPort, [int]$RemotePort, [string]$StateText, [string]$Proc, [string]$Who, [string]$Purpose)
    $dash = 8787
    try { $dash = [int]$State.Settings['DashboardPort'] } catch { }
    $closing = $(if ($StateText -in 'TIME_WAIT', 'CLOSE_WAIT', 'FIN_WAIT1', 'FIN_WAIT2', 'CLOSING', 'LAST_ACK') { ' The connection is closing down.' } else { '' })
    if ($StateText -eq 'LISTEN') {
        if ($LocalPort -eq $dash) { return ('Phone dashboard: waits for your phone to open http://<this PC>:{0}/<key> on the home network (Settings -> PHONE DASHBOARD). Nothing is sent until your phone asks.' -f $LocalPort) }
        if ($Proc -like 'web view*') { return 'Internal port of the Browser tab (Edge engine); not reachable from the network.' }
        return ('Waiting for incoming connections on port {0}, opened by one of the tools.' -f $LocalPort)
    }
    if ($Proto -like 'UDP*') {
        if ([bool]$State.Settings['SyslogEnabled'] -and $LocalPort -eq [int]$State.Settings['SyslogPort']) { return 'Router log receiver: your router sends its log lines here (Tools -> Router logs). Listens only.' }
        switch ($LocalPort) {
            5353 { return 'mDNS: listens for devices announcing their names and services (phones, printers, Chromecast, AirPlay). Used for device names.' }
            1900 { return 'UPnP / SSDP discovery: finds the router, TVs and media devices on the network.' }
            5355 { return 'LLMNR: Windows-style name lookups on the local network.' }
            137 { return 'NetBIOS: asks Windows PCs and NAS boxes for their names.' }
            3702 { return 'WS-Discovery: finds printers and Windows devices.' }
            68 { return 'DHCP: checks which DHCP servers answer on the network (rogue DHCP check).' }
        }
        if ($Proc -like 'web view*') { return 'The Browser tab (Edge engine): UDP for DNS or QUIC (HTTP/3) to the web sites you open.' }
        return 'Short-lived UDP socket for lookups: DNS questions, device discovery or ping-sweep answers. UDP has no fixed partner, so there is no remote address.'
    }
    $port = $(if ($script:CnPorts.ContainsKey($RemotePort)) { [string]$script:CnPorts[$RemotePort] } else { 'port ' + $RemotePort })
    if ($Proc -like 'web view*') { return ('Browser tab (Edge engine) loading a web page, content or ads from {0} ({1}).{2}' -f $(if ($Who -ne '') { $Who } else { $Ip }), $port, $closing) }
    if ($RemotePort -eq $dash -or $LocalPort -eq $dash) { return ('Your phone ({0}) is reading the phone dashboard.{1}' -f $(if ($Who -ne '') { $Who } else { $Ip }), $closing) }
    if ($script:CnKnown.ContainsKey($Ip)) { $k = $script:CnKnown[$Ip]; return ('{0}: {1} ({2}, {3}).{4}' -f $k.Short, $k.Long, $k.Host, $port, $closing) }
    if ($script:CnFixed.ContainsKey($Ip)) { return ('{0}: a public DNS service - DNS checks, DNS benchmark or the internet ping ({1}).{2}' -f $script:CnFixed[$Ip], $port, $closing) }
    if ($Who -eq 'this PC' -or $Who -eq 'this PC (IPv6)') { return ('Connection inside this PC ({0}).{1}' -f $port, $closing) }
    if (Test-NtCnLan $State $Ip $Who) {
        $dev = $(if ($Who -ne '') { $Who } else { 'A device' })
        switch ($RemotePort) {
            161 { return ('{0} on your network: reading its SNMP information (Tools -> SNMP / switch tools).{1}' -f $dev, $closing) }
            1883 { return ('{0} on your network: MQTT broker (Home Assistant).{1}' -f $dev, $closing) }
            5201 { return ('{0} on your network: LAN speed test.{1}' -f $dev, $closing) }
        }
        if ($RemotePort -in 80, 443, 8080, 8443, 5000, 49152, 1400, 8008, 8009) { return ('{0} on your network: the tool reads its web page / UPnP description to identify the device (model, maker), or a tool you opened ({1}).{2}' -f $dev, $port, $closing) }
        return ('{0} on your network: the port check sees which services it offers - connects and closes again, nothing else is sent ({1}).{2}' -f $dev, $port, $closing)
    }
    ('Internet server {0} ({1}). Not one of the tool''s regular services - most likely started by a tool you ran (Tools tab), e.g. port check, IP info or VPN test.{2}' -f $(if ($Who -ne '') { $Who } else { $Ip }), $port, $closing)
}

function Get-NtCnPurpose {
    param($State, [string]$Proto, [int]$LocalPort, [int]$RemotePort, [string]$StateText, [string]$Proc)
    $dash = 8787
    try { $dash = [int]$State.Settings['DashboardPort'] } catch { }
    if ($StateText -eq 'LISTEN') {
        if ($LocalPort -eq $dash) { return 'phone dashboard (waits for your phone)' }
        return ('listening on {0}' -f $LocalPort)
    }
    if ($Proto -like 'UDP*') {
        if ($LocalPort -eq [int]$State.Settings['SyslogPort'] -and [bool]$State.Settings['SyslogEnabled']) { return 'router logs (syslog receiver)' }
        if ($script:CnPorts.ContainsKey($LocalPort)) { return [string]$script:CnPorts[$LocalPort] }
        if ($Proc -like 'web view*') { return 'web page (QUIC / DNS)' }
        return 'UDP socket (lookups / discovery)'
    }
    if ($RemotePort -eq $dash -or $LocalPort -eq $dash) { return 'phone dashboard' }
    $p = ''
    if ($script:CnPorts.ContainsKey($RemotePort)) { $p = [string]$script:CnPorts[$RemotePort] } else { $p = ('port {0}' -f $RemotePort) }
    if ($Proc -like 'web view*') { $p = 'web page: ' + $p }
    $p
}

function Format-NtCnBytes {
    param([string]$B)
    if ($B -eq '') { return '' }
    $v = [double]$B
    if ($v -ge 1MB) { return ('{0:N1} MB' -f ($v / 1MB)) }
    if ($v -ge 1KB) { return ('{0:N1} KB' -f ($v / 1KB)) }
    ('{0:N0} B' -f $v)
}

# Builds the rows: @{ Key; Cells }.
function Get-NtConnsRows {
    param($State)
    $rows = New-Object System.Collections.ArrayList
    $web = [bool]$State.Conns.Web.Checked
    $closed = [bool]$State.Conns.Closed.Checked
    foreach ($r in @(Get-NtAppSockets)) {
        $procId = [int]$r[6]
        if (-not $web -and $procId -ne $PID) { continue }
        $st = [string]$r[5]
        if (-not $closed -and $st -in 'TIME_WAIT', 'CLOSE_WAIT', 'FIN_WAIT1', 'FIN_WAIT2', 'CLOSING', 'LAST_ACK', 'CLOSED', 'DELETE_TCB') { continue }
        $proc = Get-NtCnProcName $procId
        $lp = [int]$r[2]
        $rp = 0; if ([string]$r[4] -ne '') { $rp = [int]$r[4] }
        $local = $(if ([string]$r[1] -match ':') { '[{0}]:{1}' -f $r[1], $lp } else { '{0}:{1}' -f $r[1], $lp })
        $remote = ''
        if ([string]$r[3] -ne '' -and $st -ne 'LISTEN') { $remote = $(if ([string]$r[3] -match ':') { '[{0}]:{1}' -f $r[3], $rp } else { '{0}:{1}' -f $r[3], $rp }) }
        $who = $(if ($remote -ne '') { Get-NtCnWho $State ([string]$r[3]) } else { '' })
        $order = $(switch ($st) { 'ESTABLISHED' { 0 } 'LISTEN' { 1 } 'BOUND' { 2 } default { 3 } })
        $purpose = Get-NtCnPurpose $State ([string]$r[0]) $lp $rp $st $proc
        if ($remote -ne '' -and $script:CnKnown.ContainsKey([string]$r[3])) { $purpose = [string]$script:CnKnown[[string]$r[3]].Short }
        $desc = Get-NtCnDescription $State ([string]$r[0]) ([string]$r[3]) $lp $rp $st $proc $who $purpose
        $scope = Get-NtCnScope $State ([string]$r[0]) $(if ($remote -ne '') { [string]$r[3] } else { '' }) $st $who
        [void]$rows.Add(@{ Key = ('{0}|{1}|{2}' -f $r[0], $local, $remote); Order = $order; Scope = $scope; Cells = @([string]$r[0], $local, $remote, $who, $st, $purpose, $proc, (Format-NtCnBytes ([string]$r[7])), (Format-NtCnBytes ([string]$r[8])), $desc) })
    }
    # ICMP: the tool's own pings (live map, ping graph, path trace)
    $paused = [bool]$State.MonPaused
    $icmpState = $(if ($paused) { 'paused' } else { 'pinging' })
    if ($paused) { $icmpState = 'paused' }
    # while paused nothing is pinged: no ICMP rows
    if (-not $paused) { try {
        foreach ($ip in @($State.Stats.Keys)) {
            $rec = $State.Stats[$ip]
            $lost = [int]$rec.Sent - [int]$rec.Ok
            $w = Get-NtCnWho $State ([string]$ip)
            $d = $(if ($ip -eq [string]$State.GwIP) { 'Pings the router every few seconds: is the local network (Wi-Fi / cable) OK? Feeds the live map, outages and lag-spike detection.' } elseif ($ip -eq [string]$State.ProbeHost) { 'Pings an internet address every few seconds: is the internet OK? Feeds the live map, outages, the ISP report and lag-spike detection.' } else { 'Pings this device regularly to see whether it is online (live map, device timeline, uptime).' })
            [void]$rows.Add(@{ Key = 'ICMP|live|' + $ip; Order = 4; Scope = (Get-NtCnScope $State 'ICMP' ([string]$ip) 'ICMP' $w); Cells = @('ICMP', '', [string]$ip, $w, $icmpState, ('live ping ({0} sent, {1} lost)' -f [int]$rec.Sent, $lost), 'tool', '', '', $d) })
        }
    } catch { }
    try {
        if ($null -ne $State.PG) {
            foreach ($t in @($State.PG.Targets)) {
                [void]$rows.Add(@{ Key = 'ICMP|pg|' + [string]$t.Address; Order = 4; Scope = (Get-NtCnScope $State 'ICMP' ([string]$t.Address) 'ICMP' (Get-NtCnWho $State ([string]$t.Address))); Cells = @('ICMP', '', [string]$t.Address, ([string]$t.Label), $icmpState, 'Ping graph (every second)', 'tool', '', '', ('Ping graph tab: pings {0} every second and draws the latency (Settings -> ping graph targets).' -f [string]$t.Label)) })
            }
        }
    } catch { } }
    try {
        $pth = $State.Mon.Path
        if ($null -ne $pth -and [bool]$pth.Running) {
            [void]$rows.Add(@{ Key = 'ICMP|path'; Order = 4; Scope = (Get-NtCnScope $State 'ICMP' ([string]$pth.TargetIP) 'ICMP' (Get-NtCnWho $State ([string]$pth.TargetIP))); Cells = @('ICMP', '', [string]$pth.TargetIP, [string]$pth.Target, $icmpState, 'Path trace (pings with rising TTL)', 'tool', '', '', ('Path tab: traces every hop between you and {0} with pings that expire one hop further each time, to show where delay or loss starts. Runs until you press Stop.' -f [string]$pth.Target)) })
        }
    } catch { }
    # filter (Show box) and sort: this PC, local network, internet
    $show = 0
    try { $show = [int]$State.Conns.Show.SelectedIndex } catch { }
    $keep = switch ($show) { 1 { @('local') } 2 { @('lan') } 3 { @('inet') } 4 { @('lan', 'inet') } default { @('local', 'lan', 'inet') } }
    $rank = @{ local = 0; lan = 1; inet = 2 }
    @($rows | Where-Object { $keep -contains $_.Scope } | Sort-Object { $rank[$_.Scope] }, { $_.Order }, { $_.Cells[0] }, { $_.Cells[2] })
}

# Scope name + the cells (the export order: Scope first, Description last).
function Get-NtCnRowCells {
    param($Row)
    @([string]$script:CnScopes[[string]$Row.Scope][0]) + @($Row.Cells)
}

function Get-NtConnsText {
    $st = $script:CnState
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine((@($script:CnCols | ForEach-Object { $_[0] }) -join "`t"))
    foreach ($r in @($st.Conns.Rows)) { [void]$sb.AppendLine((@(Get-NtCnRowCells $r) -join "`t")) }
    $sb.ToString()
}

# Refreshes the list every 2 seconds while the tab is shown.
function Update-NtConnsTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [bool]$Visible = $false)
    $c = $State.Conns
    if ($null -eq $c -or -not $Visible) { return }
    if (((Get-Date) - [DateTime]$c.Last).TotalSeconds -lt 2) { return }
    $c.Last = Get-Date
    try { Update-NtCnKnown $State } catch { }
    $rows = @(Get-NtConnsRows $State)
    $c.Rows = $rows
    $list = $c.List
    $selKey = ''
    if ($list.SelectedItems.Count -gt 0) { $selKey = [string]$list.SelectedItems[0].Tag }
    $top = 0
    try { if ($null -ne $list.TopItem) { $top = $list.TopItem.Index } } catch { }
    $list.BeginUpdate()
    try {
        $list.Items.Clear()
        foreach ($r in $rows) {
            $it = New-Object System.Windows.Forms.ListViewItem([string]$script:CnScopes[[string]$r.Scope][0])
            for ($i = 0; $i -lt $r.Cells.Count; $i++) { [void]$it.SubItems.Add([string]$r.Cells[$i]) }
            try { $it.Group = $c.Groups[[string]$r.Scope] } catch { }
            $it.Tag = [string]$r.Key
            $it.ToolTipText = ('{0}  {1} -> {2}{3}{4}' -f $r.Cells[0], $r.Cells[1], $r.Cells[2], [Environment]::NewLine, $r.Cells[9])
            [void]$list.Items.Add($it)
            if ($selKey -ne '' -and [string]$r.Key -eq $selKey) { $it.Selected = $true }
        }
    } finally { $list.EndUpdate() }
    try { if ($top -gt 0 -and $top -lt $list.Items.Count) { $list.TopItem = $list.Items[$top] } } catch { }
    $tcp = @($rows | Where-Object { $_.Cells[0] -like 'TCP*' })
    $est = @($tcp | Where-Object { $_.Cells[4] -eq 'ESTABLISHED' }).Count
    $lis = @($tcp | Where-Object { $_.Cells[4] -eq 'LISTEN' }).Count
    $udp = @($rows | Where-Object { $_.Cells[0] -like 'UDP*' }).Count
    $icmp = @($rows | Where-Object { $_.Cells[0] -eq 'ICMP' }).Count
    $bytesNote = $(if (Get-NtAppIsAdminStats) { 'bytes per connection since it was first seen' } else { 'run as administrator to see bytes per TCP connection' })
    $nLocal = @($rows | Where-Object { $_.Scope -eq 'local' }).Count
    $nLan = @($rows | Where-Object { $_.Scope -eq 'lan' }).Count
    $nInet = @($rows | Where-Object { $_.Scope -eq 'inet' }).Count
    foreach ($k in $script:CnScopes.Keys) {
        $n = @($rows | Where-Object { $_.Scope -eq $k }).Count
        try { $c.Groups[$k].Header = ('{0}   ({1})' -f $script:CnScopes[$k][1], $n) } catch { }
    }
    $c.Label.Text = $(if ([bool]$State.MonPaused) { 'PAUSED (nothing is pinged or scanned; what is left closes within ~10 s)   ' } else { '' }) + ('This PC {0}  |  Local network {1}  |  Internet {2}     TCP {3} ({4} open, {5} listening)  UDP {6}  ICMP {7}   |   {8}' -f $nLocal, $nLan, $nInet, $tcp.Count, $est, $lis, $udp, $icmp, $bytesNote)
}

# Saves the list as CSV (opens in Excel; uses this PC's list separator), aligned text, or an HTML
# report with the descriptions. The format follows the file extension.
function Export-NtConnsFile {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $st = $script:CnState
    $c = $st.Conns
    $c.Last = [DateTime]::MinValue
    Update-NtConnsTab -State $st -Visible $true
    $rows = @($c.Rows)
    $head = @($script:CnCols | ForEach-Object { [string]$_[0] })
    $when = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    $ext = [System.IO.Path]::GetExtension($Path).ToLower()
    $enc = New-Object System.Text.UTF8Encoding($true)          # BOM: Excel reads the characters right
    $sb = New-Object System.Text.StringBuilder
    if ($ext -eq '.csv') {
        $sep = [System.Globalization.CultureInfo]::CurrentCulture.TextInfo.ListSeparator
        if ([string]::IsNullOrEmpty($sep)) { $sep = ',' }
        $q = { param($v) '"' + ([string](ConvertTo-NtCsvSafe $v)).Replace('"', '""') + '"' }
        [void]$sb.AppendLine((@($head | ForEach-Object { & $q $_ }) -join $sep))
        foreach ($r in $rows) { [void]$sb.AppendLine((@(Get-NtCnRowCells $r | ForEach-Object { & $q $_ }) -join $sep)) }
    } elseif ($ext -eq '.html' -or $ext -eq '.htm') {
        $h = { param($v) [System.Net.WebUtility]::HtmlEncode([string]$v) }
        [void]$sb.AppendLine('<!DOCTYPE html><html><head><meta charset="utf-8"><title>Network tool - app connections</title>')
        [void]$sb.AppendLine('<style>body{font-family:Consolas,monospace;background:#0c0700;color:#ffb000;margin:20px}h1{font-size:18px}p{color:#c27f00}table{border-collapse:collapse;width:100%}th,td{border:1px solid #7a4f00;padding:4px 6px;text-align:left;vertical-align:top;font-size:12px}th{background:#3d2700;color:#fff4d8}td.d{color:#ffe2a6;font-family:Segoe UI,Arial,sans-serif}</style></head><body>')
        [void]$sb.AppendLine(('<h1>Network tool - app connections</h1><p>{0} on {1} - {2}</p>' -f $when, (& $h ([Environment]::MachineName)), (& $h ([string]$c.Label.Text))))
        [void]$sb.AppendLine('<table><tr>' + ((@($head | ForEach-Object { '<th>' + (& $h $_) + '</th>' })) -join '') + '</tr>')
        $lastScope = ''
        foreach ($r in $rows) {
            $cells = @(Get-NtCnRowCells $r)
            if ([string]$r.Scope -ne $lastScope) { $lastScope = [string]$r.Scope; [void]$sb.AppendLine(('<tr><th colspan="{0}" style="background:#1a1000;color:#ffc23d;font-size:13px">{1}</th></tr>' -f $cells.Count, (& $h ([string]$script:CnScopes[$lastScope][1])))) }
            $tds = for ($i = 0; $i -lt $cells.Count; $i++) { if ($i -eq $cells.Count - 1) { '<td class="d">' + (& $h $cells[$i]) + '</td>' } else { '<td>' + (& $h $cells[$i]) + '</td>' } }
            [void]$sb.AppendLine('<tr>' + (@($tds) -join '') + '</tr>')
        }
        [void]$sb.AppendLine('</table></body></html>')
    } else {
        [void]$sb.AppendLine(('Network tool - app connections   {0}   {1}' -f $when, [Environment]::MachineName))
        [void]$sb.AppendLine([string]$c.Label.Text)
        [void]$sb.AppendLine('')
        $w = @(); for ($i = 0; $i -lt $head.Count - 1; $i++) { $m = $head[$i].Length; foreach ($r in $rows) { $m = [Math]::Max($m, ([string](Get-NtCnRowCells $r)[$i]).Length) }; $w += [Math]::Min($m, 60) }
        $fmt = { param($cells) $parts = for ($i = 0; $i -lt $w.Count; $i++) { $v = [string]$cells[$i]; if ($v.Length -gt $w[$i]) { $v = $v.Substring(0, $w[$i] - 1) + '~' }; $v.PadRight($w[$i]) }; (@($parts) -join '  ').TrimEnd() }
        [void]$sb.AppendLine((& $fmt $head))
        [void]$sb.AppendLine(('-' * ((($w | Measure-Object -Sum).Sum) + 2 * ($w.Count - 1))))
        $lastScope = ''
        foreach ($r in $rows) {
            if ([string]$r.Scope -ne $lastScope) { $lastScope = [string]$r.Scope; [void]$sb.AppendLine(''); [void]$sb.AppendLine(('== {0} ==' -f $script:CnScopes[$lastScope][1])) }
            [void]$sb.AppendLine((& $fmt @(Get-NtCnRowCells $r)))
            [void]$sb.AppendLine(('    ' + [string]$r.Cells[$r.Cells.Count - 1]))
        }
    }
    [System.IO.File]::WriteAllText($Path, $sb.ToString(), $enc)
    $Path
}

function Show-NtConnsExport {
    $dlg = New-Object System.Windows.Forms.SaveFileDialog
    $dlg.Filter = 'CSV for Excel (*.csv)|*.csv|HTML report (*.html)|*.html|Text (*.txt)|*.txt'
    $dlg.FileName = ('app-connections_{0}.csv' -f (Get-Date).ToString('yyyy-MM-dd_HHmm'))
    if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return '' }
    $f = $dlg.FileName
    if ([System.IO.Path]::GetExtension($f) -eq '') { $f += @('.csv', '.html', '.txt')[[Math]::Max(0, $dlg.FilterIndex - 1)] }
    [void](Export-NtConnsFile -Path $f)
    try { $script:CnState.Summary = 'Saved ' + $f } catch { }
    $f
}

Export-ModuleMember -Function New-NtConnsTab, Update-NtConnsTab, Get-NtConnsText, Export-NtConnsFile, Show-NtConnsExport
