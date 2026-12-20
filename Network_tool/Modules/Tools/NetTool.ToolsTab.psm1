# NetTool.ToolsTab
# The "Tools" tab: a list of tools on the left, the selected tool's inputs and a terminal-style
# output box on the right. Slow tools run in their own background runspace and stream their
# output lines; Update-NtToolsTab (main timer) moves them into the output box.
# Event handlers here are plain scriptblocks (no GetNewClosure) that read $script: state, so they
# can call this module's private functions. ASCII only.

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Models.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Intel.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Render.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Theme.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Monitor.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.ToolsEngine.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Extras.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Reports.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Extras2.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Watch.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Presence.psm1') -DisableNameChecking

$script:ToolModules = @(
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1'),
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Models.psm1'),
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Intel.psm1'),
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Checks.psm1'),
    (Join-Path $PSScriptRoot 'NetTool.ToolsEngine.psm1'),
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Bluetooth.psm1'),
    (Join-Path $PSScriptRoot 'NetTool.Extras.psm1'),
    (Join-Path $PSScriptRoot 'NetTool.Extras2.psm1')
)

$script:TS = $null            # the shared $State
$script:LastDiag = ''
$script:CmdsTab = $null        # Quick commands lives in its own tab once New-NtQuickCmdsTab ran
$script:LastToolIdx = -1
$script:SyslogShownVer = -1
$script:QrText = ''
$script:UI = @{}              # tool key -> controls
$script:Jobs = @{}            # job key -> running job
$script:RouterAdmin = ''      # admin page found by "Router info"
$script:Inputs = New-Object System.Collections.ArrayList
$script:WalkRows = New-Object System.Collections.ArrayList
$script:ToolList = @(
    @('wol', 'Wake-on-LAN'),
    @('ports', 'Port scan'),
    @('dns', 'DNS lookup'),
    @('whois', 'IP / domain info'),
    @('subnet', 'Subnet calculator'),
    @('perf', 'LAN speed test'),
    @('walk', 'Wi-Fi walk test + heat map'),
    @('capture', 'Packet capture'),
    @('conns', 'Connections (this PC)'),
    @('listen', 'Open ports (this PC)'),
    @('fixit', 'Fix-it'),
    @('nat', 'NAT type (gaming)'),
    @('gameping', 'Game server ping'),
    @('vpn', 'VPN leak test'),
    @('ipplan', 'IP planner'),
    @('router', 'Router info'),
    @('bt', 'Bluetooth scan'),
    @('cmds', 'Quick commands'),
    @('diag', 'Diagnostics bundle'),
    @('isp', 'ISP report'),
    @('apps', 'Programs using the network'),
    @('networks', 'Networks seen'),
    @('exposure', 'What the internet sees'),
    @('shares', 'Shared folders (LAN)'),
    @('dnsfilter', 'DNS filtering test'),
    @('snmp', 'SNMP (printers, NAS, switches)'),
    @('wifiqr', 'Wi-Fi QR code'),
    @('ipv6', 'IPv6 overview'),
    @('wifilog', 'Wi-Fi drops and roaming'),
    @('spikes', 'Latency spike hunter'),
    @('hotspot', 'Hotspot / captive portal check'),
    @('devreview', 'Device security review'),
    @('syslog', 'Router logs (syslog)'),
    @('schedule', 'Scheduled tasks'),
    @('mtu', 'MTU / fragmentation finder'),
    @('uptime', 'Device uptime leaderboard'),
    @('roam', 'Wi-Fi roaming test'),
    @('segment', 'VLAN / segmentation check'),
    @('swports', 'Switch port map (SNMP)'),
    @('poe', 'PoE power (SNMP)'),
    @('dnsbench', 'DNS benchmark'),
    @('svcboard', 'Service board (is it me or them?)')
)

# The list on the left is grouped by where the tool's traffic goes, alphabetical inside a group.
$script:ToolGroups = [ordered]@{
    wifi  = 'WI-FI TESTS'
    local = 'THIS PC  -  nothing leaves the PC'
    lan   = 'LOCAL NETWORK  -  your devices'
    inet  = 'INTERNET  -  external servers'
}
$script:ToolGroupOf = @{
    walk = 'wifi'; roam = 'wifi'; wifilog = 'wifi'
    subnet = 'local'; capture = 'local'; conns = 'local'; listen = 'local'; fixit = 'local'; ipplan = 'local'; cmds = 'local'; diag = 'local'
    isp = 'local'; apps = 'local'; networks = 'local'; wifiqr = 'local'; ipv6 = 'local'; spikes = 'local'; schedule = 'local'; uptime = 'local'
    wol = 'lan'; ports = 'lan'; perf = 'lan'; router = 'lan'; bt = 'lan'; shares = 'lan'; snmp = 'lan'; devreview = 'lan'; syslog = 'lan'
    segment = 'lan'; swports = 'lan'; poe = 'lan'
    dns = 'inet'; whois = 'inet'; nat = 'inet'; gameping = 'inet'; vpn = 'inet'; exposure = 'inet'; dnsfilter = 'inet'; hotspot = 'inet'
    mtu = 'inet'; dnsbench = 'inet'; svcboard = 'inet'
}
function Get-NtToolGroup { param([string]$Key) if ($script:ToolGroupOf.ContainsKey($Key)) { [string]$script:ToolGroupOf[$Key] } else { 'local' } }
$script:GroupRank = @{}
$gi = 0; foreach ($g in $script:ToolGroups.Keys) { $script:GroupRank[$g] = $gi; $gi++ }
$script:ToolList = @($script:ToolList | Sort-Object { $script:GroupRank[(Get-NtToolGroup ([string]$_[0]))] }, { [string]$_[1] })
# list rows: a group header (-1) or the index of a tool in $script:ToolList
$script:RowTool = New-Object System.Collections.ArrayList
$script:ToolRow = @{}
$script:RowHeader = @{}
$lastG = ''
for ($ti = 0; $ti -lt $script:ToolList.Count; $ti++) {
    $g = Get-NtToolGroup ([string]$script:ToolList[$ti][0])
    if ($g -ne $lastG) { $script:RowHeader[$script:RowTool.Count] = [string]$script:ToolGroups[$g]; [void]$script:RowTool.Add(-1); $lastG = $g }
    $script:ToolRow[$ti] = $script:RowTool.Count
    [void]$script:RowTool.Add($ti)
}
$script:LastRow = -1
$script:HeaderFont = $null

# Tools that can run on a schedule (key, name, what Target means or '').
$script:SchedTools = @(
    @('dnsfilter', 'DNS filtering test', ''), @('exposure', 'What the internet sees', ''), @('shares', 'Shared folders (LAN)', ''),
    @('ipv6', 'IPv6 overview', ''), @('hotspot', 'Hotspot / captive portal check', ''), @('devreview', 'Device security review', ''),
    @('wifilog', 'Wi-Fi drops and roaming', ''), @('bt', 'Bluetooth scan', ''), @('mtu', 'MTU / fragmentation finder', ''), @('snmp', 'SNMP read device', 'device IP'),
    @('cmds', 'Quick command', 'command name start, then | and target, e.g. ping - 4 pings|192.168.1.1'),
    @('wake', 'Wake device (Wake-on-LAN + check it came up)', 'MAC address or device name'),
    @('segment', 'VLAN / segmentation check', 'saved network name (as in Data\Networks)'),
    @('poe', 'PoE power (SNMP)', 'switch IP'),
    @('svcboard', 'Service board (is it me or them?)', '')
)
$script:SchedRunning = @{}
$script:SchedTick = [DateTime]::MinValue

# Quick commands. M: cmd | ps. C: command with {T} (target) and {X} (extra). In: what Target takes
# ('' none, host, host? optional, url, name = text with spaces, free = whole command). X: label of
# the extra box ('' = not used), XR: allowed extra, XD: default extra. Ad: needs administrator.
# Cf: ask first (text of the question).
$script:QuickCmds = @(
    @{ G = 'IP';   N = 'ipconfig /all - addresses, DNS, DHCP, MAC of every adapter'; M = 'cmd'; C = 'ipconfig /all'; In = '' },
    @{ G = 'IP';   N = 'ipconfig /flushdns - clear the DNS cache'; M = 'cmd'; C = 'ipconfig /flushdns'; In = '' },
    @{ G = 'IP';   N = 'ipconfig /displaydns - what is in the DNS cache'; M = 'cmd'; C = 'ipconfig /displaydns'; In = '' },
    @{ G = 'IP';   N = 'ipconfig /release + /renew - new DHCP lease'; M = 'cmd'; C = 'ipconfig /release && ipconfig /renew'; In = ''; Cf = 'This drops the network connection for a few seconds while Windows asks the router for a new address. Continue?' },
    @{ G = 'IP';   N = 'ipconfig /registerdns - re-register this PC in DNS (domain)'; M = 'cmd'; C = 'ipconfig /registerdns'; In = ''; Ad = $true },
    @{ G = 'IP';   N = 'Get-NetIPConfiguration - short IP overview'; M = 'ps'; C = 'Get-NetIPConfiguration -Detailed'; In = '' },
    @{ G = 'IP';   N = 'Get-NetAdapter - adapters, status, link speed'; M = 'ps'; C = 'Get-NetAdapter | Sort-Object Status, Name | Format-Table -AutoSize Name, InterfaceDescription, Status, LinkSpeed, MacAddress, MediaType'; In = '' },
    @{ G = 'IP';   N = 'netsh interface ipv4 show config'; M = 'cmd'; C = 'netsh interface ipv4 show config'; In = '' },
    @{ G = 'IP';   N = 'getmac /v - MAC addresses'; M = 'cmd'; C = 'getmac /v /fo list'; In = '' },
    @{ G = 'IP';   N = 'arp -a - neighbours (IP -> MAC)'; M = 'cmd'; C = 'arp -a'; In = '' },
    @{ G = 'IP';   N = 'route print - routing table'; M = 'cmd'; C = 'route print'; In = '' },
    @{ G = 'DNS';  N = 'nslookup - look up a name (optional: DNS server)'; M = 'cmd'; C = 'nslookup {T} {X}'; In = 'host'; X = 'DNS server'; XR = '^[A-Za-z0-9\.\-:]*$' },
    @{ G = 'DNS';  N = 'Resolve-DnsName - any record type (A, AAAA, MX, TXT, CNAME, NS, SRV, PTR)'; M = 'ps'; C = "Resolve-DnsName -Name '{T}' -Type {X} -ErrorAction Continue | Format-Table -AutoSize -Wrap"; In = 'host'; X = 'Type'; XR = '^[A-Za-z]{1,6}$'; XD = 'A' },
    @{ G = 'DNS';  N = 'Get-DnsClientServerAddress - DNS servers per adapter'; M = 'ps'; C = 'Get-DnsClientServerAddress -AddressFamily IPv4 | Where-Object { $_.ServerAddresses } | Format-Table -AutoSize InterfaceAlias, ServerAddresses'; In = '' },
    @{ G = 'Test'; N = 'ping - 4 pings (optional: count)'; M = 'cmd'; C = 'ping -n {X} {T}'; In = 'host'; X = 'Count'; XR = '^\d{1,4}$'; XD = '4' },
    @{ G = 'Test'; N = 'ping -t - ping until Stop'; M = 'cmd'; C = 'ping -t {T}'; In = 'host' },
    @{ G = 'Test'; N = 'tracert -d - route to a host'; M = 'cmd'; C = 'tracert -d -w 1000 {T}'; In = 'host' },
    @{ G = 'Test'; N = 'pathping - route with loss per hop (takes 1-2 min)'; M = 'cmd'; C = 'pathping -n -q 25 {T}'; In = 'host' },
    @{ G = 'Test'; N = 'Test-NetConnection - is a TCP port open? (e.g. 443, 3389, 445)'; M = 'ps'; C = "Test-NetConnection -ComputerName '{T}' -Port {X} -InformationLevel Detailed -WarningAction Continue"; In = 'host'; X = 'Port'; XR = '^\d{1,5}$'; XD = '443' },
    @{ G = 'Test'; N = 'curl -I - HTTP headers of a web address'; M = 'cmd'; C = 'curl.exe -sS -I -L --max-time 15 "{T}"'; In = 'url' },
    @{ G = 'Test'; N = 'nbtstat -A - NetBIOS name of an IP'; M = 'cmd'; C = 'nbtstat -A {T}'; In = 'host' },
    @{ G = 'Test'; N = 'w32tm - time difference to a time server'; M = 'cmd'; C = 'w32tm /stripchart /computer:{T} /samples:5 /dataonly'; In = 'host?'; TD = 'time.windows.com' },
    @{ G = 'Conn'; N = 'netstat -ano - all connections with process ID'; M = 'cmd'; C = 'netstat -ano'; In = '' },
    @{ G = 'Conn'; N = 'netstat -e -s - traffic and error counters'; M = 'cmd'; C = 'netstat -e -s'; In = '' },
    @{ G = 'Conn'; N = 'netsh winhttp show proxy - system proxy'; M = 'cmd'; C = 'netsh winhttp show proxy'; In = '' },
    @{ G = 'WiFi'; N = 'netsh wlan show interfaces - current Wi-Fi'; M = 'cmd'; C = 'netsh wlan show interfaces'; In = '' },
    @{ G = 'WiFi'; N = 'netsh wlan show profiles - saved Wi-Fi networks'; M = 'cmd'; C = 'netsh wlan show profiles'; In = '' },
    @{ G = 'WiFi'; N = 'Saved Wi-Fi password - your own saved profile (Target = Wi-Fi name)'; M = 'cmd'; C = 'netsh wlan show profile name="{T}" key=clear'; In = 'name'; Ad = $true },
    @{ G = 'WiFi'; N = 'netsh wlan show drivers - what the Wi-Fi card supports'; M = 'cmd'; C = 'netsh wlan show drivers'; In = '' },
    @{ G = 'WiFi'; N = 'netsh wlan show wlanreport - Wi-Fi report (HTML, last 3 days)'; M = 'cmd'; C = 'netsh wlan show wlanreport && start "" "%ProgramData%\Microsoft\Windows\WlanReport\wlan-report-latest.html"'; In = ''; Ad = $true },
    @{ G = 'PC';   N = 'hostname + whoami /all - user, groups, privileges'; M = 'cmd'; C = 'hostname && whoami /all'; In = '' },
    @{ G = 'PC';   N = 'systeminfo - Windows version, uptime, hotfixes'; M = 'cmd'; C = 'systeminfo'; In = '' },
    @{ G = 'PC';   N = 'query user - who is logged on'; M = 'cmd'; C = 'query user'; In = '' },
    @{ G = 'PC';   N = 'tasklist /svc - processes and their services'; M = 'cmd'; C = 'tasklist /svc'; In = '' },
    @{ G = 'PC';   N = 'net use - mapped network drives'; M = 'cmd'; C = 'net use'; In = '' },
    @{ G = 'PC';   N = 'net share - folders this PC shares'; M = 'cmd'; C = 'net share'; In = '' },
    @{ G = 'PC';   N = 'w32tm /query /status - time sync status'; M = 'cmd'; C = 'w32tm /query /status'; In = '' },
    @{ G = 'Dom';  N = 'gpresult /r - applied group policies'; M = 'cmd'; C = 'gpresult /r'; In = '' },
    @{ G = 'Dom';  N = 'dsregcmd /status - Entra ID (Azure AD) / domain join'; M = 'cmd'; C = 'dsregcmd /status'; In = '' },
    @{ G = 'Dom';  N = 'klist - Kerberos tickets'; M = 'cmd'; C = 'klist'; In = '' },
    @{ G = 'Dom';  N = 'nltest /dsgetdc - domain controller in use (optional: domain)'; M = 'cmd'; C = 'nltest /dsgetdc:{T}'; In = 'host?' },
    @{ G = 'Dom';  N = 'net user /domain - account: locked, password expiry (Target = user)'; M = 'cmd'; C = 'net user {T} /domain'; In = 'name?'; TD = '%USERNAME%' },
    @{ G = 'Own';  N = 'Custom command (cmd.exe)'; M = 'cmd'; C = '{T}'; In = 'free' },
    @{ G = 'Own';  N = 'Custom command (PowerShell)'; M = 'ps'; C = '{T}'; In = 'free' }
)

# Windows consoles for the "Open" row (all built into Windows).
$script:QuickApps = @(
    @('Network connections', 'ncpa.cpl'),
    @('Network settings', 'ms-settings:network'),
    @('Device Manager', 'devmgmt.msc'),
    @('Services', 'services.msc'),
    @('Event Viewer', 'eventvwr.msc'),
    @('Firewall', 'wf.msc'),
    @('Proxy / Internet options', 'inetcpl.cpl'),
    @('Computer management', 'compmgmt.msc'),
    @('Resource Monitor', 'resmon.exe'),
    @('Remote desktop', 'mstsc.exe')
)

# ============================================================================ small control helpers

function New-NtTLabel {
    param([string]$Text, [int]$Top = 9)
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $Text
    $l.AutoSize = $true
    $l.Margin = New-Object System.Windows.Forms.Padding(8, $Top, 4, 0)
    $l
}

function New-NtTBox {
    param([string]$Text = '', [int]$Width = 160)
    $b = New-Object System.Windows.Forms.TextBox
    $b.Text = $Text
    $b.Width = $Width
    $b.Margin = New-Object System.Windows.Forms.Padding(0, 5, 0, 0)
    [void]$script:Inputs.Add($b)
    $b
}

function New-NtTCombo {
    param([string[]]$Items = @(), [int]$Width = 160, [bool]$Editable = $false)
    $c = New-Object System.Windows.Forms.ComboBox
    $c.Width = $Width
    $c.Margin = New-Object System.Windows.Forms.Padding(0, 5, 0, 0)
    if ($Editable) { $c.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDown }
    else { $c.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList }
    foreach ($i in $Items) { [void]$c.Items.Add($i) }
    if ($c.Items.Count -gt 0 -and -not $Editable) { $c.SelectedIndex = 0 }
    [void]$script:Inputs.Add($c)
    $c
}

function New-NtTButton {
    param([string]$Text, [string]$Key, [string]$Action, [int]$Width = 0)
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $Text
    $b.AutoSize = ($Width -le 0)
    if ($Width -gt 0) { $b.Width = $Width }
    $b.Height = 26
    $b.Margin = New-Object System.Windows.Forms.Padding(8, 4, 0, 0)
    $b.Tag = ('{0}|{1}' -f $Key, $Action)
    $b.Add_Click({
        param($sender, $e)
        $parts = ([string]$sender.Tag).Split('|')
        try { Invoke-NtToolAction -Key $parts[0] -Action $parts[1] }
        catch { Add-NtToolOutput $parts[0] ('ERROR: ' + $_.Exception.Message) }
    })
    $b
}

function New-NtToolPanel {
    param([string]$Key, [string]$Title, [string]$Desc, [int]$Bars = 1)
    $p = New-Object System.Windows.Forms.Panel
    $p.Dock = [System.Windows.Forms.DockStyle]::Fill
    $p.BackColor = Get-NtColor 'Back'

    $head = New-Object System.Windows.Forms.Label
    $head.Dock = [System.Windows.Forms.DockStyle]::Top
    $head.Height = 52
    $head.Padding = New-Object System.Windows.Forms.Padding(8, 6, 8, 0)
    $head.Text = ('> {0}{1}  {2}' -f $Title.ToUpper(), "`r`n", $Desc)
    $head.ForeColor = Get-NtColor 'Text'
    $head.BackColor = Get-NtColor 'Back'

    $barList = New-Object System.Collections.ArrayList
    for ($i = 0; $i -lt $Bars; $i++) {
        $bar = New-Object System.Windows.Forms.FlowLayoutPanel
        $bar.Dock = [System.Windows.Forms.DockStyle]::Top
        $bar.Height = 36
        $bar.WrapContents = $false
        $bar.BackColor = Get-NtColor 'Node'
        [void]$barList.Add($bar)
    }

    $out = New-Object System.Windows.Forms.TextBox
    $out.Dock = [System.Windows.Forms.DockStyle]::Fill
    $out.Multiline = $true
    $out.ReadOnly = $true
    $out.WordWrap = $false
    $out.ScrollBars = [System.Windows.Forms.ScrollBars]::Both
    $out.BackColor = Get-NtColor 'Node'
    $out.ForeColor = Get-NtColor 'Text'
    $out.BorderStyle = [System.Windows.Forms.BorderStyle]::None

    $foot = New-Object System.Windows.Forms.FlowLayoutPanel
    $foot.Dock = [System.Windows.Forms.DockStyle]::Bottom
    $foot.Height = 34
    $foot.BackColor = Get-NtColor 'Node'
    $foot.Controls.AddRange(@(
        (New-NtTButton 'Copy output' $Key 'copy'),
        (New-NtTButton 'Save output...' $Key 'save'),
        (New-NtTButton 'Clear' $Key 'clear')
    ))

    $p.Controls.Add($out)
    $p.Controls.Add($foot)
    for ($i = $barList.Count - 1; $i -ge 0; $i--) { $p.Controls.Add($barList[$i]) }
    $p.Controls.Add($head)
    @{ Key = $Key; Panel = $p; Bars = $barList.ToArray(); Bar = $barList[0]; Out = $out; Head = $head }
}

function Add-NtToolOutput {
    param([string]$Key, [string]$Text)
    if (-not $script:UI.ContainsKey($Key)) { return }
    $out = $script:UI[$Key].Out
    Add-NtTextKeepScroll $out ($Text + "`r`n")
}

# ============================================================================ helpers that read $State

function Get-NtToolDevices {
    param([bool]$IncludeOffline = $false)
    $st = $script:TS
    $items = New-Object System.Collections.ArrayList
    $seen = @{}
    foreach ($s in @($st.Topology.Subnets)) {
        foreach ($d in (@($s.Hosts) + $s.Hub)) {
            if ([string]$d.Role -eq 'This PC' -or [string]$d.IP -eq '' -or $seen.ContainsKey([string]$d.IP)) { continue }
            $seen[[string]$d.IP] = $true
            $name = Get-NtDeviceLabel -State $st -Device $d
            if ($name -eq '') { $name = [string](Get-NtDisplayName -State $st -Device $d -NoLabel).Name }
            if ($name -eq '') { $name = [string]$d.Role }
            [void]$items.Add(('{0} | {1} | {2}' -f $d.IP, $name, $d.Mac))
        }
    }
    if ($IncludeOffline -and $null -ne $st.Mon -and $null -ne $st.Mon.Inventory) {
        foreach ($e in @($st.Mon.Inventory.Values)) {
            if ([string]$e.IP -eq '' -or $seen.ContainsKey([string]$e.IP) -or [string]$e.Mac -eq '') { continue }
            $seen[[string]$e.IP] = $true
            $name = [string]$e.Label
            if ($name -eq '') { $name = [string]$e.Name }
            if ($name -eq '') { $name = [string]$e.Vendor }
            [void]$items.Add(('{0} | {1} (offline) | {2}' -f $e.IP, $name, $e.Mac))
        }
    }
    @($items.ToArray() | Sort-Object { ConvertTo-NtIPLong ($_ -split ' \| ')[0] })
}

function Get-NtBroadcasts {
    $st = $script:TS
    $list = New-Object System.Collections.ArrayList
    foreach ($n in @($st.IntelNets)) {
        try {
            $ipL = [long](ConvertTo-NtIPLong ([string]$n.IP))
            $pre = [int]$n.Prefix
            $mask = [long]0
            if ($pre -gt 0) { $mask = ([long]4294967295 -shl (32 - $pre)) -band [long]4294967295 }
            [void]$list.Add((ConvertFrom-NtIPLong (($ipL -band $mask) -bor ((-bnot $mask) -band [long]4294967295))))
        } catch { }
    }
    foreach ($s in @($st.Topology.Subnets)) {
        if ([string]$s.Cidr -match '^(\d+\.\d+\.\d+\.\d+)/(\d+)$') {
            try {
                $ipL = [long](ConvertTo-NtIPLong $Matches[1])
                $pre = [int]$Matches[2]
                $mask = [long]0
                if ($pre -gt 0) { $mask = ([long]4294967295 -shl (32 - $pre)) -band [long]4294967295 }
                [void]$list.Add((ConvertFrom-NtIPLong (($ipL -band $mask) -bor ((-bnot $mask) -band [long]4294967295))))
            } catch { }
        }
    }
    @($list.ToArray() | Select-Object -Unique)
}

function Get-NtDnsChoices {
    $st = $script:TS
    $list = New-Object System.Collections.ArrayList
    [void]$list.Add('Windows default resolver')
    foreach ($n in @($st.IntelNets)) { foreach ($d in @($n.Dns)) { if ($d) { [void]$list.Add(('{0} (your DNS)' -f $d)) } } }
    if ([string]$st.GwIP -ne '') { [void]$list.Add(('{0} (router)' -f $st.GwIP)) }
    foreach ($x in '1.1.1.1 (Cloudflare)', '8.8.8.8 (Google)', '9.9.9.9 (Quad9)') { [void]$list.Add($x) }
    [void]$list.Add('Compare all of the above')
    @($list.ToArray() | Select-Object -Unique)
}

# The router's UPnP description URL (from the port / UPnP scan), or ''.
function Get-NtIgdLocation {
    $st = $script:TS
    $loc = ''
    foreach ($ip in @($st.Intel.Keys)) {
        $u = $st.Intel[$ip].Upnp
        if ($null -eq $u) { continue }
        if ([string]$u.Type -match 'InternetGatewayDevice' -or $ip -eq [string]$st.GwIP) {
            # only the router's own description, on the router's address (any device can claim to be a gateway)
            $l = [string]$u.Location
            if ($l -ne '' -and (Test-NtWebUrl $l -LanOnly) -and ([System.Uri]$l).Host -eq [string]$st.GwIP) { $loc = $l }
            if ([string]$u.Type -match 'InternetGatewayDevice') { break }
        }
    }
    $loc
}

function Set-NtComboItems {
    param($Combo, [string[]]$Items)
    $keep = [string]$Combo.Text
    $Combo.BeginUpdate()
    try {
        $Combo.Items.Clear()
        foreach ($i in $Items) { [void]$Combo.Items.Add($i) }
    } finally { $Combo.EndUpdate() }
    if ($Combo.DropDownStyle -eq [System.Windows.Forms.ComboBoxStyle]::DropDownList) {
        if ($Combo.Items.Count -gt 0) { $Combo.SelectedIndex = 0 }
    } else { $Combo.Text = $keep }
}

# ============================================================================ jobs

function Start-NtToolJob {
    param([string]$JobKey, [string]$ToolKey, [string]$Command, [hashtable]$Arguments)
    if ($script:Jobs.ContainsKey($JobKey)) { Add-NtToolOutput $ToolKey 'Already running.'; return }
    $sync = New-NtToolSync
    $Arguments.Sync = $sync
    $rs = New-NtRunspace
    $w = Start-NtWorker -Runspace $rs -Modules $script:ToolModules -Command $Command -Arguments $Arguments
    if ($null -eq $w) { Add-NtToolOutput $ToolKey 'ERROR: could not start (see the Log tab).'; try { $rs.Dispose() } catch { }; return }
    $script:Jobs[$JobKey] = @{ Worker = $w; Sync = $sync; Shown = 0; Tool = $ToolKey; Runspace = $rs; Table = '' }
}

function Stop-NtToolJob {
    param([string]$JobKey)
    if ($script:Jobs.ContainsKey($JobKey)) { $script:Jobs[$JobKey].Sync.Cancel = $true }
}

function Test-NtToolJob { param([string]$JobKey) $script:Jobs.ContainsKey($JobKey) }

# ============================================================================ quick commands (GUI side)

function Get-NtQuickCmd {
    param($Ui)
    $i = [int]$Ui.Cmd.SelectedIndex
    if ($i -lt 0 -or $i -ge $script:QuickCmds.Count) { return $null }
    $script:QuickCmds[$i]
}

# Builds the command line from the chosen command and the boxes; $null (with a message) when the
# input is missing or contains characters that could start another command.
function Get-NtQuickCommandLine {
    param($Ui)
    $q = Get-NtQuickCmd $Ui
    if ($null -eq $q) { return $null }
    $t = ([string]$Ui.Target.Text).Trim()
    $x = ([string]$Ui.Extra.Text).Trim()
    $in = [string]$q.In
    if ($t -eq '' -and [string]$q.TD -ne '') { $t = [string]$q.TD }
    $bad = ''
    switch ($in) {
        'host'  { if ($t -eq '') { $bad = 'Type a host name or IP address in Target.' } elseif ($t -notmatch '^[A-Za-z0-9\.\-:_%\[\]]+$') { $bad = 'Target should be a host name or IP address.' } }
        'host?' { if ($t -ne '' -and $t -notmatch '^[A-Za-z0-9\.\-:_%\[\]]+$') { $bad = 'Target should be a host name or IP address (or empty).' } }
        'url'   {
            if ($t -eq '') { $bad = 'Type a web address in Target.' }
            else {
                if ($t -notmatch '^https?://') { $t = 'https://' + $t }
                if ($t -match '[\s"&|<>^]') { $bad = 'The web address contains characters that are not allowed here.' }
            }
        }
        'name'  { if ($t -eq '') { $bad = 'Type the name in Target.' } elseif ($t -match '["&|<>^%]') { $bad = 'Target contains characters that are not allowed here.' } }
        'name?' { if ($t -match '["&|<>^]') { $bad = 'Target contains characters that are not allowed here.' } }
        'free'  { if ($t -eq '') { $bad = 'Type the command in Target.' } }
    }
    if ($bad -eq '' -and [string]$q.X -ne '') {
        if ($x -eq '' -and [string]$q.XD -ne '') { $x = [string]$q.XD }
        if ($x -ne '' -and [string]$q.XR -ne '' -and $x -notmatch [string]$q.XR) { $bad = ('{0} is not valid.' -f $q.X) }
    }
    if ($bad -ne '') { Add-NtToolOutput 'cmds' $bad; return $null }
    $cmd = ([string]$q.C).Replace('{T}', $t).Replace('{X}', $x).Trim()
    @{ Mode = [string]$q.M; Command = $cmd; Admin = [bool]$q.Ad; Confirm = [string]$q.Cf }
}

# Shows what the chosen command needs in Target / Extra.
function Update-NtQuickHint {
    param($Ui)
    $q = Get-NtQuickCmd $Ui
    if ($null -eq $q) { return }
    $need = switch ([string]$q.In) {
        'host'  { 'Target: host name or IP' }
        'host?' { 'Target: optional' + $(if ([string]$q.TD -ne '') { ' (empty = ' + $q.TD + ')' } else { '' }) }
        'url'   { 'Target: web address' }
        'name'  { 'Target: name' }
        'name?' { 'Target: optional' + $(if ([string]$q.TD -ne '') { ' (empty = ' + $q.TD + ')' } else { '' }) }
        'free'  { 'Target: the whole command' }
        default { 'No input needed' }
    }
    if ([string]$q.X -ne '') { $need += ('   {0}: {1}' -f $q.X, $(if ([string]$q.XD -ne '') { 'optional, default ' + $q.XD } else { 'optional' })) }
    if ($q.Ad) { $need += '   (needs administrator)' }
    $shown = ([string]$q.C).Replace('{T}', '<target>').Replace('{X}', '<extra>')
    $Ui.Hint.Text = ('{0}      runs: {1}' -f $need, $shown)
    $Ui.Target.Enabled = ([string]$q.In -ne '')
    $Ui.Extra.Enabled = ([string]$q.X -ne '')
    $Ui.ExtraLabel.Text = $(if ([string]$q.X -ne '') { [string]$q.X } else { 'Extra' })
}

# ============================================================================ router log panel

function Update-NtSyslogPanel {
    param([bool]$Force = $false)
    $st = $script:TS
    $ui = $script:UI['syslog']
    if ($null -eq $ui -or (-not $Force -and -not $ui.Panel.Visible)) { return }
    $ver = 0
    if ($null -ne $st.Syslog) { $ver = [int]$st.Syslog.Ver }
    if (-not $Force -and $ver -eq $script:SyslogShownVer) { return }
    $script:SyslogShownVer = $ver
    $q = ([string]$ui.Filter.Text).Trim().ToLower()
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine(('ROUTER LOGS   receiver: {0}' -f (Get-NtSyslogStatus -State $st)))
    $ip = ''
    foreach ($s in @($st.Topology.Subnets)) { if ($s.HasGateway) { $ip = [string]$s.Self.IP; break } }
    if ($ip -ne '') { [void]$sb.AppendLine(('In the router set the syslog / remote log server to {0}, port {1} (UDP).' -f $ip, $st.Settings['SyslogPort'])) }
    [void]$sb.AppendLine('')
    $lines = @()
    if ($null -ne $st.Syslog) { $lines = @($st.Syslog.Lines.ToArray()) }
    if ($lines.Count -eq 0) {
        # nothing this session: show the end of the saved log
        try { $f = Get-NtDataFile -State $st -Name 'syslog.log'; if ($f -and (Test-Path -LiteralPath $f)) { $lines = @(Get-Content -LiteralPath $f -Tail 300) } } catch { }
    }
    $n = 0
    for ($i = $lines.Count - 1; $i -ge 0 -and $n -lt 500; $i--) {
        $l = [string]$lines[$i]
        if ($q -ne '' -and $l.ToLower().IndexOf($q) -lt 0) { continue }
        [void]$sb.AppendLine($l); $n++
    }
    if ($n -eq 0) { [void]$sb.AppendLine('(no log lines yet)') }
    Set-NtTextKeepScroll $ui.Out $sb.ToString()
}

# ============================================================================ scheduled tasks

function Get-NtSchedules {
    $raw = [string]$script:TS.Settings['Schedules']
    if ($raw.Trim() -eq '') { return @() }
    try { return @(($raw | ConvertFrom-Json) | ForEach-Object { $_ } | Where-Object { $null -ne $_ }) } catch { return @() }
}

function Save-NtSchedules {
    param($List)
    $script:TS.Settings['Schedules'] = (ConvertTo-Json -InputObject @($List) -Depth 3 -Compress)
    try { Save-NtAppSettings -State $script:TS } catch { }
}

function Get-NtSchedText {
    param($S)
    $nm = [string]$S.Tool
    foreach ($t in $script:SchedTools) { if ([string]$t[0] -eq [string]$S.Tool) { $nm = [string]$t[1] } }
    $tg = ''; if ([string]$S.Target -ne '') { $tg = ' (' + [string]$S.Target + ')' }
    ('{0}{1} - {2} at {3}' -f $nm, $tg, $S.Days, $S.Time)
}

function Show-NtSchedules {
    $ui = $script:UI['schedule']
    $all = @(Get-NtSchedules)
    Set-NtComboItems $ui.Pick ([string[]]@($all | ForEach-Object { Get-NtSchedText $_ }))
    if ($ui.Pick.Items.Count -gt 0 -and $ui.Pick.SelectedIndex -lt 0) { $ui.Pick.SelectedIndex = 0 }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine(('SCHEDULED TASKS ({0})' -f $all.Count))
    foreach ($s in $all) { [void]$sb.AppendLine(('  {0,-70} last run: {1}' -f (Get-NtSchedText $s), $(if ([string]$s.Last -ne '') { $s.Last } else { 'never' }))) }
    if ($all.Count -eq 0) { [void]$sb.AppendLine('  none yet - pick a tool, days and time above and press Add.') }
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('Tasks run while the network tool is running (also minimized to the tray). A task that was missed (PC off) runs once when the tool starts later that day.')
    Set-NtTextKeepScroll $ui.Out $sb.ToString()
}

function Test-NtSchedDay {
    param([string]$Days, [DateTime]$Now)
    $d = $Now.DayOfWeek.ToString()
    switch ($Days) {
        'Every day' { return $true }
        'Weekdays'  { return ($d -notin 'Saturday', 'Sunday') }
        'Weekends'  { return ($d -in 'Saturday', 'Sunday') }
    }
    ($Days -eq $d)
}

# Finds a device by MAC or by (part of) its name / label in the inventory: @{ Mac; IP; Name } or $null.
function Find-NtWakeDevice {
    param([string]$What)
    $st = $script:TS
    $w = $What.Trim()
    $macT = ($w -replace '[^0-9A-Fa-f]', '')
    foreach ($e in @($st.Mon.Inventory.Values)) {
        $mac = [string]$e.Mac
        if ($mac -eq '') { continue }
        $nm = [string]$e.Label; if ($nm -eq '') { $nm = [string]$e.Name }
        if (($macT.Length -eq 12 -and ($mac -replace '[^0-9A-Fa-f]', '') -eq $macT) -or ($w -ne '' -and $nm -like ('*' + $w + '*'))) { return @{ Mac = $mac; IP = [string]$e.IP; Name = $(if ($nm -ne '') { $nm } else { $mac }) } }
    }
    if ($macT.Length -eq 12) { return @{ Mac = $w; IP = ''; Name = $w } }
    $null
}

# Data\Networks folders other than the connected one: @(@{ Dir; Label })
function Get-NtOtherNetworks {
    $st = $script:TS
    $root = Join-Path ([string]$st.Mon.RootDir) 'Networks'
    $out = @()
    if (-not (Test-Path -LiteralPath $root)) { return $out }
    foreach ($d in @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue)) {
        if ($d.FullName -eq [string]$st.Mon.DataDir) { continue }
        $lbl = $d.Name
        try { $o = [System.IO.File]::ReadAllText((Join-Path $d.FullName 'network.json')) | ConvertFrom-Json; if ([string]$o.Label -ne '') { $lbl = [string]$o.Label } } catch { }
        $out += @{ Dir = $d.FullName; Label = $lbl }
    }
    $out
}

# "ip|name" targets of a saved network: its router and its known devices.
function Get-NtNetworkTargets {
    param([string]$Dir)
    $t = @()
    try { $o = [System.IO.File]::ReadAllText((Join-Path $Dir 'network.json')) | ConvertFrom-Json; if ([string]$o.GwIP -ne '') { $t += ('{0}|router' -f $o.GwIP) } } catch { }
    try {
        foreach ($e in @(([System.IO.File]::ReadAllText((Join-Path $Dir 'devices.json')) | ConvertFrom-Json) | ForEach-Object { $_ })) {
            if ([string]$e.IP -eq '') { continue }
            $nm = [string]$e.Label; if ($nm -eq '') { $nm = [string]$e.Name }; if ($nm -eq '') { $nm = [string]$e.Vendor }
            $t += ('{0}|{1}' -f $e.IP, ($nm -replace '\|', '/'))
        }
    } catch { }
    @($t | Select-Object -Unique)
}

# Starts one scheduled task in the background (fills the tool's inputs without switching panels).
function Start-NtScheduled {
    param($S)
    $key = [string]$S.Tool
    if ($key -eq 'wake') {
        if (Test-NtToolJob 'wake') { return }
        $d = Find-NtWakeDevice ([string]$S.Target)
        if ($null -eq $d) { Add-NtAlert -State $script:TS -Level 'warn' -Text ('Scheduled: wake "{0}" - no such device or MAC' -f $S.Target); return }
        $script:SchedRunning['wake'] = (Get-NtSchedText $S)
        Add-NtToolOutput 'wol' ''
        Start-NtToolJob 'wake' 'wol' 'Invoke-NtWakeAndVerify' @{ Mac = $d.Mac; IP = $d.IP; Name = $d.Name; Broadcasts = [string[]]@(Get-NtBroadcasts); WaitSec = 180 }
        return
    }
    if ($key -eq 'segment') {
        $ui = $script:UI['segment']
        $hit = @(Get-NtOtherNetworks | Where-Object { [string]$_.Label -like ('*' + [string]$S.Target + '*') })
        if ($hit.Count -eq 0) { Add-NtAlert -State $script:TS -Level 'warn' -Text ('Scheduled: segmentation check - no saved network "{0}"' -f $S.Target); return }
        if (Test-NtToolJob 'segment') { return }
        $script:SchedRunning['segment'] = (Get-NtSchedText $S)
        $ui.Out.Clear()
        Start-NtToolJob 'segment' 'segment' 'Invoke-NtToolSegment' @{ Targets = [string[]](Get-NtNetworkTargets $hit[0].Dir); What = [string]$hit[0].Label }
        return
    }
    $ui = $script:UI[$key]
    if ($null -eq $ui) { return }
    $jobKey = $key
    if (Test-NtToolJob $jobKey) { Write-NtLog -Level Warn -Message ('Scheduled {0}: still running from before, skipped' -f $key); return }
    switch ($key) {
        'snmp' { $ui.Target.Text = [string]$S.Target }
        'poe' { $ui.Target.Text = [string]$S.Target }
        'cmds' {
            $p = ([string]$S.Target).Split('|', 2)
            $idx = -1
            for ($i = 0; $i -lt $script:QuickCmds.Count; $i++) { if (([string]$script:QuickCmds[$i].N).StartsWith($p[0].Trim()) -and [string]$script:QuickCmds[$i].Cf -eq '') { $idx = $i; break } }
            if ($idx -lt 0) { Write-NtLog -Level Warn -Message ('Scheduled quick command "{0}" not found' -f $p[0]); return }
            $ui.Cmd.SelectedIndex = $idx
            $ui.Target.Text = $(if ($p.Count -gt 1) { $p[1].Trim() } else { '' })
            $ui.Extra.Text = ''
        }
    }
    $script:SchedRunning[$jobKey] = (Get-NtSchedText $S)
    Write-NtLog ('Scheduled task started: ' + (Get-NtSchedText $S))
    Invoke-NtToolAction -Key $key -Action 'run'
    if (-not (Test-NtToolJob $jobKey)) { $script:SchedRunning.Remove($jobKey) }
}

function Complete-NtScheduled {
    param([string]$JobKey, $Job)
    $name = [string]$script:SchedRunning[$JobKey]
    $script:SchedRunning.Remove($JobKey)
    $txt = ''
    try { $txt = [string]$script:UI[$Job.Tool].Out.Text } catch { }
    try {
        $f = Get-NtDataFile -State $script:TS -Name 'scheduled.log'
        if ($f) { [System.IO.File]::AppendAllText($f, ('=== {0}  {1}{2}{3}{2}{2}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm'), $name, [Environment]::NewLine, $txt.TrimEnd())) }
    } catch { }
    if ($JobKey -eq 'wake') {
        $res = [string]$Job.Sync.Result
        if ($res -eq 'down') { Add-NtAlert -State $script:TS -Level 'warn' -Text ('Scheduled: {0} - the device did NOT wake up' -f $name); return }
        Add-NtAlert -State $script:TS -Level 'info' -Text ('Scheduled: {0} - {1}' -f $name, $(if ($res -eq 'already') { 'it was already awake' } elseif ($res -eq 'up') { 'it woke up' } else { 'magic packet sent' }))
        return
    }
    if ($JobKey -eq 'svcboard') {
        $tbl = ''
        try { $tbl = [string]$Job.Sync.Table } catch { }
        if ($tbl -match 'VERDICT: it is (YOU|THEM)[^\r\n]*') { Add-NtAlert -State $script:TS -Level 'warn' -Text ('Scheduled service board: ' + ($Matches[0] -replace '^VERDICT: ', '')); return }
    }
    if ($JobKey -eq 'segment' -and $txt -match 'NOT isolated') { Add-NtAlert -State $script:TS -Level 'warn' -Text ('Scheduled: {0} - networks are NOT isolated (see Tools -> VLAN / segmentation check)' -f $name); return }
    Add-NtAlert -State $script:TS -Level 'info' -Text ('Scheduled: {0} finished (Tools -> Scheduled tasks -> Open results log)' -f $name)
}

# Main timer: starts the tasks that are due (checked every 20 s).
function Invoke-NtSchedules {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $now = Get-Date
    if (($now - $script:SchedTick).TotalSeconds -lt 20) { return }
    $script:SchedTick = $now
    $all = @(Get-NtSchedules)
    if ($all.Count -eq 0) { return }
    $today = $now.ToString('yyyy-MM-dd')
    $changed = $false
    foreach ($s in $all) {
        $at = [TimeSpan]::Zero
        if (-not [TimeSpan]::TryParse([string]$s.Time, [ref]$at)) { continue }
        if (-not (Test-NtSchedDay ([string]$s.Days) $now)) { continue }
        if ($now.TimeOfDay -lt $at -or ([string]$s.Last).StartsWith($today)) { continue }
        $s.Last = $now.ToString('yyyy-MM-dd HH:mm')
        $changed = $true
        try { Start-NtScheduled $s } catch { Write-NtLog -Level Warn -Message ('Scheduled task failed: ' + $_.Exception.Message) }
    }
    if ($changed) { Save-NtSchedules $all; if ($script:UI['schedule'].Panel.Visible) { Show-NtSchedules } }
}

# ============================================================================ actions

function Invoke-NtToolAction {
    param([string]$Key, [string]$Action)
    $ui = $script:UI[$Key]
    $st = $script:TS
    switch ($Action) {
        'copy'  { if ($ui.Out.Text -ne '') { [System.Windows.Forms.Clipboard]::SetText($ui.Out.Text) }; return }
        'clear' { $ui.Out.Clear(); if ($Key -eq 'walk') { $script:WalkRows.Clear() }; return }
        'save' {
            $dlg = New-Object System.Windows.Forms.SaveFileDialog
            $dlg.Filter = 'Text file|*.txt'
            $dlg.FileName = ('{0}_{1}.txt' -f $Key, (Get-Date).ToString('yyyy-MM-dd_HHmm'))
            if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
                [System.IO.File]::WriteAllText($dlg.FileName, $ui.Out.Text, (New-Object System.Text.UTF8Encoding($false)))
            }
            return
        }
    }
    switch ($Key) {
        'wol' {
            if ($Action -eq 'refresh') { Set-NtComboItems $ui.Device (Get-NtToolDevices -IncludeOffline $true); return }
            if ($Action -eq 'check') {
                $mac = ([string]$ui.Mac.Text).Trim()
                if ($mac -eq '') { Add-NtToolOutput $Key 'Pick a device or type its MAC address first.'; return }
                $d = Find-NtWakeDevice $mac
                $ip = ''; $nm = $mac
                if ($null -ne $d) { $ip = [string]$d.IP; $nm = [string]$d.Name }
                if ([string]$ui.Device.Text -match '^(\d{1,3}(?:\.\d{1,3}){3})') { $ip = $Matches[1] }
                Start-NtToolJob 'wake' 'wol' 'Invoke-NtWakeAndVerify' @{ Mac = $mac; IP = $ip; Name = $nm; Broadcasts = [string[]]@(Get-NtBroadcasts); WaitSec = 180 }
                return
            }
            $mac = ([string]$ui.Mac.Text).Trim()
            if ($mac -eq '') { Add-NtToolOutput $Key 'Pick a device or type its MAC address first.'; return }
            Add-NtToolOutput $Key ('{0}  {1}' -f (Get-Date).ToString('HH:mm:ss'), (Send-NtWakeOnLan -Mac $mac -Broadcasts (Get-NtBroadcasts)))
            Add-NtToolOutput $Key '          The device must support Wake-on-LAN and have it enabled (BIOS/UEFI and network adapter settings); it usually takes 10-60 s to appear.'
        }
        'ports' {
            if ($Action -eq 'stop') { Stop-NtToolJob 'ports'; return }
            if ($Action -eq 'refresh') { Set-NtComboItems $ui.Target (Get-NtToolDevices); return }
            $t = ([string]$ui.Target.Text).Trim()
            if ($t -match '^(\S+)\s*\|') { $t = $Matches[1] }
            if ($t -eq '') { Add-NtToolOutput $Key 'Enter an IP address or host name.'; return }
            $spec = [string]$ui.Ports.Text
            if ($spec -like 'Top 100*') { $spec = 'top' } elseif ($spec -like 'All 1-1024*') { $spec = '1-1024' }
            $to = 800
            if ([string]$ui.Timeout.SelectedItem -match '^(\d+)') { $to = [int]$Matches[1] }
            $ui.Out.Clear()
            Start-NtToolJob 'ports' $Key 'Invoke-NtToolPortScan' @{ Target = $t; PortSpec = $spec; TimeoutMs = $to }
        }
        'dns' {
            if ($Action -eq 'refresh') { Set-NtComboItems $ui.Server (Get-NtDnsChoices); return }
            $name = ([string]$ui.Name.Text).Trim()
            if ($name -eq '') { Add-NtToolOutput $Key 'Enter a name (or an IP address for a reverse lookup).'; return }
            $choice = [string]$ui.Server.Text
            $servers = New-Object System.Collections.ArrayList
            $labels = New-Object System.Collections.ArrayList
            $pick = {
                param($c)
                if ($c -like 'Windows default*') { [void]$servers.Add(''); [void]$labels.Add('Windows default resolver') }
                elseif ($c -match '^(\d+\.\d+\.\d+\.\d+)') { [void]$servers.Add($Matches[1]); [void]$labels.Add($c) }
            }
            if ($choice -like 'Compare all*') { foreach ($c in @($ui.Server.Items)) { & $pick ([string]$c) } }
            elseif ($choice -match '^\d+\.\d+\.\d+\.\d+') { & $pick $choice }
            else { & $pick 'Windows default' }
            $ui.Out.Clear()
            Add-NtToolOutput $Key ('{0} {1}' -f [string]$ui.Type.SelectedItem, $name)
            Start-NtToolJob 'dns' $Key 'Invoke-NtToolDns' @{ Name = $name; Type = [string]$ui.Type.SelectedItem; Servers = [string[]]$servers.ToArray(); Labels = [string[]]$labels.ToArray() }
        }
        'whois' {
            $q = ([string]$ui.Query.Text).Trim()
            if ($q -eq '') { Add-NtToolOutput $Key 'Enter an IP address or a domain name.'; return }
            $ui.Out.Clear()
            Start-NtToolJob 'whois' $Key 'Invoke-NtToolWhois' @{ Query = $q }
        }
        'subnet' {
            $ui.Out.Clear()
            foreach ($l in (Get-NtSubnetInfo -Text ([string]$ui.Input.Text))) { Add-NtToolOutput $Key $l }
        }
        'perf' {
            switch ($Action) {
                'server' {
                    $port = 5201
                    [void][int]::TryParse(([string]$ui.Port.Text).Trim(), [ref]$port)
                    Start-NtToolJob 'perfsrv' $Key 'Invoke-NtToolPerfServer' @{ Port = $port }
                }
                'serverstop' { Stop-NtToolJob 'perfsrv' }
                'stop' { Stop-NtToolJob 'perfcli' }
                default {
                    $srv = ([string]$ui.Server.Text).Trim()
                    if ($srv -match '^(\S+)\s*\|') { $srv = $Matches[1] }
                    if ($srv -eq '') { Add-NtToolOutput $Key 'Enter the IP address of the PC running "Start server".'; return }
                    $port = 5201
                    [void][int]::TryParse(([string]$ui.Port.Text).Trim(), [ref]$port)
                    $secs = 10
                    if ([string]$ui.Duration.SelectedItem -match '^(\d+)') { $secs = [int]$Matches[1] }
                    Start-NtToolJob 'perfcli' $Key 'Invoke-NtToolPerfClient' @{ Server = $srv; Port = $port; Seconds = $secs }
                }
            }
        }
        'walk' {
            if ($Action -eq 'loadmap') {
                $dlg = New-Object System.Windows.Forms.OpenFileDialog
                $dlg.Filter = 'Pictures|*.png;*.jpg;*.jpeg;*.bmp;*.gif'
                if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
                    if ($script:Map.Points.Count -gt 0) {
                        $ans = [System.Windows.Forms.MessageBox]::Show('A new floor plan starts a new map (the current spots are removed). Continue?', 'Floor plan', [System.Windows.Forms.MessageBoxButtons]::YesNo)
                        if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { return }
                    }
                    Set-NtWalkMapImage -Path $dlg.FileName
                }
                return
            }
            if ($Action -eq 'clearmap') { $script:Map.Points.Clear(); $script:Map.Pending = $null; $script:Map.Unplaced = $null; $script:Map.HeatKey = ''; Save-NtWalkMap; $ui.Map.Invalidate(); return }
            if ($Action -eq 'savemap') {
                if ($null -eq $script:Map.Image) { Add-NtToolOutput $Key 'Load a floor plan first.'; return }
                $dlg = New-Object System.Windows.Forms.SaveFileDialog
                $dlg.Filter = 'PNG image|*.png'
                $dlg.FileName = ('wifi-heatmap_{0}.png' -f (Get-Date).ToString('yyyy-MM-dd'))
                if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
                    $bmp = New-NtWalkMapBitmap
                    try { $bmp.Save($dlg.FileName, [System.Drawing.Imaging.ImageFormat]::Png) } finally { $bmp.Dispose() }
                    $ui.Map.Invalidate()
                    Add-NtToolOutput $Key ('Heat map saved: ' + $dlg.FileName)
                }
                return
            }
            if ($Action -eq 'opencsv') {
                $f = Get-NtDataFile -State $st -Name 'walktest.csv'
                if ($f -and (Test-Path -LiteralPath $f)) { Start-Process -FilePath $f } else { Add-NtToolOutput $Key 'No walk test saved yet.' }
                return
            }
            $loc = ([string]$ui.Location.Text).Trim()
            if ($loc -eq '') { $loc = 'Spot ' + ($script:WalkRows.Count + 1) }
            Start-NtToolJob 'walk' $Key 'Invoke-NtToolWalk' @{ Location = $loc; Gateway = [string]$st.GwIP; Probe = [string]$st.ProbeHost }
        }
        'conns' {
            $ui.Out.Clear()
            $wait = ([string]$ui.Mode.SelectedItem -like '*closing*')
            Start-NtToolJob 'conns' $Key 'Invoke-NtToolConnections' @{ IncludeWaiting = $wait; Filter = ([string]$ui.Filter.Text).Trim() }
        }
        'ipplan' {
            $ui.Out.Clear()
            Invoke-NtIpPlan -Key $Key
        }
        'router' {
            if ($Action -eq 'bookmark') {
                $b = Get-NtRouterBookmark -State $st
                $cur = $b.Url; if ($cur -eq '') { $cur = Get-NtRouterAdminUrl -State $st }
                $nu = [Microsoft.VisualBasic.Interaction]::InputBox('Admin page of the router on this network (saved per network; Ctrl+L "router" and the tray menu open it):', 'Router admin bookmark', $cur)
                if ($nu -ne '' -and $nu -match '^https?://') { Set-NtRouterBookmark -State $st -Url $nu; Add-NtToolOutput 'router' ('Bookmark saved: ' + $nu) }
                return
            }
            if ($Action -eq 'open') {
                $u = Get-NtRouterAdminUrl -State $st
                if ($u -eq '') { $u = 'http://' + [string]$st.GwIP + '/' }
                if ([string]$script:RouterAdmin -ne '' -and (Get-NtRouterBookmark -State $st).Url -eq '') { $u = [string]$script:RouterAdmin }
                if ([string]$st.GwIP -ne '') { if (-not (Open-NtWebUrl $u)) { Add-NtToolOutput 'router' ('Not opened - not a normal web address: ' + $u) } }
                return
            }
            $ui.Out.Clear()
            $gwDev = $null
            foreach ($s in @($st.Topology.Subnets)) { if ($s.HasGateway) { $gwDev = $s.Gateway; break } }
            $mac = ''; $ven = ''
            if ($null -ne $gwDev) { $mac = [string]$gwDev.Mac; $ven = [string](Get-NtHostIntel -State $st -Device $gwDev).Vendor }
            Start-NtToolJob 'router' $Key 'Invoke-NtToolRouterInfo' @{ IgdLocation = (Get-NtIgdLocation); Gateway = [string]$st.GwIP; GwMac = $mac; GwVendor = $ven }
        }
        'dnsbench' {
            if ($Action -eq 'stop') { Stop-NtToolJob 'dnsbench'; return }
            $ui.Out.Clear()
            Start-NtToolJob 'dnsbench' $Key 'Invoke-NtToolDnsBench' @{ OwnDns = [string[]]@($st.DnsServers) }
        }
        'svcboard' {
            if ($Action -eq 'stop') { Stop-NtToolJob 'svcboard'; return }
            $extra = ([string]$ui.Extra.Text).Trim()
            if ([string]$st.Settings['ServiceBoardExtra'] -ne $extra) { $st.Settings['ServiceBoardExtra'] = $extra; try { Save-NtAppSettings -State $st } catch { } }
            $ui.Out.Clear()
            Start-NtToolJob 'svcboard' $Key 'Invoke-NtToolServiceBoard' @{ Extra = [string[]]@(($extra -split '[,;]') | Where-Object { $_.Trim() -ne '' }) }
        }
        'roam' {
            if ($Action -eq 'stop') { Stop-NtToolJob 'roam'; return }
            if ($Action -eq 'spot') {
                $spot = ([string]$ui.Spot.Text).Trim()
                if ($script:Jobs.ContainsKey('roam')) { $script:Jobs['roam'].Sync.Spot = $spot }
                return
            }
            if ([string]$st.GwIP -eq '') { Add-NtToolOutput 'roam' 'No router found yet - wait for the first scan.'; return }
            $ui.Out.Clear()
            $log = Get-NtDataFile -State $st -Name ('roaming-{0}.csv' -f (Get-Date).ToString('yyyy-MM-dd_HHmm'))
            Start-NtToolJob 'roam' $Key 'Invoke-NtToolRoam' @{ Gateway = [string]$st.GwIP; LogFile = [string]$log }
            if ($script:Jobs.ContainsKey('roam')) { $script:Jobs['roam'].Sync.Spot = ([string]$ui.Spot.Text).Trim() }
        }
        'segment' {
            if ($Action -eq 'stop') { Stop-NtToolJob 'segment'; return }
            if ($Action -eq 'refresh') { Set-NtComboItems $ui.Net ([string[]]@(Get-NtOtherNetworks | ForEach-Object { [string]$_.Label })); if ($ui.Net.Items.Count -gt 0 -and $ui.Net.SelectedIndex -lt 0) { $ui.Net.SelectedIndex = 0 }; return }
            $targets = @()
            $what = ''
            $nets = @(Get-NtOtherNetworks)
            $i = $ui.Net.SelectedIndex
            if ($i -ge 0 -and $i -lt $nets.Count) { $targets += @(Get-NtNetworkTargets $nets[$i].Dir); $what = [string]$nets[$i].Label }
            foreach ($x in (([string]$ui.Extra.Text) -split '[,; ]+')) { if ($x -match '^\d{1,3}(\.\d{1,3}){3}$') { $targets += ('{0}|' -f $x) } }
            if ($targets.Count -eq 0) { Add-NtToolOutput 'segment' 'Pick a saved network (its router and known devices are tested) and / or type IP addresses.'; return }
            if ($what -eq '') { $what = 'the addresses you typed' }
            $ui.Out.Clear()
            Start-NtToolJob 'segment' $Key 'Invoke-NtToolSegment' @{ Targets = [string[]]$targets; What = $what }
        }
        'swports' {
            if ($Action -eq 'stop') { Stop-NtToolJob 'swports'; return }
            if ($Action -eq 'refresh') { Set-NtComboItems $ui.Target (Get-NtToolDevices); return }
            $t = ([string]$ui.Target.Text).Split('|')[0].Trim()
            if ($t -notmatch '^[A-Za-z0-9\.\-]+$') { Add-NtToolOutput 'swports' 'Pick the switch or type its IP address.'; return }
            $comm = ([string]$ui.Community.Text).Trim(); if ($comm -eq '') { $comm = 'public' }
            $known = @()
            foreach ($d in @(Get-NtToolDevices -IncludeOffline $true)) { $p = ([string]$d).Split('|'); if ($p.Count -ge 3 -and $p[2].Trim() -ne '') { $known += ('{0}|{1}|{2}' -f $p[2].Trim(), $p[1].Trim(), $p[0].Trim()) } }
            $ui.Out.Clear()
            Start-NtToolJob 'swports' $Key 'Invoke-NtToolSwitchPorts' @{ Target = $t; Community = $comm; Known = [string[]]$known }
        }
        'poe' {
            if ($Action -eq 'refresh') { Set-NtComboItems $ui.Target (Get-NtToolDevices); return }
            $t = ([string]$ui.Target.Text).Split('|')[0].Trim()
            if ($t -notmatch '^[A-Za-z0-9\.\-]+$') { Add-NtToolOutput 'poe' 'Pick the switch or type its IP address.'; return }
            $comm = ([string]$ui.Community.Text).Trim(); if ($comm -eq '') { $comm = 'public' }
            if ($Action -eq 'watch') {
                $st.Settings['PoeWatch'] = $true; $st.Settings['PoeHost'] = $t; $st.Settings['PoeCommunity'] = $comm
                try { Save-NtAppSettings -State $st } catch { }
                Add-NtToolOutput 'poe' ('PoE watch is on for {0}: checked every {1} min, alerts when a port stops delivering power (Settings -> POE WATCH).' -f $t, $st.Settings['PoeMinutes'])
                return
            }
            $ui.Out.Clear()
            Start-NtToolJob 'poe' $Key 'Invoke-NtToolPoe' @{ Target = $t; Community = $comm }
        }
        'mtu' {
            if ($Action -eq 'stop') { Stop-NtToolJob 'mtu'; return }
            $ui.Out.Clear()
            $x = ([string]$ui.Target.Text).Trim()
            if ($x -ne '' -and $x -notmatch '^[A-Za-z0-9\.\-]+$') { Add-NtToolOutput 'mtu' 'Extra target should be a host name or IP address.'; return }
            Start-NtToolJob 'mtu' $Key 'Invoke-NtToolMtu' @{ Gateway = [string]$st.GwIP; Extra = $x }
        }
        'uptime' {
            $days = 7
            if ([string]$ui.Days.SelectedItem -match '^(\d+)') { $days = [int]$Matches[1] }
            $sort = 'least'
            switch ($ui.Sort.SelectedIndex) { 1 { $sort = 'drops' } 2 { $sort = 'most' } }
            try { Save-NtPresence -State $st } catch { }
            Set-NtTextKeepScroll $ui.Out (Get-NtUptimeBoard -State $st -Days $days -Sort $sort)
        }
        'ipv6' {
            $ui.Out.Clear()
            $names = @{}
            foreach ($d in @(Get-NtToolDevices)) { $p = ([string]$d).Split('|'); if ($p.Count -ge 3 -and $p[2].Trim() -ne '') { $names[$p[2].Trim().ToUpper().Replace(':', '-')] = ('{0} ({1})' -f $p[1].Trim(), $p[0].Trim()) } }
            Start-NtToolJob 'ipv6' $Key 'Invoke-NtToolIpv6' @{ MacNames = $names }
        }
        'wifilog' {
            $ui.Out.Clear()
            $days = 7
            if ([string]$ui.Days.SelectedItem -match '^(\d+)') { $days = [int]$Matches[1] }
            Start-NtToolJob 'wifilog' $Key 'Invoke-NtToolWifiLog' @{ Days = $days }
        }
        'spikes' { Set-NtTextKeepScroll $ui.Out (Get-NtSpikeReport -State $st) }
        'hotspot' {
            $ui.Out.Clear()
            $n = 0
            foreach ($s in @($st.Topology.Subnets)) { $n += @($s.Hosts | Where-Object { [string]$_.Role -eq 'Host' }).Count }
            Start-NtToolJob 'hotspot' $Key 'Invoke-NtToolHotspot' @{ LanDevices = $n; Gateway = [string]$st.GwIP }
        }
        'devreview' {
            if ($Action -eq 'stop') { Stop-NtToolJob 'devreview'; return }
            $ui.Out.Clear()
            $list = @()
            $seenIp = @{}
            foreach ($s in @($st.Topology.Subnets)) {
                foreach ($d in (@($s.Hosts) + $s.Hub)) {
                    $ip = [string]$d.IP
                    if ($ip -eq '' -or $seenIp.ContainsKey($ip) -or [string]$d.Role -eq 'This PC') { continue }
                    $seenIp[$ip] = $true
                    $it = Get-NtHostIntel -State $st -Device $d
                    $nm = Get-NtDeviceLabel -State $st -Device $d
                    if ($nm -eq '') { $nm = [string](Get-NtDisplayName -State $st -Device $d -NoLabel).Name }
                    $model = ('{0} {1} {2} {3}' -f $it.UpnpMaker, $it.UpnpName, $it.UpnpModel, $it.MdnsModel).Trim() -replace '\|', '/'
                    $list += ('{0}|{1}|{2}|{3}|{4}|{5}|{6}' -f $ip, ($nm -replace '\|', '/'), ([string]$it.Vendor -replace '\|', '/'), $model, ([string]$it.UpnpServer -replace '\|', '/'), (@($it.Ports) -join ','), [string]$d.Role)
                }
            }
            if ($list.Count -eq 0) { Add-NtToolOutput 'devreview' 'No devices yet - wait for the first scan.'; return }
            if (@($st.Intel.Keys).Count -eq 0) { Add-NtToolOutput 'devreview' 'Note: the port / UPnP scan has not finished yet; results are better after it (LAN details shows "(scanning...)" until then).' }
            $comm = ([string]$ui.Community.Text).Trim(); if ($comm -eq '') { $comm = 'public' }
            Start-NtToolJob 'devreview' $Key 'Invoke-NtToolDevReview' @{ Devices = [string[]]$list; Community = $comm }
        }
        'syslog' {
            if ($Action -eq 'open') { $f = Get-NtDataFile -State $st -Name 'syslog.log'; if ($f -and (Test-Path -LiteralPath $f)) { Start-Process 'notepad.exe' -ArgumentList ('"{0}"' -f $f) }; return }
            $script:SyslogShownVer = -1
            Update-NtSyslogPanel -Force $true
        }
        'schedule' {
            switch ($Action) {
                'add' {
                    $ti = $ui.Tool.SelectedIndex
                    if ($ti -lt 0) { return }
                    $tm = ([string]$ui.Time.Text).Trim()
                    $ts = [TimeSpan]::Zero
                    if (-not [TimeSpan]::TryParse($tm, [ref]$ts)) { Add-NtToolOutput 'schedule' 'Time must be HH:mm, e.g. 07:30.'; return }
                    $tool = $script:SchedTools[$ti]
                    $tgt = ([string]$ui.Target.Text).Trim()
                    if ([string]$tool[2] -ne '' -and $tgt -eq '') { Add-NtToolOutput 'schedule' ('This one needs Target: {0}.' -f $tool[2]); return }
                    $all = @(Get-NtSchedules)
                    $all += [pscustomobject]@{ Tool = [string]$tool[0]; Target = $tgt; Days = [string]$ui.Days.SelectedItem; Time = $ts.ToString('hh\:mm'); Last = '' }
                    Save-NtSchedules $all
                    Show-NtSchedules
                }
                'remove' {
                    $i = $ui.Pick.SelectedIndex
                    $all = @(Get-NtSchedules)
                    if ($i -lt 0 -or $i -ge $all.Count) { return }
                    $keep = @(); for ($k = 0; $k -lt $all.Count; $k++) { if ($k -ne $i) { $keep += $all[$k] } }
                    Save-NtSchedules $keep
                    Show-NtSchedules
                }
                'now' {
                    $i = $ui.Pick.SelectedIndex
                    $all = @(Get-NtSchedules)
                    if ($i -lt 0 -or $i -ge $all.Count) { return }
                    Start-NtScheduled $all[$i]
                }
                'log' { $f = Get-NtDataFile -State $st -Name 'scheduled.log'; if ($f -and (Test-Path -LiteralPath $f)) { Start-Process 'notepad.exe' -ArgumentList ('"{0}"' -f $f) } }
                default { Show-NtSchedules }
            }
        }
        'diag' {
            if ($Action -eq 'show') {
                if ([string]$script:LastDiag -ne '' -and (Test-Path -LiteralPath $script:LastDiag)) { Start-Process 'explorer.exe' -ArgumentList ('/select,"{0}"' -f $script:LastDiag) }
                return
            }
            $dlg = New-Object System.Windows.Forms.SaveFileDialog
            $dlg.Filter = 'Zip file|*.zip'
            $dlg.InitialDirectory = [Environment]::GetFolderPath('Desktop')
            $dlg.FileName = ('network-diagnostics_{0}_{1}.zip' -f [Environment]::MachineName, (Get-Date).ToString('yyyy-MM-dd_HHmm'))
            if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
            $ui.Out.Clear()
            $files = @{}
            foreach ($n in 'outages.csv', 'speed-history.csv', 'alerts.log', 'changes.log', 'routes.log') { $f = Get-NtDataFile -State $st -Name $n; if ($f) { $files[$n] = $f } }
            $script:LastDiag = $dlg.FileName
            Add-NtToolOutput 'diag' 'Collecting...'
            Start-NtToolJob 'diag' $Key 'Invoke-NtToolDiag' @{ ZipPath = $dlg.FileName; Summary = (Get-NtDiagSummary -State $st); Files = $files; Gateway = [string]$st.GwIP }
        }
        'isp' {
            $days = 30
            if ([string]$ui.Days.SelectedItem -match '^(\d+)') { $days = [int]$Matches[1] }
            $html = New-NtIspReportHtml -State $st -Days $days
            $dir = Get-NtDataFile -State $st -Name 'reports'
            if (-not $dir) { $dir = [System.IO.Path]::GetTempPath() }
            if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
            $file = Join-Path $dir ('isp-report_{0}d_{1}.html' -f $days, (Get-Date).ToString('yyyy-MM-dd_HHmm'))
            [System.IO.File]::WriteAllText($file, $html, (New-Object System.Text.UTF8Encoding($false)))
            $ui.Out.Clear()
            Add-NtToolOutput 'isp' ('Report for the last {0} days saved and opened in your browser:' -f $days)
            Add-NtToolOutput 'isp' ('  ' + $file)
            Add-NtToolOutput 'isp' 'Print it or save it as PDF from the browser (Ctrl+P) to send it to your ISP.'
            if ([double]$st.Settings['SubscribedDown'] -le 0) { Add-NtToolOutput 'isp' 'Tip: set your plan speed in Settings (subscribed download / upload) so the report compares every test with it.' }
            try { Start-Process $file } catch { }
        }
        'apps' {
            if ($Action -eq 'stop') { Stop-NtToolJob 'apps'; return }
            $ui.Out.Clear()
            Add-NtToolOutput 'apps' 'Starting...'
            Start-NtToolJob 'apps' $Key 'Invoke-NtToolApps' @{}
        }
        'networks' {
            if ($Action -eq 'open') {
                $d = Join-Path ([string]$st.Mon.RootDir) 'Networks'
                if (Test-Path -LiteralPath $d) { Start-Process 'explorer.exe' -ArgumentList ('"{0}"' -f $d) }
                return
            }
            Set-NtTextKeepScroll $ui.Out (Get-NtNetworkOverview -State $st)
        }
        'exposure' {
            $ui.Out.Clear()
            $pub = ''
            if ($null -ne $st.Public -and $st.Public.Found) { $pub = [string]$st.Public.IP }
            $fw = @()
            try { foreach ($pm in @($st.IntelPortMaps.Maps)) { if ($null -ne $pm) { $fw += ('{0} {1} -> {2}:{3}  {4}' -f $pm.Protocol, $pm.External, $pm.Client, $pm.Internal, $pm.Description) } } } catch { }
            Start-NtToolJob 'exposure' $Key 'Invoke-NtToolExposure' @{ PublicIP = $pub; Forwards = [string[]]$fw }
        }
        'shares' {
            if ($Action -eq 'stop') { Stop-NtToolJob 'shares'; return }
            $ui.Out.Clear()
            $hosts = @(Get-NtToolDevices | ForEach-Object { $p = ([string]$_).Split('|'); ('{0}|{1}' -f $p[0].Trim(), $(if ($p.Count -gt 1) { $p[1].Trim() } else { '' })) })
            Start-NtToolJob 'shares' $Key 'Invoke-NtToolShares' @{ Hosts = [string[]]$hosts }
        }
        'dnsfilter' {
            $ui.Out.Clear()
            $srv = @()
            foreach ($s in @($st.DnsServers)) { if ([string]$s -match '^\d{1,3}(\.\d{1,3}){3}$') { $srv += [string]$s } }
            Start-NtToolJob 'dnsfilter' $Key 'Invoke-NtToolDnsFilter' @{ Servers = [string[]]$srv }
        }
        'snmp' {
            if ($Action -eq 'refresh') { Set-NtComboItems $ui.Target (Get-NtToolDevices); return }
            if ($Action -eq 'stop') { Stop-NtToolJob 'snmp'; return }
            $comm = ([string]$ui.Community.Text).Trim()
            if ($comm -eq '') { $comm = 'public' }
            $ui.Out.Clear()
            if ($Action -eq 'scan') {
                $hosts = @(Get-NtToolDevices | ForEach-Object { ([string]$_).Split('|')[0].Trim() })
                Start-NtToolJob 'snmp' $Key 'Invoke-NtToolSnmpScan' @{ Hosts = [string[]]$hosts; Community = $comm }
                return
            }
            $t = ([string]$ui.Target.Text).Split('|')[0].Trim()
            if ($t -notmatch '^[A-Za-z0-9\.\-]+$') { Add-NtToolOutput 'snmp' 'Pick a device or type its IP address.'; return }
            Start-NtToolJob 'snmp' $Key 'Invoke-NtToolSnmp' @{ Target = $t; Community = $comm }
        }
        'wifiqr' {
            switch ($Action) {
                'refresh' {
                    $prof = @(Get-NtWifiProfiles)
                    $cur = ''
                    try { $cur = [string](Get-NtWifiSummary $st.Mon.Wifi.Info).SSID } catch { }
                    Set-NtComboItems $ui.Profile $prof
                    if ($cur -ne '' -and $ui.Profile.Items.Contains($cur)) { $ui.Profile.SelectedItem = $cur }
                    elseif ($ui.Profile.Items.Count -gt 0 -and $ui.Profile.SelectedIndex -lt 0) { $ui.Profile.SelectedIndex = 0 }
                    $ui.Out.Clear()
                    Add-NtToolOutput 'wifiqr' ('{0} saved Wi-Fi network(s) on this PC.' -f $prof.Count)
                }
                'getkey' {
                    $name = [string]$ui.Profile.Text
                    if ($name -eq '') { return }
                    $k = Get-NtWifiProfileKey $name
                    if ($k.Key -ne '') { $ui.Password.Text = $k.Key; Add-NtToolOutput 'wifiqr' ('Password of "{0}" filled in ({1}).' -f $name, $k.Auth) }
                    else { Add-NtToolOutput 'wifiqr' $k.Error }
                }
                'show' { $ui.Password.UseSystemPasswordChar = -not $ui.Password.UseSystemPasswordChar }
                'save' {
                    if ($null -eq $ui.Pic.Image) { Add-NtToolOutput 'wifiqr' 'Make the QR code first.'; return }
                    $dlg = New-Object System.Windows.Forms.SaveFileDialog
                    $dlg.Filter = 'PNG image|*.png'
                    $dlg.FileName = ('wifi-{0}.png' -f (([string]$ui.Profile.Text) -replace '[\\/:\*\?"<>\|]', '_'))
                    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
                        $big = New-NtQrBitmap -Text $script:QrText -Pixels 1200
                        try { $big.Save($dlg.FileName, [System.Drawing.Imaging.ImageFormat]::Png) } finally { $big.Dispose() }
                        Add-NtToolOutput 'wifiqr' ('Saved: ' + $dlg.FileName)
                    }
                }
                default {
                    $ssid = [string]$ui.Profile.Text
                    if ($ssid -eq '') { Add-NtToolOutput 'wifiqr' 'Pick or type the Wi-Fi name.'; return }
                    $sec = 'WPA'
                    if ([string]$ui.Security.SelectedItem -like 'WEP*') { $sec = 'WEP' } elseif ([string]$ui.Security.SelectedItem -like 'Open*') { $sec = 'nopass' }
                    $script:QrText = Get-NtWifiQrText -Ssid $ssid -Password ([string]$ui.Password.Text) -Security $sec -Hidden ([bool]$ui.Hidden.Checked)
                    $px = [Math]::Max(200, [Math]::Min($ui.Pic.Width, $ui.Pic.Height) - 10)
                    $bmp = New-NtQrBitmap -Text $script:QrText -Pixels $px
                    if ($null -eq $bmp) { Add-NtToolOutput 'wifiqr' 'Name + password are too long for a QR code.'; return }
                    if ($null -ne $ui.Pic.Image) { try { $ui.Pic.Image.Dispose() } catch { } }
                    $ui.Pic.Image = $bmp
                    $ui.Out.Clear()
                    Add-NtToolOutput 'wifiqr' ('QR code for "{0}" ({1}). Point the phone camera at it to join.' -f $ssid, $(if ($sec -eq 'nopass') { 'no password' } else { $sec }))
                    Add-NtToolOutput 'wifiqr' 'The code contains the password in plain text: share or print it only for a guest network you are happy to give out.'
                }
            }
        }
        'cmds' {
            if ($Action -eq 'stop') { Stop-NtToolJob 'cmds'; return }
            if ($Action -like 'open:*') {
                $what = $Action.Substring(5)
                try { Start-Process $what } catch { Add-NtToolOutput 'cmds' ('ERROR: could not open {0}: {1}' -f $what, $_.Exception.Message) }
                return
            }
            $line = Get-NtQuickCommandLine $ui
            if ($null -eq $line) { return }
            if ([string]$line.Confirm -ne '') {
                $ans = [System.Windows.Forms.MessageBox]::Show([string]$line.Confirm, 'Quick commands', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
                if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { return }
            }
            if (Test-NtToolJob 'cmds') { Add-NtToolOutput 'cmds' 'A command is still running - press Stop first.'; return }
            if ($ui.Out.TextLength -gt 0) { Add-NtToolOutput 'cmds' '' }
            $prompt = '>'
            if ($line.Mode -eq 'ps') { $prompt = 'PS>' }
            Add-NtToolOutput 'cmds' ('{0} {1}   [{2}]' -f $prompt, $line.Command, (Get-Date).ToString('HH:mm:ss'))
            if ($line.Admin -and -not (Test-NtIsAdmin)) { Add-NtToolOutput 'cmds' '(this one needs administrator rights - use "Restart as administrator" in the tray menu if it fails)' }
            Start-NtToolJob 'cmds' $Key 'Invoke-NtToolCommand' @{ Mode = $line.Mode; Command = $line.Command }
        }
        'bt' {
            if ($Action -eq 'stop') { Stop-NtToolJob 'bt'; return }
            $ui.Out.Clear()
            $secs = 15
            if ([string]$ui.Duration.SelectedItem -match '^(\d+)') { $secs = [int]$Matches[1] }
            $cls = -not ([string]$ui.Mode.SelectedItem -like '*LE only*')
            Start-NtToolJob 'bt' $Key 'Invoke-NtToolBluetooth' @{ Seconds = $secs; Classic = $cls }
        }
        'vpn' {
            $ui.Out.Clear()
            Start-NtToolJob 'vpn' $Key 'Invoke-NtToolVpnLeak' @{ IgdLocation = (Get-NtIgdLocation) }
        }
        'nat' {
            $ui.Out.Clear()
            $loc = Get-NtIgdLocation
            $pub = ''
            if ($null -ne $st.Public -and $st.Public.Found) { $pub = [string]$st.Public.IP }
            Start-NtToolJob 'nat' $Key 'Invoke-NtToolNat' @{ IgdLocation = $loc; Gateway = [string]$st.GwIP; PublicIP = $pub }
        }
        'gameping' {
            if ($Action -eq 'stop') { Stop-NtToolJob 'gameping'; return }
            $ui.Out.Clear()
            $rounds = 8
            if ([string]$ui.Rounds.SelectedItem -match '^(\d+)') { $rounds = [int]$Matches[1] }
            Start-NtToolJob 'gameping' $Key 'Invoke-NtToolGamePing' @{ Rounds = $rounds; Extra = ([string]$ui.Extra.Text).Trim() }
        }
        'listen' {
            $ui.Out.Clear()
            Start-NtToolJob 'listen' $Key 'Invoke-NtToolListening' @{}
        }
        'fixit' {
            if ($Action -eq 'admin') {
                if ($null -ne $st.Tools -and $null -ne $st.Tools.OnRestartAdmin) { & $st.Tools.OnRestartAdmin }
                return
            }
            $warn = @{
                release = 'Release and renew the IP address? The network connection drops for a few seconds.'
                adapter = ('Restart the adapter "{0}"? The connection drops for 5-20 seconds.' -f ([string]$ui.Adapter.Text))
                winsock = 'Reset Winsock and the TCP/IP stack? This fixes broken network settings left by old VPN/security software, but Windows must be RESTARTED afterwards and static IP settings must be entered again.'
            }
            if ($warn.ContainsKey($Action)) {
                $ans = [System.Windows.Forms.MessageBox]::Show([string]$warn[$Action], 'Network tool - Fix-it', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning)
                if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { Add-NtToolOutput $Key 'Cancelled.'; return }
            }
            Start-NtToolJob ('fix-' + $Action) $Key 'Invoke-NtToolFix' @{ Action = $Action; Adapter = ([string]$ui.Adapter.Text) }
        }
        'capture' {
            switch ($Action) {
                'stop' { Stop-NtToolJob 'capture' }
                'folder' {
                    $dir = Get-NtDataFile -State $st -Name 'captures'
                    if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
                    Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f $dir)
                }
                'admin' {
                    if ($null -ne $st.Tools -and $null -ne $st.Tools.OnRestartAdmin) { & $st.Tools.OnRestartAdmin }
                }
                { $_ -in 'sumlast', 'sumfile' } {
                    $path = ''
                    $capDir = Get-NtDataFile -State $st -Name 'captures'
                    if ($Action -eq 'sumlast') {
                        if ($capDir -and (Test-Path -LiteralPath $capDir)) { $f = @(Get-ChildItem -LiteralPath $capDir -Filter '*.pcap*' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1); if ($f.Count -gt 0) { $path = $f[0].FullName } }
                        if ($path -eq '') { Add-NtToolOutput 'capture' 'No capture yet - press Start capture first, or use "Summarize a file...".'; return }
                    } else {
                        $dlg = New-Object System.Windows.Forms.OpenFileDialog
                        $dlg.Filter = 'Captures (*.pcapng;*.pcap)|*.pcapng;*.pcap|All files|*.*'
                        if ($capDir -and (Test-Path -LiteralPath $capDir)) { $dlg.InitialDirectory = $capDir }
                        if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
                        $path = $dlg.FileName
                    }
                    $ui.Out.Clear()
                    Start-NtToolJob 'pcapview' 'capture' 'Invoke-NtToolPcapView' @{ Path = $path }
                }
                default {
                    $secs = 30
                    if ([string]$ui.Duration.SelectedItem -match '^(\d+)') { $secs = [int]$Matches[1] }
                    $ip = ([string]$ui.IP.Text).Trim()
                    if ($ip -match '^(\S+)\s*\|') { $ip = $Matches[1] }
                    $ui.Out.Clear()
                    Start-NtToolJob 'capture' $Key 'Invoke-NtToolCapture' @{ Seconds = $secs; IP = $ip; Port = ([string]$ui.Port.Text).Trim(); Dir = (Get-NtDataFile -State $st -Name 'captures') }
                }
            }
        }
    }
}

# Walk test: turn a sample into a table row, save it, print the table.
function Add-NtWalkRow {
    param($Result)
    if ($null -eq $Result -or $null -eq $Result.PSObject.Properties['Location']) { return }
    $a = Get-NtWifiSummary $Result.Wifi1
    $b = Get-NtWifiSummary $Result.Wifi2
    $sig = -1
    if ($a.Signal -ge 0 -and $b.Signal -ge 0) { $sig = [int](($a.Signal + $b.Signal) / 2) } elseif ($a.Signal -ge 0) { $sig = $a.Signal } else { $sig = $b.Signal }
    $gw = $Result.Pings[[string]$Result.Gateway]
    $net = $Result.Pings[[string]$Result.Probe]
    $fmt = { param($v, $f) if ($null -eq $v -or [double]$v -lt 0) { '-' } else { ([double]$v).ToString($f) } }
    $row = [pscustomobject]@{
        Time = $Result.Time.ToString('yyyy-MM-dd HH:mm:ss'); Location = $Result.Location; SignalPct = $sig
        RxMbps = $b.Rx; TxMbps = $b.Tx; Channel = $b.Channel; Band = $b.Band; BSSID = $b.BSSID
        RouterMs = (& $fmt $gw.Avg 'F1'); RouterLossPct = (& $fmt $gw.Loss 'F0'); RouterJitterMs = (& $fmt $gw.Jitter 'F1')
        InternetMs = (& $fmt $net.Avg 'F1'); InternetLossPct = (& $fmt $net.Loss 'F0')
    }
    [void]$script:WalkRows.Add($row)
    # place it on the floor plan when a spot was clicked
    if ([int]$sig -lt 0) {
        # explain why there is no colour for this spot
        $why = 'Windows did not report a Wi-Fi signal'
        $raw = ''
        try { $raw = [string]$Result.WifiRaw } catch { }
        if ($raw -match '(?i)location|plassering|posisjon|standort') { $why += ': Windows needs LOCATION permission for Wi-Fi information. Turn on Settings -> Privacy & security -> Location (and "Let desktop apps access your location"), then measure again.' }
        elseif ($raw -match '(?i)not running|kj.rer ikke|ikke startet') { $why += ': the WLAN AutoConfig service is not running.' }
        elseif ($b.SSID -eq '' -and $a.SSID -eq '') { $why += ': this PC is not connected to Wi-Fi (on a cable?).' }
        if ($raw -ne '') { $why += ('  (netsh said: {0})' -f $raw) }
        Add-NtToolOutput 'walk' ('Spot "{0}" was NOT placed on the map. {1}' -f $Result.Location, $why)
        $script:Map.LastError = $why
    }
    if ($null -ne $script:Map.Image) {
        if ([int]$sig -lt 0) {
            $script:Map.Pending = $null
        } elseif ($null -ne $script:Map.Pending) {
            [void]$script:Map.Points.Add([pscustomobject]@{ X = [double]$script:Map.Pending.X; Y = [double]$script:Map.Pending.Y; Signal = [double]$sig; Location = [string]$Result.Location; RouterMs = [string]$row.RouterMs; Loss = [string]$row.RouterLossPct })
            $script:Map.Pending = $null
            $script:Map.HeatKey = ''
            $script:Map.LastError = ''
            Save-NtWalkMap
        } else {
            # measured without clicking first: the next click on the map places it
            $script:Map.Unplaced = [pscustomobject]@{ Signal = [double]$sig; Location = [string]$Result.Location; RouterMs = [string]$row.RouterMs; Loss = [string]$row.RouterLossPct }
        }
        try { $script:UI['walk'].Map.Invalidate() } catch { }
    }
    try {
        $f = Get-NtDataFile -State $script:TS -Name 'walktest.csv'
        $csv = @($row | ConvertTo-Csv -NoTypeInformation)
        if (Test-Path -LiteralPath $f) { $csv = @($csv | Select-Object -Skip 1) }
        [System.IO.File]::AppendAllText($f, (($csv -join [Environment]::NewLine) + [Environment]::NewLine))
    } catch { }
    $ui = $script:UI['walk']
    $ui.Out.Clear()
    Add-NtToolOutput 'walk' ('{0,-18} {1,6} {2,8} {3,8} {4,5} {5,-8} {6,9} {7,7} {8,8} {9,9} {10,7}' -f 'LOCATION', 'SIGNAL', 'RX MBIT', 'TX MBIT', 'CH', 'BAND', 'ROUTER ms', 'LOSS %', 'JITTER', 'INET ms', 'LOSS %')
    foreach ($r in $script:WalkRows) {
        $loc = [string]$r.Location
        if ($loc.Length -gt 18) { $loc = $loc.Substring(0, 17) + '~' }
        Add-NtToolOutput 'walk' ('{0,-18} {1,5}% {2,8} {3,8} {4,5} {5,-8} {6,9} {7,7} {8,8} {9,9} {10,7}' -f $loc, $r.SignalPct, $r.RxMbps, $r.TxMbps, $r.Channel, $r.Band, $r.RouterMs, $r.RouterLossPct, $r.RouterJitterMs, $r.InternetMs, $r.InternetLossPct)
    }
    if ($script:WalkRows.Count -ge 2) {
        $best = @($script:WalkRows | Sort-Object { [int]$_.SignalPct } -Descending)[0]
        $worst = @($script:WalkRows | Sort-Object { [int]$_.SignalPct })[0]
        Add-NtToolOutput 'walk' ''
        Add-NtToolOutput 'walk' ('Strongest: {0} ({1}%)   weakest: {2} ({3}%). Below ~40% expect slow speeds and drop-outs; a mesh node or extender works best where the signal is still 50-70%.' -f $best.Location, $best.SignalPct, $worst.Location, $worst.SignalPct)
    }
    Add-NtToolOutput 'walk' ('(saved to Data\walktest.csv)')
}

# ---------------------------------------------------------------------------- IP planner (GUI side)

function Invoke-NtIpPlan {
    param([string]$Key)
    $st = $script:TS
    $out = New-Object System.Collections.ArrayList
    $sub = $null
    foreach ($s in @($st.Topology.Subnets)) { if ($s.HasGateway) { $sub = $s; break } }
    if ($null -eq $sub) { foreach ($s in @($st.Topology.Subnets)) { $sub = $s; break } }
    if ($null -eq $sub) { Add-NtToolOutput $Key 'No network scanned yet.'; return }
    $selfIp = [string]$sub.Self.IP
    $gwIp = ''
    if ($sub.HasGateway) { $gwIp = [string]$sub.Gateway.IP }
    $o = $selfIp.Split('.')
    $prefix = ('{0}.{1}.{2}.' -f $o[0], $o[1], $o[2])
    # who uses which address
    $use = @{}
    foreach ($d in (@($sub.Hosts) + $sub.Hub)) { if ($null -ne $d -and [string]$d.IP -like ($prefix + '*')) { $use[[int]([string]$d.IP).Split('.')[3]] = $d } }
    $known = @{}
    foreach ($e in @($st.Mon.Inventory.Values)) { if ([string]$e.IP -like ($prefix + '*')) { $known[[int]([string]$e.IP).Split('.')[3]] = $e } }
    # DHCP pool: from Settings, else estimated
    $set = $st.Settings
    $p0 = 0; $p1 = 0; $poolNote = ''
    try { $p0 = [int]$set['DhcpPoolStart']; $p1 = [int]$set['DhcpPoolEnd'] } catch { }
    if ($p0 -ge 1 -and $p1 -ge $p0 -and $p1 -le 254) { $poolNote = 'from Settings' }
    else {
        $obs = @(@($use.Keys) + @($known.Keys) | Where-Object { $_ -ne [int]$gwIp.Split('.')[-1] } | Sort-Object -Unique)
        if ($obs.Count -gt 0) {
            $lo = [int]($obs | Measure-Object -Minimum).Minimum; $hi = [int]($obs | Measure-Object -Maximum).Maximum
            # snap to the usual router defaults
            $cands = @(@(2, 254), @(100, 199), @(100, 249), @(100, 254), @(10, 254), @(50, 250), @(64, 253), @(20, 250), @(2, 200))
            $best = $null
            foreach ($c in $cands) { if ($lo -ge $c[0] -and $hi -le $c[1]) { if ($null -eq $best -or ($c[1] - $c[0]) -lt ($best[1] - $best[0])) { $best = $c } } }
            if ($null -eq $best) { $best = @($lo, $hi) }
            $p0 = [int]$best[0]; $p1 = [int]$best[1]
            $poolNote = 'ESTIMATED from the addresses in use - check the router''s LAN / DHCP page and enter the real range in Settings'
        }
    }
    [void]$out.Add(('IP PLANNER  {0}0/24   router {1}   this PC {2}' -f $prefix, $gwIp, $selfIp))
    if ($p0 -gt 0) { [void]$out.Add(('DHCP pool: .{0} - .{1}  ({2})' -f $p0, $p1, $poolNote)) }
    [void]$out.Add('')
    [void]$out.Add('       0   1   2   3   4   5   6   7   8   9  10  11  12  13  14  15')
    for ($r = 0; $r -lt 16; $r++) {
        $line = ('{0,4} ' -f ($r * 16))
        for ($c = 0; $c -lt 16; $c++) {
            $n = $r * 16 + $c
            $ch = '.'
            if ($n -eq 0 -or $n -eq 255) { $ch = ' ' }
            elseif ($p0 -gt 0 -and $n -ge $p0 -and $n -le $p1) { $ch = ':' }
            if ($known.ContainsKey($n)) { $ch = 'o' }
            if ($use.ContainsKey($n)) { $ch = '#' }
            if ($n -eq [int]$selfIp.Split('.')[-1]) { $ch = 'P' }
            if ($gwIp -ne '' -and $n -eq [int]$gwIp.Split('.')[-1]) { $ch = 'G' }
            $line += ('  {0} ' -f $ch)
        }
        [void]$out.Add($line)
    }
    [void]$out.Add('')
    [void]$out.Add('G router   P this PC   # online   o known, offline   : free inside the DHCP pool   . free outside the pool')
    $freeOut = @(1..254 | Where-Object { -not $use.ContainsKey($_) -and -not $known.ContainsKey($_) -and ($p0 -eq 0 -or $_ -lt $p0 -or $_ -gt $p1) })
    $freeIn = @(1..254 | Where-Object { -not $use.ContainsKey($_) -and -not $known.ContainsKey($_) -and $p0 -gt 0 -and $_ -ge $p0 -and $_ -le $p1 })
    [void]$out.Add(('Free: {0} outside the pool, {1} inside. In use now: {2}; known but offline: {3}.' -f $freeOut.Count, $freeIn.Count, $use.Count, @($known.Keys | Where-Object { -not $use.ContainsKey($_) }).Count))
    [void]$out.Add('')
    # who should get a fixed address
    [void]$out.Add('DEVICES THAT SHOULD KEEP THE SAME ADDRESS (port forwards, printers, servers, consoles, cameras ...):')
    $nextFree = 0
    $sugg = 0
    foreach ($n in @($use.Keys | Sort-Object)) {
        $d = $use[$n]
        if ([string]$d.Role -in 'This PC', 'Gateway') { continue }
        $intel = Get-NtHostIntel -State $st -Device $d
        $label = Get-NtDeviceLabel -State $st -Device $d
        $name = $label; if ($name -eq '') { $name = [string](Get-NtDisplayName -State $st -Device $d -NoLabel).Name }; if ($name -eq '') { $name = [string]$intel.Vendor }
        $why = ''
        if ([string]$intel.Type -match '(?i)console|printer|scanner|NAS|camera|server|raspberry|home assistant|plex|hue|sonos|TV|media') { $why = [string]$intel.Type }
        elseif (@($intel.Ports | Where-Object { $_ -in 21, 22, 80, 443, 445, 554, 3389, 5000, 5001, 8080, 8123, 8443, 32400 }).Count -gt 0) { $why = 'runs services (' + (@($intel.Ports) -join ',') + ')' }
        elseif ($label -ne '') { $why = 'you named it' }
        if ($why -eq '') { continue }
        $sugg++
        $alt = ''
        if ($p0 -gt 0 -and $freeOut.Count -gt $nextFree) { $alt = ('  or fixed .{0} (outside the pool)' -f $freeOut[$nextFree]); $nextFree++ }
        [void]$out.Add(('  {0,-15} {1,-28} {2,-17} {3}' -f $d.IP, $(if ($name.Length -gt 28) { $name.Substring(0, 27) + '~' } else { $name }), $d.Mac, $why))
        [void]$out.Add(('                  -> reserve {0} for MAC {1} in the router''s DHCP reservations{2}' -f $d.IP, $d.Mac, $alt))
    }
    if ($sugg -eq 0) { [void]$out.Add('  none spotted (rename a device in LAN details to include it here)') }
    [void]$out.Add('')
    [void]$out.Add('A DHCP reservation keeps the device on automatic settings but always gives it the same address - the safest choice. A fixed address set on the device itself must be outside the DHCP pool, or two devices can end up with the same address.')
    $outside = @($use.Keys | Where-Object { $p0 -gt 0 -and ($_ -lt $p0 -or $_ -gt $p1) -and $_ -ne [int]$gwIp.Split('.')[-1] } | Sort-Object)
    if ($outside.Count -gt 0 -and $poolNote -eq 'from Settings') { [void]$out.Add(('Outside the pool now (fixed addresses, set on the device): {0}' -f ((@($outside | ForEach-Object { '.' + $_ })) -join ', '))) }
    foreach ($l in $out) { Add-NtToolOutput $Key $l }
}

# ============================================================================ floor-plan heat map

$script:HeatSource = @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

public static class NtHeatV2
{
    // Colour for a 0..100 position on the scale: red - orange - yellow - green.
    public static Color ColorFor(double t)
    {
        double[] stops = { 0, 33, 66, 100 };
        int[,] rgb = { { 230, 40, 40 }, { 255, 140, 0 }, { 240, 220, 40 }, { 40, 220, 90 } };
        if (t <= 0) return Color.FromArgb(rgb[0, 0], rgb[0, 1], rgb[0, 2]);
        for (int i = 1; i < stops.Length; i++)
        {
            if (t <= stops[i])
            {
                double f = (t - stops[i - 1]) / (stops[i] - stops[i - 1]);
                return Color.FromArgb(
                    (int)(rgb[i - 1, 0] + f * (rgb[i, 0] - rgb[i - 1, 0])),
                    (int)(rgb[i - 1, 1] + f * (rgb[i, 1] - rgb[i - 1, 1])),
                    (int)(rgb[i - 1, 2] + f * (rgb[i, 2] - rgb[i - 1, 2])));
            }
        }
        return Color.FromArgb(rgb[3, 0], rgb[3, 1], rgb[3, 2]);
    }

    // Small bitmap (w x h cells); xs/ys are 0..1 positions, vals 0..100 scale positions.
    // Inverse-distance weighting; fades out far away from every measured spot.
    public static Bitmap Render(int w, int h, double[] xs, double[] ys, double[] vals, int alpha)
    {
        Bitmap bmp = new Bitmap(w, h, PixelFormat.Format32bppArgb);
        BitmapData d = bmp.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.WriteOnly, PixelFormat.Format32bppArgb);
        byte[] buf = new byte[d.Stride * h];
        double aspect = (double)w / Math.Max(1, h);
        for (int y = 0; y < h; y++)
        {
            for (int x = 0; x < w; x++)
            {
                double px = (x + 0.5) / w, py = (y + 0.5) / h;
                double num = 0, den = 0, nearest = 1e9;
                for (int i = 0; i < vals.Length; i++)
                {
                    double dx = (px - xs[i]) * aspect, dy = py - ys[i];
                    double dist2 = dx * dx + dy * dy + 1e-6;
                    double wgt = 1.0 / (dist2 * dist2);
                    num += wgt * vals[i]; den += wgt;
                    if (dist2 < nearest) nearest = dist2;
                }
                double v = den > 0 ? num / den : 0;
                double near = Math.Sqrt(nearest);
                double fade = near < 0.18 ? 1.0 : Math.Max(0.0, 1.0 - (near - 0.18) / 0.22);
                Color c = ColorFor(v);
                int i0 = y * d.Stride + x * 4;
                buf[i0] = c.B; buf[i0 + 1] = c.G; buf[i0 + 2] = c.R; buf[i0 + 3] = (byte)(alpha * fade);
            }
        }
        Marshal.Copy(buf, 0, d.Scan0, buf.Length);
        bmp.UnlockBits(d);
        return bmp;
    }
}
'@

function Initialize-NtHeat {
    if ('NtHeatV2' -as [type]) { return $true }
    try { Add-NtType -Source $script:HeatSource -References @('System.Drawing'); $true }
    catch { Write-NtLog -Level Error -Message ('Heat map helper: {0}' -f $_.Exception.Message); $false }
}

$script:Map = @{ Image = $null; ImagePath = ''; Points = (New-Object System.Collections.ArrayList); Pending = $null; Unplaced = $null; Heat = $null; HeatKey = ''; Rect = [System.Drawing.Rectangle]::Empty; LastError = ''; Relative = $false }

# Colour position (0 red .. 33 orange .. 66 yellow .. 100 green) for a Windows Wi-Fi signal %.
# Windows' signal % is 2 x (dBm + 100), so: 80 % = -60 dBm (good) -> green, 66 % = -67 dBm (fine
# for streaming and calls) -> yellow, 50 % = -75 dBm (slow, drops) -> orange, 40 % = -80 dBm and
# below (barely usable) -> red.
function Get-NtSignalColorPos {
    param([double]$Pct)
    $pts = @(@(40.0, 0.0), @(50.0, 33.0), @(66.0, 66.0), @(80.0, 100.0))
    if ($Pct -le $pts[0][0]) { return 0.0 }
    for ($i = 1; $i -lt $pts.Count; $i++) {
        if ($Pct -le $pts[$i][0]) { $f = ($Pct - $pts[$i - 1][0]) / ($pts[$i][0] - $pts[$i - 1][0]); return ($pts[$i - 1][1] + $f * ($pts[$i][1] - $pts[$i - 1][1])) }
    }
    100.0
}

function Get-NtMapFile { param([string]$Name) Get-NtDataFile -State $script:TS -Name $Name }

function Import-NtWalkMap {
    try {
        $j = Get-NtMapFile 'walkmap.json'
        if ($j -and (Test-Path -LiteralPath $j)) {
            $o = (Get-Content -Raw -LiteralPath $j) | ConvertFrom-Json
            $script:Map.Points.Clear()
            foreach ($p in @($o.Points | Where-Object { $null -ne $_ })) { [void]$script:Map.Points.Add([pscustomobject]@{ X = [double]$p.X; Y = [double]$p.Y; Signal = [double]$p.Signal; Location = [string]$p.Location; RouterMs = [string]$p.RouterMs; Loss = [string]$p.Loss }) }
            $img = [string]$o.Image
            # the floor plan moved with its network folder: look for it next to walkmap.json
            if ($img -ne '' -and -not (Test-Path -LiteralPath $img)) { $img = Get-NtMapFile ([System.IO.Path]::GetFileName($img)) }
            if ($img -ne '' -and (Test-Path -LiteralPath $img)) { Set-NtWalkMapImage -Path $img -Keep $true }
        }
    } catch { Write-NtLog -Level Warn -Message ('walkmap.json: {0}' -f $_.Exception.Message) }
}

function Save-NtWalkMap {
    try {
        $j = Get-NtMapFile 'walkmap.json'
        $o = [pscustomobject]@{ Image = $script:Map.ImagePath; Points = @($script:Map.Points.ToArray()) }
        [System.IO.File]::WriteAllText($j, (ConvertTo-Json -InputObject $o -Depth 4))
    } catch { Write-NtLog -Level Warn -Message ('Could not save walkmap.json: {0}' -f $_.Exception.Message) }
}

# Loads a floor plan (copied into Data so the map survives moving the original).
function Set-NtWalkMapImage {
    param([string]$Path, [bool]$Keep = $false)
    $target = $Path
    if (-not $Keep) {
        $ext = [System.IO.Path]::GetExtension($Path).ToLower()
        $target = Get-NtMapFile ('floorplan' + $ext)
        $same = ([System.IO.Path]::GetFullPath($Path) -eq [System.IO.Path]::GetFullPath($target))
        if (-not $same) {
            Copy-Item -LiteralPath $Path -Destination $target -Force
            $script:Map.Points.Clear()
        }
        $script:Map.Pending = $null
        $script:Map.Unplaced = $null
    }
    # load without locking the file
    $bytes = [System.IO.File]::ReadAllBytes($target)
    $ms = New-Object System.IO.MemoryStream(, $bytes)
    $img = [System.Drawing.Image]::FromStream($ms)
    if ($null -ne $script:Map.Image) { try { $script:Map.Image.Dispose() } catch { } }
    $script:Map.Image = New-Object System.Drawing.Bitmap($img)
    $img.Dispose(); $ms.Dispose()
    $script:Map.ImagePath = $target
    $script:Map.HeatKey = ''
    $ui = $script:UI['walk']
    $ui.Map.Visible = $true
    Update-NtWalkLayout
    if (-not $Keep) { Save-NtWalkMap }
    $ui.Map.Invalidate()
}

function Update-NtWalkLayout {
    $ui = $script:UI['walk']
    if ($null -eq $ui -or $null -eq $ui.Map) { return }
    $w = [int]($ui.Panel.ClientSize.Width * 0.55)
    if ($w -lt 300) { $w = 300 }
    $ui.Map.Width = $w
}

# Draws floor plan + heat overlay + spots. Returns nothing.
function Invoke-NtDrawWalkMap {
    param([System.Drawing.Graphics]$G, [int]$W, [int]$H)
    $G.Clear((Get-NtColor 'Back'))
    $mp = $script:Map
    $sub = New-Object System.Drawing.SolidBrush((Get-NtColor 'Sub'))
    $txt = New-Object System.Drawing.SolidBrush((Get-NtColor 'Text'))
    $font = New-NtThemeFont 9
    $small = New-NtThemeFont 8
    $labBg = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(170, 0, 0, 0))
    $heatOk = Initialize-NtHeat
    try {
        if ($null -eq $mp.Image) {
            $G.DrawString('Load a floor plan (photo or drawing of your home), click where you stand, then press "Measure here".', $font, $sub, [System.Drawing.RectangleF]::new(10, 10, [single]($W - 20), 80))
            return
        }
        $img = $mp.Image
        $sc = [Math]::Min(($W - 20) / [double]$img.Width, ($H - 40) / [double]$img.Height)
        $iw = [int]($img.Width * $sc); $ih = [int]($img.Height * $sc)
        $rx = [int](($W - $iw) / 2); $ry = 30
        $mp.Rect = [System.Drawing.Rectangle]::new($rx, $ry, $iw, $ih)
        $G.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $G.DrawImage($img, $mp.Rect)
        $pts = @($mp.Points.ToArray())
        # colour scale: weakest measured spot = red, strongest = green (at least 15 points wide), because
        # Windows reports signal as a 0-100 quality that sits near 100 % in most rooms
        $lo = 0.0; $hi = 100.0
        $rel = [bool]$mp.Relative
        if ($pts.Count -gt 0 -and $rel) {
            $vals = @($pts | ForEach-Object { [double]$_.Signal })
            $lo = ($vals | Measure-Object -Minimum).Minimum
            $hi = ($vals | Measure-Object -Maximum).Maximum
            if (($hi - $lo) -lt 15) { $mid = ($hi + $lo) / 2.0; $lo = $mid - 7.5; $hi = $mid + 7.5 }
        }
        # colours: by real signal quality (default), or stretched between the weakest and strongest spot
        $norm = $(if ($rel) { { param($v) [Math]::Max(0.0, [Math]::Min(100.0, 100.0 * ([double]$v - $lo) / ($hi - $lo))) } } else { { param($v) Get-NtSignalColorPos ([double]$v) } })
        $heatErr = ''
        if ($pts.Count -ge 1 -and $heatOk) { try {
            $key = ('{0}|{1}|{2}|{3}' -f $iw, $ih, $rel, (@($pts | ForEach-Object { '{0:F3},{1:F3},{2}' -f $_.X, $_.Y, $_.Signal }) -join ';'))
            if ($key -ne $mp.HeatKey -or $null -eq $mp.Heat) {
                if ($null -ne $mp.Heat) { $mp.Heat.Dispose(); $mp.Heat = $null }
                $cw = [Math]::Max(8, [int]($iw / 6)); $ch = [Math]::Max(8, [int]($ih / 6))
                $mp.Heat = [NtHeatV2]::Render($cw, $ch, [double[]]@($pts | ForEach-Object { $_.X }), [double[]]@($pts | ForEach-Object { $_.Y }), [double[]]@($pts | ForEach-Object { & $norm $_.Signal }), 130)
                $mp.HeatKey = $key
            }
            $G.DrawImage($mp.Heat, $mp.Rect)
            # legend
            $lw = [Math]::Min(320, $iw); $lx = $rx; $ly = $ry + $ih + 6
            if ($rel) {
                for ($i = 0; $i -lt $lw; $i += 2) {
                    $lb = New-Object System.Drawing.SolidBrush([NtHeatV2]::ColorFor(100.0 * $i / $lw))
                    try { $G.FillRectangle($lb, ($lx + $i), $ly, 2, 8) } finally { $lb.Dispose() }
                }
                $G.DrawString(('{0:N0} %' -f $lo), $small, $sub, [single]$lx, [single]($ly + 9))
                $G.DrawString(('{0:N0} % signal (your spots compared)' -f $hi), $small, $sub, [single]($lx + $lw - 190), [single]($ly + 9))
            } else {
                # fixed scale 30 .. 100 % with the meaning of each colour
                for ($i = 0; $i -lt $lw; $i += 2) {
                    $pct = 30.0 + 70.0 * $i / $lw
                    $lb = New-Object System.Drawing.SolidBrush([NtHeatV2]::ColorFor((Get-NtSignalColorPos $pct)))
                    try { $G.FillRectangle($lb, ($lx + $i), $ly, 2, 8) } finally { $lb.Dispose() }
                }
                foreach ($tk in @(@(40, 'weak'), @(50, ''), @(66, 'OK'), @(80, 'good'), @(100, ''))) {
                    $tx = $lx + ($tk[0] - 30) / 70.0 * $lw
                    $G.FillRectangle($sub, [single]$tx, [single]($ly + 8), 1, 3)
                    $G.DrawString(('{0}%{1}' -f $tk[0], $(if ($tk[1] -ne '') { ' ' + $tk[1] } else { '' })), $small, $sub, [single]([Math]::Min($tx - 6, $lx + $lw - 36)), [single]($ly + 10))
                }
            }
        } catch { $heatErr = $_.Exception.Message; $mp.HeatKey = ''; Write-NtLog -Level Error -Message ('Heat map colours: {0}' -f $heatErr) } }
        elseif ($pts.Count -ge 1 -and -not $heatOk) { $heatErr = 'the colour helper could not be loaded (see the Log tab)' }
        $G.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        foreach ($p in $pts) {
            $x = $rx + $p.X * $iw; $y = $ry + $p.Y * $ih
            $c = Get-NtColor 'Ok'
            if ($heatOk) { $c = [NtHeatV2]::ColorFor((& $norm $p.Signal)) }
            $b = New-Object System.Drawing.SolidBrush($c)
            $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::Black, 1.5)
            try {
                $G.FillEllipse($b, [single]($x - 6), [single]($y - 6), 12, 12)
                $G.DrawEllipse($pen, [single]($x - 6), [single]($y - 6), 12, 12)
            } finally { $b.Dispose(); $pen.Dispose() }
            $lab = ('{0} {1:N0}%' -f $p.Location, $p.Signal)
            $G.FillRectangle($labBg, [single]($x + 8), [single]($y - 8), [single]($G.MeasureString($lab, $small).Width + 2), 15)
            $G.DrawString($lab, $small, [System.Drawing.Brushes]::White, [single]($x + 9), [single]($y - 7))
        }
        if ($null -ne $mp.Pending) {
            $x = $rx + $mp.Pending.X * $iw; $y = $ry + $mp.Pending.Y * $ih
            $pen = New-Object System.Drawing.Pen((Get-NtColor 'Pc'), 2)
            try {
                $G.DrawLine($pen, [single]($x - 10), [single]$y, [single]($x + 10), [single]$y)
                $G.DrawLine($pen, [single]$x, [single]($y - 10), [single]$x, [single]($y + 10))
                $G.DrawEllipse($pen, [single]($x - 7), [single]($y - 7), 14, 14)
            } finally { $pen.Dispose() }
        }
        $hint = 'Click on the map where you are, then "Measure here" (or measure first and click afterwards).'
        if ($null -ne $mp.Unplaced) { $hint = ('Click on the map where you measured "{0}" ({1:N0} %) to place it.' -f $mp.Unplaced.Location, $mp.Unplaced.Signal) }
        elseif ($null -ne $mp.Pending) { $hint = 'Spot marked. Now press "Measure here".' }
        elseif ($pts.Count -ge 2 -and $rel) { $hint = ('{0} spots compared: red = your weakest, green = your strongest spot (not how good they are).' -f $pts.Count) }
        elseif ($pts.Count -ge 1) { $hint = ('{0} spot(s). Green = good (80 %+ / about -60 dBm), yellow = OK (~66 %), orange = slow (~50 %), red = weak (40 % or less). Colours between spots are estimated.' -f $pts.Count) }
        if ($heatErr -ne '') { $hint = ('No colours: ' + $heatErr) }
        elseif ([string]$mp.LastError -ne '') { $hint = ('Last spot was not placed - ' + [string]$mp.LastError) }
        $G.DrawString($hint, $small, $sub, 10, 8)
    } finally { $sub.Dispose(); $txt.Dispose(); $font.Dispose(); $small.Dispose(); $labBg.Dispose() }
}

function New-NtWalkMapBitmap {
    $ui = $script:UI['walk']
    $w = [Math]::Max(900, $ui.Map.Width); $h = [Math]::Max(650, $ui.Map.Height)
    $bmp = New-Object System.Drawing.Bitmap($w, $h)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $script:Map.HeatKey = ''
    try { Invoke-NtDrawWalkMap -G $g -W $w -H $h } finally { $g.Dispose(); $script:Map.HeatKey = '' }
    $bmp
}

# ============================================================================ build the tab

function New-NtToolsTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $script:TS = $State
    if ($null -eq $State.Tools) { $State.Tools = @{} }

    $page = New-Object System.Windows.Forms.TabPage
    $page.Text = 'Tools'
    $page.BackColor = Get-NtColor 'Back'

    $list = New-Object System.Windows.Forms.ListBox
    $list.Dock = [System.Windows.Forms.DockStyle]::Left
    $list.Width = 190
    $list.BorderStyle = [System.Windows.Forms.BorderStyle]::None
    $list.BackColor = Get-NtColor 'Node'
    $list.ForeColor = Get-NtColor 'Text'
    $list.Font = New-NtThemeFont 10
    $list.DrawMode = [System.Windows.Forms.DrawMode]::OwnerDrawFixed
    $list.ItemHeight = 28
    for ($r = 0; $r -lt $script:RowTool.Count; $r++) {
        $ti = [int]$script:RowTool[$r]
        if ($ti -lt 0) { [void]$list.Items.Add([string]$script:RowHeader[$r]) } else { [void]$list.Items.Add([string]$script:ToolList[$ti][1]) }
    }
    $list.Add_DrawItem({
        param($sender, $e)
        try {
            if ($e.Index -lt 0) { return }
            if ([int]$script:RowTool[$e.Index] -lt 0) {
                # group header
                $hb = New-Object System.Drawing.SolidBrush((Get-NtColor 'Back'))
                try { $e.Graphics.FillRectangle($hb, $e.Bounds) } finally { $hb.Dispose() }
                $lp = New-Object System.Drawing.Pen((Get-NtColor 'Line'), 1)
                try { $e.Graphics.DrawLine($lp, $e.Bounds.Left, ($e.Bounds.Bottom - 2), $e.Bounds.Right, ($e.Bounds.Bottom - 2)) } finally { $lp.Dispose() }
                if ($null -eq $script:HeaderFont) { $script:HeaderFont = New-NtThemeFont 8 $true }
                $hf = $script:HeaderFont
                [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, (' ' + [string]$sender.Items[$e.Index]), $hf, $e.Bounds, (Get-NtColor 'Sub'),
                    ([System.Windows.Forms.TextFormatFlags]::Bottom -bor [System.Windows.Forms.TextFormatFlags]::Left -bor [System.Windows.Forms.TextFormatFlags]::EndEllipsis))
                return
            }
            $sel = (($e.State -band [System.Windows.Forms.DrawItemState]::Selected) -ne 0)
            $bg = Get-NtColor 'Node'; $fg = Get-NtColor 'Text'
            if ($sel) { $bg = Get-NtColor 'Text'; $fg = Get-NtColor 'Back' }
            $b = New-Object System.Drawing.SolidBrush($bg)
            try { $e.Graphics.FillRectangle($b, $e.Bounds) } finally { $b.Dispose() }
            $txt = ('  ' + [string]$sender.Items[$e.Index])
            [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, $txt, $sender.Font, $e.Bounds, $fg,
                ([System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::Left -bor [System.Windows.Forms.TextFormatFlags]::EndEllipsis))
        } catch { }
    })

    # wide enough for the longest tool name; the bar next to it can be dragged to resize
    $wMax = 150
    foreach ($t in $script:ToolList) {
        $tw = [System.Windows.Forms.TextRenderer]::MeasureText(('  ' + [string]$t[1]), $list.Font).Width + 28
        if ($tw -gt $wMax) { $wMax = $tw }
    }
    foreach ($h in $script:RowHeader.Values) {
        $tw = [System.Windows.Forms.TextRenderer]::MeasureText((' ' + [string]$h), (New-NtThemeFont 8 $true)).Width + 20
        if ($tw -gt $wMax) { $wMax = $tw }
    }
    $list.Width = $wMax

    $split = New-Object System.Windows.Forms.Splitter
    $split.Dock = [System.Windows.Forms.DockStyle]::Left
    $split.Width = 5
    $split.MinSize = 120
    $split.MinExtra = 300
    $split.BackColor = Get-NtColor 'Line'
    $split.Cursor = [System.Windows.Forms.Cursors]::VSplit

    $host2 = New-Object System.Windows.Forms.Panel
    $host2.Dock = [System.Windows.Forms.DockStyle]::Fill
    $host2.BackColor = Get-NtColor 'Back'
    $page.Controls.Add($host2)
    $page.Controls.Add($split)
    $page.Controls.Add($list)

    # ---- Wake-on-LAN
    $u = New-NtToolPanel 'wol' 'Wake-on-LAN' 'Wake a sleeping PC, NAS or console by sending it a "magic packet". Offline devices from earlier scans are listed too.'
    $u.Device = New-NtTCombo -Width 420
    $u.Device.Add_SelectionChangeCommitted({
        param($sender, $e)
        try { if ([string]$sender.SelectedItem -match '(([0-9A-Fa-f]{2}[-:]){5}[0-9A-Fa-f]{2})\s*$') { $script:UI['wol'].Mac.Text = $Matches[1] } } catch { }
    })
    $u.Mac = New-NtTBox '' 160
    $u.Bar.Controls.AddRange(@((New-NtTLabel 'Device'), $u.Device, (New-NtTButton 'Refresh' 'wol' 'refresh'), (New-NtTLabel 'MAC'), $u.Mac, (New-NtTButton 'Wake up' 'wol' 'run'), (New-NtTButton 'Wake + check it came up' 'wol' 'check')))
    $script:UI['wol'] = $u

    # ---- Port scan
    $u = New-NtToolPanel 'ports' 'Port scan' 'Which TCP ports a device has open, with the service banner or TLS certificate behind each. Only scan devices you own or may test.'
    $u.Target = New-NtTCombo -Width 320 -Editable $true
    $u.Ports = New-NtTCombo -Items @('Top 100 common ports', 'All 1-1024', '1-65535') -Width 170 -Editable $true
    $u.Ports.Text = 'Top 100 common ports'
    $u.Timeout = New-NtTCombo -Items @('800 ms timeout', '300 ms timeout (LAN)', '2000 ms timeout (slow / internet)') -Width 200
    $u.Bar.Controls.AddRange(@((New-NtTLabel 'Target'), $u.Target, (New-NtTButton 'Devices' 'ports' 'refresh'), (New-NtTLabel 'Ports'), $u.Ports, $u.Timeout, (New-NtTButton 'Scan' 'ports' 'run'), (New-NtTButton 'Stop' 'ports' 'stop')))
    $script:UI['ports'] = $u

    # ---- DNS lookup
    $u = New-NtToolPanel 'dns' 'DNS lookup' 'Look up any record type through any resolver, or compare what different resolvers answer. An IP address gives a reverse (PTR) lookup.'
    $u.Name = New-NtTBox 'example.com' 240
    $u.Type = New-NtTCombo -Items @('A', 'AAAA', 'CNAME', 'MX', 'TXT', 'NS', 'SOA', 'SRV', 'PTR') -Width 80
    $u.Server = New-NtTCombo -Items @('Windows default resolver') -Width 260
    $u.Bar.Controls.AddRange(@((New-NtTLabel 'Name'), $u.Name, (New-NtTLabel 'Type'), $u.Type, (New-NtTLabel 'Resolver'), $u.Server, (New-NtTButton 'Look up' 'dns' 'run')))
    $script:UI['dns'] = $u

    # ---- IP / domain info
    $u = New-NtToolPanel 'whois' 'IP / domain info' 'Who owns an address or domain: reverse name, network (ASN), registry record, abuse contact, registrar and dates. Uses public RDAP and Team Cymru lookups.'
    $u.Query = New-NtTBox '' 300
    $u.Bar.Controls.AddRange(@((New-NtTLabel 'IP or domain'), $u.Query, (New-NtTButton 'Look up' 'whois' 'run')))
    $script:UI['whois'] = $u

    # ---- Subnet calculator
    $u = New-NtToolPanel 'subnet' 'Subnet calculator' 'Network, broadcast, host range and size for an address and mask (192.168.1.10/24 or 192.168.1.10 255.255.255.0).'
    $u.Input = New-NtTBox '192.168.1.10/24' 260
    $u.Bar.Controls.AddRange(@((New-NtTLabel 'Address / mask'), $u.Input, (New-NtTButton 'Calculate' 'subnet' 'run')))
    $script:UI['subnet'] = $u

    # ---- LAN speed test
    $u = New-NtToolPanel 'perf' 'LAN speed test' 'Real speed between two PCs on your network: run "Start server" on one PC, then "Run test" on the other with the first PC''s IP. Shows whether Wi-Fi/extender or the internet is the bottleneck.' 2
    $u.Port = New-NtTBox '5201' 60
    $u.Bars[0].Controls.AddRange(@((New-NtTLabel 'This PC as server - port'), $u.Port, (New-NtTButton 'Start server' 'perf' 'server'), (New-NtTButton 'Stop server' 'perf' 'serverstop')))
    $u.Server = New-NtTCombo -Width 320 -Editable $true
    $u.Duration = New-NtTCombo -Items @('10 s each way', '5 s each way', '20 s each way') -Width 140
    $u.Bars[1].Controls.AddRange(@((New-NtTLabel 'Test against server'), $u.Server, $u.Duration, (New-NtTButton 'Run test' 'perf' 'run'), (New-NtTButton 'Stop' 'perf' 'stop')))
    $script:UI['perf'] = $u

    # ---- Wi-Fi walk test
    $u = New-NtToolPanel 'walk' 'Wi-Fi walk test + heat map' 'Carry the laptop around: name the spot, press Measure (about 10 s) and repeat in each room. Builds a table of signal, link rate, latency and loss per spot.'
    $u.Location = New-NtTBox '' 220
    # Enter in the spot name = "Measure here" (on the spot marked on the map, if any)
    $u.Location.Add_KeyDown({ param($sender, $e) if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter) { $e.SuppressKeyPress = $true; try { Invoke-NtToolAction -Key 'walk' -Action 'run' } catch { Add-NtToolOutput 'walk' ('ERROR: ' + $_.Exception.Message) } } })
    $u.Relative = New-Object System.Windows.Forms.CheckBox
    $u.Relative.Text = 'Compare my spots (weakest red, strongest green)'
    $u.Relative.AutoSize = $true
    $u.Relative.Margin = New-Object System.Windows.Forms.Padding(10, 6, 0, 0)
    $u.Relative.Add_CheckedChanged({ param($sender, $e) try { $script:Map.Relative = [bool]$sender.Checked; $script:Map.HeatKey = ''; $script:UI['walk'].Map.Invalidate() } catch { } })
    $u.Bar.Controls.AddRange(@((New-NtTLabel 'Spot / room'), $u.Location, (New-NtTButton 'Measure here' 'walk' 'run'), (New-NtTButton 'Open CSV' 'walk' 'opencsv'), (New-NtTButton 'Load floor plan...' 'walk' 'loadmap'), (New-NtTButton 'Clear map spots' 'walk' 'clearmap'), (New-NtTButton 'Save heat map PNG' 'walk' 'savemap'), $u.Relative))
    # floor-plan heat map, right half of the walk-test panel
    $map = New-Object System.Windows.Forms.Panel
    $map.Dock = [System.Windows.Forms.DockStyle]::Right
    $map.Width = 520
    $map.BackColor = Get-NtColor 'Back'
    $map.GetType().GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance,NonPublic').SetValue($map, $true, $null)
    $map.Add_Paint({ param($sender, $e) try { $s = Get-NtUiScale; $e.Graphics.ScaleTransform([single]$s, [single]$s); Invoke-NtDrawWalkMap -G $e.Graphics -W ([int]($sender.ClientSize.Width / $s)) -H ([int]($sender.ClientSize.Height / $s)) } catch { Write-NtLog -Level Error -Message ('Paint (heat map): {0}' -f $_.Exception.Message) } })
    $map.Add_MouseClick({
        param($sender, $e)
        try {
            $r = $script:Map.Rect
            $s = Get-NtUiScale
            $lp = New-Object System.Drawing.Point([int]($e.X / $s), [int]($e.Y / $s))
            if ($null -eq $script:Map.Image -or $r.Width -le 0 -or -not $r.Contains($lp)) { return }
            $px = ($lp.X - $r.X) / [double]$r.Width; $py = ($lp.Y - $r.Y) / [double]$r.Height
            if ($null -ne $script:Map.Unplaced) {
                $u0 = $script:Map.Unplaced
                [void]$script:Map.Points.Add([pscustomobject]@{ X = $px; Y = $py; Signal = [double]$u0.Signal; Location = [string]$u0.Location; RouterMs = [string]$u0.RouterMs; Loss = [string]$u0.Loss })
                $script:Map.Unplaced = $null
                $script:Map.HeatKey = ''
                Save-NtWalkMap
                $sender.Invalidate()
                return
            }
            $script:Map.Pending = [pscustomobject]@{ X = $px; Y = $py }
            $sender.Invalidate()
            $box = $script:UI['walk'].Location
            if (([string]$box.Text).Trim() -eq '') { $box.Text = ('Spot ' + ($script:Map.Points.Count + 1)) }
        } catch { }
    })
    $map.Add_Resize({ param($sender, $e) try { $script:Map.HeatKey = ''; $sender.Invalidate() } catch { } })
    $u.Panel.Controls.Add($map)
    $map.BringToFront()
    $u.Out.BringToFront()
    $u.Panel.Add_Resize({ try { Update-NtWalkLayout } catch { } })
    $u.Map = $map
    $script:UI['walk'] = $u
    try { Import-NtWalkMap } catch { }

    # ---- Packet capture
    $u = New-NtToolPanel 'capture' 'Packet capture' 'Record network traffic with Windows'' built-in pktmon and save it as .pcapng for Wireshark - then see a summary right here: protocols, top talkers, ports, DNS names, HTTPS sites (SNI), unencrypted HTTP. Needs administrator rights. Captures may contain private data.' 2
    $u.Duration = New-NtTCombo -Items @('30 s', '10 s', '60 s', '120 s', '300 s') -Width 80
    $u.IP = New-NtTCombo -Width 260 -Editable $true
    $u.Port = New-NtTBox '' 70
    $u.Bars[0].Controls.AddRange(@((New-NtTLabel 'Duration'), $u.Duration, (New-NtTLabel 'Only IP (optional)'), $u.IP, (New-NtTLabel 'Only port'), $u.Port, (New-NtTButton 'Start capture' 'capture' 'run'), (New-NtTButton 'Stop' 'capture' 'stop')))
    $u.AdminLabel = New-NtTLabel ''
    $u.AutoSum = New-Object System.Windows.Forms.CheckBox
    $u.AutoSum.Text = 'Show a summary after capture'
    $u.AutoSum.AutoSize = $true
    $u.AutoSum.Checked = $true
    $u.AutoSum.Margin = New-Object System.Windows.Forms.Padding(10, 8, 0, 0)
    $u.Bars[1].Controls.AddRange(@($u.AdminLabel, (New-NtTButton 'Restart as administrator' 'capture' 'admin'), (New-NtTButton 'Open captures folder' 'capture' 'folder'), (New-NtTButton 'Summary of last capture' 'capture' 'sumlast'), (New-NtTButton 'Summarize a file...' 'capture' 'sumfile'), $u.AutoSum))
    $script:UI['capture'] = $u

    # ---- Connections of this PC
    $u = New-NtToolPanel 'conns' 'Connections (this PC)' 'Which programs on this PC are talking to which servers right now, with the server''s name, network owner (ASN) and country. Data rates per program are not available without admin tracing.'
    $u.Mode = New-NtTCombo -Items @('Active connections', 'Include closing / waiting') -Width 200
    $u.Filter = New-NtTBox '' 180
    $u.Bar.Controls.AddRange(@($u.Mode, (New-NtTLabel 'Filter (program or IP)'), $u.Filter, (New-NtTButton 'Refresh' 'conns' 'run')))
    $script:UI['conns'] = $u

    # ---- Listening ports of this PC
    $u = New-NtToolPanel 'listen' 'Open ports (this PC)' 'What this PC offers to the network: every listening port with its program, whether other devices can reach it, and what the firewall says. Sensitive services open to the LAN are flagged.'
    $u.Bar.Controls.AddRange(@((New-NtTButton 'Check this PC' 'listen' 'run')))
    $script:UI['listen'] = $u

    # ---- NAT type
    $u = New-NtToolPanel 'nat' 'NAT type (gaming)' 'What consoles and games see: NAT mapping behaviour (via public STUN servers), UPnP on the router, double NAT and carrier-grade NAT, translated into the likely Xbox NAT type (Open / Moderate / Strict) with fixes.'
    $u.Bar.Controls.AddRange(@((New-NtTButton 'Check NAT type' 'nat' 'run')))
    $script:UI['nat'] = $u

    # ---- Game server ping
    $u = New-NtToolPanel 'gameping' 'Game server ping' 'Round-trip time and jitter to Xbox network, PlayStation Network, Steam, Epic, Battle.net, Riot, EA and the cloud regions where many game servers run.'
    $u.Rounds = New-NtTCombo -Items @('8 rounds', '4 rounds (quick)', '20 rounds (steadier)') -Width 170
    $u.Extra = New-NtTBox '' 260
    $u.Bar.Controls.AddRange(@($u.Rounds, (New-NtTLabel 'Extra servers (host:port)'), $u.Extra, (New-NtTButton 'Measure' 'gameping' 'run'), (New-NtTButton 'Stop' 'gameping' 'stop')))
    $script:UI['gameping'] = $u

    # ---- IP planner
    $u = New-NtToolPanel 'ipplan' 'IP planner' 'Map of your /24 network: which addresses are used, free, inside or outside the DHCP pool, and which devices should get a DHCP reservation (fixed address). Set the real DHCP range under Settings for exact results.'
    $u.Bar.Controls.AddRange(@((New-NtTButton 'Show plan' 'ipplan' 'run')))
    $script:UI['ipplan'] = $u

    # ---- Router info
    $u = New-NtToolPanel 'router' 'Router info' 'What your router tells about itself over UPnP: model, firmware, uptime, WAN link and traffic, NAT, port forwards, and where its admin page is.'
    $u.Bar.Controls.AddRange(@((New-NtTButton 'Read router info' 'router' 'run'), (New-NtTButton 'Open admin page' 'router' 'open'), (New-NtTButton 'Edit bookmark...' 'router' 'bookmark')))
    $script:UI['router'] = $u

    # ---- VPN leak test
    $u = New-NtToolPanel 'vpn' 'VPN leak test' 'With your VPN connected: checks that web traffic, IPv6 and DNS lookups really leave through the VPN and not through your own ISP (identified via the router).'
    $u.Bar.Controls.AddRange(@((New-NtTButton 'Run test' 'vpn' 'run')))
    $script:UI['vpn'] = $u

    # ---- Diagnostics bundle
    $u = New-NtToolPanel 'diag' 'Diagnostics bundle' 'One zip with everything IT support or your ISP asks for: ipconfig /all, routes, DNS lookups, ping and traceroute results, Wi-Fi details, proxy, adapters, recent outages, speed tests and alerts, plus a summary. Takes about a minute.'
    $u.Bar.Controls.AddRange(@((New-NtTButton 'Make bundle...' 'diag' 'run'), (New-NtTButton 'Show in folder' 'diag' 'show')))
    $script:UI['diag'] = $u

    # ---- ISP report
    $u = New-NtToolPanel 'isp' 'ISP report' 'A printable page for complaints to the internet provider: availability per day, every internet outage while the router was fine (home-network problems left out), and every speed test compared with your plan.'
    $u.Days = New-NtTCombo -Items @('30 days', '7 days', '14 days', '60 days') -Width 100
    $u.Bar.Controls.AddRange(@((New-NtTLabel 'Period'), $u.Days, (New-NtTButton 'Make report' 'isp' 'run')))
    $script:UI['isp'] = $u

    # ---- Programs using the network
    $u = New-NtToolPanel 'apps' 'Programs using the network' 'Live list of the programs on this PC with internet / LAN connections, how many hosts they talk to and in which countries; download / upload per program when the tool runs as administrator.'
    $u.Bar.Controls.AddRange(@((New-NtTButton 'Start' 'apps' 'run'), (New-NtTButton 'Stop' 'apps' 'stop')))
    $script:UI['apps'] = $u

    # ---- Networks seen
    $u = New-NtToolPanel 'networks' 'Networks seen' 'Every Wi-Fi and wired network this PC has been on (Data\Networks), side by side: last seen, devices, speed, outages and days of history.'
    $u.Bar.Controls.AddRange(@((New-NtTButton 'Refresh' 'networks' 'run'), (New-NtTButton 'Open folder' 'networks' 'open')))
    $script:UI['networks'] = $u

    # ---- What the internet sees
    $u = New-NtToolPanel 'exposure' 'What the internet sees' 'Looks up your public IP in Shodan InternetDB: open ports that internet-wide scanners have found on it, the software they saw and known vulnerabilities. No scan is sent from here.'
    $u.Bar.Controls.AddRange(@((New-NtTButton 'Check my public IP' 'exposure' 'run')))
    $script:UI['exposure'] = $u

    # ---- Shared folders
    $u = New-NtToolPanel 'shares' 'Shared folders (LAN)' 'Finds devices that share folders over SMB (NAS, PCs, routers with USB disks) and whether this PC can open them - shares anyone on the network can read are worth a password. Nothing is written.'
    $u.Bar.Controls.AddRange(@((New-NtTButton 'Scan' 'shares' 'run'), (New-NtTButton 'Stop' 'shares' 'stop')))
    $script:UI['shares'] = $u

    # ---- DNS filtering test
    $u = New-NtToolPanel 'dnsfilter' 'DNS filtering test' 'Checks whether your DNS (router, Pi-hole, AdGuard, Quad9, ...) blocks ads, trackers and known malware / phishing test domains, compared with an unfiltered resolver.'
    $u.Bar.Controls.AddRange(@((New-NtTButton 'Run test' 'dnsfilter' 'run')))
    $script:UI['dnsfilter'] = $u

    # ---- SNMP
    $u = New-NtToolPanel 'snmp' 'SNMP (printers, NAS, switches)' 'Reads what a device reports over SNMP v2c (read-only): model, uptime, interfaces with traffic and errors, disk use, toner / ink levels. "Find SNMP devices" asks every device with the community name you entered.'
    $u.Target = New-NtTCombo -Width 320 -Editable $true
    $u.Community = New-NtTBox 'public' 110
    $u.Bar.Controls.AddRange(@((New-NtTLabel 'Device'), $u.Target, (New-NtTButton 'Devices' 'snmp' 'refresh'), (New-NtTLabel 'Community'), $u.Community, (New-NtTButton 'Read device' 'snmp' 'run'), (New-NtTButton 'Find SNMP devices' 'snmp' 'scan'), (New-NtTButton 'Stop' 'snmp' 'stop')))
    $script:UI['snmp'] = $u

    # ---- Wi-Fi QR code
    $u = New-NtToolPanel 'wifiqr' 'Wi-Fi QR code' 'Makes a QR code guests can scan with the phone camera to join a Wi-Fi. Pick a saved network; the password can be read from Windows (needs administrator) or typed in.' 2
    $u.Profile = New-NtTCombo -Width 240 -Editable $true
    $u.Password = New-NtTBox '' 200
    $u.Password.UseSystemPasswordChar = $true
    $u.Security = New-NtTCombo -Items @('WPA / WPA2 / WPA3', 'WEP', 'Open (no password)') -Width 150
    $u.Hidden = New-Object System.Windows.Forms.CheckBox
    $u.Hidden.Text = 'Hidden network'
    $u.Hidden.AutoSize = $true
    $u.Hidden.Margin = New-Object System.Windows.Forms.Padding(10, 8, 0, 0)
    $u.Bars[0].Controls.AddRange(@((New-NtTLabel 'Wi-Fi'), $u.Profile, (New-NtTButton 'Saved networks' 'wifiqr' 'refresh'), (New-NtTLabel 'Password'), $u.Password, (New-NtTButton 'Show' 'wifiqr' 'show'), (New-NtTButton 'Get saved password' 'wifiqr' 'getkey')))
    $u.Bars[1].Controls.AddRange(@($u.Security, $u.Hidden, (New-NtTButton 'Make QR code' 'wifiqr' 'run'), (New-NtTButton 'Save PNG...' 'wifiqr' 'save')))
    $u.Pic = New-Object System.Windows.Forms.PictureBox
    $u.Pic.Dock = [System.Windows.Forms.DockStyle]::Right
    $u.Pic.Width = 420
    $u.Pic.BackColor = [System.Drawing.Color]::White
    $u.Pic.SizeMode = [System.Windows.Forms.PictureBoxSizeMode]::CenterImage
    $u.Panel.Controls.Add($u.Pic)
    $u.Pic.BringToFront()
    $u.Out.BringToFront()
    $script:UI['wifiqr'] = $u

    # ---- DNS benchmark
    $u = New-NtToolPanel 'dnsbench' 'DNS benchmark' 'Which DNS service answers fastest from your connection? Your own DNS (router / ISP) against Cloudflare, Google, Quad9, OpenDNS and AdGuard: cached answers for popular names and uncached lookups. Takes about half a minute.'
    $u.Bar.Controls.AddRange(@((New-NtTButton 'Run benchmark' 'dnsbench' 'run'), (New-NtTButton 'Stop' 'dnsbench' 'stop')))
    $script:UI['dnsbench'] = $u

    # ---- service board
    $u = New-NtToolPanel 'svcboard' 'Service board (is it me or them?)' 'Checks popular services (Google, Microsoft 365, Teams, Netflix, Steam, PlayStation, Xbox, Discord, BankID, Vipps, NRK, Altinn ...): name lookup, connection and an HTTPS answer. If only one service fails it is them; if everything fails it is your connection. Add your own as name=host.'
    $u.Extra = New-NtTBox '' 380
    $u.Bar.Controls.AddRange(@((New-NtTButton 'Check now' 'svcboard' 'run'), (New-NtTButton 'Stop' 'svcboard' 'stop'), (New-NtTLabel 'Also check'), $u.Extra))
    $script:UI['svcboard'] = $u

    # ---- Wi-Fi roaming test
    $u = New-NtToolPanel 'roam' 'Wi-Fi roaming test' 'Walk through the house with the laptop while this runs: it shows which access point / band / channel you are on, the signal, and for every switch of access point (handover) how long the connection stalled. Type where you are and press "Mark spot" as you go. Saved as roaming-*.csv.'
    $u.Spot = New-NtTBox '' 180
    $u.Bar.Controls.AddRange(@((New-NtTButton 'Start' 'roam' 'run'), (New-NtTButton 'Stop' 'roam' 'stop'), (New-NtTLabel 'Where am I'), $u.Spot, (New-NtTButton 'Mark spot' 'roam' 'spot')))
    $u.Spot.Add_KeyDown({ param($sender, $e) if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter) { $e.SuppressKeyPress = $true; try { Invoke-NtToolAction -Key 'roam' -Action 'spot' } catch { } } })
    $script:UI['roam'] = $u

    # ---- VLAN / segmentation check
    $u = New-NtToolPanel 'segment' 'VLAN / segmentation check' 'Is your guest / IoT network really separated? Connect this PC to one network and test whether the devices of another saved network (its router and known devices) or typed addresses can be reached. Ping and plain TCP connects only.'
    $u.Net = New-NtTCombo -Width 260
    $u.Extra = New-NtTBox '' 220
    $u.Bar.Controls.AddRange(@((New-NtTLabel 'Saved network'), $u.Net, (New-NtTButton 'Refresh' 'segment' 'refresh'), (New-NtTLabel 'and / or IPs'), $u.Extra, (New-NtTButton 'Test' 'segment' 'run'), (New-NtTButton 'Stop' 'segment' 'stop')))
    $script:UI['segment'] = $u

    # ---- Switch port map
    $u = New-NtToolPanel 'swports' 'Switch port map (SNMP)' 'For managed switches with SNMP: every port with state, speed, description and errors, and which devices are plugged into it (from the switch''s MAC table, matched with known devices) plus LLDP neighbours (other switches, access points).'
    $u.Target = New-NtTCombo -Width 300 -Editable $true
    $u.Community = New-NtTBox 'public' 100
    $u.Bar.Controls.AddRange(@((New-NtTLabel 'Switch'), $u.Target, (New-NtTButton 'Devices' 'swports' 'refresh'), (New-NtTLabel 'Community'), $u.Community, (New-NtTButton 'Map ports' 'swports' 'run'), (New-NtTButton 'Stop' 'swports' 'stop')))
    $script:UI['swports'] = $u

    # ---- PoE
    $u = New-NtToolPanel 'poe' 'PoE power (SNMP)' 'Power over Ethernet on a managed switch: power budget and use, and per port whether it powers a device (camera, access point, phone), its class and watts. "Watch this switch" alerts when a port stops delivering power.'
    $u.Target = New-NtTCombo -Width 300 -Editable $true
    $u.Community = New-NtTBox 'public' 100
    $u.Bar.Controls.AddRange(@((New-NtTLabel 'Switch'), $u.Target, (New-NtTButton 'Devices' 'poe' 'refresh'), (New-NtTLabel 'Community'), $u.Community, (New-NtTButton 'Read PoE' 'poe' 'run'), (New-NtTButton 'Watch this switch' 'poe' 'watch')))
    $script:UI['poe'] = $u

    # ---- MTU
    $u = New-NtToolPanel 'mtu' 'MTU / fragmentation finder' 'Finds the biggest packet that reaches the router and the internet in one piece (don''t-fragment pings). A too-small or broken path MTU makes VPNs, games, VoIP or some web pages stall; the tool says what to set.'
    $u.Target = New-NtTBox '' 200
    $u.Bar.Controls.AddRange(@((New-NtTButton 'Find MTU' 'mtu' 'run'), (New-NtTButton 'Stop' 'mtu' 'stop'), (New-NtTLabel 'Also test (optional)'), $u.Target))
    $script:UI['mtu'] = $u

    # ---- Uptime leaderboard
    $u = New-NtToolPanel 'uptime' 'Device uptime leaderboard' 'How much each device was online this week or month (from the device timeline), how often it dropped off and its longest absence - spots the flaky camera, smart plug or access point.'
    $u.Days = New-NtTCombo -Items @('7 days', '30 days', '1 day') -Width 90
    $u.Sort = New-NtTCombo -Items @('Least online first', 'Most drops first', 'Most online first') -Width 170
    $u.Days.Add_SelectedIndexChanged({ try { Invoke-NtToolAction -Key 'uptime' -Action 'run' } catch { } })
    $u.Sort.Add_SelectedIndexChanged({ try { Invoke-NtToolAction -Key 'uptime' -Action 'run' } catch { } })
    $u.Bar.Controls.AddRange(@((New-NtTLabel 'Period'), $u.Days, (New-NtTLabel 'Sort'), $u.Sort, (New-NtTButton 'Refresh' 'uptime' 'run')))
    $script:UI['uptime'] = $u

    # ---- IPv6
    $u = New-NtToolPanel 'ipv6' 'IPv6 overview' 'Whether IPv6 works end to end: this PC''s IPv6 addresses (global, privacy, local), the prefix from your ISP, the router''s IPv6 route and DNS, which LAN devices use IPv6, and common setup problems.'
    $u.Bar.Controls.AddRange(@((New-NtTButton 'Check IPv6' 'ipv6' 'run')))
    $script:UI['ipv6'] = $u

    # ---- Wi-Fi drops and roaming
    $u = New-NtToolPanel 'wifilog' 'Wi-Fi drops and roaming' 'Every Wi-Fi connect, disconnect and failed connect from Windows'' own log, with the reason Windows gives, per day and per hour, and which access points the PC used. Good for "my Wi-Fi drops every evening".'
    $u.Days = New-NtTCombo -Items @('7 days', '1 day', '30 days') -Width 90
    $u.Bar.Controls.AddRange(@((New-NtTLabel 'Period'), $u.Days, (New-NtTButton 'Show log' 'wifilog' 'run')))
    $script:UI['wifilog'] = $u

    # ---- Latency spikes
    $u = New-NtToolPanel 'spikes' 'Latency spike hunter' 'Runs all the time: catches short lag spikes on the internet ping and notes what else happened at that moment (Wi-Fi / router, own downloads, roaming, a new device, a speed test) - or that it was the internet side.'
    $u.Bar.Controls.AddRange(@((New-NtTButton 'Refresh' 'spikes' 'run')))
    $script:UI['spikes'] = $u

    # ---- Hotspot check
    $u = New-NtToolPanel 'hotspot' 'Hotspot / captive portal check' 'For hotels, trains, cafes and guest Wi-Fi: finds the login page and opens it, then checks DNS, which outgoing ports and UDP are blocked (will my VPN work?) and whether other guests can see this PC.'
    $u.Bar.Controls.AddRange(@((New-NtTButton 'Check this network' 'hotspot' 'run')))
    $script:UI['hotspot'] = $u

    # ---- Device security review
    $u = New-NtToolPanel 'devreview' 'Device security review' 'Looks at every device''s web page header / title, UPnP and SNMP description: flags makers known for factory logins, old firmware and software (old Linux kernels, web servers, UPnP stacks), Telnet and HTTP-only admin pages. Never logs in.'
    $u.Community = New-NtTBox 'public' 100
    $u.Bar.Controls.AddRange(@((New-NtTButton 'Review devices' 'devreview' 'run'), (New-NtTButton 'Stop' 'devreview' 'stop'), (New-NtTLabel 'SNMP community'), $u.Community))
    $script:UI['devreview'] = $u

    # ---- Router logs
    $u = New-NtToolPanel 'syslog' 'Router logs (syslog)' 'Shows the log lines your router / access points send to this PC. Turn it on in Settings -> ROUTER LOGS, then in the router''s admin page set "remote log / syslog server" to this PC''s IP. Errors become alerts and show in the Events tab.'
    $u.Filter = New-NtTBox '' 220
    $u.Filter.Add_TextChanged({ try { $script:SyslogShownVer = -1; Update-NtSyslogPanel -Force $true } catch { } })
    $u.Bar.Controls.AddRange(@((New-NtTLabel 'Filter'), $u.Filter, (New-NtTButton 'Refresh' 'syslog' 'run'), (New-NtTButton 'Open log file' 'syslog' 'open')))
    $script:UI['syslog'] = $u

    # ---- Scheduled tasks
    $u = New-NtToolPanel 'schedule' 'Scheduled tasks' 'Runs tools on their own at set times while the tool is running (e.g. DNS filter test every Sunday, SNMP toner check on Mondays). Results go to the tool''s output, to scheduled.log of this network and to the Events tab.' 2
    $u.Tool = New-NtTCombo -Items @($script:SchedTools | ForEach-Object { [string]$_[1] }) -Width 230
    $u.Target = New-NtTBox '' 200
    $u.Days = New-NtTCombo -Items @('Every day', 'Weekdays', 'Weekends', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday') -Width 110
    $u.Time = New-NtTBox '07:30' 60
    $u.Pick = New-NtTCombo -Width 420
    $u.Bars[0].Controls.AddRange(@($u.Tool, (New-NtTLabel 'Target'), $u.Target, $u.Days, (New-NtTLabel 'at'), $u.Time, (New-NtTButton 'Add' 'schedule' 'add')))
    $u.Bars[1].Controls.AddRange(@((New-NtTLabel 'Task'), $u.Pick, (New-NtTButton 'Run now' 'schedule' 'now'), (New-NtTButton 'Remove' 'schedule' 'remove'), (New-NtTButton 'Open results log' 'schedule' 'log')))
    $script:UI['schedule'] = $u

    # ---- Quick commands
    $u = New-NtToolPanel 'cmds' 'Quick commands' 'Everyday Windows network and IT commands (ipconfig, nslookup, ping, tracert, netstat, netsh, gpresult, dsregcmd ...) with the output here. Pick a command, fill in Target if it asks for one, press Run or Enter.' 3
    $u.Cmd = New-NtTCombo -Items @($script:QuickCmds | ForEach-Object { [string]$_.N }) -Width 470
    $u.Cmd.MaxDropDownItems = 25
    $u.Target = New-NtTBox '' 230
    $u.ExtraLabel = New-NtTLabel 'Extra'
    $u.Extra = New-NtTBox '' 110
    $u.Bars[0].Controls.AddRange(@($u.Cmd, (New-NtTLabel 'Target'), $u.Target, $u.ExtraLabel, $u.Extra, (New-NtTButton 'Run' 'cmds' 'run'), (New-NtTButton 'Stop' 'cmds' 'stop')))
    $u.Hint = New-NtTLabel ''
    $u.Bars[1].Controls.Add($u.Hint)
    $u.Bars[2].WrapContents = $true
    $u.Bars[2].Height = 66
    $u.Bars[2].Controls.Add((New-NtTLabel 'Open'))
    foreach ($a in $script:QuickApps) { $u.Bars[2].Controls.Add((New-NtTButton ([string]$a[0]) 'cmds' ('open:' + [string]$a[1]))) }
    $u.Cmd.Add_SelectedIndexChanged({ try { Update-NtQuickHint $script:UI['cmds'] } catch { } })
    $enter = {
        param($sender, $e)
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter) {
            $e.SuppressKeyPress = $true
            try { Invoke-NtToolAction -Key 'cmds' -Action 'run' } catch { Add-NtToolOutput 'cmds' ('ERROR: ' + $_.Exception.Message) }
        }
    }
    $u.Target.Add_KeyDown($enter)
    $u.Extra.Add_KeyDown($enter)
    $script:UI['cmds'] = $u
    Update-NtQuickHint $u

    # ---- Bluetooth scan
    $u = New-NtToolPanel 'bt' 'Bluetooth scan' 'Listens for Bluetooth devices around this PC and flags suspicious ones: pop-up spam attacks (Flipper Zero and similar), hacking gadgets, trackers that follow you (AirTag, Tile, SmartTag) and look-alikes of devices paired with this PC. Read-only: it never connects or pairs.'
    $u.Duration = New-NtTCombo -Items @('15 s', '30 s', '60 s') -Width 80
    $u.Mode = New-NtTCombo -Items @('LE + classic Bluetooth', 'LE only (quicker)') -Width 190
    $u.Bar.Controls.AddRange(@((New-NtTLabel 'Listen for'), $u.Duration, $u.Mode, (New-NtTButton 'Scan' 'bt' 'run'), (New-NtTButton 'Stop' 'bt' 'stop')))
    $script:UI['bt'] = $u

    # ---- Fix-it
    $u = New-NtToolPanel 'fixit' 'Fix-it' 'Standard Windows network repairs, from harmless to drastic. Start with "Quick diagnosis". Actions that drop the connection ask first; some need administrator rights.' 2
    $u.Bars[0].Controls.AddRange(@((New-NtTButton 'Quick diagnosis' 'fixit' 'diag'), (New-NtTButton 'Flush DNS cache' 'fixit' 'flushdns'), (New-NtTButton 'Renew IP address' 'fixit' 'renew'), (New-NtTButton 'Release + renew' 'fixit' 'release')))
    $u.Adapter = New-NtTCombo -Width 220
    $u.AdminLabel = New-NtTLabel ''
    $u.Bars[1].Controls.AddRange(@((New-NtTLabel 'Adapter'), $u.Adapter, (New-NtTButton 'Restart adapter' 'fixit' 'adapter'), (New-NtTButton 'Reset Winsock + TCP/IP' 'fixit' 'winsock'), (New-NtTButton 'Restart as administrator' 'fixit' 'admin'), $u.AdminLabel))
    $script:UI['fixit'] = $u

    foreach ($t in $script:ToolList) {
        $p = $script:UI[[string]$t[0]].Panel
        $p.Visible = $false
        $host2.Controls.Add($p)
    }
    $list.Add_SelectedIndexChanged({
        param($sender, $e)
        try {
            $r = [int]$sender.SelectedIndex
            if ($r -lt 0) { return }
            $ti = [int]$script:RowTool[$r]
            if ($ti -lt 0) {
                # a group header cannot be chosen: move on to the tool in the direction you went
                $dir = $(if ($r -lt $script:LastRow) { -1 } else { 1 })
                $n = $r + $dir
                if ($n -lt 0 -or $n -ge $script:RowTool.Count) { $n = $r - $dir }
                if ($n -ge 0 -and $n -lt $script:RowTool.Count -and [int]$script:RowTool[$n] -lt 0) { $n = $n + $dir }
                if ($n -ge 0 -and $n -lt $script:RowTool.Count) { $sender.SelectedIndex = $n }
                return
            }
            $script:LastRow = $r
            Show-NtToolPanel -Index $ti
        } catch { }
    })
    $State.Tools.List = $list
    $State.Tools.Split = $split
    $State.Tools.Page = $page
    $list.SelectedIndex = [int]$script:ToolRow[0]
    $page
}

function Show-NtToolPanel {
    param([int]$Index)
    if ($Index -lt 0) { return }
    $key = [string]$script:ToolList[$Index][0]
    if ($key -eq 'cmds' -and $null -ne $script:CmdsTab) {
        # Quick commands has its own tab: go there and keep the Tools tab on the tool it showed
        try { if ($null -ne $script:TS.Hooks.ShowCmdsTab) { & $script:TS.Hooks.ShowCmdsTab } } catch { }
        if ($script:LastToolIdx -ge 0 -and $script:LastToolIdx -ne $Index) { $script:TS.Tools.List.SelectedIndex = [int]$script:ToolRow[$script:LastToolIdx] }
        return
    }
    $script:LastToolIdx = $Index
    foreach ($t in $script:ToolList) {
        if ([string]$t[0] -eq 'cmds' -and $null -ne $script:CmdsTab) { continue }
        $script:UI[[string]$t[0]].Panel.Visible = ([string]$t[0] -eq $key)
    }
    $ui = $script:UI[$key]
    $st = $script:TS
    # fill drop-downs with what the tool knows right now
    switch ($key) {
        'wol'   { if ($ui.Device.Items.Count -eq 0) { Set-NtComboItems $ui.Device (Get-NtToolDevices -IncludeOffline $true) } }
        'ports' { if ($ui.Target.Items.Count -eq 0) { Set-NtComboItems $ui.Target (Get-NtToolDevices) } }
        'dns'   { Set-NtComboItems $ui.Server (Get-NtDnsChoices) }
        'perf'  { if ($ui.Server.Items.Count -eq 0) { Set-NtComboItems $ui.Server (Get-NtToolDevices) } }
        'fixit' {
            $names = New-Object System.Collections.ArrayList
            try {
                foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
                    $t = [string]$nic.NetworkInterfaceType
                    if ($t -ne 'Wireless80211' -and $t -notmatch 'Ethernet') { continue }
                    if ([string]$nic.Description -match '(?i)virtual|hyper-v|vmware|virtualbox|bluetooth|tap-|wi-fi direct|loopback') { continue }
                    [void]$names.Add([string]$nic.Name)
                }
            } catch { }
            if ($ui.Adapter.Items.Count -ne $names.Count) { Set-NtComboItems $ui.Adapter ([string[]]$names.ToArray()) }
            if (Test-NtIsAdmin) { $ui.AdminLabel.Text = 'admin: yes' } else { $ui.AdminLabel.Text = 'admin: NO (some fixes need it)' }
        }
        'conns'  { if ($ui.Out.Text -eq '' -and -not (Test-NtToolJob 'conns')) { Invoke-NtToolAction -Key 'conns' -Action 'run' } }
        'spikes' { try { Invoke-NtToolAction -Key 'spikes' -Action 'run' } catch { } }
        'uptime' { try { Invoke-NtToolAction -Key 'uptime' -Action 'run' } catch { } }
        'svcboard' { if ([string]$ui.Extra.Text -eq '' -and [string]$script:TS.Settings['ServiceBoardExtra'] -ne '') { $ui.Extra.Text = [string]$script:TS.Settings['ServiceBoardExtra'] } }
        'segment' { if ($ui.Net.Items.Count -eq 0) { try { Invoke-NtToolAction -Key 'segment' -Action 'refresh' } catch { } } }
        'swports' { if ($ui.Target.Items.Count -eq 0) { Set-NtComboItems $ui.Target (Get-NtToolDevices) } }
        'poe' { if ($ui.Target.Items.Count -eq 0) { Set-NtComboItems $ui.Target (Get-NtToolDevices); if ([string]$script:TS.Settings['PoeHost'] -ne '') { $ui.Target.Text = [string]$script:TS.Settings['PoeHost'] } } }
        'syslog' { $script:SyslogShownVer = -1; try { Update-NtSyslogPanel -Force $true } catch { } }
        'schedule' { try { Show-NtSchedules } catch { } }
        'wifiqr' { if ($ui.Profile.Items.Count -eq 0) { try { Invoke-NtToolAction -Key 'wifiqr' -Action 'refresh' } catch { } } }
        'snmp' { if ($ui.Target.Items.Count -eq 0) { Set-NtComboItems $ui.Target (Get-NtToolDevices) } }
        'networks' { try { Invoke-NtToolAction -Key 'networks' -Action 'run' } catch { } }
        'capture' {
            if ($ui.IP.Items.Count -eq 0) { Set-NtComboItems $ui.IP (Get-NtToolDevices) }
            if (Test-NtIsAdmin) { $ui.AdminLabel.Text = 'Running as administrator: yes' } else { $ui.AdminLabel.Text = 'Running as administrator: NO - capture needs it' }
        }
        'subnet' {
            if ($ui.Out.Text -eq '') {
                $n = @($st.IntelNets | Select-Object -First 1)
                if ($n.Count -gt 0) { $ui.Input.Text = ('{0}/{1}' -f $n[0].IP, $n[0].Prefix) }
            }
        }
    }
}

# ============================================================================ public

# Main timer: move streamed lines into the output boxes, finish jobs, enable/disable buttons.
function Update-NtToolsTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    try { Update-NtSyslogPanel } catch { }
    foreach ($k in @($script:Jobs.Keys)) {
        $j = $script:Jobs[$k]
        # live tables (Programs using the network) replace the whole output
        if ($j.Sync.ContainsKey('Table') -and [string]$j.Sync.Table -ne [string]$j.Table) {
            $j.Table = [string]$j.Sync.Table
            if ($script:UI.ContainsKey($j.Tool)) { Set-NtTextKeepScroll $script:UI[$j.Tool].Out $j.Table }
        }
        $lines = $j.Sync.Lines
        while ([int]$j.Shown -lt $lines.Count) {
            Add-NtToolOutput $j.Tool ([string]$lines[[int]$j.Shown])
            $j.Shown = [int]$j.Shown + 1
        }
        if (Test-NtWorkerDone $j.Worker) {
            $res = $null
            try { $res = Complete-NtWorker $j.Worker } catch { }
            while ([int]$j.Shown -lt $lines.Count) {
                Add-NtToolOutput $j.Tool ([string]$lines[[int]$j.Shown])
                $j.Shown = [int]$j.Shown + 1
            }
            if ($k -eq 'walk') { try { Add-NtWalkRow $res } catch { Add-NtToolOutput 'walk' ('ERROR: ' + $_.Exception.Message) } }
            try { $j.Runspace.Dispose() } catch { }
            if ($k -eq 'router' -and [string]$j.Sync.AdminUrl -ne '' -and (Test-NtWebUrl ([string]$j.Sync.AdminUrl) -LanOnly)) { $script:RouterAdmin = [string]$j.Sync.AdminUrl; try { Set-NtRouterBookmark -State $script:TS -Url ([string]$j.Sync.AdminUrl) } catch { } }
            if ($k -eq 'capture' -and [string]$j.Sync.Result -match '\.pcap' -and [bool]$script:UI['capture'].AutoSum.Checked) {
                try {
                    Add-NtToolOutput 'capture' ''
                    Start-NtToolJob 'pcapview' 'capture' 'Invoke-NtToolPcapView' @{ Path = [string]$j.Sync.Result }
                } catch { }
            }
            if ($k -eq 'hotspot' -and [string]$j.Sync.Result -match '^https?://') { try { [void](Open-NtWebUrl ([string]$j.Sync.Result)) } catch { } }
            if ($script:SchedRunning.ContainsKey($k)) { try { Complete-NtScheduled $k $j } catch { } }
            $script:Jobs.Remove($k)
        }
    }
}

# The data folder changed to another network: show that network's floor plan and heat map.
function Update-NtToolsNetwork {
    [CmdletBinding()]
    param()
    if ($null -ne $script:Map.Image) { try { $script:Map.Image.Dispose() } catch { } }
    $script:Map.Image = $null
    $script:Map.ImagePath = ''
    $script:Map.Points.Clear()
    $script:Map.Pending = $null
    $script:Map.Unplaced = $null
    if ($null -ne $script:Map.Heat) { try { $script:Map.Heat.Dispose() } catch { } }
    $script:Map.Heat = $null
    $script:Map.HeatKey = ''
    try { Import-NtWalkMap } catch { }
    try { if ($null -ne $script:UI['walk'] -and $null -ne $script:UI['walk'].Map) { $script:UI['walk'].Map.Invalidate() } } catch { }
}

# Opens the Tools tab on one tool with a value filled in (used by the LAN details right-click menu).
function Show-NtTool {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [string]$Key, [string]$Value = '')
    $idx = -1
    for ($i = 0; $i -lt $script:ToolList.Count; $i++) { if ([string]$script:ToolList[$i][0] -eq $Key) { $idx = $i } }
    if ($idx -lt 0) { return }
    $State.Tools.List.SelectedIndex = [int]$script:ToolRow[$idx]
    Show-NtToolPanel -Index $idx
    $ui = $script:UI[$Key]
    switch ($Key) {
        'wol'     { $ui.Mac.Text = $Value }
        'ports'   { $ui.Target.Text = $Value }
        'dns'     { $ui.Name.Text = $Value }
        'whois'   { $ui.Query.Text = $Value }
        'perf'    { $ui.Server.Text = $Value }
        'capture' { $ui.IP.Text = $Value }
        'subnet'  { $ui.Input.Text = $Value }
        'cmds'    { $ui.Target.Text = $Value }
        'snmp'    { $ui.Target.Text = $Value }
    }
}

function Invoke-NtTool {
    [CmdletBinding()]
    param([string]$Key)
    Invoke-NtToolAction -Key $Key -Action 'run'
}

# For the address bar: the tool shown in the Tools tab, or the chosen quick command.
function Get-NtToolsNavText {
    [CmdletBinding()]
    param([ValidateSet('tools', 'cmds')][string]$Which = 'tools')
    if ($Which -eq 'cmds') {
        $ui = $script:UI['cmds']
        $t = [string]$ui.Cmd.SelectedItem
        $i = $t.IndexOf(' - ')
        if ($i -gt 0) { $t = $t.Substring(0, $i) }
        return $t
    }
    if ($script:LastToolIdx -ge 0 -and $script:LastToolIdx -lt $script:ToolList.Count) { return [string]$script:ToolList[$script:LastToolIdx][1] }
    ''
}

function Get-NtToolsCurrentKey {
    [CmdletBinding()]
    param()
    if ($script:LastToolIdx -ge 0 -and $script:LastToolIdx -lt $script:ToolList.Count) { return [string]$script:ToolList[$script:LastToolIdx][0] }
    ''
}

# Moves the Quick commands panel into a tab of its own (it stays in the Tools list as a shortcut).
function New-NtQuickCmdsTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $page = New-Object System.Windows.Forms.TabPage
    $page.Text = 'Quick commands'
    $page.BackColor = Get-NtColor 'Back'
    $p = $script:UI['cmds'].Panel
    $p.Parent.Controls.Remove($p)
    $page.Controls.Add($p)
    $p.Dock = [System.Windows.Forms.DockStyle]::Fill
    $p.Visible = $true
    $script:CmdsTab = $page
    $page
}

# Tool keys and names (for the Ctrl+L palette).
function Get-NtToolCatalog {
    [CmdletBinding()]
    param()
    @($script:ToolList | ForEach-Object { [pscustomobject]@{ Key = [string]$_[0]; Name = [string]$_[1]; Group = [string]$script:ToolGroups[(Get-NtToolGroup ([string]$_[0]))] } })
}

# Quick command names and whether they need a target (for the palette).
function Get-NtQuickCommandList {
    [CmdletBinding()]
    param()
    $i = 0
    foreach ($q in $script:QuickCmds) { [pscustomobject]@{ Index = $i; Name = [string]$q.N; NeedsTarget = ([string]$q.In -in 'host', 'url', 'name', 'free') }; $i++ }
}

# Opens Quick commands on one command (by index or by the start of its name), fills Target and
# runs it when $Run (and nothing is missing).
function Invoke-NtQuickCommand {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [int]$Index = -1, [string]$Match = '', [string]$Target = '', [string]$Extra = '', [bool]$Run = $false)
    Show-NtTool -State $State -Key 'cmds'
    $ui = $script:UI['cmds']
    if ($Index -lt 0 -and $Match -ne '') {
        for ($i = 0; $i -lt $script:QuickCmds.Count; $i++) { if (([string]$script:QuickCmds[$i].N).StartsWith($Match)) { $Index = $i; break } }
    }
    if ($Index -ge 0 -and $Index -lt $ui.Cmd.Items.Count) { $ui.Cmd.SelectedIndex = $Index }
    if ($Target -ne '') { $ui.Target.Text = $Target }
    if ($Extra -ne '') { $ui.Extra.Text = $Extra }
    if ($Run) { Invoke-NtToolAction -Key 'cmds' -Action 'run' } else { try { $ui.Target.Focus() } catch { } }
}

# Output of the tool that is currently visible (for "Export TXT").
function Get-NtToolOutput {
    [CmdletBinding()]
    param([string]$Key = '')
    if ($Key -ne '') { return @{ Key = $Key; Text = [string]$script:UI[$Key].Out.Text } }
    foreach ($t in $script:ToolList) {
        if ([string]$t[0] -eq 'cmds' -and $null -ne $script:CmdsTab) { continue }
        $ui = $script:UI[[string]$t[0]]
        if ($ui.Panel.Visible) { return @{ Key = [string]$t[0]; Text = [string]$ui.Out.Text } }
    }
    @{ Key = 'tools'; Text = '' }
}

# After the theme pass: make input fields stand out and give outputs a monospace font.
function Set-NtToolInputStyle {
    [CmdletBinding()]
    param()
    $fill = Get-NtColor 'Input'
    foreach ($c in $script:Inputs) {
        try {
            $c.BackColor = $fill
            $c.ForeColor = Get-NtColor 'Text'
            $c.Font = New-NtThemeFont 9.5
            if ($c -is [System.Windows.Forms.TextBox]) { $c.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle }
            if ($c -is [System.Windows.Forms.ComboBox]) { $c.FlatStyle = [System.Windows.Forms.FlatStyle]::Standard }
        } catch { }
    }
    foreach ($t in $script:ToolList) {
        $ui = $script:UI[[string]$t[0]]
        try {
            $ui.Out.Font = New-NtThemeFont 9.5
            $ui.Head.Font = New-NtThemeFont 9.5
            $ui.Head.ForeColor = Get-NtColor 'Text'
        } catch { }
    }
}

function Stop-NtAllToolJobs {
    [CmdletBinding()]
    param()
    foreach ($k in @($script:Jobs.Keys)) {
        try { $script:Jobs[$k].Sync.Cancel = $true } catch { }
        try { Stop-NtWorker $script:Jobs[$k].Worker } catch { }
        try { $script:Jobs[$k].Runspace.Dispose() } catch { }
    }
    $script:Jobs.Clear()
}

Export-ModuleMember -Function Get-NtToolsNavText, Get-NtToolsCurrentKey, New-NtQuickCmdsTab, Invoke-NtSchedules, Get-NtToolCatalog, Get-NtQuickCommandList, Invoke-NtQuickCommand, Update-NtToolsNetwork, New-NtToolsTab, Update-NtToolsTab, Show-NtTool, Invoke-NtTool, Get-NtToolOutput, Set-NtToolInputStyle, Stop-NtAllToolJobs
