# NetTool.Dashboard
# Read-only status page for your phone on the home network: http://<this PC>:<port>/<key>
# A tiny HTTP server (TcpListener, no admin rights needed) runs in a background runspace and
# serves a page the GUI timer rebuilds every 5 s. Only private (LAN) addresses get an answer,
# and the random key in the address keeps other people on the network out. ASCII only.

Import-Module (Join-Path $PSScriptRoot 'NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Models.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Live.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Intel.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Render.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Monitor.psm1') -DisableNameChecking

$script:DashModules = @(
    (Join-Path $PSScriptRoot 'NetTool.Core.psm1'),
    (Join-Path $PSScriptRoot 'NetTool.DashServer.psm1')
)

function New-NtDashKey {
    $chars = 'abcdefghjkmnpqrstuvwxyz23456789'
    $rng = New-Object System.Random
    -join (1..10 | ForEach-Object { $chars[$rng.Next(0, $chars.Length)] })
}

# ---------------------------------------------------------------------------- server (runspace)

# ---------------------------------------------------------------------------- GUI side

function Get-NtDashUrl {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $ip = ''
    foreach ($s in @($State.Topology.Subnets)) { if ($s.HasGateway -and $null -ne $s.Self) { $ip = [string]$s.Self.IP; break } }
    if ($ip -eq '') { foreach ($n in @($State.IntelNets)) { if ([string]$n.IP -ne '') { $ip = [string]$n.IP; break } } }
    if ($ip -eq '') { $ip = '<this-pc-ip>' }
    ('http://{0}:{1}/{2}' -f $ip, [int]$State.Settings['DashboardPort'], [string]$State.Settings['DashboardKey'])
}

# Starts or stops the server to match the settings. Safe to call repeatedly.
function Sync-NtDashboard {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $set = $State.Settings
    if ([string]$set['DashboardKey'] -eq '') { $set['DashboardKey'] = New-NtDashKey; if ($null -ne $State.Hooks -and $null -ne $State.Hooks.SaveSettings) { & $State.Hooks.SaveSettings } }
    $want = [bool]$set['DashboardEnabled']
    $port = [int]$set['DashboardPort']
    $d = $State.Dash
    $running = ($null -ne $d -and $null -ne $d.Worker)
    if ($running -and (-not $want -or [int]$d.Sync.Port -ne $port -or [string]$d.Sync.Key -ne [string]$set['DashboardKey'])) { Stop-NtDashboard -State $State; $running = $false }
    if ($want -and -not $running) {
        $sync = [hashtable]::Synchronized(@{ Port = $port; Key = [string]$set['DashboardKey']; Html = 'Starting...'; Json = '{}'; Stop = $false; Running = $false; Error = ''; Hits = 0; LastClient = '' })
        $rs = New-NtRunspace
        $w = Start-NtWorker -Runspace $rs -Modules $script:DashModules -Command 'Invoke-NtDashboardServer' -Arguments @{ Sync = $sync }
        $State.Dash = @{ Sync = $sync; Worker = $w; Runspace = $rs; Tick = [DateTime]::MinValue; Logged = $false }
        # firewall: allow the port on private networks (only possible as administrator; otherwise
        # Windows asks the first time)
        try {
            $p = New-Object System.Security.Principal.WindowsPrincipal([System.Security.Principal.WindowsIdentity]::GetCurrent())
            if ($p.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) {
                $rule = 'Network tool phone dashboard'
                if ($null -eq (Get-NetFirewallRule -DisplayName $rule -ErrorAction SilentlyContinue)) {
                    [void](New-NetFirewallRule -DisplayName $rule -Direction Inbound -Protocol TCP -LocalPort $port -Profile Private -Action Allow -ErrorAction Stop)
                    Write-NtLog ('Firewall rule added for TCP {0} (private networks)' -f $port)
                }
            }
        } catch { }
    }
}

function Stop-NtDashboard {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $d = $State.Dash
    if ($null -eq $d) { return }
    try { $d.Sync.Stop = $true } catch { }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 600 -and [bool]$d.Sync.Running) { Start-Sleep -Milliseconds 50 }
    try { Stop-NtWorker $d.Worker } catch { }
    try { $d.Runspace.Dispose() } catch { }
    $State.Dash = $null
}

function ConvertTo-NtHtml { param($Text) [System.Net.WebUtility]::HtmlEncode([string]$Text) }

function Get-NtHexColor {
    param([string]$Name)
    $c = Get-NtColor $Name
    ('#{0:x2}{1:x2}{2:x2}' -f $c.R, $c.G, $c.B)
}

# GUI timer: rebuild the page every 5 s while the server runs.
function Update-NtDashboard {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $d = $State.Dash
    if ($null -eq $d) { return }
    if (-not $d.Logged -and ([bool]$d.Sync.Running -or [string]$d.Sync.Error -ne '')) {
        $d.Logged = $true
        if ([string]$d.Sync.Error -ne '') { Write-NtLog -Level Error -Message ('Phone dashboard could not start on port {0}: {1}' -f $d.Sync.Port, $d.Sync.Error) }
        else { Write-NtLog ('Phone dashboard running: {0}  (open it on a phone on the same Wi-Fi)' -f (Get-NtDashUrl -State $State)) }
    }
    $now = Get-Date
    if (($now - [DateTime]$d.Tick).TotalSeconds -lt 5) { return }
    $d.Tick = $now
    $H = { param($t) ConvertTo-NtHtml $t }
    $sb = New-Object System.Text.StringBuilder
    $bg = Get-NtHexColor 'Back'; $node = Get-NtHexColor 'Node'; $tx = Get-NtHexColor 'Text'; $sub = Get-NtHexColor 'Sub'; $ln = Get-NtHexColor 'Line'
    $ok = Get-NtHexColor 'Ok'; $warn = Get-NtHexColor 'Gw'; $bad = Get-NtHexColor 'Bad'
    [void]$sb.Append('<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta http-equiv="refresh" content="15">')
    [void]$sb.Append(('<title>Network - {0}</title><style>' -f (& $H ([Environment]::MachineName))))
    [void]$sb.Append(('body{{margin:0;padding:12px;background:{0};color:{1};font:14px/1.45 Consolas,Menlo,monospace}}h1{{font-size:17px;margin:0 0 2px}}h2{{font-size:14px;margin:18px 0 6px;color:{1};border-bottom:1px solid {2};padding-bottom:3px}}.s{{color:{3}}}.card{{background:{4};border:1px solid {2};padding:8px 10px;margin:6px 0}}.ok{{color:{5}}}.warn{{color:{6}}}.bad{{color:{7}}}table{{width:100%;border-collapse:collapse}}td{{padding:3px 4px;border-bottom:1px solid {2};vertical-align:top}}td.r{{text-align:right;white-space:nowrap}}' -f $bg, $tx, $ln, $sub, $node, $ok, $warn, $bad))
    [void]$sb.Append('</style></head><body>')
    [void]$sb.Append(('<h1>&gt; {0}</h1><div class="s">updated {1} - refreshes every 15 s - read only</div>' -f (& $H ([Environment]::MachineName)), $now.ToString('HH:mm:ss')))

    # status
    $lineFor = {
        param($label, $ip)
        if ([string]$ip -eq '' -or -not $State.Stats.ContainsKey([string]$ip)) { return ('<tr><td>{0}</td><td class="r s">-</td></tr>' -f (& $H $label)) }
        $sum = Get-NtStatSummary $State.Stats[[string]$ip]
        $cls = 'ok'; $txt = ('{0} ms' -f $sum.Last)
        if ($sum.Last -lt 0) { $cls = 'bad'; $txt = 'NO REPLY' } elseif ($sum.LossPct -ge 2 -or $sum.Avg -ge 80) { $cls = 'warn' }
        ('<tr><td>{0} <span class="s">{1}</span></td><td class="r {2}">{3}</td><td class="r s">avg {4} | loss {5}%</td></tr>' -f (& $H $label), (& $H $ip), $cls, $txt, $sum.Avg, $sum.LossPct)
    }
    [void]$sb.Append('<h2>STATUS</h2><div class="card"><table>')
    [void]$sb.Append((& $lineFor 'Router' $State.GwIP))
    [void]$sb.Append((& $lineFor 'Internet' $State.ProbeHost))
    $pub = $State.Public
    if ($null -ne $pub -and $pub.Found) { [void]$sb.Append(('<tr><td>Public IP</td><td class="r" colspan="2">{0} <span class="s">{1}</span></td></tr>' -f (& $H $pub.IP), (& $H $pub.Org))) }
    $links = @()
    if ($null -ne $State.Mon -and $State.Mon.ContainsKey('Links')) { $links = @($State.Mon.Links | Where-Object { $null -ne $_ }) }
    foreach ($l in $links) {
        if ([string]$l.Kind -eq 'Mobile' -and [string]$l.State -ne 'connected') { continue }
        $cls = 'ok'; if ([string]$l.State -ne 'connected') { $cls = 'warn' }
        [void]$sb.Append(('<tr><td>{0} <span class="s">{1}</span></td><td class="r {2}" colspan="2">{3} {4}</td></tr>' -f (& $H $l.Kind), (& $H $l.Name), $cls, (& $H $l.State), (& $H $l.Speed)))
    }
    try {
        $w = Get-NtWifiSummary $State.Mon.Wifi.Info
        if ($w.SSID -ne '') { [void]$sb.Append(('<tr><td>Wi-Fi <span class="s">{0}</span></td><td class="r" colspan="2">{1}% signal, ch {2}</td></tr>' -f (& $H $w.SSID), $w.Signal, $w.Channel)) }
    } catch { }
    [void]$sb.Append('</table></div>')

    # alerts
    [void]$sb.Append('<h2>LATEST ALERTS</h2><div class="card"><table>')
    $al = @($State.Mon.Alerts | Select-Object -First 10)
    if ($al.Count -eq 0) { [void]$sb.Append('<tr><td class="s">none</td></tr>') }
    foreach ($a in $al) {
        $cls = 's'; if ($a.Level -eq 'warn') { $cls = 'warn' } elseif ($a.Level -eq 'bad') { $cls = 'bad' }
        [void]$sb.Append(('<tr><td class="s">{0}</td><td class="{1}">{2}</td></tr>' -f ([DateTime]$a.Time).ToString('dd.MM HH:mm'), $cls, (& $H $a.Text)))
    }
    [void]$sb.Append('</table></div>')

    # speed
    $last = @($State.Mon.SpeedHist | Select-Object -Last 1)
    if ($last.Count -gt 0 -and $null -ne $last[0]) {
        $r = $last[0]
        [void]$sb.Append(('<h2>LAST SPEED TEST</h2><div class="card">{0}<br>down <b>{1}</b> Mbps - up <b>{2}</b> Mbps - ping {3} ms - loss {4}% - bufferbloat {5}</div>' -f (& $H $r.Time), (& $H $r.DownMbps), (& $H $r.UpMbps), (& $H $r.IdleMs), (& $H $r.LossInternet), (& $H $r.Bufferbloat)))
    }

    # devices
    $rows = New-Object System.Collections.ArrayList
    foreach ($s in @($State.Topology.Subnets)) {
        foreach ($dv in (@($s.Hosts) + $s.Hub)) {
            if ($null -eq $dv -or [string]$dv.IP -eq '') { continue }
            $nm = Get-NtDeviceLabel -State $State -Device $dv
            if ($nm -eq '') { $nm = [string](Get-NtDisplayName -State $State -Device $dv -NoLabel).Name }
            if ($nm -eq '') { $nm = [string]$dv.Role }
            $pt = '-'; $cls = 's'
            if ($State.Stats.ContainsKey([string]$dv.IP)) {
                $sm = Get-NtStatSummary $State.Stats[[string]$dv.IP]
                if ($sm.Last -ge 0) { $pt = ('{0} ms' -f $sm.Last); $cls = 'ok' } elseif ($sm.Sent -gt 0) { $pt = 'no reply'; $cls = 'warn' }
            }
            [void]$rows.Add(@{ Sort = (ConvertTo-NtIPLong ([string]$dv.IP)); Html = ('<tr><td>{0}</td><td class="s">{1}</td><td class="r {2}">{3}</td></tr>' -f (& $H $nm), (& $H $dv.IP), $cls, $pt) })
        }
    }
    [void]$sb.Append(('<h2>DEVICES ({0})</h2><div class="card"><table>' -f $rows.Count))
    foreach ($r in @($rows | Sort-Object { $_.Sort })) { [void]$sb.Append($r.Html) }
    [void]$sb.Append('</table></div>')
    [void]$sb.Append('<p class="s">Network tool - phone dashboard. Only reachable from your own network.</p></body></html>')
    $d.Sync.Html = $sb.ToString()

    # small JSON for scripts / widgets
    try {
        $gw = $null; $net = $null
        if ($State.Stats.ContainsKey([string]$State.GwIP)) { $gw = Get-NtStatSummary $State.Stats[[string]$State.GwIP] }
        if ($State.Stats.ContainsKey([string]$State.ProbeHost)) { $net = Get-NtStatSummary $State.Stats[[string]$State.ProbeHost] }
        $obj = [pscustomobject]@{
            time = $now.ToString('s'); host = [Environment]::MachineName; devices = $rows.Count
            router = $(if ($null -ne $gw) { [pscustomobject]@{ last = $gw.Last; avg = $gw.Avg; loss = $gw.LossPct } } else { $null })
            internet = $(if ($null -ne $net) { [pscustomobject]@{ last = $net.Last; avg = $net.Avg; loss = $net.LossPct } } else { $null })
            alerts = @($al | ForEach-Object { [pscustomobject]@{ time = ([DateTime]$_.Time).ToString('s'); level = [string]$_.Level; text = [string]$_.Text } })
        }
        $d.Sync.Json = ConvertTo-Json -InputObject $obj -Depth 4 -Compress
    } catch { }
}

Export-ModuleMember -Function New-NtDashKey, Get-NtDashUrl, Sync-NtDashboard, Stop-NtDashboard, Update-NtDashboard
