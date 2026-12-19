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
        MinimizeToTray   = $true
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
        Theme            = 'green'
    }
}

function Get-NtSettingsPath {
    param($State)
    $dir = [string]$State.Mon.DataDir
    if ($dir -eq '') { return '' }
    Join-Path $dir 'settings.json'
}

# Loads settings.json over the defaults into $State.Settings. $Overrides: launch parameters.
function Initialize-NtAppSettings {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [hashtable]$Overrides = @{})
    $s = Get-NtDefaultSettings
    $f = Get-NtSettingsPath $State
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
    foreach ($k in @($Overrides.Keys)) { $s[$k] = $Overrides[$k] }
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
        [System.IO.File]::WriteAllText($f, ([pscustomobject]$State.Settings | ConvertTo-Json -Depth 3))
    } catch { Write-NtLog -Level Error -Message ('Could not save settings: {0}' -f $_.Exception.Message) }
}

# ============================================================================ Settings tab

$script:TS = $null
$script:Fields = New-Object System.Collections.ArrayList
$script:SetInputs = New-Object System.Collections.ArrayList

$script:Spec = @(
    @{ Section = 'GENERAL' },
    @{ Key = 'ProbeHost'; Label = 'Internet probe host (pinged every second)'; Type = 'text'; Width = 200 },
    @{ Key = 'ScanInterval'; Label = 'Auto-scan interval (seconds)'; Type = 'int'; Min = 10; Max = 3600 },
    @{ Key = 'SpeedTestHours'; Label = 'Automatic speed + loss test every (hours)'; Type = 'num'; Min = 1; Max = 720 },
    @{ Key = 'SubscribedDown'; Label = 'Subscribed download speed (Mbit/s, 0 = unknown)'; Type = 'num'; Min = 0; Max = 100000 },
    @{ Key = 'SubscribedUp'; Label = 'Subscribed upload speed (Mbit/s, 0 = unknown)'; Type = 'num'; Min = 0; Max = 100000 },
    @{ Key = 'PingTargets'; Label = 'Ping graph targets (comma separated; "router" = your router)'; Type = 'text'; Width = 420 },
    @{ Section = 'WINDOW' },
    @{ Key = 'Theme'; Label = 'Colour theme (CRT phosphor; the tool restarts to apply it)'; Type = 'choice'; Items = @('green', 'amber', 'blue', 'white') },
    @{ Key = 'MinimizeToTray'; Label = 'Minimize to the tray'; Type = 'bool' },
    @{ Key = 'CloseToTray'; Label = 'Close button keeps it running in the tray'; Type = 'bool' },
    @{ Key = 'StartWithWindows'; Label = 'Start with Windows (minimized to the tray)'; Type = 'bool' },
    @{ Section = 'DESKTOP NOTIFICATIONS' },
    @{ Key = 'DesktopNotify'; Label = 'Show Windows notifications for alerts'; Type = 'bool' },
    @{ Key = 'DesktopMinLevel'; Label = 'Minimum level for notifications'; Type = 'choice'; Items = @('info', 'warn', 'bad') },
    @{ Key = 'QuietEnabled'; Label = 'Quiet hours (no pop-ups or phone alerts, except critical)'; Type = 'bool' },
    @{ Key = 'QuietFrom'; Label = 'Quiet from (HH:mm)'; Type = 'time' },
    @{ Key = 'QuietTo'; Label = 'Quiet until (HH:mm)'; Type = 'time' },
    @{ Section = 'ALERT TYPES (desktop and phone)' },
    @{ Key = 'Cat_Outages'; Label = 'Outages (router / internet / DNS)'; Type = 'bool' },
    @{ Key = 'Cat_Devices'; Label = 'Devices joining, leaving, moving'; Type = 'bool' },
    @{ Key = 'Cat_Security'; Label = 'Security and network checks'; Type = 'bool' },
    @{ Key = 'Cat_Services'; Label = 'Service checks'; Type = 'bool' },
    @{ Key = 'Cat_Wifi'; Label = 'Wi-Fi (signal, roaming, evil twin)'; Type = 'bool' },
    @{ Key = 'Cat_Adapters'; Label = 'Network adapters (link speed, errors)'; Type = 'bool' },
    @{ Key = 'Cat_Changes'; Label = 'Configuration changes (public IP, gateway, DNS...)'; Type = 'bool' },
    @{ Section = 'PHONE / REMOTE ALERTS' },
    @{ Key = 'DiscordWebhook'; Label = 'Discord webhook URL'; Type = 'text'; Width = 520 },
    @{ Key = 'NtfyUrl'; Label = 'ntfy topic URL (e.g. https://ntfy.sh/your-secret-topic)'; Type = 'text'; Width = 420 },
    @{ Key = 'NtfyToken'; Label = 'ntfy access token (optional)'; Type = 'secret'; Width = 300 },
    @{ Key = 'RemoteMinLevel'; Label = 'Minimum level sent to the phone'; Type = 'choice'; Items = @('info', 'warn', 'bad') },
    @{ Section = 'DAILY SUMMARY' },
    @{ Key = 'DailySummary'; Label = 'Send a summary of yesterday every day'; Type = 'bool' },
    @{ Key = 'DailySummaryTime'; Label = 'Send at (HH:mm)'; Type = 'time' }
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
        @('Save and apply', 'save'), @('Undo changes', 'reload'), @('Test Discord', 'discord'), @('Test ntfy', 'ntfy'),
        @('Send daily summary now', 'summary'), @('Open settings.json', 'file')
    )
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

    foreach ($f in $script:Spec) {
        if ($f.ContainsKey('Section')) {
            $h = New-Object System.Windows.Forms.Label
            $h.Text = ('> ' + $f.Section)
            $h.AutoSize = $true
            $h.Margin = New-Object System.Windows.Forms.Padding(8, 14, 0, 4)
            $h.ForeColor = Get-NtColor 'Text'
            $h.Tag = 'section'
            $flow.Controls.Add($h)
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
        $flow.Controls.Add((New-NtSetRow ([string]$f.Label) $ctl))
        [void]$script:Fields.Add(@{ Spec = $f; Control = $ctl })
    }
    $note = New-Object System.Windows.Forms.Label
    $note.AutoSize = $true
    $note.MaximumSize = New-Object System.Drawing.Size(900, 0)
    $note.Margin = New-Object System.Windows.Forms.Padding(12, 16, 0, 16)
    $note.Text = ('Phone alerts: for Discord, create a webhook under Server settings > Integrations > Webhooks and paste its URL. ' +
        'For ntfy, install the ntfy app, subscribe to a hard-to-guess topic name and paste https://ntfy.sh/<that topic> here ' +
        '(anyone who knows the topic name can read it). Settings are stored in Data\settings.json next to the script.')
    $flow.Controls.Add($note)

    $page.Controls.Add($flow)
    $page.Controls.Add($bar)
    $State.SettingsUi = @{ Page = $page; Status = $status }
    Read-NtSettingsIntoUi
    $page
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

function Invoke-NtSettingsAction {
    param([string]$Action)
    $st = $script:TS
    switch ($Action) {
        'reload' { Read-NtSettingsIntoUi; Set-NtSettingsStatus 'Changes undone.' }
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

Export-ModuleMember -Function Get-NtDefaultSettings, Initialize-NtAppSettings, Save-NtAppSettings, New-NtSettingsTab, Set-NtSettingsInputStyle, Update-NtSettingsUi
