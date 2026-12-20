# NetTool.Settings
# All user options in one place: Data\settings.json, merged over defaults. Launch parameters that
# were given explicitly override the saved value for that session. The Settings tab edits them;
# "Save and apply" writes the file and calls $State.Hooks.ApplySettings (set by the main script).
# ASCII only.

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Import-Module (Join-Path $PSScriptRoot 'NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Render.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Theme.psm1') -DisableNameChecking

function Get-NtDefaultSettings {
    [ordered]@{
        ProbeHost        = '1.1.1.1'
        ScanInterval     = 30
        SpeedTestHours   = 24
        SubscribedDown   = 0
        SubscribedUp     = 0
        PingTargets      = 'router, 1.1.1.1, 8.8.8.8, google.com'
        TrayOnMinimize   = $false
        CloseToTray      = $true
        StartWithWindows = $false
        DesktopNotify    = $true
        DesktopMinLevel  = 'warn'
        QuietEnabled     = $false
        QuietFrom        = '23:00'
        QuietTo          = '07:00'
        Cat_Devices      = $true
        Cat_Outages      = $true
        Cat_Services     = $true
        Cat_Security     = $true
        Cat_Wifi         = $true
        Cat_Adapters     = $true
        Cat_Changes      = $true
        DiscordWebhook   = ''
        NtfyUrl          = ''
        NtfyToken        = ''
        RemoteMinLevel   = 'warn'
        DailySummary     = $true
        DailySummaryTime = '08:00'
        Theme            = 'amber'
        ThemeV           = 2
        CertWarnDays     = 21
        MqttEnabled      = $false
        MqttHost         = ''
        MqttPort         = 1883
        MqttUser         = ''
        MqttPassword     = ''
        MqttBaseTopic    = 'nettool'
        MqttDiscovery    = $true
        MqttInterval     = 30
        ExtraSubnets     = ''
        SyslogEnabled    = $false
        SyslogPort       = 514
        SyslogAlertLevel = 3
        SpikeAlerts      = $true
        MutedGroups      = ''
        AikoQuiet        = $false
        AikoGreeting     = $true
        Pins             = ''
        Schedules        = '[]'
        LastGreet        = ''
        WeeklyReport     = $false
        WeeklyDay        = 'Monday'
        WeeklyTime       = '08:00'
        LastWeekly       = ''
        BtWatch          = $false
        BtWatchMinutes   = 10
        PoeWatch         = $false
        PoeHost          = ''
        PoeCommunity     = 'public'
        PoeMinutes       = 5
        DhcpPoolStart    = 0
        DhcpPoolEnd      = 0
        PortWatchAlerts  = $true
        VpnWatch         = $true
        PublicModeAuto   = $true
        PublicModeWinPublic = $false
        PublicModeIgnore = ''
        ServiceBoardExtra = ''
        RebuildReminder  = $true
        AskOnNewNetwork  = $true
        UpdateCheck      = $true
        UpdateRepo       = ''
        UpdateSkip       = ''
        LastUpdateCheck  = ''
        WindowBounds     = ''
        WindowMode       = ''
        StartWindowMode  = 'Windowed'
        NativeTitleBar   = $false
        NotifyAsked      = $false
        UiZoom           = 100
        UiDensity        = 'Auto'
        SecWatch         = $true
        IntelAutoUpdate  = $false
        IntelLastUpdate  = ''
        MonitoredNetworks = ''
        PausedNetworks   = ''
        DashboardEnabled = $false
        DashboardPort    = 8787
        DashboardKey     = ''
        DashKeyV         = 0
        SyslogAllowFrom  = ''
    }
}

function Get-NtSettingsPath {
    param($State)
    $dir = [string]$State.Mon.RootDir
    if ($dir -eq '') { return '' }
    Join-Path $dir 'settings.json'
}

# Settings that are secrets: stored encrypted for this Windows user (DPAPI) in settings.json.
$script:SecretKeys = @('DiscordWebhook', 'NtfyUrl', 'NtfyToken', 'MqttPassword', 'DashboardKey', 'PoeCommunity')

# Loads settings.json over the defaults into $State.Settings. $Overrides: launch parameters.
function Initialize-NtAppSettings {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [hashtable]$Overrides = @{})
    $s = Get-NtDefaultSettings
    $f = Get-NtSettingsPath $State
    $o = $null
    try {
        if ($f -and (Test-Path -LiteralPath $f)) {
            $o = (Get-Content -Raw -LiteralPath $f) | ConvertFrom-Json
            foreach ($p in $o.PSObject.Properties) {
                if ($s.Contains($p.Name)) {
                    $def = $s[$p.Name]
                    if ($def -is [bool]) { $s[$p.Name] = [bool]$p.Value }
                    elseif ($def -is [int]) { $s[$p.Name] = ConvertTo-NtInt $p.Value $def }
                    else { $s[$p.Name] = $p.Value }
                }
            }
        }
    } catch {
        Write-NtLog -Level Warn -Message ('settings.json could not be read ({0}); using defaults' -f $_.Exception.Message)
    }
    # settings saved before amber became the default: "green" there just meant "the default"
    if ($null -ne $o -and $null -eq $o.PSObject.Properties['ThemeV'] -and [string]$s['Theme'] -eq 'green') { $s['Theme'] = 'amber' }
    $s['ThemeV'] = 2
    foreach ($k in @($Overrides.Keys)) { $s[$k] = $Overrides[$k] }
    # secrets: decrypt; older plain-text ones are encrypted at the next save
    foreach ($k in $script:SecretKeys) { if ($s.Contains($k)) { $s[$k] = Unprotect-NtSecret ([string]$s[$k]) } }
    $State.Settings = $s
    $s
}

function Save-NtAppSettings {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $f = Get-NtSettingsPath $State
    if (-not $f) { return }
    try {
        $dir = Split-Path -Parent $f
        if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
        $out = [ordered]@{}
        foreach ($k in @($State.Settings.Keys)) { $out[$k] = $State.Settings[$k] }
        foreach ($k in $script:SecretKeys) { if ($out.Contains($k)) { $out[$k] = Protect-NtSecret ([string]$out[$k]) } }
        [System.IO.File]::WriteAllText($f, ([pscustomobject]$out | ConvertTo-Json -Depth 3))
    } catch { Write-NtLog -Level Error -Message ('Could not save settings: {0}' -f $_.Exception.Message) }
}

# ============================================================================ Settings tab

$script:TS = $null
$script:Fields = New-Object System.Collections.ArrayList
$script:SetInputs = New-Object System.Collections.ArrayList

$script:Spec = @(
    @{ Group = 'GENERAL'; Note = 'Scanning, speed tests and the network itself' },
    @{ Section = 'GENERAL' },
    @{ Key = 'ProbeHost'; Label = 'Internet probe host (pinged every second)'; Type = 'text'; Width = 200 },
    @{ Key = 'ScanInterval'; Label = 'Auto-scan interval (seconds)'; Type = 'int'; Min = 10; Max = 3600 },
    @{ Key = 'SpeedTestHours'; Label = 'Automatic speed + loss test every (hours)'; Type = 'num'; Min = 1; Max = 720 },
    @{ Key = 'SubscribedDown'; Label = 'Subscribed download speed (Mbit/s, 0 = unknown)'; Type = 'num'; Min = 0; Max = 100000 },
    @{ Key = 'SubscribedUp'; Label = 'Subscribed upload speed (Mbit/s, 0 = unknown)'; Type = 'num'; Min = 0; Max = 100000 },
    @{ Key = 'CertWarnDays'; Label = 'Warn this many days before a watched certificate / domain expires'; Type = 'int'; Min = 1; Max = 365 },
    @{ Key = 'PingTargets'; Label = 'Ping graph targets (comma separated; "router" = your router)'; Type = 'text'; Width = 420 },
    @{ Section = 'NEW NETWORKS' },
    @{ Key = 'AskOnNewNetwork'; Label = 'Start paused on networks the tool has not monitored before (press start once to remember a network; a pause is remembered per network too)'; Type = 'bool' },
    @{ Section = 'OTHER SUBNETS / VLANS (scanned by ping through the router; no MAC addresses)' },
    @{ Key = 'ExtraSubnets'; Label = 'Extra ranges, comma separated (e.g. 192.168.20.0/24, 10.0.30.0/24; /22 - /30)'; Type = 'text'; Width = 380 },
    @{ Section = 'IP PLANNER (your router''s DHCP range, last number of the address; 0 = estimate)' },
    @{ Key = 'DhcpPoolStart'; Label = 'DHCP pool starts at .'; Type = 'int'; Min = 0; Max = 254 },
    @{ Key = 'DhcpPoolEnd'; Label = 'DHCP pool ends at .'; Type = 'int'; Min = 0; Max = 254 },
    @{ Group = 'WINDOW AND LOOK'; Note = 'Theme, size, start-up and the assistant' },
    @{ Section = 'WINDOW' },
    @{ Key = 'Theme'; Label = 'Colour theme (switches as soon as you pick one)'; Type = 'choice'; Items = @(Get-NtThemeNames) },
    @{ Key = 'UiZoom'; Label = 'UI size in % (also Ctrl+Plus / Ctrl+Minus; 100 = fitted to the screen and Windows scaling)'; Type = 'int'; Min = 70; Max = 160 },
    @{ Key = 'UiDensity'; Label = 'Layout: Auto (compact header on smaller screens), Comfortable or Compact'; Type = 'choice'; Items = @('Auto', 'Comfortable', 'Compact') },
    @{ Key = 'StartWindowMode'; Label = 'Start in (Windowed = the size and place it had; Alt+Enter switches any time)'; Type = 'choice'; Items = @('Windowed', 'Full screen') },
    @{ Key = 'NativeTitleBar'; Label = 'Use the Windows title bar and border instead of the tool''s own (restart the tool to apply)'; Type = 'bool' },
    @{ Key = 'TrayOnMinimize'; Label = 'Minimize to the tray instead of the taskbar'; Type = 'bool' },
    @{ Key = 'CloseToTray'; Label = 'Close button keeps it running in the tray'; Type = 'bool' },
    @{ Key = 'StartWithWindows'; Label = 'Start with Windows (minimized to the tray)'; Type = 'bool' },
    @{ Section = 'AIKO (assistant)' },
    @{ Key = 'AikoQuiet'; Label = 'Quiet AIKO: only speaks up about warnings, problems and speed tests'; Type = 'bool' },
    @{ Key = 'AikoGreeting'; Label = 'Morning greeting with how the night went'; Type = 'bool' },
    @{ Group = 'NOTIFICATIONS'; Note = 'Pop-ups, alert types, quiet hours, reports, phone' },
    @{ Section = 'NOTIFICATIONS' },
    @{ Key = 'DesktopNotify'; Label = 'Show Windows notifications (pop-ups) for alerts'; Type = 'bool' },
    @{ Key = 'DesktopMinLevel'; Label = 'Minimum level for pop-ups'; Type = 'choice'; Items = @('info', 'warn', 'bad') },
    @{ Key = 'QuietEnabled'; Label = 'Quiet hours (no pop-ups or phone alerts, except critical)'; Type = 'bool' },
    @{ Key = 'QuietFrom'; Label = 'Quiet from (HH:mm)'; Type = 'time' },
    @{ Key = 'QuietTo'; Label = 'Quiet until (HH:mm)'; Type = 'time' },
    @{ Key = 'Cat_Outages'; Label = 'Alerts about: outages (router / internet / DNS)'; Type = 'bool' },
    @{ Key = 'Cat_Devices'; Label = 'Alerts about: devices joining, leaving, moving'; Type = 'bool' },
    @{ Key = 'Cat_Security'; Label = 'Alerts about: security and network checks'; Type = 'bool' },
    @{ Key = 'Cat_Services'; Label = 'Alerts about: service checks'; Type = 'bool' },
    @{ Key = 'Cat_Wifi'; Label = 'Alerts about: Wi-Fi (signal, roaming, evil twin)'; Type = 'bool' },
    @{ Key = 'Cat_Adapters'; Label = 'Alerts about: network adapters (link speed, errors)'; Type = 'bool' },
    @{ Key = 'Cat_Changes'; Label = 'Alerts about: configuration changes (public IP, gateway, DNS...)'; Type = 'bool' },
    @{ Key = 'PortWatchAlerts'; Label = 'Alert when a known device opens a new port (e.g. a camera suddenly offers Telnet)'; Type = 'bool' },
    @{ Key = 'SpikeAlerts'; Label = 'Alert when there are 5+ lag spikes within 10 minutes'; Type = 'bool' },
    @{ Key = 'MutedGroups'; Label = 'No join / leave alerts for these groups (comma separated, e.g. Guests, IoT)'; Type = 'text'; Width = 300 },
    @{ Key = 'VpnWatch'; Label = 'Show VPN status and country in the status bar, alert when the VPN connects / drops'; Type = 'bool' },
    @{ Key = 'WeeklyReport'; Label = 'Weekly report: summary of the last 7 days to Discord / ntfy (also Data\Networks\<network>\weekly-reports.log)'; Type = 'bool' },
    @{ Key = 'WeeklyDay'; Label = 'Weekly report day'; Type = 'choice'; Items = @('Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday') },
    @{ Key = 'WeeklyTime'; Label = 'Weekly report at (HH:mm)'; Type = 'time' },
    @{ Key = 'DailySummary'; Label = 'Daily summary of yesterday to Discord / ntfy'; Type = 'bool' },
    @{ Key = 'DailySummaryTime'; Label = 'Daily summary at (HH:mm)'; Type = 'time' },
    @{ Section = 'NOTIFICATIONS: PHONE (Discord / ntfy)' },
    @{ Key = 'DiscordWebhook'; Label = 'Discord webhook URL'; Type = 'text'; Width = 520 },
    @{ Key = 'NtfyUrl'; Label = 'ntfy topic URL (e.g. https://ntfy.sh/your-secret-topic)'; Type = 'text'; Width = 420 },
    @{ Key = 'NtfyToken'; Label = 'ntfy access token (optional)'; Type = 'secret'; Width = 300 },
    @{ Key = 'RemoteMinLevel'; Label = 'Minimum level sent to the phone'; Type = 'choice'; Items = @('info', 'warn', 'bad') },
    @{ Group = 'SECURITY'; Note = 'Security audit, public Wi-Fi mode, Bluetooth watch' },
    @{ Section = 'SECURITY AUDIT' },
    @{ Key = 'SecWatch'; Label = 'Watch network settings (new IPv6 router, changed DNS / DHCP / router) and unknown devices - local checks only'; Type = 'bool' },
    @{ Key = 'IntelAutoUpdate'; Label = 'Update the intel lists once a day (fixed public lists; nothing about the LAN is sent)'; Type = 'bool' },
    @{ Section = 'PUBLIC WI-FI MODE (hotel, cafe, airport: no scanning of other people''s devices)' },
    @{ Key = 'PublicModeAuto'; Label = 'Switch on automatically on open Wi-Fi (no password) or behind a login page (captive portal)'; Type = 'bool' },
    @{ Key = 'PublicModeWinPublic'; Label = 'Also when Windows calls the network "Public" (many home networks are set to Public too)'; Type = 'bool' },
    @{ Key = 'PublicModeIgnore'; Label = 'Never on these networks (comma separated network names)'; Type = 'text'; Width = 320 },
    @{ Section = 'BLUETOOTH WATCH (listens only; needs a Bluetooth adapter)' },
    @{ Key = 'BtWatch'; Label = 'Listen for Bluetooth threats in the background (spam attacks, hacking gadgets, trackers following you)'; Type = 'bool' },
    @{ Key = 'BtWatchMinutes'; Label = 'Check every (minutes; each check listens for 15 s)'; Type = 'int'; Min = 2; Max = 240 },
    @{ Group = 'MONITORING'; Note = 'PoE switch and router logs' },
    @{ Section = 'POE WATCH (managed PoE switch with SNMP, read-only)' },
    @{ Key = 'PoeWatch'; Label = 'Alert when a PoE port stops delivering power (camera / access point lost power) or reports a fault'; Type = 'bool' },
    @{ Key = 'PoeHost'; Label = 'Switch IP address'; Type = 'text'; Width = 160 },
    @{ Key = 'PoeCommunity'; Label = 'SNMP community'; Type = 'text'; Width = 120 },
    @{ Key = 'PoeMinutes'; Label = 'Check every (minutes)'; Type = 'int'; Min = 1; Max = 120 },
    @{ Section = 'ROUTER LOGS (syslog: set the router''s remote log server to this PC''s IP)' },
    @{ Key = 'SyslogEnabled'; Label = 'Receive router logs (Windows may ask to allow it through the firewall)'; Type = 'bool' },
    @{ Key = 'SyslogPort'; Label = 'UDP port (514 is the standard)'; Type = 'int'; Min = 1; Max = 65535 },
    @{ Key = 'SyslogAlertLevel'; Label = 'Alert from level (0 emergency ... 3 error, 4 warning, 7 debug)'; Type = 'int'; Min = 0; Max = 7 },
    @{ Key = 'SyslogAllowFrom'; Label = 'Accept logs from the router and also from (IP addresses, comma separated; others are ignored)'; Type = 'text'; Width = 260 },
    @{ Group = 'INTEGRATIONS'; Note = 'Phone dashboard, Home Assistant / MQTT' },
    @{ Section = 'PHONE DASHBOARD (read-only page for phones on your Wi-Fi; link in the tray menu and the Log)' },
    @{ Key = 'DashboardEnabled'; Label = 'Serve the phone dashboard on the local network'; Type = 'bool' },
    @{ Key = 'DashboardPort'; Label = 'Port'; Type = 'int'; Min = 1024; Max = 65535 },
    @{ Key = 'DashboardKey'; Label = 'Secret part of the address (empty = new random one)'; Type = 'text'; Width = 160 },
    @{ Section = 'HOME ASSISTANT / MQTT (Prometheus: <dashboard link>/metrics while the phone dashboard is on)' },
    @{ Key = 'MqttEnabled'; Label = 'Publish to an MQTT broker'; Type = 'bool' },
    @{ Key = 'MqttHost'; Label = 'Broker address (e.g. 192.168.1.10 or homeassistant.local)'; Type = 'text'; Width = 220 },
    @{ Key = 'MqttPort'; Label = 'Port (plain MQTT, no TLS)'; Type = 'int'; Min = 1; Max = 65535 },
    @{ Key = 'MqttUser'; Label = 'User name (optional)'; Type = 'text'; Width = 160 },
    @{ Key = 'MqttPassword'; Label = 'Password (optional; stored in settings.json)'; Type = 'secret'; Width = 160 },
    @{ Key = 'MqttBaseTopic'; Label = 'Base topic'; Type = 'text'; Width = 160 },
    @{ Key = 'MqttDiscovery'; Label = 'Home Assistant auto-discovery (sensors appear by themselves)'; Type = 'bool' },
    @{ Key = 'MqttInterval'; Label = 'Publish every (seconds)'; Type = 'int'; Min = 10; Max = 3600 },
    @{ Group = 'UPDATES'; Note = 'GitHub updates and NETWORK_TOOL.exe' },
    @{ Section = 'UPDATES (GitHub)' },
    @{ Key = 'UpdateCheck'; Label = 'Check for updates after start (once a day): git pull if this folder is a git copy, else the latest release'; Type = 'bool' },
    @{ Key = 'UpdateRepo'; Label = 'GitHub repository for releases (owner/name; empty = the one built into the code)'; Type = 'text'; Width = 260 },
    @{ Section = 'NETWORK_TOOL.EXE' },
    @{ Key = 'RebuildReminder'; Label = 'Remind me to run Build-Exe.ps1 when the code is newer than NETWORK_TOOL.exe'; Type = 'bool' }
)

function New-NtSetRow {
    param([string]$Label, $Control)
    $row = New-Object System.Windows.Forms.FlowLayoutPanel
    $row.AutoSize = $true
    $row.WrapContents = $false
    $row.Margin = New-Object System.Windows.Forms.Padding(12, 2, 0, 2)
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $Label
    $l.Width = 460
    $l.Height = 24
    $l.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $row.Controls.Add($l)
    $row.Controls.Add($Control)
    $row
}

function New-NtSettingsTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $script:TS = $State
    $page = New-Object System.Windows.Forms.TabPage
    $page.Text = 'Settings'
    $page.BackColor = Get-NtColor 'Back'

    $bar = New-Object System.Windows.Forms.FlowLayoutPanel
    $bar.Dock = [System.Windows.Forms.DockStyle]::Top
    $bar.Height = 38
    $bar.Padding = New-Object System.Windows.Forms.Padding(6, 6, 6, 0)
    $bar.BackColor = Get-NtColor 'Node'
    $actions = @(
        @('Save and apply', 'save'), @('Undo changes', 'reload'), @('Test Discord', 'discord'), @('Test ntfy', 'ntfy'), @('Test MQTT', 'mqtt'),
        @('Send daily summary now', 'summary'), @('Send weekly report now', 'weekly'), @('Open settings.json', 'file'), @('Back up...', 'backup'), @('Restore...', 'restore')
    )
    $script:SetActions = $actions
    foreach ($a in $actions) {
        $b = New-Object System.Windows.Forms.Button
        $b.Text = [string]$a[0]
        $b.AutoSize = $true
        $b.Height = 26
        $b.Margin = New-Object System.Windows.Forms.Padding(6, 0, 0, 0)
        $b.Tag = [string]$a[1]
        $b.Add_Click({
            param($sender, $e)
            try { Invoke-NtSettingsAction -Action ([string]$sender.Tag) }
            catch { Write-NtLog -Level Error -Message ('Settings: {0}' -f $_.Exception.Message); Set-NtSettingsStatus ('Error: ' + $_.Exception.Message) }
        })
        $bar.Controls.Add($b)
    }
    $status = New-Object System.Windows.Forms.Label
    $status.AutoSize = $true
    $status.Margin = New-Object System.Windows.Forms.Padding(14, 6, 0, 0)
    $bar.Controls.Add($status)

    $flow = New-Object System.Windows.Forms.FlowLayoutPanel
    $flow.Dock = [System.Windows.Forms.DockStyle]::Fill
    $flow.FlowDirection = [System.Windows.Forms.FlowDirection]::TopDown
    $flow.WrapContents = $false
    $flow.AutoScroll = $true
    $flow.BackColor = Get-NtColor 'Back'

    # categories on the left (GENERAL, WINDOW AND LOOK, NOTIFICATIONS ...); the page shows the
    # settings of the chosen category
    $script:SetGroups = New-Object System.Collections.ArrayList
    $script:SetGroupCtls = @{}
    $curSection = ''
    $curGroup = ''
    foreach ($f in $script:Spec) {
        if ($f.ContainsKey('Group')) {
            $curGroup = [string]$f.Group
            [void]$script:SetGroups.Add(@{ Name = $curGroup; Note = [string]$f.Note })
            $script:SetGroupCtls[$curGroup] = New-Object System.Collections.ArrayList
            $gh = New-Object System.Windows.Forms.Label
            $gh.Text = ('{0}  -  {1}' -f $curGroup, [string]$f.Note)
            $gh.AutoSize = $true
            $gh.Margin = New-Object System.Windows.Forms.Padding(8, 10, 0, 2)
            $gh.ForeColor = Get-NtColor 'Sub'
            $gh.Tag = 'group'
            $flow.Controls.Add($gh)
            [void]$script:SetGroupCtls[$curGroup].Add($gh)
            continue
        }
        if ($f.ContainsKey('Section')) {
            $curSection = [string]$f.Section
            $h = New-Object System.Windows.Forms.Label
            $h.Text = ('> ' + $f.Section)
            $h.AutoSize = $true
            $h.Margin = New-Object System.Windows.Forms.Padding(8, 14, 0, 4)
            $h.ForeColor = Get-NtColor 'Text'
            $h.Tag = 'section'
            $flow.Controls.Add($h)
            if ($curGroup -ne '') { [void]$script:SetGroupCtls[$curGroup].Add($h) }
            continue
        }
        $ctl = $null
        switch ([string]$f.Type) {
            'bool' {
                $ctl = New-Object System.Windows.Forms.CheckBox
                $ctl.Text = ''
                $ctl.AutoSize = $true
                $ctl.Margin = New-Object System.Windows.Forms.Padding(0, 4, 0, 0)
            }
            'choice' {
                $ctl = New-Object System.Windows.Forms.ComboBox
                $ctl.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
                foreach ($i in $f.Items) { [void]$ctl.Items.Add($i) }
                $ctl.Width = 120
                [void]$script:SetInputs.Add($ctl)
            }
            default {
                $ctl = New-Object System.Windows.Forms.TextBox
                $w = 120
                if ($f.ContainsKey('Width')) { $w = [int]$f.Width }
                $ctl.Width = $w
                if ([string]$f.Type -eq 'secret') { $ctl.UseSystemPasswordChar = $true }
                [void]$script:SetInputs.Add($ctl)
            }
        }
        # the colour theme switches as soon as it is picked (and is saved), no "Save and apply" needed
        if ([string]$f.Key -eq 'Theme') {
            $ctl.Add_SelectedIndexChanged({
                param($sender, $e)
                try {
                    $want = ([string]$sender.SelectedItem).ToLower()
                    if ($want -eq '' -or $want -eq (Get-NtThemeName)) { return }
                    $script:TS.Settings['Theme'] = $want
                    Save-NtAppSettings -State $script:TS
                    $h = $script:TS.Hooks.Theme
                    if ($null -ne $h) { & $h $want }
                } catch { Write-NtLog -Level Warn -Message ('Theme: ' + $_.Exception.Message) }
            })
        }
        $row = New-NtSetRow ([string]$f.Label) $ctl
        $flow.Controls.Add($row)
        if ($curGroup -ne '') { [void]$script:SetGroupCtls[$curGroup].Add($row) }
        [void]$script:Fields.Add(@{ Spec = $f; Control = $ctl; Row = $row; Section = $curSection; Group = $curGroup })
    }
    $note = New-Object System.Windows.Forms.Label
    $note.AutoSize = $true
    $note.MaximumSize = New-Object System.Drawing.Size(900, 0)
    $note.Margin = New-Object System.Windows.Forms.Padding(12, 16, 0, 16)
    $note.Text = ('Phone alerts: for Discord, create a webhook under Server settings > Integrations > Webhooks and paste its URL. ' +
        'For ntfy, install the ntfy app, subscribe to a hard-to-guess topic name and paste https://ntfy.sh/<that topic> here ' +
        '(anyone who knows the topic name can read it). Settings are stored in Data\settings.json next to the script.')
    $flow.Controls.Add($note)
    if ($script:SetGroupCtls.ContainsKey('NOTIFICATIONS')) { [void]$script:SetGroupCtls['NOTIFICATIONS'].Add($note) }

    $cats = New-Object System.Windows.Forms.ListBox
    $cats.Dock = [System.Windows.Forms.DockStyle]::Left
    $cats.Width = 200
    $cats.BorderStyle = [System.Windows.Forms.BorderStyle]::None
    $cats.IntegralHeight = $false
    $cats.DrawMode = [System.Windows.Forms.DrawMode]::OwnerDrawFixed
    $cats.ItemHeight = 30
    $cats.BackColor = Get-NtColor 'Node'
    $cats.ForeColor = Get-NtColor 'Text'
    foreach ($g in $script:SetGroups) { [void]$cats.Items.Add([string]$g.Name) }
    $cats.Add_DrawItem({
        param($sender, $e)
        try {
            if ($e.Index -lt 0) { return }
            $sel = (($e.State -band [System.Windows.Forms.DrawItemState]::Selected) -ne 0)
            $bg = Get-NtColor 'Node'; $fg = Get-NtColor 'Text'
            if ($sel) { $bg = Get-NtColor 'Text'; $fg = Get-NtColor 'Back' }
            $b = New-Object System.Drawing.SolidBrush($bg)
            try { $e.Graphics.FillRectangle($b, $e.Bounds) } finally { $b.Dispose() }
            $rc = [System.Drawing.Rectangle]::new(($e.Bounds.X + 12), $e.Bounds.Y, [Math]::Max(1, $e.Bounds.Width - 14), $e.Bounds.Height)
            [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, ([string]$sender.Items[$e.Index]), $sender.Font, $rc, $fg,
                ([System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::Left -bor [System.Windows.Forms.TextFormatFlags]::EndEllipsis))
        } catch { }
    })
    $cats.Add_SelectedIndexChanged({ param($sender, $e) try { if ($sender.SelectedIndex -ge 0) { Show-NtSettingsGroup ([string]$sender.Items[$sender.SelectedIndex]) } } catch { } })
    $gap = New-Object System.Windows.Forms.Panel
    $gap.Dock = [System.Windows.Forms.DockStyle]::Left
    $gap.Width = 1
    $gap.BackColor = Get-NtColor 'Line'

    $page.Controls.Add($flow)
    $page.Controls.Add($gap)
    $page.Controls.Add($cats)
    $page.Controls.Add($bar)
    $State.SettingsUi = @{ Page = $page; Status = $status; Flow = $flow; Cats = $cats }
    Read-NtSettingsIntoUi
    if ($cats.Items.Count -gt 0) { $cats.SelectedIndex = 0 }
    $page
}

# Shows the settings of one category (the others are hidden; nothing is lost or reset).
function Show-NtSettingsGroup {
    [CmdletBinding()]
    param([string]$Name)
    $ui = $script:TS.SettingsUi
    if ($null -eq $ui -or -not $script:SetGroupCtls.ContainsKey($Name)) { return }
    $flow = $ui.Flow
    $flow.SuspendLayout()
    try {
        foreach ($g in $script:SetGroupCtls.Keys) {
            $vis = ($g -eq $Name)
            # set every time: Visible reads false while the page itself is not shown yet
            foreach ($c in $script:SetGroupCtls[$g]) { $c.Visible = $vis }
        }
    } finally { $flow.ResumeLayout() }
    $script:SetGroupShown = $Name
    $script:NavSetting = $Name
    try { $flow.AutoScrollPosition = New-Object System.Drawing.Point(0, 0) } catch { }
    $i = $ui.Cats.Items.IndexOf($Name)
    if ($i -ge 0 -and $ui.Cats.SelectedIndex -ne $i) { $ui.Cats.SelectedIndex = $i }
}

# ============================================================================ search (Ctrl+L)

# Extra words people might type for a setting (matched against "section key label").
$script:SetWords = @{
    'NOTIFICATIONS'         = 'notifications notification popup pop-up toast balloon alerts windows categories types what to alert quiet report summary weekly daily spikes groups mute port watch vpn'
    'NOTIFICATIONS: PHONE'  = 'phone push notifications alerts mobile remote discord ntfy'
    'PHONE DASHBOARD'       = 'phone mobile web page dashboard browser'
    'HOME ASSISTANT / MQTT' = 'home assistant mqtt smart home prometheus grafana'
    'BLUETOOTH WATCH'       = 'bluetooth ble tracker airtag flipper'
    'OTHER SUBNETS / VLANS' = 'vlan subnet range network extra iot guest'
    'IP PLANNER'            = 'dhcp pool range addresses'
    'WINDOW'                = 'window appearance look tray startup'
    'GENERAL'               = 'general basic'
    'Theme'                 = 'colour color theme dark light night amber green blue cyan red white synthwave solarized nord dracula paper look appearance'
    'StartWithWindows'      = 'autostart startup boot login launch'
    'TrayOnMinimize'        = 'tray background hide minimise'
    'CloseToTray'           = 'tray background exit quit close'
    'QuietEnabled'          = 'quiet hours do not disturb night silent mute'
    'SubscribedDown'        = 'plan subscription isp contract internet speed'
    'SubscribedUp'          = 'plan subscription isp contract internet speed'
    'ProbeHost'             = 'ping probe internet check host'
    'ScanInterval'          = 'scan interval refresh how often'
    'SpeedTestHours'        = 'speed test automatic schedule'
    'DiscordWebhook'        = 'discord webhook'
    'NtfyUrl'               = 'ntfy push'
    'CertWarnDays'          = 'certificate ssl tls https domain expiry expire'
    'ROUTER LOGS'           = 'syslog router log logs remote logging'
    'AIKO'                  = 'aiko assistant character mascot quiet greeting talk chatty'
    'PingTargets'           = 'ping graph targets latency'
}

# One entry per setting for the Ctrl+L palette: Key, Label, Section, Search (lower case words).
function Get-NtSettingsCatalog {
    [CmdletBinding()]
    param()
    foreach ($fld in $script:Fields) {
        $k = [string]$fld.Spec.Key
        $sec = [string]$fld.Section
        $short = ($sec -replace '\s*\(.*$', '').Trim()
        $extra = ''
        foreach ($w in $script:SetWords.Keys) { if ($w -eq $k -or $w -eq $short) { $extra += ' ' + $script:SetWords[$w] } }
        [pscustomobject]@{ Key = $k; Label = [string]$fld.Spec.Label; Section = $short; Search = ('setting settings {0} {1} {2} {3}' -f $short, $k, $fld.Spec.Label, $extra).ToLower() }
    }
}

# The buttons on top of the Settings tab (label, action) for the palette.
function Get-NtSettingsActions {
    [CmdletBinding()]
    param()
    # full sentences for the search list (the buttons themselves are short, "Back up..." etc.)
    $long = @{
        save = 'Save and apply the settings'; reload = 'Undo unsaved changes'
        discord = 'Send a test message to Discord'; ntfy = 'Send a test message to ntfy'; mqtt = 'Test the connection to the MQTT broker'
        summary = 'Send the daily summary now'; weekly = 'Send the weekly report now'; file = 'Open settings.json in Notepad'
        backup = 'Back up all data and settings to a zip file (you pick where)'; restore = 'Restore data and settings from a backup zip (you pick the file)'
    }
    foreach ($a in @($script:SetActions)) {
        $t = [string]$a[0]
        if ($long.ContainsKey([string]$a[1])) { $t = [string]$long[[string]$a[1]] }
        [pscustomobject]@{ Text = $t; Action = [string]$a[1] }
    }
}

function Invoke-NtSettingsButton {
    [CmdletBinding()]
    param([string]$Action)
    try { Invoke-NtSettingsAction -Action $Action }
    catch { Write-NtLog -Level Error -Message ('Settings: {0}' -f $_.Exception.Message); Set-NtSettingsStatus ('Error: ' + $_.Exception.Message) }
}

$script:Hl = $null
$script:NavSetting = ''

# For the address bar: the setting last jumped to with Ctrl+L ('' when none).
function Get-NtSettingsNavText { $script:NavSetting }

# Scrolls to a setting, puts the cursor in it and flashes its row for about 3 seconds.
function Show-NtSetting {
    [CmdletBinding()]
    param([string]$Key)
    $fld = $null
    foreach ($x in $script:Fields) { if ([string]$x.Spec.Key -eq $Key) { $fld = $x; break } }
    if ($null -eq $fld) { return }
    $ui = $script:TS.SettingsUi
    if ([string]$fld.Group -ne '' -and [string]$fld.Group -ne [string]$script:SetGroupShown) { Show-NtSettingsGroup ([string]$fld.Group) }
    $script:NavSetting = ('{0} > {1}' -f (([string]$fld.Section -replace '\s*\(.*$', '').Trim()), [string]$fld.Spec.Label)
    Stop-NtSettingHighlight
    try { $ui.Flow.ScrollControlIntoView($fld.Row) } catch { }
    try { [void]$fld.Control.Focus() } catch { }
    $row = $fld.Row
    $script:Hl = @{ Row = $row; Back = $row.BackColor; Fore = $row.Controls[0].ForeColor; N = 0; Timer = (New-Object System.Windows.Forms.Timer) }
    $script:Hl.Timer.Interval = 300
    $script:Hl.Timer.Add_Tick({
        try {
            $h = $script:Hl
            if ($null -eq $h) { return }
            $h.N = [int]$h.N + 1
            # on - off - on - off - on, then steady on for the rest, then back to normal
            $on = ($h.N -le 5 -and ($h.N % 2) -eq 1) -or ($h.N -gt 5 -and $h.N -lt 11)
            if ($h.N -ge 11) { Stop-NtSettingHighlight; return }
            if ($on) { $h.Row.BackColor = Get-NtColor 'Text'; $h.Row.Controls[0].ForeColor = Get-NtColor 'Back' }
            else { $h.Row.BackColor = $h.Back; $h.Row.Controls[0].ForeColor = $h.Fore }
        } catch { }
    })
    $row.BackColor = Get-NtColor 'Text'
    $row.Controls[0].ForeColor = Get-NtColor 'Back'
    $script:Hl.Timer.Start()
}

function Stop-NtSettingHighlight {
    $h = $script:Hl
    if ($null -eq $h) { return }
    $script:Hl = $null
    try { $h.Timer.Stop(); $h.Timer.Dispose() } catch { }
    try { $h.Row.BackColor = $h.Back; $h.Row.Controls[0].ForeColor = $h.Fore } catch { }
}

function Set-NtSettingsStatus {
    param([string]$Text)
    if ($null -ne $script:TS.SettingsUi) { $script:TS.SettingsUi.Status.Text = $Text }
}

function Read-NtSettingsIntoUi {
    $s = $script:TS.Settings
    foreach ($fld in $script:Fields) {
        $k = [string]$fld.Spec.Key
        $c = $fld.Control
        $v = $s[$k]
        switch ([string]$fld.Spec.Type) {
            'bool'   { $c.Checked = [bool]$v }
            'choice' { $i = $c.Items.IndexOf([string]$v); if ($i -lt 0) { $i = 1 }; $c.SelectedIndex = $i }
            default  { $c.Text = [string]$v }
        }
    }
}

# Reads the form; returns an error text or ''.
function Write-NtSettingsFromUi {
    $s = $script:TS.Settings
    $errors = New-Object System.Collections.ArrayList
    foreach ($fld in $script:Fields) {
        $f = $fld.Spec
        $k = [string]$f.Key
        $c = $fld.Control
        switch ([string]$f.Type) {
            'bool'   { $s[$k] = [bool]$c.Checked }
            'choice' { $s[$k] = [string]$c.SelectedItem }
            'int' {
                $v = 0
                if ([int]::TryParse(([string]$c.Text).Trim(), [ref]$v) -and $v -ge [int]$f.Min -and $v -le [int]$f.Max) { $s[$k] = $v }
                else { [void]$errors.Add(('{0}: whole number {1}-{2}' -f $f.Label, $f.Min, $f.Max)) }
            }
            'num' {
                $v = 0.0
                $t = ([string]$c.Text).Trim().Replace(',', '.')
                if ([double]::TryParse($t, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$v) -and $v -ge [double]$f.Min -and $v -le [double]$f.Max) { $s[$k] = $v }
                else { [void]$errors.Add(('{0}: number {1}-{2}' -f $f.Label, $f.Min, $f.Max)) }
            }
            'time' {
                $t = ([string]$c.Text).Trim()
                if ($t -match '^([01]?\d|2[0-3]):[0-5]\d$') { $s[$k] = $t } else { [void]$errors.Add(('{0}: use HH:mm' -f $f.Label)) }
            }
            default {
                $t = ([string]$c.Text).Trim()
                if ($k -eq 'DiscordWebhook' -and $t -ne '' -and $t -notmatch '^https://(discord|discordapp)\.com/api/webhooks/') { [void]$errors.Add('Discord webhook URL must start with https://discord.com/api/webhooks/') }
                elseif ($k -eq 'NtfyUrl' -and $t -ne '' -and $t -notmatch '^https?://[^/]+/[^/\s]+$') { [void]$errors.Add('ntfy URL must look like https://ntfy.sh/your-topic') }
                elseif ($k -eq 'ProbeHost' -and $t -eq '') { [void]$errors.Add('Probe host cannot be empty') }
                else { $s[$k] = $t }
            }
        }
    }
    ($errors.ToArray() -join '; ')
}

# ============================================================================ backup / restore

# Zips the Data folder (settings, labels, inventory, history, timeline, Wi-Fi / AP data ...)
# without packet captures and old backups. Returns the number of files.
function Export-NtBackup {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][string]$Path)
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $dir = [string]$State.Mon.RootDir
    if ($null -ne $State.Hooks -and $null -ne $State.Hooks.FlushData) { try { & $State.Hooks.FlushData } catch { } }
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force }
    $zip = [System.IO.Compression.ZipFile]::Open($Path, [System.IO.Compression.ZipArchiveMode]::Create)
    $n = 0
    try {
        $root = (Resolve-Path -LiteralPath $dir).Path.TrimEnd('\') + '\'
        foreach ($f in @(Get-ChildItem -LiteralPath $dir -Recurse -File -ErrorAction SilentlyContinue)) {
            $rel = $f.FullName.Substring($root.Length)
            if ($rel -match '^(captures|backups)\\' -or $rel -like '*.etl' -or $rel -like '*.pcapng') { continue }
            try {
                # copy through a shared read so files the tool is writing can still be backed up
                $entry = $zip.CreateEntry(($rel -replace '\\', '/'), [System.IO.Compression.CompressionLevel]::Optimal)
                $es = $entry.Open()
                try {
                    $fs = New-Object System.IO.FileStream($f.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
                    try { $fs.CopyTo($es) } finally { $fs.Dispose() }
                } finally { $es.Dispose() }
                $n++
            } catch { Write-NtLog -Level Warn -Message ('Backup skipped {0}: {1}' -f $rel, $_.Exception.Message) }
        }
        $m = $zip.CreateEntry('backup-info.txt')
        $w = New-Object System.IO.StreamWriter($m.Open())
        try { $w.WriteLine(('Network tool backup {0} from {1}, {2} files' -f (Get-Date).ToString('yyyy-MM-dd HH:mm'), [Environment]::MachineName, $n)) } finally { $w.Dispose() }
    } finally { $zip.Dispose() }
    Write-NtLog ('Backup written: {0} ({1} files)' -f $Path, $n)
    $n
}

# Restores a backup zip into the Data folder (after saving the current data as a backup too).
# Returns '' on success or an error text. The caller restarts the tool afterwards.
function Import-NtBackup {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][string]$Path)
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $dir = [string]$State.Mon.RootDir
    $zip = $null
    try { $zip = [System.IO.Compression.ZipFile]::OpenRead($Path) } catch { return ('cannot open the file: ' + $_.Exception.Message) }
    try {
        $names = @($zip.Entries | ForEach-Object { $_.FullName })
        if (-not ($names -contains 'settings.json' -or $names -contains 'devices.json' -or $names -contains 'backup-info.txt')) { return 'this is not a Network tool backup' }
        $safeDir = Join-Path $dir 'backups'
        if (-not (Test-Path -LiteralPath $safeDir)) { [void](New-Item -ItemType Directory -Path $safeDir -Force) }
        [void](Export-NtBackup -State $State -Path (Join-Path $safeDir ('before-restore_{0}.zip' -f (Get-Date).ToString('yyyy-MM-dd_HHmmss'))))
        $full = (Resolve-Path -LiteralPath $dir).Path.TrimEnd('\') + '\'
        foreach ($e in $zip.Entries) {
            if ($e.FullName -eq 'backup-info.txt' -or $e.Name -eq '') { continue }
            $target = [System.IO.Path]::GetFullPath((Join-Path $dir ($e.FullName -replace '/', '\')))
            if (-not $target.StartsWith($full, [StringComparison]::OrdinalIgnoreCase)) { continue }      # no paths outside Data
            $tdir = Split-Path -Parent $target
            if (-not (Test-Path -LiteralPath $tdir)) { [void](New-Item -ItemType Directory -Path $tdir -Force) }
            [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e, $target, $true)
        }
    } catch { return $_.Exception.Message } finally { $zip.Dispose() }
    Write-NtLog ('Backup restored from {0}' -f $Path)
    ''
}

function Invoke-NtSettingsAction {
    param([string]$Action)
    $st = $script:TS
    switch ($Action) {
        'reload' { Read-NtSettingsIntoUi; Set-NtSettingsStatus 'Changes undone.' }
        'backup' {
            $dlg = New-Object System.Windows.Forms.SaveFileDialog
            $dlg.Filter = 'Backup (zip)|*.zip'
            $dlg.FileName = ('network-tool-backup_{0}_{1}.zip' -f [Environment]::MachineName, (Get-Date).ToString('yyyy-MM-dd'))
            if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
            $n = Export-NtBackup -State $st -Path $dlg.FileName
            Set-NtSettingsStatus ('Backup saved ({0} files): {1}' -f $n, $dlg.FileName)
        }
        'restore' {
            $dlg = New-Object System.Windows.Forms.OpenFileDialog
            $dlg.Filter = 'Backup (zip)|*.zip'
            if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
            $ans = [System.Windows.Forms.MessageBox]::Show('Replace the current settings, labels, history and other data with this backup? The current data is saved to Data\backups first, and the tool restarts.', 'Restore backup', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning)
            if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { return }
            if ($null -ne $st.Hooks -and $null -ne $st.Hooks.PauseAll) { & $st.Hooks.PauseAll }
            $err = Import-NtBackup -State $st -Path $dlg.FileName
            if ($err -ne '') { Set-NtSettingsStatus ('Restore failed: ' + $err); if ($null -ne $st.Hooks.ResumeAll) { & $st.Hooks.ResumeAll }; return }
            $st.SkipSave = $true
            & $st.Hooks.Restart
        }
        'file' {
            Save-NtAppSettings -State $st
            Start-Process -FilePath 'notepad.exe' -ArgumentList ('"{0}"' -f (Get-NtSettingsPath $st))
        }
        default {
            $err = Write-NtSettingsFromUi
            if ($err -ne '') { Set-NtSettingsStatus ('Not saved: ' + $err); return }
            Save-NtAppSettings -State $st
            if ($null -ne $st.Hooks -and $null -ne $st.Hooks.ApplySettings) { & $st.Hooks.ApplySettings }
            switch ($Action) {
                'save'    { Set-NtSettingsStatus ('Saved and applied at {0}.' -f (Get-Date).ToString('HH:mm:ss')) }
                'discord' { & $st.Hooks.TestRemote 'discord'; Set-NtSettingsStatus 'Test message sent to Discord (see the Log tab if it does not arrive).' }
                'ntfy'    { & $st.Hooks.TestRemote 'ntfy'; Set-NtSettingsStatus 'Test message sent to ntfy (see the Log tab if it does not arrive).' }
                'summary' { & $st.Hooks.SendSummary; Set-NtSettingsStatus 'Daily summary sent.' }
                'weekly'  { & $st.Hooks.SendWeekly; Set-NtSettingsStatus 'Weekly report sent.' }
                'mqtt'    {
                    Set-NtSettingsStatus 'Publishing to the MQTT broker...'
                    [System.Windows.Forms.Application]::DoEvents()
                    $merr = Test-NtMqtt -State $st
                    if ([string]$merr -eq '') { Set-NtSettingsStatus 'MQTT OK: published. In Home Assistant look for the device "Network tool <PC name>".' }
                    else { Set-NtSettingsStatus ('MQTT failed: ' + $merr) }
                }
            }
        }
    }
}

# Call after the theme pass so text boxes and drop-downs stand out.
function Set-NtSettingsInputStyle {
    [CmdletBinding()]
    param()
    $fill = Get-NtColor 'Input'
    foreach ($c in $script:SetInputs) {
        try {
            $c.BackColor = $fill
            $c.ForeColor = Get-NtColor 'Text'
            $c.Font = New-NtThemeFont 9.5
            if ($c -is [System.Windows.Forms.TextBox]) { $c.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle }
            if ($c -is [System.Windows.Forms.ComboBox]) { $c.FlatStyle = [System.Windows.Forms.FlatStyle]::Standard }
        } catch { }
    }
    $page = $script:TS.SettingsUi.Page
    foreach ($ctl in $page.Controls) {
        if ($ctl -is [System.Windows.Forms.FlowLayoutPanel] -and $ctl.FlowDirection -eq [System.Windows.Forms.FlowDirection]::TopDown) {
            foreach ($child in $ctl.Controls) {
                if ([string]$child.Tag -eq 'section') { $child.Font = New-NtThemeFont 10 $true; $child.ForeColor = Get-NtColor 'Text' }
            }
        }
    }
}

# Refresh the form from $State.Settings (e.g. after the tray menu changed an option).
function Update-NtSettingsUi {
    [CmdletBinding()]
    param()
    Read-NtSettingsIntoUi
}

Export-ModuleMember -Function Show-NtSettingsGroup, Get-NtSettingsNavText, Get-NtSettingsCatalog, Get-NtSettingsActions, Invoke-NtSettingsButton, Show-NtSetting, Export-NtBackup, Import-NtBackup, Get-NtDefaultSettings, Initialize-NtAppSettings, Save-NtAppSettings, New-NtSettingsTab, Set-NtSettingsInputStyle, Update-NtSettingsUi
