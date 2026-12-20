# NetTool.Web
# Microsoft Edge (WebView2) tabs inside the GUI.
#
# Two things are needed on the PC:
#   1. The Edge WebView2 Runtime (preinstalled on Windows 11 and most up-to-date Windows 10).
#   2. The WebView2 .NET wrapper DLLs. They are not part of Windows, so they are downloaded once
#      from the official Microsoft.Web.WebView2 NuGet package into the tool's Libs folder.
#
# Tabs are created lazily when first selected. If something is missing, the tab shows what is
# missing with buttons to fix it or to open the page in Edge instead, and never throws.
# ASCII only.

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Theme.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Models.psm1') -DisableNameChecking

$script:WebModules = @(
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1'),
    (Join-Path $PSScriptRoot 'NetTool.Web.psm1')
)
$script:WebLoaded = $false
$script:RuntimeUrl = 'https://developer.microsoft.com/microsoft-edge/webview2/#download'

# ---------------------------------------------------------------------------- environment checks

function Get-NtWebFramework {
    if ($PSVersionTable.PSEdition -eq 'Core') { return 'netcoreapp3.0' }
    'net462'
}

function Get-NtWebArch {
    try {
        $a = [string][System.Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture
        if ($a -eq 'Arm64') { return 'arm64' }
        if ($a -eq 'X86') { return 'x86' }
        return 'x64'
    } catch {
        if ([Environment]::Is64BitProcess) { return 'x64' }
        'x86'
    }
}

# Installed WebView2 Runtime version, or '' when it is not installed (documented registry check).
function Get-NtWebView2RuntimeVersion {
    $guid = '{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'
    $paths = @(
        ('HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\' + $guid),
        ('HKLM:\SOFTWARE\Microsoft\EdgeUpdate\Clients\' + $guid),
        ('HKCU:\Software\Microsoft\EdgeUpdate\Clients\' + $guid)
    )
    foreach ($p in $paths) {
        try {
            $v = [string](Get-ItemProperty -LiteralPath $p -Name 'pv' -ErrorAction Stop).pv
            if ($v -and $v -ne '0.0.0.0') { return $v }
        } catch { }
    }
    ''
}

function Test-NtWebView2Files {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$LibDir)
    $fw = Get-NtWebFramework
    (Test-Path -LiteralPath (Join-Path $LibDir "$fw\Microsoft.Web.WebView2.Core.dll")) -and
    (Test-Path -LiteralPath (Join-Path $LibDir "$fw\Microsoft.Web.WebView2.WinForms.dll"))
}

# ---------------------------------------------------------------------------- component download

# Runs in a background runspace. Returns @{ Success; Message }.
function Install-NtWebView2Sdk {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$LibDir)

    $result = [pscustomobject]@{ Success = $false; Message = '' }
    $ProgressPreference = 'SilentlyContinue'    # progress rendering makes downloads very slow in PowerShell 5.1
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('webview2-' + [guid]::NewGuid().ToString('N') + '.nupkg')
    try {
        try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
        [void](New-Item -ItemType Directory -Path $LibDir -Force -ErrorAction Stop)

        Write-NtLog 'Downloading Microsoft.Web.WebView2 package from nuget.org ...'
        Invoke-WebRequest -Uri 'https://www.nuget.org/api/v2/package/Microsoft.Web.WebView2' `
            -OutFile $tmp -UseBasicParsing -TimeoutSec 180 -ErrorAction Stop

        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [System.IO.Compression.ZipFile]::OpenRead($tmp)
        $extracted = 0
        try {
            foreach ($entry in $zip.Entries) {
                $dest = $null
                if ($entry.FullName -match '^lib/(net462|netcoreapp3\.0)/(Microsoft\.Web\.WebView2\.(?:Core|WinForms)\.dll)$') {
                    $dest = Join-Path (Join-Path $LibDir $Matches[1]) $Matches[2]
                } elseif ($entry.FullName -match '^runtimes/win-(x64|x86|arm64)/native/WebView2Loader\.dll$') {
                    $dest = Join-Path (Join-Path $LibDir $Matches[1]) 'WebView2Loader.dll'
                }
                if ($null -ne $dest) {
                    [void](New-Item -ItemType Directory -Path (Split-Path -Parent $dest) -Force)
                    [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $dest, $true)
                    $extracted++
                }
            }
        } finally {
            $zip.Dispose()
        }

        $bad = Test-NtWebView2Signatures @(Get-ChildItem -LiteralPath $LibDir -Recurse -Filter '*.dll' | ForEach-Object { $_.FullName })
        if ($bad -ne '') {
            Get-ChildItem -LiteralPath $LibDir -Recurse -Filter '*.dll' | Remove-Item -Force -ErrorAction SilentlyContinue
            $result.Message = ('The downloaded WebView2 files are not signed by Microsoft and were removed: {0}' -f $bad)
            Write-NtLog -Level Error -Message $result.Message
        } elseif ($extracted -lt 3) {
            $result.Message = 'The downloaded package did not contain the expected WebView2 files.'
            Write-NtLog -Level Error -Message $result.Message
        } else {
            $result.Success = $true
            $result.Message = ('Installed {0} files into {1}' -f $extracted, $LibDir)
            Write-NtLog $result.Message
        }
    } catch {
        $result.Message = 'Download failed: ' + $_.Exception.Message
        Write-NtLog -Level Error -Message $result.Message
    } finally {
        try { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force } } catch { }
    }
    $result
}

# ---------------------------------------------------------------------------- loading

# Loads the WebView2 assemblies into this process. Returns @{ Success; Message }.
# The WebView2 DLLs must carry a valid Microsoft signature (they are downloaded, and the Libs
# folder can be written to by anything running as you). Returns '' or what is wrong.
function Test-NtWebView2Signatures {
    param([string[]]$Files)
    foreach ($f in $Files) {
        if (-not (Test-Path -LiteralPath $f)) { continue }
        try {
            $sig = Get-AuthenticodeSignature -LiteralPath $f -ErrorAction Stop
            if ([string]$sig.Status -ne 'Valid' -or [string]$sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') { return ('{0}: signature {1} ({2})' -f (Split-Path -Leaf $f), $sig.Status, $sig.SignerCertificate.Subject) }
        } catch { return ('{0}: signature could not be checked ({1})' -f (Split-Path -Leaf $f), $_.Exception.Message) }
    }
    ''
}

function Initialize-NtWebView2 {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$LibDir)

    $result = [pscustomobject]@{ Success = $false; Message = '' }
    if ($script:WebLoaded) { $result.Success = $true; return $result }

    $fw = Get-NtWebFramework
    $arch = Get-NtWebArch
    $dllDir = Join-Path $LibDir $fw
    $core = Join-Path $dllDir 'Microsoft.Web.WebView2.Core.dll'
    $wf   = Join-Path $dllDir 'Microsoft.Web.WebView2.WinForms.dll'
    if (-not (Test-Path -LiteralPath $core) -or -not (Test-Path -LiteralPath $wf)) {
        $result.Message = 'WebView2 components are not installed yet.'
        return $result
    }

    $bad = Test-NtWebView2Signatures @($core, $wf, (Join-Path (Join-Path $LibDir $arch) 'WebView2Loader.dll'))
    if ($bad -ne '') {
        $result.Message = ('The WebView2 components in {0} are not signed by Microsoft and were NOT loaded: {1}. Delete that folder and download them again.' -f $LibDir, $bad)
        Write-NtLog -Level Error -Message $result.Message
        return $result
    }

    try {
        # the native loader must be findable: next to the wrapper (per architecture) and on PATH
        $loaderSrc = Join-Path (Join-Path $LibDir $arch) 'WebView2Loader.dll'
        if (Test-Path -LiteralPath $loaderSrc) {
            foreach ($sub in @($arch, ('runtimes\win-' + $arch + '\native'))) {
                $target = Join-Path $dllDir $sub
                [void](New-Item -ItemType Directory -Path $target -Force)
                $dst = Join-Path $target 'WebView2Loader.dll'
                if (-not (Test-Path -LiteralPath $dst)) { Copy-Item -LiteralPath $loaderSrc -Destination $dst -Force }
            }
            $env:PATH = ((Join-Path $LibDir $arch) + ';' + $env:PATH)
        }
        Add-Type -Path $core
        Add-Type -Path $wf
        $script:WebLoaded = $true
        $result.Success = $true
    } catch {
        $result.Message = 'Could not load the WebView2 assemblies: ' + $_.Exception.Message
        Write-NtLog -Level Error -Message $result.Message
    }
    $result
}

# ---------------------------------------------------------------------------- state + helpers

function New-NtWebState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$LibDir, [Parameter(Mandatory)][string]$UserDataFolder)
    @{
        LibDir         = $LibDir
        UserDataFolder = $UserDataFolder
        Pages          = (New-Object System.Collections.ArrayList)
        InstallWorker  = $null
        InstallMessage = ''
        Runspace       = $null
        RuntimeVersion = ''
    }
}

function Open-NtExternalEdge {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Url)
    try {
        Start-Process -FilePath 'msedge.exe' -ArgumentList $Url -ErrorAction Stop
    } catch {
        try { Start-Process -FilePath $Url } catch { Write-NtLog -Level Error -Message ('Cannot open {0}: {1}' -f $Url, $_.Exception.Message) }
    }
}

function Test-NtWebTabPage {
    [CmdletBinding()]
    param($Page)
    if ($null -eq $Page) { return $false }
    $tag = $Page.Tag
    ($tag -is [hashtable]) -and $tag.ContainsKey('IsWebTab')
}

# Replaces the tab body with a message and a row of buttons. Buttons = @( @{ Text = ''; Action = {} } ).
function Set-NtWebPlaceholder {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Page, [Parameter(Mandatory)][string]$Message, [object[]]$Buttons = @())
    $body = $Page.Tag.Body
    $body.SuspendLayout()
    try {
        foreach ($c in @($body.Controls)) { $body.Controls.Remove($c); $c.Dispose() }

        $flow = New-Object System.Windows.Forms.FlowLayoutPanel
        $flow.Dock = [System.Windows.Forms.DockStyle]::Fill
        $flow.FlowDirection = [System.Windows.Forms.FlowDirection]::TopDown
        $flow.WrapContents = $false
        $flow.Padding = New-Object System.Windows.Forms.Padding(30, 30, 30, 0)
        $flow.BackColor = [System.Drawing.Color]::FromArgb(20, 24, 31)

        $label = New-Object System.Windows.Forms.Label
        $label.AutoSize = $true
        $label.MaximumSize = New-Object System.Drawing.Size(720, 0)
        $label.ForeColor = [System.Drawing.Color]::FromArgb(230, 233, 239)
        $label.Font = New-Object System.Drawing.Font('Segoe UI', 10)
        $label.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 16)
        $label.Text = $Message
        $flow.Controls.Add($label)

        foreach ($b in $Buttons) {
            $action = $b.Action
            $btn = New-Object System.Windows.Forms.Button
            $btn.Text = [string]$b.Text
            $btn.AutoSize = $true
            $btn.FlatStyle = [System.Windows.Forms.FlatStyle]::System
            $btn.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 8)
            $btn.Add_Click({
                try { & $action } catch { Write-NtLog -Level Error -Message ('Button action failed: {0}' -f $_.Exception.Message) }
            }.GetNewClosure())
            $flow.Controls.Add($btn)
        }
        Set-NtThemeControl -Control $flow
        $body.Controls.Add($flow)
    } finally {
        $body.ResumeLayout()
    }
}

# ---------------------------------------------------------------------------- tab creation

# Creates a tab page with a small toolbar and an empty body. Nothing heavy happens until the tab is shown.
function New-NtWebTab {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$State,
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Url
    )
    $page = New-Object System.Windows.Forms.TabPage
    $page.Text = $Title
    $page.BackColor = [System.Drawing.Color]::FromArgb(20, 24, 31)

    $bar = New-Object System.Windows.Forms.FlowLayoutPanel
    $bar.Dock = [System.Windows.Forms.DockStyle]::Top
    $bar.Height = 34
    $bar.Padding = New-Object System.Windows.Forms.Padding(4, 4, 4, 0)
    $bar.BackColor = [System.Drawing.Color]::FromArgb(30, 37, 48)

    $btnBack = New-Object System.Windows.Forms.Button
    $btnBack.Text = 'Back'
    $btnBack.Width = 60
    $btnBack.FlatStyle = [System.Windows.Forms.FlatStyle]::System
    $btnReload = New-Object System.Windows.Forms.Button
    $btnReload.Text = 'Reload'
    $btnReload.Width = 70
    $btnReload.FlatStyle = [System.Windows.Forms.FlatStyle]::System
    $btnEdge = New-Object System.Windows.Forms.Button
    $btnEdge.Text = 'Open in Edge'
    $btnEdge.Width = 100
    $btnEdge.FlatStyle = [System.Windows.Forms.FlatStyle]::System
    $urlLabel = New-Object System.Windows.Forms.Label
    $urlLabel.AutoSize = $true
    $urlLabel.ForeColor = [System.Drawing.Color]::FromArgb(139, 149, 165)
    $urlLabel.Margin = New-Object System.Windows.Forms.Padding(10, 6, 0, 0)
    $urlLabel.Text = $Url
    $bar.Controls.AddRange(@($btnBack, $btnReload, $btnEdge, $urlLabel))

    $body = New-Object System.Windows.Forms.Panel
    $body.Dock = [System.Windows.Forms.DockStyle]::Fill
    $body.BackColor = [System.Drawing.Color]::FromArgb(20, 24, 31)

    $page.Controls.Add($body)     # Fill first, then Top, so docking lays out correctly
    $page.Controls.Add($bar)

    $info = @{
        IsWebTab = $true
        Title    = $Title
        Url      = $Url
        Stage    = 'idle'        # idle | ready | needs-sdk | installing | error
        Body     = $body
        UrlLabel = $urlLabel
        View     = $null
    }
    $page.Tag = $info

    $btnBack.Add_Click({
        try { if ($null -ne $info.View -and $info.View.CanGoBack) { $info.View.GoBack() } } catch { }
    }.GetNewClosure())
    $btnReload.Add_Click({
        try { if ($null -ne $info.View) { $info.View.Reload() } } catch { }
    }.GetNewClosure())
    $btnEdge.Add_Click({
        Open-NtExternalEdge -Url $info.Url
    }.GetNewClosure())

    [void]$State.Web.Pages.Add($page)
    $page
}

function New-NtWebView {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Page)
    $info = $Page.Tag
    $body = $info.Body
    foreach ($c in @($body.Controls)) { $body.Controls.Remove($c); $c.Dispose() }

    $props = New-Object Microsoft.Web.WebView2.WinForms.CoreWebView2CreationProperties
    $props.UserDataFolder = [string]$State.Web.UserDataFolder
    $wv = New-Object Microsoft.Web.WebView2.WinForms.WebView2
    $wv.CreationProperties = $props
    $wv.Dock = [System.Windows.Forms.DockStyle]::Fill

    $urlLabel = $info.UrlLabel
    $wv.add_CoreWebView2InitializationCompleted({
        param($sender, $e)
        try {
            if (-not $e.IsSuccess) {
                Write-NtLog -Level Error -Message ('WebView2 failed to start: {0}' -f $e.InitializationException.Message)
            }
        } catch { }
    }.GetNewClosure())
    # Ctrl+L inside the web page opens the tool's "Go to" box (the page runs in Edge's own process,
    # so the window's key filter never sees these keys)
    $wv.add_KeyDown({
        param($sender, $e)
        try {
            if ($e.Control -and -not $e.Alt -and -not $e.Shift -and $e.KeyCode -eq [System.Windows.Forms.Keys]::L -and $null -ne $State.Hooks -and $null -ne $State.Hooks.Palette) {
                $e.Handled = $true
                $null = $sender.BeginInvoke([Action]{ & $State.Hooks.Palette }.GetNewClosure())
            }
            if ($e.Control -and -not $e.Alt -and -not $e.Shift -and $e.KeyCode -eq [System.Windows.Forms.Keys]::E -and $null -ne $State.Hooks -and $null -ne $State.Hooks.Export) {
                $e.Handled = $true
                $null = $sender.BeginInvoke([Action]{ & $State.Hooks.Export }.GetNewClosure())
            }
        } catch { }
    }.GetNewClosure())
    $wv.add_SourceChanged({
        param($sender, $e)
        try { $urlLabel.Text = [string]$sender.Source } catch { }
    }.GetNewClosure())

    $body.Controls.Add($wv)
    $info.View = $wv
    $info.Stage = 'ready'
    $wv.Source = [Uri]$info.Url     # also starts the Edge engine once the tab is visible
}

# Called when a web tab is selected. Walks the setup steps and shows what is missing, if anything.
function Enable-NtWebTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$Page)
    if (-not (Test-NtWebTabPage $Page)) { return }
    $info = $Page.Tag
    $w = $State.Web
    if ($info.Stage -eq 'ready' -or $info.Stage -eq 'installing' -or $info.Stage -eq 'paused') { return }

    $url = [string]$info.Url
    $openEdge = @{ Text = 'Open in Edge instead'; Action = { Open-NtExternalEdge -Url $url }.GetNewClosure() }
    $retry = @{ Text = 'Check again'; Action = { $info.Stage = 'idle'; Enable-NtWebTab -State $State -Page $Page }.GetNewClosure() }

    try {
        # 1. the Edge WebView2 Runtime
        $w.RuntimeVersion = Get-NtWebView2RuntimeVersion
        if (-not $w.RuntimeVersion) {
            $info.Stage = 'error'
            $runtimeUrl = $script:RuntimeUrl
            Set-NtWebPlaceholder -Page $Page -Message 'The Microsoft Edge WebView2 Runtime was not found on this PC. Install it (free, from Microsoft), then press "Check again".' -Buttons @(
                @{ Text = 'Open the WebView2 Runtime download page'; Action = { Open-NtExternalEdge -Url $runtimeUrl }.GetNewClosure() },
                $retry,
                $openEdge
            )
            return
        }

        # 2. the .NET wrapper DLLs
        if (-not (Test-NtWebView2Files -LibDir $w.LibDir)) {
            $info.Stage = 'needs-sdk'
            $msg = 'To show this page inside the tool, the WebView2 components (a few small DLLs from Microsoft''s official NuGet package) need to be downloaded once into:' + "`r`n" + $w.LibDir
            if ($w.InstallMessage) { $msg += "`r`n`r`n" + [string]$w.InstallMessage }
            Set-NtWebPlaceholder -Page $Page -Message $msg -Buttons @(
                @{ Text = 'Download components'; Action = { Start-NtWebInstall -State $State }.GetNewClosure() },
                $openEdge
            )
            return
        }

        # 3. load them and create the browser control
        $init = Initialize-NtWebView2 -LibDir $w.LibDir
        if (-not $init.Success) {
            $info.Stage = 'error'
            Set-NtWebPlaceholder -Page $Page -Message ([string]$init.Message) -Buttons @($retry, $openEdge)
            return
        }
        New-NtWebView -State $State -Page $Page
    } catch {
        $info.Stage = 'error'
        Write-NtLog -Level Error -Message ('Web tab {0}: {1}' -f $info.Title, $_.Exception.Message)
        try {
            Set-NtWebPlaceholder -Page $Page -Message ('This tab could not be created: ' + $_.Exception.Message) -Buttons @($retry, $openEdge)
        } catch { }
    }
}

function Start-NtWebInstall {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $w = $State.Web
    if ($null -ne $w.InstallWorker) { return }
    foreach ($p in $w.Pages) {
        if ($p.Tag.Stage -eq 'needs-sdk') {
            $p.Tag.Stage = 'installing'
            Set-NtWebPlaceholder -Page $p -Message 'Downloading the WebView2 components ...'
        }
    }
    $w.InstallWorker = Start-NtWorker -Runspace $w.Runspace -Modules $script:WebModules `
        -Command 'Install-NtWebView2Sdk' -Arguments @{ LibDir = [string]$w.LibDir }
    if ($null -eq $w.InstallWorker) {
        $w.InstallMessage = 'Could not start the download (see Log tab).'
        foreach ($p in $w.Pages) { if ($p.Tag.Stage -eq 'installing') { $p.Tag.Stage = 'idle'; Enable-NtWebTab -State $State -Page $p } }
    }
}

# Call from the GUI timer: finishes the component download and builds the waiting tabs.
function Update-NtWebTabs {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $w = $State.Web
    if ($null -eq $w.InstallWorker -or -not (Test-NtWorkerDone $w.InstallWorker)) { return }

    $res = Complete-NtWorker $w.InstallWorker
    $w.InstallWorker = $null
    if ($null -ne $res -and $res.Success) {
        $w.InstallMessage = ''
    } else {
        $w.InstallMessage = 'The download failed: ' + [string](Get-NtProp $res 'Message' 'unknown error (see Log tab)')
    }
    foreach ($p in $w.Pages) {
        if ($p.Tag.Stage -eq 'installing') {
            $p.Tag.Stage = 'idle'
            Enable-NtWebTab -State $State -Page $p
        }
    }
}

# Pause: every loaded web tab is closed (its Edge processes exit, so no traffic at all); the
# address is kept and the page comes back on resume.
function Suspend-NtWebTabs {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Keep = $null)
    foreach ($p in @($State.Web.Pages)) {
        if ($null -ne $Keep -and [object]::ReferenceEquals($p, $Keep)) { continue }
        $info = $p.Tag
        if ($null -eq $info -or $null -eq $info.View -or [string]$info.Stage -ne 'ready') { continue }
        try {
            $cur = ''
            try { $cur = [string]$info.View.Source } catch { }
            if ($cur -eq '' -or $cur -like 'about:*') { $cur = [string]$info.Url }
            $info.PausedUrl = $cur
            $v = $info.View
            $info.View = $null
            $info.Body.Controls.Remove($v)
            $v.Dispose()
            $info.Stage = 'paused'
            Set-NtWebPlaceholder -Page $p -Message 'Monitoring is paused, so this page was closed to stop its traffic. It comes back when you resume (button in APP USAGE, top right) - or open it now:' -Buttons @(
                @{ Text = 'Open the page now'; Action = { Resume-NtWebTabs -State $State -Only $p }.GetNewClosure() }
            )
        } catch { Write-NtLog -Level Warn -Message ('Pause web tab: {0}' -f $_.Exception.Message) }
    }
}

# Resume (all, or just one tab): rebuild the browser and go back to the address it had.
function Resume-NtWebTabs {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Only = $null)
    foreach ($p in @($State.Web.Pages)) {
        if ($null -ne $Only -and -not [object]::ReferenceEquals($p, $Only)) { continue }
        $info = $p.Tag
        if ($null -eq $info -or [string]$info.Stage -ne 'paused') { continue }
        $u = [string]$info.PausedUrl
        $info.PausedUrl = ''
        $info.Stage = 'idle'
        try {
            Enable-NtWebTab -State $State -Page $p
            if ($u -ne '' -and $u -ne [string]$info.Url -and $null -ne $info.View) { $info.View.Source = [Uri]$u }
        } catch { Write-NtLog -Level Warn -Message ('Resume web tab: {0}' -f $_.Exception.Message) }
    }
}

function Remove-NtWebTabs {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    Stop-NtWorker $State.Web.InstallWorker
    foreach ($p in $State.Web.Pages) {
        try { if ($null -ne $p.Tag.View) { $p.Tag.View.Dispose() } } catch { }
    }
}

Export-ModuleMember -Function Suspend-NtWebTabs, Resume-NtWebTabs, Get-NtWebView2RuntimeVersion, Test-NtWebView2Files, Install-NtWebView2Sdk,
    Initialize-NtWebView2, New-NtWebState, Open-NtExternalEdge, Test-NtWebTabPage, Set-NtWebPlaceholder,
    New-NtWebTab, New-NtWebView, Enable-NtWebTab, Start-NtWebInstall, Update-NtWebTabs, Remove-NtWebTabs
