# NetTool.SecurityTab
# The "Security" tab: one-click security audit with a score and what changed since the last
# audit, the intel lists (downloaded to Data\intel, used only locally), approved devices,
# the network-settings baseline (IPv6 routers, DNS, DHCP, router MAC) with alerts when it
# changes, and an HTML report. ASCII only.
#
# Files in Data\security:
#   approved.json   network key -> approved MAC addresses
#   baseline.json   network key -> the network settings you accepted
#   audits\<network>\<time>.json   the last 30 audits per network

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Theme.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Render.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Monitor.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.SecIntel.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Security.psm1') -DisableNameChecking

$script:Sec = @{ State = $null; Dir = ''; IntelDir = ''; UI = @{}; Audit = $null; AuditSync = $null; IntelJob = $null; IntelSync = $null; Watch = $null
    NextWatch = [DateTime]::MinValue; Alerted = @{}; Last = $null; LastScanNo = -1; NextIntelAuto = (Get-Date).AddMinutes(3) }
$script:SecModules = @(
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1'),
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Models.psm1'),
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Intel.psm1'),
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Checks.psm1'),
    (Join-Path $PSScriptRoot 'NetTool.SecIntel.psm1'),
    (Join-Path $PSScriptRoot 'NetTool.Security.psm1')
)

# ---------------------------------------------------------------- storage
function Read-NtSecJson {
    param([string]$Name)
    $p = Join-Path $script:Sec.Dir $Name
    if (-not (Test-Path -LiteralPath $p)) { return @{} }
    $h = @{}
    try {
        $o = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($pr in $o.PSObject.Properties) { $h[$pr.Name] = $pr.Value }
    } catch { }
    $h
}
function Write-NtSecJson {
    param([string]$Name, $Data)
    if (-not (Test-Path -LiteralPath $script:Sec.Dir)) { [void](New-Item -ItemType Directory -Path $script:Sec.Dir -Force) }
    [IO.File]::WriteAllText((Join-Path $script:Sec.Dir $Name), ([pscustomobject]$Data | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))
}
function Get-NtSecNetKey {
    $k = ''
    try { $h = $script:Sec.State.Hooks.NetKey; if ($null -ne $h) { $k = [string](& $h) } } catch { }
    $k
}
function Get-NtSecSafeName { param([string]$Key) (($Key -replace '[^A-Za-z0-9._-]', '_') + '').Trim('_') }

function Get-NtApprovedMacs {
    [CmdletBinding()]
    param([string]$NetKey = '')
    if ($NetKey -eq '') { $NetKey = Get-NtSecNetKey }
    if ($NetKey -eq '') { return @() }
    $all = Read-NtSecJson 'approved.json'
    if ($all.ContainsKey($NetKey)) { return @($all[$NetKey] | ForEach-Object { ([string]$_).ToUpperInvariant() }) }
    @()
}
function Add-NtApprovedMacs {
    [CmdletBinding()]
    param([string[]]$Macs, [string]$NetKey = '')
    if ($NetKey -eq '') { $NetKey = Get-NtSecNetKey }
    if ($NetKey -eq '') { return 0 }
    $all = Read-NtSecJson 'approved.json'
    $cur = New-Object System.Collections.ArrayList
    if ($all.ContainsKey($NetKey)) { foreach ($m in @($all[$NetKey])) { [void]$cur.Add(([string]$m).ToUpperInvariant()) } }
    $n = 0
    foreach ($m in $Macs) { $u = ([string]$m).ToUpperInvariant(); if ($u -ne '' -and -not $cur.Contains($u)) { [void]$cur.Add($u); $n++ } }
    $all[$NetKey] = $cur.ToArray()
    Write-NtSecJson 'approved.json' $all
    $n
}

# Right-click "Approve device" in LAN details / Topology.
function Approve-NtSecDevice {
    [CmdletBinding()]
    param([string]$Mac, [string]$Label = '')
    if ($Mac -eq '') { return }
    $n = Add-NtApprovedMacs -Macs @($Mac)
    $State = $script:Sec.State
    $State.Summary = $(if ($n -gt 0) { ('Approved {0} on this network' -f $(if ($Label) { $Label } else { $Mac })) } else { 'Already approved' })
}

function Get-NtSecBaseline {
    param([string]$NetKey)
    $all = Read-NtSecJson 'baseline.json'
    if ($NetKey -eq '' -or -not $all.ContainsKey($NetKey)) { return $null }
    $b = $all[$NetKey]
    @{ V6Routers = @($b.V6Routers); V6Prefixes = @($b.V6Prefixes); Dns = @($b.Dns); Dhcp = @($b.Dhcp); Gateway = [string]$b.Gateway; GwMac = [string]$b.GwMac; Domain = [string]$b.Domain; Time = [string]$b.Time }
}
function Set-NtSecBaseline {
    param([string]$NetKey, $Snap)
    if ($NetKey -eq '' -or $null -eq $Snap) { return }
    $all = Read-NtSecJson 'baseline.json'
    $all[$NetKey] = $Snap
    Write-NtSecJson 'baseline.json' $all
}

# ---------------------------------------------------------------- tab page
function New-NtSecButton {
    param([string]$Text, [scriptblock]$Click)
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $Text
    $b.AutoSize = $true
    $b.Margin = New-Object System.Windows.Forms.Padding(0, 0, 6, 0)
    $b.Add_Click($Click)
    $b
}

function New-NtSecurityTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][string]$DataDir)
    $script:Sec.State = $State
    $script:Sec.Dir = Join-Path $DataDir 'security'
    $script:Sec.IntelDir = Join-Path $DataDir 'intel'
    $page = New-Object System.Windows.Forms.TabPage
    $page.Text = 'Security'
    $page.BackColor = Get-NtColor 'Back'
    $bar = New-Object System.Windows.Forms.FlowLayoutPanel
    $bar.Dock = [System.Windows.Forms.DockStyle]::Top
    $bar.Height = 38
    $bar.Padding = New-Object System.Windows.Forms.Padding(6, 6, 6, 0)
    $bar.BackColor = Get-NtColor 'Node'
    $ui = $script:Sec.UI
    $ui.Run = New-NtSecButton 'Run security audit' { try { Start-NtSecAudit } catch { Write-NtLog -Level Error -Message ('Security audit: ' + $_.Exception.Message) } }
    $ui.Stop = New-NtSecButton 'Stop' { try { if ($null -ne $script:Sec.AuditSync) { $script:Sec.AuditSync.Cancel = $true }; if ($null -ne $script:Sec.IntelSync) { $script:Sec.IntelSync.Cancel = $true } } catch { } }
    $ui.Intel = New-NtSecButton 'Update intel lists' { try { Start-NtSecIntelUpdate $false } catch { } }
    $ui.Cve = New-NtSecButton 'Full CVE database...' { try { Start-NtSecCveDownload } catch { } }
    $ui.Approve = New-NtSecButton 'Approve all current devices' { try { Invoke-NtSecApproveAll } catch { } }
    $ui.Accept = New-NtSecButton 'Accept network settings' { try { Invoke-NtSecAcceptBaseline } catch { } }
    $ui.Export = New-NtSecButton 'Export report...' { try { Export-NtSecReport } catch { Write-NtLog -Level Error -Message ('Security report: ' + $_.Exception.Message) } }
    $bar.Controls.AddRange(@($ui.Run, $ui.Stop, $ui.Intel, $ui.Cve, $ui.Approve, $ui.Accept, $ui.Export))
    # summary on the left, findings on the right, details at the bottom
    $split = New-Object System.Windows.Forms.SplitContainer
    $split.Dock = [System.Windows.Forms.DockStyle]::Fill
    $split.FixedPanel = [System.Windows.Forms.FixedPanel]::Panel1
    $split.SplitterWidth = 6
    $split.BackColor = Get-NtColor 'Line'
    $split.Panel1.BackColor = Get-NtColor 'Back'
    $split.Panel2.BackColor = Get-NtColor 'Back'
    $sum = New-Object System.Windows.Forms.Panel
    $sum.Dock = [System.Windows.Forms.DockStyle]::Fill
    $sum.BackColor = Get-NtColor 'Back'
    $sum.Tag = 'secsum'
    $sum.Add_Paint({ param($sender, $e) try { Invoke-NtDrawSecSummary -Graphics $e.Graphics -Width $sender.ClientSize.Width -Height $sender.ClientSize.Height } catch { } })
    $sum.Add_Resize({ param($sender, $e) try { $sender.Invalidate() } catch { } })
    try { $sum.GetType().GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance,NonPublic').SetValue($sum, $true, $null) } catch { }
    $split.Panel1.Controls.Add($sum)
    $list = New-Object System.Windows.Forms.ListView
    $list.View = [System.Windows.Forms.View]::Details
    $list.FullRowSelect = $true
    $list.HideSelection = $false
    $list.MultiSelect = $false
    $list.Dock = [System.Windows.Forms.DockStyle]::Fill
    $list.BorderStyle = [System.Windows.Forms.BorderStyle]::None
    [void]$list.Columns.Add('Severity', 90)
    [void]$list.Columns.Add('Area', 120)
    [void]$list.Columns.Add('Finding', 760)
    $list.Add_SelectedIndexChanged({ param($sender, $e) try { Show-NtSecDetail } catch { } })
    $detail = New-Object System.Windows.Forms.TextBox
    $detail.Multiline = $true
    $detail.ReadOnly = $true
    $detail.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
    $detail.Dock = [System.Windows.Forms.DockStyle]::Bottom
    $detail.Height = 130
    $detail.BorderStyle = [System.Windows.Forms.BorderStyle]::None
    $split.Panel2.Controls.Add($list)
    $split.Panel2.Controls.Add($detail)
    $page.Controls.Add($split)
    $page.Controls.Add($bar)
    $ui.Page = $page; $ui.List = $list; $ui.Detail = $detail; $ui.Sum = $sum; $ui.Split = $split
    $page.Add_Resize({ param($sender, $e) try { if ($script:Sec.UI.Split.Width -gt 400) { $script:Sec.UI.Split.SplitterDistance = [int][Math]::Min(380 * (Get-NtUiScale), $script:Sec.UI.Split.Width * 0.32) } } catch { } })
    Enable-NtThemeList -List $list
    # the last audit of this network, if there is one
    try { Import-NtSecLastAudit } catch { }
    $page
}

# Detail line and the "what to do" of the selected finding.
function Show-NtSecDetail {
    $ui = $script:Sec.UI
    $it = $null
    if ($ui.List.SelectedItems.Count -gt 0) { $it = $ui.List.SelectedItems[0] }
    if ($null -eq $it -or $null -eq $it.Name -or $null -eq $script:Sec.Last) { $ui.Detail.Text = ''; return }
    $f = $null
    foreach ($x in @($script:Sec.Last.Findings)) { if ([string]$x.Key -eq [string]$it.Name) { $f = $x; break } }
    if ($null -eq $f) { $ui.Detail.Text = [string]$it.SubItems[2].Text; return }
    $t = [string]$f.Title
    if ([string]$f.Detail -ne '') { $t += "`r`n`r`n" + [string]$f.Detail }
    if ([string]$f.Fix -ne '') { $t += "`r`n`r`nWHAT TO DO: " + [string]$f.Fix }
    $ui.Detail.Text = $t
}

function Get-NtSecSevColor {
    param([string]$Sev)
    switch ($Sev) { 'bad' { Get-NtColor 'Bad' } 'warn' { Get-NtColor 'Gw' } 'ok' { Get-NtColor 'Ok' } default { Get-NtColor 'Sub' } }
}

# Fills the list: changes since the last audit first, then the findings (worst first).
function Show-NtSecFindings {
    $ui = $script:Sec.UI
    $a = $script:Sec.Last
    $ui.List.BeginUpdate()
    try {
        $ui.List.Items.Clear()
        if ($null -eq $a) { return }
        foreach ($c in @($a.New)) {
            $it = New-Object System.Windows.Forms.ListViewItem('NEW')
            [void]$it.SubItems.Add([string]$c.Cat); [void]$it.SubItems.Add('since last audit: ' + [string]$c.Title)
            $it.Name = [string]$c.Key; $it.Tag = Get-NtColor 'Bad'
            [void]$ui.List.Items.Add($it)
        }
        foreach ($c in @($a.Fixed)) {
            $it = New-Object System.Windows.Forms.ListViewItem('FIXED')
            [void]$it.SubItems.Add([string]$c.Cat); [void]$it.SubItems.Add('since last audit: ' + [string]$c.Title)
            $it.Name = 'fixed:' + [string]$c.Key; $it.Tag = Get-NtColor 'Ok'
            [void]$ui.List.Items.Add($it)
        }
        foreach ($f in @($a.Findings)) {
            $lab = switch ([string]$f.Sev) { 'bad' { '[!!] BAD' } 'warn' { '[!] WARN' } 'ok' { 'OK' } default { 'INFO' } }
            $it = New-Object System.Windows.Forms.ListViewItem($lab)
            [void]$it.SubItems.Add([string]$f.Cat); [void]$it.SubItems.Add([string]$f.Title)
            $it.Name = [string]$f.Key; $it.Tag = Get-NtSecSevColor ([string]$f.Sev)
            [void]$ui.List.Items.Add($it)
        }
    } finally { $ui.List.EndUpdate() }
    $ui.Sum.Invalidate()
}

# Left panel: score, counts, when, and the age of the intel lists.
function Invoke-NtDrawSecSummary {
    param([System.Drawing.Graphics]$Graphics, [int]$Width, [int]$Height)
    $g = $Graphics
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
    $s = Get-NtUiScale
    # fonts in points already follow the screen DPI; only the layout factor is added
    $lf = $s / [Math]::Max(0.5, ($g.DpiX / 96.0))
    if ($null -eq $script:SecFonts -or [double]$script:SecFonts.Lf -ne $lf -or [string]$script:SecFonts.Name -ne [string](Get-NtFontName)) {
        $script:SecFonts = @{ Lf = $lf; Name = [string](Get-NtFontName); Big = (New-NtThemeFont (26 * $lf) $true); H = (New-NtThemeFont (10 * $lf) $true); T = (New-NtThemeFont (9 * $lf)) }
    }
    $fBig = $script:SecFonts.Big; $fH = $script:SecFonts.H; $fT = $script:SecFonts.T
    $x = [int](14 * $s); $y = [int](12 * $s)
    $cText = Get-NtColor 'Text'; $cSub = Get-NtColor 'Sub'
    $draw = { param([string]$t, $f, $c) [System.Windows.Forms.TextRenderer]::DrawText($g, $t, $f, (New-Object System.Drawing.Point($x, $y)), $c); $script:SecY = $y + [int]$f.GetHeight($g) + [int](4 * $s) }
    $a = $script:Sec.Last
    & $draw 'SECURITY AUDIT' $fH $cText; $y = $script:SecY
    if ($null -eq $a) {
        & $draw 'No audit yet on this network.' $fT $cSub; $y = $script:SecY
        & $draw 'Press "Run security audit".' $fT $cSub; $y = $script:SecY + [int](8 * $s)
    } else {
        $sc = [int]$a.Score
        $c = $(if ($sc -ge 85) { Get-NtColor 'Ok' } elseif ($sc -ge 60) { Get-NtColor 'Gw' } else { Get-NtColor 'Bad' })
        & $draw ('{0}/100' -f $sc) $fBig $c; $y = $script:SecY
        $nb = @($a.Findings | Where-Object { $_.Sev -eq 'bad' }).Count
        $nw = @($a.Findings | Where-Object { $_.Sev -eq 'warn' }).Count
        $ni = @($a.Findings | Where-Object { $_.Sev -eq 'info' }).Count
        $no = @($a.Findings | Where-Object { $_.Sev -eq 'ok' }).Count
        & $draw ('{0} bad   {1} warnings' -f $nb, $nw) $fH $c; $y = $script:SecY
        & $draw ('{0} info   {1} OK' -f $ni, $no) $fT $cSub; $y = $script:SecY
        $t = $null; try { $t = [DateTime]::Parse([string]$a.Time) } catch { }
        if ($null -ne $t) { & $draw ('Audit: {0:yyyy-MM-dd HH:mm}' -f $t) $fT $cSub; $y = $script:SecY }
        & $draw ('{0} devices checked' -f [int]$a.Devices) $fT $cSub; $y = $script:SecY
        if (@($a.New).Count + @($a.Fixed).Count -gt 0) { & $draw ('Since last audit: {0} new, {1} fixed' -f @($a.New).Count, @($a.Fixed).Count) $fT $cText; $y = $script:SecY }
        $y += [int](8 * $s)
    }
    $st = $script:Sec.AuditSync
    if ($null -ne $script:Sec.Audit -and $null -ne $st) { & $draw ('Running: ' + [string]$st.Status) $fT $cText; $y = $script:SecY + [int](8 * $s) }
    $is = $script:Sec.IntelSync
    if ($null -ne $script:Sec.IntelJob -and $null -ne $is) { & $draw ([string]$is.Status) $fT $cText; $y = $script:SecY + [int](8 * $s) }
    & $draw 'INTEL LISTS (on this PC)' $fH $cText; $y = $script:SecY
    $meta = Get-NtIntelMeta -Dir $script:Sec.IntelDir
    $feeds = Get-NtIntelFeeds
    $names = [ordered]@{}
    foreach ($k in $feeds.Keys) { $names[$k] = $feeds[$k].Name }
    $names['cve'] = 'Full CVE list (optional)'
    foreach ($k in $names.Keys) {
        $line = ''
        if ($meta.ContainsKey($k) -and [string]$meta[$k].Time -ne '') {
            $age = ''
            try { $d = (Get-Date) - [DateTime]::Parse([string]$meta[$k].Time); $age = $(if ($d.TotalDays -ge 1) { ('{0:N0} d old' -f $d.TotalDays) } else { 'today' }) } catch { }
            $line = ('{0}: {1:N0} entries, {2}' -f $names[$k], [int]$meta[$k].Items, $age)
            if ([string]$meta[$k].Error -ne '') { $line += ' (last update failed)' }
        } else {
            $line = ('{0}: not downloaded' -f $names[$k])
        }
        & $draw $line $fT $cSub; $y = $script:SecY
    }
    $y += [int](8 * $s)
    & $draw 'Nothing about your LAN is sent anywhere:' $fT $cSub; $y = $script:SecY
    & $draw 'the lists are compared on this PC.' $fT $cSub
}

# ---------------------------------------------------------------- audit
# The devices of the current network as lines: ip|mac|name|vendor|model|upnpServer|ports|role|type
function Get-NtSecDeviceLines {
    $st = $script:Sec.State
    $list = New-Object System.Collections.ArrayList
    $seen = @{}
    foreach ($s in @($st.Topology.Subnets)) {
        foreach ($d in (@($s.Hosts) + $s.Hub)) {
            if ($null -eq $d) { continue }
            $ip = [string]$d.IP
            if ($ip -eq '' -or $seen.ContainsKey($ip)) { continue }
            $seen[$ip] = $true
            $it = Get-NtHostIntel -State $st -Device $d
            $nm = ''
            try { $nm = Get-NtDeviceLabel -State $st -Device $d } catch { }
            if ($nm -eq '') { try { $nm = [string](Get-NtDisplayName -State $st -Device $d -NoLabel).Name } catch { } }
            $model = ('{0} {1} {2} {3}' -f $it.UpnpMaker, $it.UpnpName, $it.UpnpModel, $it.MdnsModel).Trim()
            $f = @($ip, [string]$d.Mac, $nm, [string]$it.Vendor, $model, [string]$it.UpnpServer, (@($it.Ports) -join ','), [string]$d.Role, [string]$it.Type) | ForEach-Object { ([string]$_) -replace '\|', '/' }
            [void]$list.Add(($f -join '|'))
        }
    }
    $list.ToArray()
}

function Start-NtSecAudit {
    [CmdletBinding()]
    param()
    if ($null -ne $script:Sec.Audit) { return }
    $st = $script:Sec.State
    $lines = @(Get-NtSecDeviceLines)
    $dns = New-Object System.Collections.ArrayList
    foreach ($n in @($st.IntelNets)) { foreach ($d in @($n.Dns)) { if ($d -and -not $dns.Contains([string]$d)) { [void]$dns.Add([string]$d) } } }
    foreach ($d in @($st.DnsServers)) { if ($d -and -not $dns.Contains([string]$d)) { [void]$dns.Add([string]$d) } }
    $loc = ''
    foreach ($ip in @($st.Intel.Keys)) {
        $u = $st.Intel[$ip].Upnp
        if ($null -eq $u) { continue }
        $l = [string]$u.Location
        if ($ip -eq [string]$st.GwIP -and $l -ne '' -and (Test-NtWebUrl $l -LanOnly) -and ([System.Uri]$l).Host -eq [string]$st.GwIP) { $loc = $l; break }
    }
    $mac = ''
    foreach ($n in @($st.IntelNets)) { if (@($n.Gateways).Count -gt 0 -and [string]$n.Mac -ne '') { $mac = [string]$n.Mac; break } }
    $pub = ''
    if ($null -ne $st.Public -and $st.Public.Found) { $pub = [string]$st.Public.IP }
    $maps = @()
    try { if ($st.IntelPortMaps.Found) { $maps = @($st.IntelPortMaps.Maps | ForEach-Object { ('{0} {1} -> {2}:{3} {4}' -f $_.Protocol, $_.External, $_.Client, $_.Internal, $_.Description).Trim() }) } } catch { }
    $key = Get-NtSecNetKey
    $sync = [hashtable]::Synchronized(@{ Status = 'Starting'; Cancel = $false })
    $script:Sec.AuditSync = $sync
    $script:Sec.AuditKey = $key
    $script:Sec.Audit = Start-NtWorker -Runspace $st.Runspaces.Security -Modules $script:SecModules -Command 'Invoke-NtSecurityAudit' -Arguments @{
        Devices = [string[]]$lines; DnsServers = [string[]]$dns.ToArray(); Gateway = [string]$st.GwIP; ProbeHost = [string]$st.ProbeHost; IgdLocation = $loc
        PublicIP = $pub; Mac = $mac; IntelDir = $script:Sec.IntelDir; Approved = [string[]]@(Get-NtApprovedMacs -NetKey $key); Baseline = (Get-NtSecBaseline $key)
        PortMaps = [string[]]$maps; WifiScan = $true; Sync = $sync
    }
    if ($null -eq $script:Sec.Audit) { $script:Sec.AuditSync = $null; return }
    $st.Summary = 'Security audit running (Security tab)...'
    $script:Sec.UI.Run.Enabled = $false
    $script:Sec.UI.Sum.Invalidate()
}

# Saves the audit, works out new / fixed against the previous one, shows it.
function Complete-NtSecAudit {
    param($Result, [string]$NetKey)
    $st = $script:Sec.State
    if ($null -eq $Result) { $st.Summary = 'Security audit failed (see the Log tab)'; return }
    $findings = @($Result.Findings)
    $dir = Join-Path (Join-Path $script:Sec.Dir 'audits') $(if ($NetKey -ne '') { Get-NtSecSafeName $NetKey } else { 'unknown' })
    if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
    $prev = $null
    $pf = @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -ErrorAction SilentlyContinue | Sort-Object Name -Descending) | Select-Object -First 1
    if ($null -ne $pf) { try { $prev = Get-Content -LiteralPath $pf.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } catch { } }
    $new = @(); $fixed = @()
    if ($null -ne $prev) {
        $prevKeys = @{}
        foreach ($f in @($prev.Findings)) { if ([string]$f.Sev -in 'bad', 'warn') { $prevKeys[[string]$f.Key] = $f } }
        $nowKeys = @{}
        foreach ($f in $findings) { if ([string]$f.Sev -in 'bad', 'warn') { $nowKeys[[string]$f.Key] = $f } }
        $new = @($nowKeys.Keys | Where-Object { -not $prevKeys.ContainsKey($_) } | ForEach-Object { $nowKeys[$_] })
        $fixed = @($prevKeys.Keys | Where-Object { -not $nowKeys.ContainsKey($_) } | ForEach-Object { $prevKeys[$_] })
    }
    $rec = [pscustomobject]@{ Time = [string]$Result.Time; Network = $NetKey; Score = [int]$Result.Score; Devices = [int]$Result.Devices; Findings = $findings; New = $new; Fixed = $fixed }
    try {
        $file = Join-Path $dir ((Get-Date).ToString('yyyyMMdd-HHmmss') + '.json')
        [IO.File]::WriteAllText($file, ($rec | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))
        @(Get-ChildItem -LiteralPath $dir -Filter '*.json' | Sort-Object Name -Descending) | Select-Object -Skip 30 | Remove-Item -Force -ErrorAction SilentlyContinue
    } catch { Write-NtLog -Level Warn -Message ('Security audit not saved: ' + $_.Exception.Message) }
    # first audit on a network: its current settings become the baseline
    if ($NetKey -ne '' -and $null -eq (Get-NtSecBaseline $NetKey) -and $null -ne $Result.Snapshot) { Set-NtSecBaseline $NetKey $Result.Snapshot }
    $script:Sec.Last = $rec
    Show-NtSecFindings
    $nb = @($findings | Where-Object { $_.Sev -eq 'bad' }).Count
    $nw = @($findings | Where-Object { $_.Sev -eq 'warn' }).Count
    $st.Summary = ('Security audit: score {0}/100, {1} bad, {2} warnings' -f $Result.Score, $nb, $nw)
    Add-NtAlert -State $st -Level $(if ($nb -gt 0) { 'bad' } elseif ($nw -gt 0) { 'warn' } else { 'info' }) -Text ('Security audit: score {0}/100 ({1} bad, {2} warnings{3})' -f $Result.Score, $nb, $nw, $(if (@($new).Count -gt 0) { ', ' + @($new).Count + ' new since last time' } else { '' }))
}

function Import-NtSecLastAudit {
    $key = Get-NtSecNetKey
    $script:Sec.Last = $null
    if ($key -eq '') { Show-NtSecFindings; return }
    $dir = Join-Path (Join-Path $script:Sec.Dir 'audits') (Get-NtSecSafeName $key)
    $pf = @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -ErrorAction SilentlyContinue | Sort-Object Name -Descending) | Select-Object -First 1
    if ($null -ne $pf) { try { $script:Sec.Last = Get-Content -LiteralPath $pf.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } catch { } }
    $script:Sec.LastKey = $key
    Show-NtSecFindings
}

# ---------------------------------------------------------------- intel lists
function Start-NtSecIntelUpdate {
    param([bool]$Cve = $false, [bool]$Quiet = $false)
    if ($null -ne $script:Sec.IntelJob) { return }
    $st = $script:Sec.State
    $sync = [hashtable]::Synchronized(@{ Status = 'Starting download'; Cancel = $false })
    $script:Sec.IntelSync = $sync
    $script:Sec.IntelJob = Start-NtWorker -Runspace $st.Runspaces.SecIntel -Modules @((Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1'), (Join-Path $PSScriptRoot 'NetTool.SecIntel.psm1')) -Command 'Update-NtIntelFeeds' -Arguments @{ Dir = $script:Sec.IntelDir; Cve = $Cve; Sync = $sync }
    if ($null -eq $script:Sec.IntelJob) { $script:Sec.IntelSync = $null; return }
    $script:Sec.IntelQuiet = $Quiet
    if (-not $Quiet) { $st.Summary = 'Downloading intel lists (Security tab)...' }
    $script:Sec.UI.Intel.Enabled = $false; $script:Sec.UI.Cve.Enabled = $false
    $script:Sec.UI.Sum.Invalidate()
}

function Start-NtSecCveDownload {
    $msg = 'The full CVE list (CVEProject, all published vulnerabilities) is a large download - several hundred MB - and reading it takes a while (often 10-30 minutes, in the background).' + "`r`n`r`n" +
        'Only a small index (vendor, product, CVE id, score) is kept in Data\intel; the download itself is deleted afterwards. It is downloaded from GitHub; nothing about your devices is sent.' + "`r`n`r`n" + 'Download it now?'
    $r = [System.Windows.Forms.MessageBox]::Show($msg, 'Full CVE database', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
    if ($r -eq [System.Windows.Forms.DialogResult]::Yes) { Start-NtSecIntelUpdate $true }
}

# ---------------------------------------------------------------- approvals, baseline
function Invoke-NtSecApproveAll {
    $st = $script:Sec.State
    $key = Get-NtSecNetKey
    if ($key -eq '') { $st.Summary = 'No network identified yet'; return }
    $macs = New-Object System.Collections.ArrayList
    foreach ($s in @($st.Topology.Subnets)) { foreach ($d in (@($s.Hosts) + $s.Hub)) { if ($null -ne $d -and [string]$d.Mac -ne '') { [void]$macs.Add(([string]$d.Mac).ToUpperInvariant()) } } }
    if ($macs.Count -eq 0) { $st.Summary = 'No devices yet - wait for the first scan'; return }
    $r = [System.Windows.Forms.MessageBox]::Show(('Approve all {0} devices that are on this network now?{1}{1}Only do this when you know them all. Devices that join later and are not approved show up in the audit and as an alert.' -f $macs.Count, "`r`n"), 'Approve devices', [System.Windows.Forms.MessageBoxButtons]::OKCancel, [System.Windows.Forms.MessageBoxIcon]::Question)
    if ($r -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $n = Add-NtApprovedMacs -Macs $macs.ToArray() -NetKey $key
    $st.Summary = ('{0} device(s) approved on this network' -f $n)
}

function Invoke-NtSecAcceptBaseline {
    $st = $script:Sec.State
    $key = Get-NtSecNetKey
    if ($key -eq '') { $st.Summary = 'No network identified yet'; return }
    $snap = Get-NtSecSnapshot
    $b = Get-NtSecBaseline $key
    $txt = ('IPv6 routers: {0}{6}IPv6 prefixes: {1}{6}DNS servers: {2}{6}DHCP server: {3}{6}Router: {4} ({5})' -f (@($snap.V6Routers) -join ', '), (@($snap.V6Prefixes) -join ', '), (@($snap.Dns) -join ', '), (@($snap.Dhcp) -join ', '), $snap.Gateway, $snap.GwMac, "`r`n")
    $r = [System.Windows.Forms.MessageBox]::Show(('Save these as the expected settings of this network?{0}{0}{1}{0}{0}Changes from these raise an alert (rogue IPv6 router, changed DNS, another DHCP server, a different router).' -f "`r`n", $txt), 'Network settings', [System.Windows.Forms.MessageBoxButtons]::OKCancel, [System.Windows.Forms.MessageBoxIcon]::Question)
    if ($r -ne [System.Windows.Forms.DialogResult]::OK) { return }
    Set-NtSecBaseline $key $snap
    foreach ($k in @($script:Sec.Alerted.Keys)) { if ($k -like 'chg:*') { $script:Sec.Alerted.Remove($k) } }
    $st.Summary = $(if ($null -eq $b) { 'Network settings saved' } else { 'Network settings accepted' })
}

# ---------------------------------------------------------------- report
function Export-NtSecReport {
    $a = $script:Sec.Last
    $st = $script:Sec.State
    if ($null -eq $a) { $st.Summary = 'Run a security audit first'; return }
    $dlg = New-Object System.Windows.Forms.SaveFileDialog
    $dlg.Filter = 'HTML report (*.html)|*.html'
    $dlg.FileName = ('Network security audit {0:yyyy-MM-dd}.html' -f (Get-Date))
    $dlg.InitialDirectory = [Environment]::GetFolderPath('MyDocuments')
    if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $e = { param($t) [System.Net.WebUtility]::HtmlEncode([string]$t) }
    $hex = { param($c) ('#{0:x2}{1:x2}{2:x2}' -f $c.R, $c.G, $c.B) }
    $col = @{ bad = '#c62828'; warn = '#e65100'; info = '#555'; ok = '#2e7d32' }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('<!DOCTYPE html><html><head><meta charset="utf-8"><title>Network security audit</title><style>body{font-family:Segoe UI,Arial,sans-serif;max-width:1000px;margin:30px auto;color:#222}h1{font-size:22px}.s{font-size:40px;font-weight:bold}table{border-collapse:collapse;width:100%}td,th{border-bottom:1px solid #ddd;padding:6px;text-align:left;vertical-align:top}th{background:#f3f3f3}.d{color:#555;font-size:13px}.f{font-size:13px}</style></head><body>')
    [void]$sb.Append(('<h1>Network security audit</h1><p>Network: {0}<br>Time: {1}<br>Devices checked: {2}</p><p class="s">{3}/100</p>' -f (& $e $a.Network), (& $e $a.Time), [int]$a.Devices, [int]$a.Score))
    if (@($a.New).Count + @($a.Fixed).Count -gt 0) {
        [void]$sb.Append('<h2>Since the last audit</h2><ul>')
        foreach ($c in @($a.New)) { [void]$sb.Append(('<li><b>New:</b> {0}</li>' -f (& $e $c.Title))) }
        foreach ($c in @($a.Fixed)) { [void]$sb.Append(('<li><b>Fixed:</b> {0}</li>' -f (& $e $c.Title))) }
        [void]$sb.Append('</ul>')
    }
    [void]$sb.Append('<h2>Findings</h2><table><tr><th>Severity</th><th>Area</th><th>Finding</th></tr>')
    foreach ($f in @($a.Findings)) {
        $c = $col[[string]$f.Sev]; if ($null -eq $c) { $c = '#555' }
        [void]$sb.Append(('<tr><td style="color:{0};font-weight:bold">{1}</td><td>{2}</td><td>{3}' -f $c, ([string]$f.Sev).ToUpper(), (& $e $f.Cat), (& $e $f.Title)))
        if ([string]$f.Detail -ne '') { [void]$sb.Append(('<div class="d">{0}</div>' -f (& $e $f.Detail))) }
        if ([string]$f.Fix -ne '') { [void]$sb.Append(('<div class="f"><b>What to do:</b> {0}</div>' -f (& $e $f.Fix))) }
        [void]$sb.Append('</td></tr>')
    }
    [void]$sb.Append('</table><p class="d">Made by the Network tool. Read-only checks; intel lists compared on the PC (CISA KEV, endoflife.date, Spamhaus DROP, abuse.ch Feodo Tracker, FireHOL level 1, CVE list).</p></body></html>')
    [IO.File]::WriteAllText($dlg.FileName, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))
    $st.Summary = ('Report saved: ' + $dlg.FileName)
}

# ---------------------------------------------------------------- timer
# Finishes workers; every 2 minutes reads the network settings and compares them with the
# baseline; after each scan, alerts once about devices that are not approved.
function Update-NtSecurity {
    [CmdletBinding()]
    param([bool]$Visible = $false)
    $st = $script:Sec.State
    $ui = $script:Sec.UI
    if ($null -ne $script:Sec.Audit) {
        if (Test-NtWorkerDone $script:Sec.Audit) {
            $r = Complete-NtWorker $script:Sec.Audit
            $script:Sec.Audit = $null; $script:Sec.AuditSync = $null
            $ui.Run.Enabled = $true
            try { Complete-NtSecAudit -Result $r -NetKey ([string]$script:Sec.AuditKey) } catch { Write-NtLog -Level Error -Message ('Security audit: ' + $_.Exception.Message) }
        } elseif ($Visible) { $ui.Sum.Invalidate() }
    }
    if ($null -ne $script:Sec.IntelJob) {
        if (Test-NtWorkerDone $script:Sec.IntelJob) {
            $m = Complete-NtWorker $script:Sec.IntelJob
            $script:Sec.IntelJob = $null; $script:Sec.IntelSync = $null
            $ui.Intel.Enabled = $true; $ui.Cve.Enabled = $true
            try { $st.Settings['IntelLastUpdate'] = (Get-Date).ToString('o'); Save-NtAppSettings -State $st } catch { }
            $errs = @()
            if ($m -is [hashtable]) { foreach ($k in $m.Keys) { if ([string]$m[$k].Error -ne '') { $errs += $k } } }
            if (-not $script:Sec.IntelQuiet -or $errs.Count -gt 0) { $st.Summary = $(if ($errs.Count -gt 0) { 'Intel lists updated, failed: ' + ($errs -join ', ') } else { 'Intel lists updated' }) }
            $ui.Sum.Invalidate()
        } elseif ($Visible) { $ui.Sum.Invalidate() }
    }
    # another network: show its last audit
    $key = Get-NtSecNetKey
    if ($key -ne [string]$script:Sec.LastKey) { try { Import-NtSecLastAudit } catch { } }
    if (-not [bool]$st.Settings['SecWatch'] -or $key -eq '') { return }
    # network settings watch (local queries only)
    if ($null -ne $script:Sec.Watch) {
        if (Test-NtWorkerDone $script:Sec.Watch) {
            $snap = Complete-NtWorker $script:Sec.Watch
            $script:Sec.Watch = $null
            if ($null -ne $snap -and [string]$script:Sec.WatchKey -eq $key) {
                $base = Get-NtSecBaseline $key
                if ($null -eq $base) { Set-NtSecBaseline $key $snap }
                else {
                    foreach ($f in @(Compare-NtSecBaseline -Base $base -Now $snap)) {
                        if ($f.Sev -eq 'info' -or $script:Sec.Alerted.ContainsKey($f.Key)) { continue }
                        $script:Sec.Alerted[$f.Key] = $true
                        Add-NtAlert -State $st -Level $f.Sev -Text ('Security: ' + $f.Title)
                    }
                }
            }
        }
    } elseif ((Get-Date) -ge $script:Sec.NextWatch) {
        $script:Sec.NextWatch = (Get-Date).AddMinutes(2)
        $script:Sec.WatchKey = $key
        $script:Sec.Watch = Start-NtWorker -Runspace $st.Runspaces.SecWatch -Modules $script:SecModules -Command 'Get-NtSecSnapshot'
    }
    # unknown devices: once per device and session, after a scan, when you have approved some
    if ([int]$st.ScanNo -ne $script:Sec.LastScanNo) {
        $script:Sec.LastScanNo = [int]$st.ScanNo
        $appr = @(Get-NtApprovedMacs -NetKey $key)
        if ($appr.Count -gt 0) {
            foreach ($s in @($st.Topology.Subnets)) {
                foreach ($d in (@($s.Hosts) + $s.Hub)) {
                    if ($null -eq $d) { continue }
                    $mac = ([string]$d.Mac).ToUpperInvariant()
                    if ($mac -eq '' -or [string]$d.Role -eq 'This PC' -or $appr -contains $mac -or $script:Sec.Alerted.ContainsKey('dev:' + $mac)) { continue }
                    $script:Sec.Alerted['dev:' + $mac] = $true
                    $vend = ''
                    try { $vend = [string](Get-NtHostIntel -State $st -Device $d).Vendor } catch { }
                    Add-NtAlert -State $st -Level 'warn' -Text ('Unknown device on the network: {0} {1} {2} (approve it in LAN details if you know it)' -f [string]$d.IP, $mac, $vend)
                }
            }
        }
    }
    # optional daily update of the lists (not while paused or on public Wi-Fi)
    if ([bool]$st.Settings['IntelAutoUpdate'] -and (Get-Date) -ge $script:Sec.NextIntelAuto -and $null -eq $script:Sec.IntelJob -and -not $st.MonPaused -and -not $st.PublicMode) {
        $script:Sec.NextIntelAuto = (Get-Date).AddHours(1)
        $last = [DateTime]::MinValue
        try { $last = [DateTime]::Parse([string]$st.Settings['IntelLastUpdate']) } catch { }
        if (((Get-Date) - $last).TotalHours -ge 24) { Start-NtSecIntelUpdate $false $true }
    }
}

function Test-NtSecBusy { [CmdletBinding()] param() ($null -ne $script:Sec.Audit -or $null -ne $script:Sec.IntelJob) }

function Stop-NtSecurity {
    [CmdletBinding()]
    param()
    foreach ($w in @($script:Sec.Audit, $script:Sec.IntelJob, $script:Sec.Watch)) { try { if ($null -ne $w) { Stop-NtWorker $w } } catch { } }
    try { if ($null -ne $script:Sec.AuditSync) { $script:Sec.AuditSync.Cancel = $true } } catch { }
    try { if ($null -ne $script:Sec.IntelSync) { $script:Sec.IntelSync.Cancel = $true } } catch { }
}

Export-ModuleMember -Function New-NtSecurityTab, Update-NtSecurity, Start-NtSecAudit, Approve-NtSecDevice, Get-NtApprovedMacs, Test-NtSecBusy, Stop-NtSecurity, Start-NtSecIntelUpdate
