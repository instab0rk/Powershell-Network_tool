#Requires -Version 5.1
<#
.SYNOPSIS
    Builds NETWORK_TOOL.exe: the Network tool as one program (Network_tool.ps1, Modules and
    speed-servers.json packed inside), with the tool's own icon.

.DESCRIPTION
    - packs Network_tool.ps1, the Modules folder and speed-servers.json (NOT Data, NOT Libs)
    - draws the icon in the tool's current colour theme
    - compiles Launcher\NetworkTool.cs with the C# compiler that comes with Windows (.NET 4)
      against this machine's Windows PowerShell 5.1 engine
    - writes NETWORK_TOOL.exe to -OutDir (default: this folder, next to Network_tool.ps1)
    - adds "Network tool" to the Start menu (skip with -NoStartMenu)
    - signs NETWORK_TOOL.exe with a code-signing certificate of your own (skip with -NoSign):
      the first build creates one for your Windows user on this PC ("Network tool local build",
      private key not exportable) and trusts it for your user only - Windows asks once whether
      to install it; answer Yes. Later builds (also the ones after an update) reuse it.
      The signature shows that the exe was built on this PC and has not been changed since.
      It is NOT trusted on other PCs, and every PC that builds the exe gets its own certificate.

    The exe runs the tool inside its own process (no powershell.exe, no console) and reads Data,
    Libs and settings from the folder it is in. Next to Network_tool.ps1 it therefore uses the same
    Data folder as the script: start whichever you like, it is the same tool with the same data,
    and only one copy runs at a time.
    Build again after changing the code (or the colour theme, for the icon colours).

.EXAMPLE
    .\Build-Exe.ps1
    .\Build-Exe.ps1 -NoStartMenu
    .\Build-Exe.ps1 -NoSign                            # build without signing
    .\Build-Exe.ps1 -OutDir D:\Tools\NetworkTool      # Data folder will then be D:\Tools\NetworkTool\Data
#>
[CmdletBinding()]
param([string]$OutDir = '', [switch]$NoStartMenu, [switch]$NoSign, [switch]$NoPrompt)
# -NoPrompt: never create or trust a new certificate (no Windows question); used by the
# rebuild after an update, which signs only if this PC already has the certificate.

$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -eq 'Core') { throw 'Run this in Windows PowerShell 5.1 (powershell.exe), not PowerShell 7: the exe is built on the 5.1 engine.' }
$root = $PSScriptRoot
if ($OutDir -eq '') { $OutDir = $root }
if (-not (Test-Path -LiteralPath $OutDir)) { [void](New-Item -ItemType Directory -Path $OutDir -Force) }
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path
$exe = Join-Path $OutDir 'NETWORK_TOOL.exe'
$src = Join-Path $root 'Launcher\NetworkTool.cs'
if (-not (Test-Path -LiteralPath $src)) { throw "Missing $src" }

# ---- local code signing ----------------------------------------------------------------------
$script:SignName = 'Network tool local build'
function Get-NtLocalSignCert {
    $now = Get-Date
    @(Get-ChildItem -Path Cert:\CurrentUser\My -CodeSigningCert -ErrorAction SilentlyContinue |
        Where-Object { $_.FriendlyName -eq $script:SignName -and $_.HasPrivateKey -and $_.NotAfter -gt $now.AddDays(7) -and $_.NotBefore -le $now } |
        Sort-Object NotAfter -Descending)[0]
}
function Test-NtCertTrusted {
    param($Cert)
    foreach ($store in 'Root', 'TrustedPublisher') {
        if (-not (Test-Path -LiteralPath ('Cert:\CurrentUser\{0}\{1}' -f $store, $Cert.Thumbprint))) { return $false }
    }
    $true
}
function Add-NtCertTrust {
    param($Cert)
    $cer = Join-Path ([IO.Path]::GetTempPath()) ('nettool-sign-{0}.cer' -f $Cert.Thumbprint.Substring(0, 8))
    try {
        [IO.File]::WriteAllBytes($cer, $Cert.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Cert))
        # current user only (not the whole PC). Root makes Windows ask once - answer Yes.
        foreach ($store in 'TrustedPublisher', 'Root') {
            if (-not (Test-Path -LiteralPath ('Cert:\CurrentUser\{0}\{1}' -f $store, $Cert.Thumbprint))) {
                [void](Import-Certificate -FilePath $cer -CertStoreLocation ('Cert:\CurrentUser\{0}' -f $store))
            }
        }
    } finally { Remove-Item -LiteralPath $cer -Force -ErrorAction SilentlyContinue }
}
function Invoke-NtLocalSign {
    param([string]$File, [bool]$AllowCreate)
    $cert = Get-NtLocalSignCert
    if ($null -eq $cert) {
        if (-not $AllowCreate) { throw 'no signing certificate on this PC yet (run .\Build-Exe.ps1 yourself once to create it)' }
        $cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject ('CN={0} ({1}@{2})' -f $script:SignName, $env:USERNAME, $env:COMPUTERNAME) `
            -FriendlyName $script:SignName -CertStoreLocation 'Cert:\CurrentUser\My' -KeyExportPolicy NonExportable `
            -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 -NotAfter (Get-Date).AddYears(5)
        Write-Host ('Signing:  created certificate "{0}" for {1} on {2}' -f $script:SignName, $env:USERNAME, $env:COMPUTERNAME)
    }
    if (-not (Test-NtCertTrusted $cert)) {
        if ($AllowCreate) {
            Write-Host 'Signing:  Windows now asks whether to install the certificate - answer Yes to trust it.'
            try { Add-NtCertTrust $cert } catch { Write-Host ('Signing:  not trusted ({0}); the exe is signed but Windows will show it as untrusted.' -f $_.Exception.Message) }
        }
    }
    # timestamp so the signature stays valid after the certificate expires; offline -> without
    $sig = $null; $chk = $null
    foreach ($ts in 'http://timestamp.digicert.com', 'http://timestamp.sectigo.com', '') {
        try {
            if ($ts -ne '') { $sig = Set-AuthenticodeSignature -FilePath $File -Certificate $cert -HashAlgorithm SHA256 -TimestampServer $ts -ErrorAction Stop }
            else { $sig = Set-AuthenticodeSignature -FilePath $File -Certificate $cert -HashAlgorithm SHA256 -ErrorAction Stop }
        } catch { }
        $chk = Get-AuthenticodeSignature -FilePath $File
        if ($null -ne $chk.SignerCertificate -and $chk.SignerCertificate.Thumbprint -eq $cert.Thumbprint) { break }
    }
    if ($null -eq $chk.SignerCertificate) { throw ('signing failed: {0}' -f $(if ($null -ne $sig) { [string]$sig.StatusMessage } else { 'unknown error' })) }
    ('{0} ({1}, valid to {2}{3})' -f [string]$chk.Status, $cert.Subject, $cert.NotAfter.ToString('yyyy-MM-dd'), $(if ($null -eq $chk.TimeStamperCertificate) { ', no timestamp' } else { '' }))
}

$build = Join-Path ([IO.Path]::GetTempPath()) ('NetworkToolBuild_' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
[void](New-Item -ItemType Directory -Path $build -Force)
try {
    # 1. pack the code (never Data / Libs: those stay next to the exe)
    $stage = Join-Path $build 'app'
    [void](New-Item -ItemType Directory -Path $stage -Force)
    Copy-Item -LiteralPath (Join-Path $root 'Network_tool.ps1') -Destination $stage
    Copy-Item -LiteralPath (Join-Path $root 'Modules') -Destination $stage -Recurse
    foreach ($extra in 'speed-servers.json', 'oui.txt') { $f = Join-Path $root $extra; if (Test-Path -LiteralPath $f) { Copy-Item -LiteralPath $f -Destination $stage } }
    Get-ChildItem -LiteralPath $stage -Recurse -File | Unblock-File -ErrorAction SilentlyContinue
    $zip = Join-Path $build 'NetworkTool.payload.zip'
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::CreateFromDirectory($stage, $zip, [System.IO.Compression.CompressionLevel]::Optimal, $false)
    $nFiles = @(Get-ChildItem -LiteralPath $stage -Recurse -File).Count
    Write-Host ('Packed:   {0} files ({1:N0} KB)' -f $nFiles, ((Get-Item -LiteralPath $zip).Length / 1KB))

    # 2. icon in the current theme
    Import-Module (Join-Path $root 'Modules\Core\NetTool.Theme.psm1') -DisableNameChecking
    Import-Module (Join-Path $root 'Modules\Core\NetTool.AppIcon.psm1') -DisableNameChecking
    $pal = Get-NtPalette
    $ico = Join-Path $build 'NetworkTool.ico'
    [void](New-NtAppIconFile -Path $ico -Back $pal['Back'] -Line $pal['Line'] -Text $pal['Text'] -Hi $pal['Hi'])
    Write-Host ('Icon:     theme {0}' -f (Get-NtThemeName))

    # 3. compile against this machine's PowerShell 5.1 engine
    $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    if (-not (Test-Path -LiteralPath $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
    if (-not (Test-Path -LiteralPath $csc)) { throw 'The .NET Framework 4 C# compiler (csc.exe) was not found.' }
    $sma = [System.Management.Automation.PSObject].Assembly.Location
    $tmpExe = Join-Path $build 'NETWORK_TOOL.exe'
    $out = & $csc /nologo /target:winexe /optimize+ /platform:anycpu ('/win32icon:' + $ico) ('/resource:' + $zip + ',NetworkTool.payload.zip') `
        ('/reference:' + $sma) /reference:System.Windows.Forms.dll /reference:System.Drawing.dll /reference:System.IO.Compression.dll /reference:System.Core.dll ('/out:' + $tmpExe) $src 2>&1
    if ($LASTEXITCODE -ne 0) { $out | ForEach-Object { Write-Host $_ }; throw 'Compiling NETWORK_TOOL.exe failed.' }

    # 3b. sign with this user's own code-signing certificate
    if (-not $NoSign) {
        try {
            $sigMsg = Invoke-NtLocalSign -File $tmpExe -AllowCreate (-not $NoPrompt)
            Write-Host ('Signed:   {0}' -f $sigMsg)
        } catch { Write-Host ('Signed:   NO - {0} (the exe works anyway)' -f $_.Exception.Message) }
    }

    try { Copy-Item -LiteralPath $tmpExe -Destination $exe -Force }
    catch { throw ('Could not write {0} - is the tool running from it? Close it (tray icon -> Exit) and build again.' -f $exe) }
    Write-Host ('Built:    {0}' -f $exe)
    Write-Host ('Data:     {0}' -f (Join-Path $OutDir 'Data'))

    # 4. Start menu entry (same taskbar identity as the tool's window)
    if (-not $NoStartMenu) {
        $lnk = Join-Path ([Environment]::GetFolderPath('Programs')) 'Network tool.lnk'
        [void](New-NtAppShortcut -Path $lnk -Target $exe -WorkDir $OutDir -Icon $exe -Description 'Network tool - LAN monitor')
        Write-Host ('Start menu: {0}' -f $lnk)
    }
} finally {
    try { Remove-Item -LiteralPath $build -Recurse -Force } catch { }
}

Write-Host ''
# the exe used to be called NetworkTool.exe: remove that old copy when it is not running
$oldExe = Join-Path $OutDir 'NetworkTool.exe'
if (Test-Path -LiteralPath $oldExe) {
    try { Remove-Item -LiteralPath $oldExe -Force -ErrorAction Stop; Write-Host 'Removed:  the old NetworkTool.exe (the exe is now called NETWORK_TOOL.exe)' }
    catch { Write-Host 'Note:     the old NetworkTool.exe is still running or locked; delete it later (the exe is now called NETWORK_TOOL.exe)' }
}
Write-Host 'Done. Start NETWORK_TOOL.exe (or "Network tool" in the Start menu), then right-click its taskbar'
Write-Host 'button -> Pin to taskbar. .\Network_tool.ps1 still works and is the same tool with the same data.'
