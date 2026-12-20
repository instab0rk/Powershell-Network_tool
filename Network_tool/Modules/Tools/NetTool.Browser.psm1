# NetTool.Browser
# "Browser" tab: an ordinary web browser inside the tool, with tabs like the Terminal tab. It uses
# the Microsoft Edge engine (WebView2; the components are downloaded once, only when you agree,
# and loaded only with Microsoft's signature) with its own profile (cookies, history) in
# %LOCALAPPDATA%\NetworkTool\Browser.
# It is something you use yourself, like the terminal: pausing the monitoring leaves it open.
# ASCII only.
#
# Keys: Ctrl+N new tab, Ctrl+W close tab, Ctrl+Tab / Ctrl+Shift+Tab next / previous,
#       Alt+D or F6 address bar, Enter in the address bar opens the address (or searches).

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Theme.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Render.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Web.psm1') -DisableNameChecking

$script:Br = @{ State = $null; Page = $null; Strip = $null; Bar = $null; Body = $null; Addr = $null; Msg = $null
    Sessions = (New-Object System.Collections.ArrayList); Active = $null; Next = 1; Ready = $false; Waiting = $false; Styled = $false; Pending = ''; ClosedAll = $false }
$script:BrSearch = 'https://duckduckgo.com/?q='
$script:BrProfile = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'NetworkTool\Browser'

function ConvertTo-NtBrHex { param([System.Drawing.Color]$C) ('#{0:x2}{1:x2}{2:x2}' -f $C.R, $C.G, $C.B) }

function New-NtBrButton {
    param([string]$Text, [string]$Tip)
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $Text
    $b.AutoSize = $true
    $b.Height = 26
    $b.Margin = New-Object System.Windows.Forms.Padding(0, 0, 4, 0)
    $b.TabStop = $false
    $b.Tag = $Tip
    $b
}

# ---------------------------------------------------------------- tab page
function New-NtBrowserTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $script:Br.State = $State
    $page = New-Object System.Windows.Forms.TabPage
    $page.Text = 'Browser'
    $page.BackColor = Get-NtColor 'Back'
    $strip = New-Object System.Windows.Forms.FlowLayoutPanel
    $strip.Dock = [System.Windows.Forms.DockStyle]::Top
    $strip.Height = 30
    $strip.WrapContents = $false
    $strip.BackColor = Get-NtColor 'Back'
    $strip.Padding = New-Object System.Windows.Forms.Padding(6, 4, 0, 0)
    # toolbar: back, forward, reload, address, open outside
    $bar = New-Object System.Windows.Forms.Panel
    $bar.Dock = [System.Windows.Forms.DockStyle]::Top
    $bar.Height = 34
    $bar.BackColor = Get-NtColor 'Back'
    $bar.Padding = New-Object System.Windows.Forms.Padding(6, 3, 6, 3)
    $left = New-Object System.Windows.Forms.FlowLayoutPanel
    $left.Dock = [System.Windows.Forms.DockStyle]::Left
    $left.AutoSize = $true
    $left.WrapContents = $false
    $left.BackColor = Get-NtColor 'Back'
    $bBack = New-NtBrButton '<' 'back'
    $bFwd = New-NtBrButton '>' 'fwd'
    $bReload = New-NtBrButton 'Reload' 'reload'
    $left.Controls.AddRange(@($bBack, $bFwd, $bReload))
    $right = New-Object System.Windows.Forms.FlowLayoutPanel
    $right.Dock = [System.Windows.Forms.DockStyle]::Right
    $right.AutoSize = $true
    $right.WrapContents = $false
    $right.BackColor = Get-NtColor 'Back'
    $bOut = New-NtBrButton 'Open in my browser' 'outside'
    $bOut.Margin = New-Object System.Windows.Forms.Padding(4, 0, 0, 0)
    $right.Controls.Add($bOut)
    $addrHost = New-Object System.Windows.Forms.Panel
    $addrHost.Dock = [System.Windows.Forms.DockStyle]::Fill
    $addrHost.Padding = New-Object System.Windows.Forms.Padding(4, 2, 4, 0)
    $addrHost.BackColor = Get-NtColor 'Back'
    $addr = New-Object System.Windows.Forms.TextBox
    $addr.Dock = [System.Windows.Forms.DockStyle]::Fill
    $addrHost.Controls.Add($addr)
    $bar.Controls.Add($addrHost)
    $bar.Controls.Add($right)
    $bar.Controls.Add($left)
    foreach ($b in @($bBack, $bFwd, $bReload, $bOut)) { $b.Add_Click({ param($sender, $e) try { Invoke-NtBrowserButton ([string]$sender.Tag) } catch { } }) }
    $addr.Add_KeyDown({
        param($sender, $e)
        try {
            if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Return -and -not $e.Alt -and -not $e.Control) { $e.SuppressKeyPress = $true; $e.Handled = $true; Open-NtBrowserAddress ([string]$sender.Text) }
            elseif ($e.KeyCode -eq [System.Windows.Forms.Keys]::Escape) { $e.SuppressKeyPress = $true; Update-NtBrowserAddress; if ($null -ne $script:Br.Active) { try { $script:Br.Active.View.Focus() } catch { } } }
        } catch { }
    })
    $addr.Add_GotFocus({ param($sender, $e) try { $sender.BeginInvoke([Action]{ try { $script:Br.Addr.SelectAll() } catch { } }) | Out-Null } catch { } })
    $body = New-Object System.Windows.Forms.Panel
    $body.Dock = [System.Windows.Forms.DockStyle]::Fill
    $body.BackColor = Get-NtColor 'Back'
    $msg = New-Object System.Windows.Forms.FlowLayoutPanel
    $msg.Dock = [System.Windows.Forms.DockStyle]::Fill
    $msg.FlowDirection = [System.Windows.Forms.FlowDirection]::TopDown
    $msg.WrapContents = $false
    $msg.Padding = New-Object System.Windows.Forms.Padding(30, 30, 30, 0)
    $msg.BackColor = Get-NtColor 'Back'
    $msg.Visible = $false
    $body.Controls.Add($msg)
    $page.Controls.Add($body)
    $page.Controls.Add($bar)
    $line = New-Object System.Windows.Forms.Panel
    $line.Dock = [System.Windows.Forms.DockStyle]::Top
    $line.Height = 1
    $line.BackColor = Get-NtColor 'Line'
    $page.Controls.Add($line)
    $page.Controls.Add($strip)
    $script:Br.Page = $page; $script:Br.Strip = $strip; $script:Br.Bar = $bar; $script:Br.Body = $body; $script:Br.Addr = $addr; $script:Br.Msg = $msg
    $page
}

function Set-NtBrowserStyle {
    $a = $script:Br.Addr
    $a.BackColor = Get-NtColor 'Input'
    $a.ForeColor = Get-NtColor 'Text'
    $a.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $a.Font = New-NtThemeFont 10
    $script:Br.Styled = $true
}

# Shows a message (and buttons) instead of the pages. Buttons: @( @('text', { action }) )
function Show-NtBrowserMessage {
    param([string]$Text, [object[]]$Buttons = @())
    $m = $script:Br.Msg
    foreach ($c in @($m.Controls)) { $m.Controls.Remove($c); $c.Dispose() }
    $l = New-Object System.Windows.Forms.Label
    $l.AutoSize = $true
    $l.MaximumSize = New-Object System.Drawing.Size(760, 0)
    $l.Font = New-NtThemeFont 10
    $l.ForeColor = Get-NtColor 'Text'
    $l.BackColor = Get-NtColor 'Back'
    $l.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 14)
    $l.Text = $Text
    $m.Controls.Add($l)
    foreach ($b in $Buttons) {
        $btn = New-Object System.Windows.Forms.Button
        $btn.Text = [string]$b[0]
        $btn.AutoSize = $true
        $btn.Tag = $b[1]
        $btn.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 8)
        Set-NtThemeControl -Control $btn
        $btn.Add_Click({ param($sender, $e) try { & $sender.Tag } catch { Write-NtLog -Level Warn -Message ('Browser: {0}' -f $_.Exception.Message) } })
        $m.Controls.Add($btn)
    }
    foreach ($s in $script:Br.Sessions) { $s.View.Visible = $false }
    $m.Visible = $true
    $m.BringToFront()
}

# WebView2 runtime + components + loaded? Shows what is missing otherwise.
function Test-NtBrowserReady {
    if ($script:Br.Ready) { return $true }
    $State = $script:Br.State
    $w = $State.Web
    if (-not (Get-NtWebView2RuntimeVersion)) {
        Show-NtBrowserMessage 'The Microsoft Edge WebView2 Runtime was not found on this PC. Install it (free, from Microsoft), then open this tab again.' @(
            @('Open the WebView2 Runtime download page', { Open-NtExternalEdge -Url 'https://developer.microsoft.com/microsoft-edge/webview2/#download' }))
        return $false
    }
    if (-not (Test-NtWebView2Files -LibDir $w.LibDir)) {
        if ($null -ne $w.InstallWorker -or $script:Br.Waiting) {
            Show-NtBrowserMessage 'Downloading the WebView2 components ...'
            return $false
        }
        $msg = 'To show web pages inside the tool, the WebView2 components (a few small DLLs from Microsoft''s official NuGet package) need to be downloaded once into:' + "`r`n" + $w.LibDir + "`r`n`r`n" + 'They are checked for Microsoft''s digital signature before they are loaded, and only then. Nothing is downloaded until you press the button.'
        if ([string]$w.InstallMessage -ne '') { $msg += "`r`n`r`n" + [string]$w.InstallMessage }
        Show-NtBrowserMessage $msg @(
            @('Download components', { $script:Br.Waiting = $true; Start-NtWebInstall -State $script:Br.State; Show-NtBrowserMessage 'Downloading the WebView2 components ...' }),
            @('Open Edge instead', { try { Start-Process -FilePath 'msedge.exe' -ErrorAction Stop } catch { Start-Process -FilePath 'https://www.bing.com/' } }))
        return $false
    }
    $init = Initialize-NtWebView2 -LibDir $w.LibDir
    if (-not $init.Success) { Show-NtBrowserMessage ([string]$init.Message); return $false }
    $script:Br.Ready = $true
    $script:Br.Msg.Visible = $false
    $true
}

# Called when the tab is shown: styles, opens the first tab, puts the focus where it belongs.
function Show-NtBrowser {
    [CmdletBinding()]
    param()
    if (-not $script:Br.Styled) { Set-NtBrowserStyle }
    if (-not (Test-NtBrowserReady)) { return }
    if ($script:Br.Sessions.Count -eq 0) {
        if (-not $script:Br.ClosedAll) { [void](New-NtBrowserSession '') }
        else { Show-NtBrowserMessage 'No browser tab open.  Ctrl+N opens a new one.'; Update-NtBrowserStrip }
        return
    }
    Select-NtBrowserSession $script:Br.Active
}

# Timer: notices when the component download is done.
function Update-NtBrowser {
    [CmdletBinding()]
    param()
    if (-not $script:Br.Waiting) { return }
    $w = $script:Br.State.Web
    if ($null -ne $w.InstallWorker) { return }
    $script:Br.Waiting = $false
    if (Test-NtWebView2Files -LibDir $w.LibDir) {
        if ($null -ne $script:Br.Page -and $script:Br.Page.Visible) { Show-NtBrowser }
    } else {
        Show-NtBrowserMessage ('The download did not work: ' + [string]$w.InstallMessage) @(
            @('Try again', { $script:Br.Waiting = $true; Start-NtWebInstall -State $script:Br.State; Show-NtBrowserMessage 'Downloading the WebView2 components ...' }))
    }
}

function Test-NtBrowserOpen { [CmdletBinding()] param() ($script:Br.Sessions.Count -gt 0) }

# The browser's own Edge processes: the pause leaves them running (you browse yourself).
function Get-NtBrowserPids {
    [CmdletBinding()]
    param()
    foreach ($s in $script:Br.Sessions) { if ([int]$s.Pid -gt 0) { [int]$s.Pid } }
}

# ---------------------------------------------------------------- tabs
function Get-NtBrowserNewTabHtml {
    $bg = ConvertTo-NtBrHex (Get-NtColor 'Back'); $fg = ConvertTo-NtBrHex (Get-NtColor 'Text'); $sub = ConvertTo-NtBrHex (Get-NtColor 'Sub')
    ('<!DOCTYPE html><html><head><meta charset="utf-8"><title>New tab</title><style>html,body{{background:{0};color:{1};font-family:Consolas,monospace;margin:0;height:100%}}div{{padding:60px}}h1{{font-size:20px;letter-spacing:2px}}p{{color:{2};font-size:14px}}a{{color:{1};font-weight:bold}}</style></head><body><div><h1>NETWORK_TOOL // BROWSER</h1><p>Type an address or a search in the bar above (Alt+D) and press Enter.</p><p>Ctrl+N new tab &nbsp; Ctrl+W close &nbsp; Ctrl+Tab next</p><p style="margin-top:36px">Speed tests: &nbsp;<a href="https://www.speedtest.net/">speedtest.net</a> &nbsp; <a href="https://packetlosstest.com/">packetlosstest.com</a> &nbsp; <a href="https://fast.com/">fast.com</a></p></div></body></html>' -f $bg, $fg, $sub)
}

function New-NtBrowserSession {
    [CmdletBinding()]
    param([string]$Url = '')
    $script:Br.ClosedAll = $false
    if (-not (Test-NtBrowserReady)) { return $null }
    $n = $script:Br.Next; $script:Br.Next++
    $props = New-Object Microsoft.Web.WebView2.WinForms.CoreWebView2CreationProperties
    $props.UserDataFolder = $script:BrProfile
    $wv = New-Object Microsoft.Web.WebView2.WinForms.WebView2
    $wv.CreationProperties = $props
    $wv.Dock = [System.Windows.Forms.DockStyle]::Fill
    try { $wv.DefaultBackgroundColor = Get-NtColor 'Back' } catch { }
    $s = @{ No = $n; View = $wv; Core = $null; Title = 'New tab'; Url = $Url; Pid = 0 }
    $wv.Tag = $s
    $wv.add_CoreWebView2InitializationCompleted({
        param($sender, $e)
        try {
            $s = $sender.Tag
            if (-not $e.IsSuccess) { Write-NtLog -Level Error -Message ('Browser: Edge did not start: {0}' -f $e.InitializationException.Message); return }
            $core = $sender.CoreWebView2
            $s.Core = $core
            try { $s.Pid = [int]$core.BrowserProcessId } catch { }
            # links that want a new window open as a new tab here
            $core.add_NewWindowRequested({
                param($cs, $ce)
                try {
                    $ce.Handled = $true
                    $u = [string]$ce.Uri
                    $script:Br.Pending = 'open|' + $u
                    [void]$script:Br.Body.BeginInvoke([Action]{ Invoke-NtBrowserPending })
                } catch { }
            })
            $core.add_DocumentTitleChanged({
                param($cs, $ce)
                try { foreach ($x in $script:Br.Sessions) { if ([object]::ReferenceEquals($x.Core, $cs)) { $x.Title = [string]$cs.DocumentTitle } }; Update-NtBrowserStrip } catch { }
            })
            if ([string]$s.Url -eq '') { $core.NavigateToString((Get-NtBrowserNewTabHtml)) }
        } catch { }
    })
    $wv.add_SourceChanged({ param($sender, $e) try { if ([object]::ReferenceEquals($sender.Tag, $script:Br.Active)) { Update-NtBrowserAddress } } catch { } })
    $wv.add_NavigationCompleted({ param($sender, $e) try { if ([object]::ReferenceEquals($sender.Tag, $script:Br.Active)) { Update-NtBrowserAddress } } catch { } })
    # keys pressed inside the page (it runs in Edge's own process, so only these reach us)
    $wv.add_KeyDown({
        param($sender, $e)
        try {
            $k = $e.KeyCode
            $act = ''
            if ($e.Control -and -not $e.Alt -and -not $e.Shift -and $k -eq [System.Windows.Forms.Keys]::N) { $act = 'new' }
            elseif ($e.Control -and -not $e.Alt -and -not $e.Shift -and $k -eq [System.Windows.Forms.Keys]::W) { $act = 'close' }
            elseif ($e.Control -and -not $e.Alt -and $k -eq [System.Windows.Forms.Keys]::Tab) { $act = $(if ($e.Shift) { 'prev' } else { 'next' }) }
            elseif ($e.Control -and -not $e.Alt -and -not $e.Shift -and $k -eq [System.Windows.Forms.Keys]::Return) { $act = 'hook|Terminal' }
            elseif ($e.Alt -and -not $e.Control -and $k -eq [System.Windows.Forms.Keys]::Return) { $act = 'hook|FullScreen' }
            elseif ($e.Control -and -not $e.Alt -and -not $e.Shift -and $k -eq [System.Windows.Forms.Keys]::L) { $act = 'hook|Palette' }
            elseif (($e.Alt -and -not $e.Control -and $k -eq [System.Windows.Forms.Keys]::D) -or ($k -eq [System.Windows.Forms.Keys]::F6 -and -not $e.Control -and -not $e.Alt)) { $act = 'addr' }
            if ($act -ne '') {
                $e.Handled = $true
                $script:Br.Pending = $act
                [void]$sender.BeginInvoke([Action]{ Invoke-NtBrowserPending })
            }
        } catch { }
    })
    $script:Br.Body.Controls.Add($wv)
    [void]$script:Br.Sessions.Add($s)
    Select-NtBrowserSession $s
    if ($Url -ne '') { try { $wv.Source = [Uri]$Url } catch { } }
    else {
        [void]$wv.EnsureCoreWebView2Async($null)
        try { $script:Br.Addr.Text = ''; $script:Br.Addr.Focus() } catch { }
    }
    $s
}

function Invoke-NtBrowserPending {
    $p = [string]$script:Br.Pending
    $script:Br.Pending = ''
    switch -Regex ($p) {
        '^new$'   { [void](New-NtBrowserSession ''); break }
        '^close$' { Close-NtBrowserSession; break }
        '^next$'  { Switch-NtBrowserSession 1; break }
        '^prev$'  { Switch-NtBrowserSession -1; break }
        '^addr$'  { try { $script:Br.Addr.Focus(); $script:Br.Addr.SelectAll() } catch { }; break }
        '^open\|' { $u = $p.Substring(5); if (Test-NtBrowserUrl $u) { [void](New-NtBrowserSession $u) }; break }
        '^hook\|' {
            $h = $script:Br.State.Hooks[$p.Substring(5)]
            if ($null -ne $h) { & $h }
            break
        }
    }
}

function Test-NtBrowserUrl {
    param([string]$Url)
    $Url -match '^(?i)(https?://|about:blank$)'
}

function Select-NtBrowserSession {
    param($S)
    $script:Br.Active = $S
    foreach ($x in $script:Br.Sessions) { $x.View.Visible = ([object]::ReferenceEquals($x, $S)) }
    if ($null -eq $S) {
        Show-NtBrowserMessage 'No browser tab open.  Ctrl+N opens a new one.'
    } else {
        $script:Br.Msg.Visible = $false
        $S.View.BringToFront()
        if ([string]$S.Url -ne '' -or $null -ne $S.Core) { try { $S.View.Focus() } catch { } }
    }
    Update-NtBrowserAddress
    Update-NtBrowserStrip
}

function Update-NtBrowserAddress {
    $s = $script:Br.Active
    $a = $script:Br.Addr
    if ($null -eq $a -or $a.Focused) { return }
    $u = ''
    if ($null -ne $s) { try { $u = [string]$s.View.Source } catch { } }
    if ($u -match '^(?i)(data:|about:)') { $u = '' }
    if ($null -ne $s -and $u -ne '') { $s.Url = $u }
    $a.Text = $u
}

function Update-NtBrowserStrip {
    $strip = $script:Br.Strip
    if ($null -eq $strip) { return }
    $strip.SuspendLayout()
    try {
        foreach ($c in @($strip.Controls)) { $strip.Controls.Remove($c); $c.Dispose() }
        $font = New-NtThemeFont 9 $true
        foreach ($s in $script:Br.Sessions) {
            $l = New-Object System.Windows.Forms.Label
            $l.AutoSize = $true
            $l.Font = $font
            $l.Padding = New-Object System.Windows.Forms.Padding(8, 3, 8, 3)
            $l.Margin = New-Object System.Windows.Forms.Padding(0, 0, 4, 0)
            $t = [string]$s.Title
            if ($t -eq '') { $t = 'New tab' }
            if ($t.Length -gt 28) { $t = $t.Substring(0, 26) + '..' }
            $l.Text = ('{0}: {1}' -f $s.No, $t)
            $l.Cursor = [System.Windows.Forms.Cursors]::Hand
            if ([object]::ReferenceEquals($s, $script:Br.Active)) { $l.BackColor = Get-NtColor 'Text'; $l.ForeColor = Get-NtColor 'Back' }
            else { $l.BackColor = Get-NtColor 'Node'; $l.ForeColor = Get-NtColor 'Sub' }
            $l.Tag = $s
            $l.Add_MouseUp({
                param($sender, $e)
                try { if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Middle) { Close-NtBrowserSession $sender.Tag } else { Select-NtBrowserSession $sender.Tag } } catch { }
            })
            $strip.Controls.Add($l)
        }
        $plus = New-Object System.Windows.Forms.Label
        $plus.AutoSize = $true
        $plus.Font = $font
        $plus.Padding = New-Object System.Windows.Forms.Padding(8, 3, 8, 3)
        $plus.Text = '+'
        $plus.ForeColor = Get-NtColor 'Text'
        $plus.BackColor = Get-NtColor 'Back'
        $plus.Cursor = [System.Windows.Forms.Cursors]::Hand
        $plus.Add_Click({ try { [void](New-NtBrowserSession '') } catch { } })
        $strip.Controls.Add($plus)
        $hint = New-Object System.Windows.Forms.Label
        $hint.AutoSize = $true
        $hint.Font = New-NtThemeFont 9
        $hint.Padding = New-Object System.Windows.Forms.Padding(16, 3, 0, 3)
        $hint.Text = 'Ctrl+N new   Ctrl+W close   Ctrl+Tab next   Alt+D address'
        $hint.ForeColor = Get-NtColor 'Sub'
        $hint.BackColor = Get-NtColor 'Back'
        $strip.Controls.Add($hint)
    } finally { $strip.ResumeLayout() }
}

function Close-NtBrowserSession {
    [CmdletBinding()]
    param($S)
    if ($null -eq $S) { $S = $script:Br.Active }
    if ($null -eq $S) { return }
    $idx = $script:Br.Sessions.IndexOf($S)
    $script:Br.Sessions.Remove($S)
    try { $script:Br.Body.Controls.Remove($S.View); $S.View.Dispose() } catch { }
    $next = $null
    if ($script:Br.Sessions.Count -gt 0) { $next = $script:Br.Sessions[[Math]::Min([Math]::Max(0, $idx - 1), $script:Br.Sessions.Count - 1)] }
    else { $script:Br.ClosedAll = $true }
    Select-NtBrowserSession $next
}

function Switch-NtBrowserSession {
    [CmdletBinding()]
    param([int]$Step = 1)
    $n = $script:Br.Sessions.Count
    if ($n -eq 0) { return }
    $i = $script:Br.Sessions.IndexOf($script:Br.Active)
    if ($i -lt 0) { $i = 0 }
    Select-NtBrowserSession $script:Br.Sessions[(($i + $Step) % $n + $n) % $n]
}

function Stop-NtBrowser {
    [CmdletBinding()]
    param()
    foreach ($s in @($script:Br.Sessions)) { try { $s.View.Dispose() } catch { } }
}

# Address bar: a web address opens it (https:// added; http:// for local addresses), anything
# else is searched. Only http and https pages.
function Open-NtBrowserAddress {
    [CmdletBinding()]
    param([string]$Text)
    $t = $Text.Trim()
    if ($t -eq '') { return }
    $url = ''
    if ($t -match '^(?i)https?://') { $url = $t }
    elseif ($t -match '^(?i)[a-z][a-z0-9+.-]*:' -and $t -notmatch '^[^:/\s]+:\d+') { $url = '' }
    elseif ($t -notmatch '\s' -and ($t -match '^(?i)localhost(:\d+)?(/|$)' -or $t -match '^\d{1,3}(\.\d{1,3}){3}(:\d+)?(/|$)' -or $t -match '^\[[0-9a-fA-F:]+\]')) { $url = 'http://' + $t }
    elseif ($t -notmatch '\s' -and $t -match '^[^/]+\.[a-zA-Z]{2,}(:\d+)?(/|$)') { $url = 'https://' + $t }
    if ($url -eq '') {
        if ($t -match '^(?i)[a-z][a-z0-9+.-]*:' -and $t -notmatch '^[^:/\s]+:\d+') { Show-NtBrowserNote 'Only http:// and https:// addresses open here.'; return }
        $url = $script:BrSearch + [Uri]::EscapeDataString($t)
    }
    $s = $script:Br.Active
    if ($null -eq $s) { [void](New-NtBrowserSession $url); return }
    $s.Url = $url
    try { $s.View.Source = [Uri]$url; $s.View.Focus() } catch { Show-NtBrowserNote ('Cannot open that address: ' + $_.Exception.Message) }
}

function Set-NtBrowserFocus {
    [CmdletBinding()]
    param([string]$What = 'addr')
    if ($What -eq 'reload') { Invoke-NtBrowserButton 'reload'; return }
    try { $script:Br.Addr.Focus(); $script:Br.Addr.SelectAll() } catch { }
}

function Show-NtBrowserNote {
    param([string]$Text)
    try { $script:Br.State.Summary = $Text } catch { }
}

function Invoke-NtBrowserButton {
    param([string]$What)
    $s = $script:Br.Active
    if ($null -eq $s -or $null -eq $s.View) { return }
    $v = $s.View
    switch ($What) {
        'back'    { if ($v.CanGoBack) { $v.GoBack() } }
        'fwd'     { if ($v.CanGoForward) { $v.GoForward() } }
        'reload'  { $v.Reload() }
        'outside' {
            $u = ''
            try { $u = [string]$v.Source } catch { }
            if ($u -match '^(?i)https?://') { try { Start-Process -FilePath $u } catch { Show-NtBrowserNote ('Could not open your browser: ' + $_.Exception.Message) } }
        }
    }
}

Export-ModuleMember -Function New-NtBrowserTab, Show-NtBrowser, Update-NtBrowser, Test-NtBrowserOpen, Get-NtBrowserPids, New-NtBrowserSession, Close-NtBrowserSession, Switch-NtBrowserSession, Stop-NtBrowser, Open-NtBrowserAddress, Set-NtBrowserFocus
