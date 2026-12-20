# NetTool.Notify
# Phone / remote alerts: Discord webhooks and ntfy topics. Alerts are queued by Add-NtAlert
# ($State.Mon.RemoteQueue) and sent here in batches (at most one message per 15 s), asynchronously
# with WebClient so the window never waits for the network. ASCII only.

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking

$script:LastFlush = [DateTime]::MinValue

function Send-NtWebPost {
    param([string]$Url, [string]$Body, [hashtable]$Headers = @{}, [string]$What = 'remote')
    $wc = New-Object System.Net.WebClient
    $wc.Encoding = [System.Text.Encoding]::UTF8
    foreach ($k in $Headers.Keys) { $wc.Headers[$k] = [string]$Headers[$k] }
    $wc.Add_UploadStringCompleted({
        param($sender, $e)
        try {
            if ($null -ne $e.Error) {
                $msg = $e.Error.Message
                if ($e.Error -is [System.Net.WebException] -and $null -ne $e.Error.Response) { $msg += (' (HTTP {0})' -f [int]$e.Error.Response.StatusCode) }
                Write-NtLog -Level Warn -Message ('Phone alert could not be sent: {0}' -f $msg)
            }
        } catch { }
        try { $sender.Dispose() } catch { }
    })
    $wc.UploadStringAsync([Uri]$Url, 'POST', $Body)
}

function Send-NtDiscord {
    [CmdletBinding()]
    param([string]$Url, [string]$Title, [string]$Text)
    if ([string]$Url -eq '') { return }
    $content = ('**{0}**{1}{2}' -f $Title, "`n", $Text)
    if ($content.Length -gt 1900) { $content = $content.Substring(0, 1900) + "`n..." }
    $body = @{ content = $content; username = 'Network tool' } | ConvertTo-Json -Compress
    Send-NtWebPost -Url $Url -Body $body -Headers @{ 'Content-Type' = 'application/json' } -What 'Discord'
}

function Send-NtNtfy {
    [CmdletBinding()]
    param([string]$Url, [string]$Title, [string]$Text, [string]$Level = 'warn', [string]$Token = '')
    if ([string]$Url -eq '') { return }
    $h = @{ 'Title' = $Title; 'Content-Type' = 'text/plain; charset=utf-8' }
    switch ($Level) {
        'bad'  { $h['Priority'] = 'high'; $h['Tags'] = 'rotating_light' }
        'warn' { $h['Priority'] = 'default'; $h['Tags'] = 'warning' }
        default { $h['Priority'] = 'low'; $h['Tags'] = 'information_source' }
    }
    if ([string]$Token -ne '') { $h['Authorization'] = 'Bearer ' + $Token }
    $t = $Text
    if ($t.Length -gt 3500) { $t = $t.Substring(0, 3500) + "`n..." }
    Send-NtWebPost -Url $Url -Body $t -Headers $h -What 'ntfy'
}

# Sends straight away to every configured channel (or one: 'discord' / 'ntfy').
function Send-NtRemoteNow {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [string]$Title, [string]$Text, [string]$Level = 'info', [string]$Only = '')
    $s = $State.Settings
    if ($null -eq $s) { return }
    if (($Only -eq '' -or $Only -eq 'discord') -and [string]$s['DiscordWebhook'] -ne '') { Send-NtDiscord -Url ([string]$s['DiscordWebhook']) -Title $Title -Text $Text }
    if (($Only -eq '' -or $Only -eq 'ntfy') -and [string]$s['NtfyUrl'] -ne '') { Send-NtNtfy -Url ([string]$s['NtfyUrl']) -Title $Title -Text $Text -Level $Level -Token ([string]$s['NtfyToken']) }
}

# Main timer: flush queued alerts as one message every 15 s at most.
function Update-NtRemote {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $q = $State.Mon.RemoteQueue
    if ($null -eq $q -or $q.Count -eq 0) { return }
    if (((Get-Date) - $script:LastFlush).TotalSeconds -lt 15) { return }
    $script:LastFlush = Get-Date
    $items = @($q.ToArray())
    $q.Clear()
    $level = 'info'
    foreach ($i in $items) {
        if ([string]$i.Level -eq 'bad') { $level = 'bad' }
        elseif ([string]$i.Level -eq 'warn' -and $level -ne 'bad') { $level = 'warn' }
    }
    $lines = @($items | Select-Object -First 12 | ForEach-Object { '{0}  {1}' -f ([DateTime]$_.Time).ToString('HH:mm'), $_.Text })
    if ($items.Count -gt 12) { $lines += ('... and {0} more (see the Health tab)' -f ($items.Count - 12)) }
    $title = ('Network tool on {0}: {1} alert(s)' -f [Environment]::MachineName, $items.Count)
    if ($items.Count -eq 1) { $title = ('Network tool on {0}' -f [Environment]::MachineName) }
    Send-NtRemoteNow -State $State -Title $title -Text ($lines -join "`n") -Level $level
}

Export-ModuleMember -Function Send-NtDiscord, Send-NtNtfy, Send-NtRemoteNow, Update-NtRemote
