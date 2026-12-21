#Requires -Version 5.1
<#
.SYNOPSIS
    Builds WifiHeatmap.exe: the whole tool as one program, with its own icon.

.DESCRIPTION
    - packs WifiHeatmap.ps1 and the src folder (never Data) into the exe
    - draws the icon in the current colour theme
    - compiles Launcher\WifiHeatmap.cs with the C# compiler that comes with Windows
    Nothing is downloaded and nothing needs to be installed.

    Next to WifiHeatmap.ps1 the exe starts that script, so your changes to the code count at once.
    Copied somewhere else on its own it runs the packed copy. Both use the Data folder next to the
    exe. Build again after changing the code, so the packed copy is up to date.

.EXAMPLE
    .\Build-Exe.ps1
    .\Build-Exe.ps1 -OutDir D:\Tools\WifiHeatmap
    .\Build-Exe.ps1 -StartMenu        # also adds a Start menu entry
#>
[CmdletBinding()]
param([string]$OutDir = '', [switch]$StartMenu)

$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -eq 'Core') { throw 'Run this in Windows PowerShell 5.1 (powershell.exe), not PowerShell 7: the exe uses the 5.1 engine.' }
$root = $PSScriptRoot
if ($OutDir -eq '') { $OutDir = $root }
if (-not (Test-Path -LiteralPath $OutDir)) { [void](New-Item -ItemType Directory -Path $OutDir -Force) }
$OutDir = (Resolve-Path -LiteralPath $OutDir).ProviderPath
$exe = Join-Path $OutDir 'WifiHeatmap.exe'

$build = Join-Path ([IO.Path]::GetTempPath()) ('WifiHeatmapBuild_' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
[void](New-Item -ItemType Directory -Path $build -Force)
try {
    # 1. pack
    $stage = Join-Path $build 'app'
    [void](New-Item -ItemType Directory -Path $stage -Force)
    Copy-Item -LiteralPath (Join-Path $root 'WifiHeatmap.ps1') -Destination $stage
    Copy-Item -LiteralPath (Join-Path $root 'src') -Destination $stage -Recurse
    Get-ChildItem -LiteralPath $stage -Recurse -File | Unblock-File
    $zip = Join-Path $build 'payload.zip'
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::CreateFromDirectory($stage, $zip)
    Write-Host ('Packed:  {0} files' -f @(Get-ChildItem -LiteralPath $stage -Recurse -File).Count)

    # 2. icon (a PNG inside an .ico file)
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    Add-Type -Path (Join-Path $root 'src\Native\Controls.cs') -ReferencedAssemblies System.Windows.Forms, System.Drawing
    $global:WmApp = @{ Settings = @{}; DataDir = (Join-Path $root 'Data') }
    foreach ($m in 'Core\Settings', 'UI\Theme', 'UI\MainWindow') { Import-Module (Join-Path $root ('src\{0}.psm1' -f $m)) -DisableNameChecking -Global -Force }
    Import-WmSettings
    Set-WmTheme ([string]$global:WmApp.Settings.Theme)
    $bmp = New-WmIconBitmap 256
    $png = New-Object System.IO.MemoryStream
    $bmp.Save($png, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
    $ico = Join-Path $build 'app.ico'
    $bw = New-Object System.IO.BinaryWriter ([System.IO.File]::Create($ico))
    try {
        foreach ($v in 0, 1, 1) { $bw.Write([uint16]$v) }
        foreach ($v in 0, 0, 0, 0) { $bw.Write([byte]$v) }          # 256 x 256
        $bw.Write([uint16]1); $bw.Write([uint16]32); $bw.Write([uint32]$png.Length); $bw.Write([uint32]22)
        $bw.Write($png.ToArray())
    } finally { $bw.Dispose() }
    Write-Host ('Icon:    theme {0}' -f (Get-WmThemeName))

    # 3. compile against this PC's PowerShell 5.1 engine
    $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    if (-not (Test-Path -LiteralPath $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
    if (-not (Test-Path -LiteralPath $csc)) { throw 'The C# compiler of .NET Framework 4 (csc.exe) was not found.' }
    $sma = [System.Management.Automation.PSObject].Assembly.Location
    $tmp = Join-Path $build 'WifiHeatmap.exe'
    $ErrorActionPreference = 'Continue'
    $out = & $csc /nologo /target:winexe /optimize+ /platform:anycpu "/win32icon:$ico" "/resource:$zip,WifiHeatmap.payload.zip" "/reference:$sma" /reference:System.Windows.Forms.dll /reference:System.IO.Compression.dll /reference:System.Core.dll "/out:$tmp" (Join-Path $root 'Launcher\WifiHeatmap.cs') 2>&1
    $ErrorActionPreference = 'Stop'
    if ($LASTEXITCODE -ne 0) { $out | ForEach-Object { Write-Host $_ }; throw 'Compiling WifiHeatmap.exe failed.' }
    try { Copy-Item -LiteralPath $tmp -Destination $exe -Force } catch { throw ('Could not write {0}. Close the tool if it is running, then build again.' -f $exe) }
    Write-Host ('Built:   {0}' -f $exe)

    if ($StartMenu) {
        $lnk = Join-Path ([Environment]::GetFolderPath('Programs')) 'WiFi Heatmap.lnk'
        $s = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
        $s.TargetPath = $exe; $s.WorkingDirectory = $OutDir; $s.Save()
        Write-Host ('Start menu: {0}' -f $lnk)
    }
} finally {
    Remove-Item -LiteralPath $build -Recurse -Force -ErrorAction SilentlyContinue
}
