#Requires -Version 5.1
<#
.SYNOPSIS
    Builds NetworkTool.exe: the Network tool as one program (Network_tool.ps1, Modules and
    speed-servers.json packed inside), with the tool's own icon.

.DESCRIPTION
    - packs Network_tool.ps1, the Modules folder and speed-servers.json (NOT Data, NOT Libs)
    - draws the icon in the tool's current colour theme
    - compiles Launcher\NetworkTool.cs with the C# compiler that comes with Windows (.NET 4)
      against this machine's Windows PowerShell 5.1 engine
    - writes NetworkTool.exe to -OutDir (default: this folder, next to Network_tool.ps1)
    - adds "Network tool" to the Start menu (skip with -NoStartMenu)

    The exe runs the tool inside its own process (no powershell.exe, no console) and reads Data,
    Libs and settings from the folder it is in. Next to Network_tool.ps1 it therefore uses the same
    Data folder as the script: start whichever you like, it is the same tool with the same data,
    and only one copy runs at a time.
    Build again after changing the code (or the colour theme, for the icon colours).

.EXAMPLE
    .\Build-Exe.ps1
    .\Build-Exe.ps1 -NoStartMenu
    .\Build-Exe.ps1 -OutDir D:\Tools\NetworkTool      # Data folder will then be D:\Tools\NetworkTool\Data
#>
[CmdletBinding()]
param([string]$OutDir = '', [switch]$NoStartMenu)

$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -eq 'Core') { throw 'Run this in Windows PowerShell 5.1 (powershell.exe), not PowerShell 7: the exe is built on the 5.1 engine.' }
$root = $PSScriptRoot
if ($OutDir -eq '') { $OutDir = $root }
if (-not (Test-Path -LiteralPath $OutDir)) { [void](New-Item -ItemType Directory -Path $OutDir -Force) }
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path
$exe = Join-Path $OutDir 'NetworkTool.exe'
$src = Join-Path $root 'Launcher\NetworkTool.cs'
if (-not (Test-Path -LiteralPath $src)) { throw "Missing $src" }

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
    Import-Module (Join-Path $root 'Modules\NetTool.Theme.psm1') -DisableNameChecking
    Import-Module (Join-Path $root 'Modules\NetTool.AppIcon.psm1') -DisableNameChecking
    $pal = Get-NtPalette
    $ico = Join-Path $build 'NetworkTool.ico'
    [void](New-NtAppIconFile -Path $ico -Back $pal['Back'] -Line $pal['Line'] -Text $pal['Text'] -Hi $pal['Hi'])
    Write-Host ('Icon:     theme {0}' -f (Get-NtThemeName))

    # 3. compile against this machine's PowerShell 5.1 engine
    $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    if (-not (Test-Path -LiteralPath $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
    if (-not (Test-Path -LiteralPath $csc)) { throw 'The .NET Framework 4 C# compiler (csc.exe) was not found.' }
    $sma = [System.Management.Automation.PSObject].Assembly.Location
    $tmpExe = Join-Path $build 'NetworkTool.exe'
    $out = & $csc /nologo /target:winexe /optimize+ /platform:anycpu ('/win32icon:' + $ico) ('/resource:' + $zip + ',NetworkTool.payload.zip') `
        ('/reference:' + $sma) /reference:System.Windows.Forms.dll /reference:System.Drawing.dll /reference:System.IO.Compression.dll /reference:System.Core.dll ('/out:' + $tmpExe) $src 2>&1
    if ($LASTEXITCODE -ne 0) { $out | ForEach-Object { Write-Host $_ }; throw 'Compiling NetworkTool.exe failed.' }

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
Write-Host 'Done. Start NetworkTool.exe (or "Network tool" in the Start menu), then right-click its taskbar'
Write-Host 'button -> Pin to taskbar. .\Network_tool.ps1 still works and is the same tool with the same data.'
Write-Host 'Testing github versioning -- does it work'
