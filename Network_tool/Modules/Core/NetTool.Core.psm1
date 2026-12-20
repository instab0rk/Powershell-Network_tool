# NetTool.Core
# Dependency-free helpers: logging, background workers, null-safe accessors, IPv4 math, formatting.
# ASCII only on purpose (Windows PowerShell 5.1 misreads non-ASCII characters in BOM-less files).
#
# Conventions used by every module:
#  - A function that returns a collection emits the items. Callers wrap the call in @( ... ),
#    which is always an array: empty when nothing came back, never $null.
#  - Data objects come from the New-Nt* factories in NetTool.Models. Every property has a
#    non-null default, so reading a property never produces $null.
#  - Anything that may legitimately be $null (Selected node, Hover, a missing cache entry) is
#    tested with  if ($null -ne $x)  or read through Get-NtProp.
#  - Event handlers and background workers never let an exception escape: they log it instead.

# ---------------------------------------------------------------------------- logging

function New-NtLogSink {
    [hashtable]::Synchronized(@{
        Lines = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
        Ver   = 0
    })
}

$script:LogSink = New-NtLogSink

# Workers run in their own runspace and have their own copy of this module. The GUI hands them
# its sink so their log lines show up in the Log tab.
function Set-NtLogSink {
    [CmdletBinding()]
    param($Sink)
    if ($null -ne $Sink) { $script:LogSink = $Sink }
}

function Get-NtLogSink { $script:LogSink }

function Write-NtLog {
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)][string]$Message = '',
        [ValidateSet('Info', 'Warn', 'Error')][string]$Level = 'Info'
    )
    try {
        $sink = $script:LogSink
        $line = '{0} [{1}] {2}' -f (Get-Date -Format 'HH:mm:ss'), $Level.ToUpper(), $Message
        [void]$sink.Lines.Add($line)
        if ($sink.Lines.Count -gt 400) { $sink.Lines.RemoveRange(0, 100) }
        $sink.Ver = [int]$sink.Ver + 1
    } catch { }
}

function Get-NtLog { $script:LogSink.Lines.ToArray() }

function Get-NtLogVersion { [int]$script:LogSink.Ver }

# ---------------------------------------------------------------------------- safe invocation

# Runs a scriptblock; on any error logs it and returns $Default instead of throwing.
function Invoke-NtSafe {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][scriptblock]$Action,
        $Default = $null,
        [string]$Context = 'operation'
    )
    try {
        & $Action
    } catch {
        Write-NtLog -Level Error -Message ('{0}: {1}' -f $Context, $_.Exception.Message)
        $Default
    }
}

# ---------------------------------------------------------------------------- background workers

function New-NtRunspace {
    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = 'MTA'
    $rs.Open()
    $rs
}

function Get-NtCoreModulePath { Join-Path $PSScriptRoot 'NetTool.Core.psm1' }

$script:WorkerBootstrap = {
    param($Mods, $Cmd, $CmdArgs, $Sink)
    $ErrorActionPreference = 'Continue'
    foreach ($m in $Mods) { Import-Module -Name $m -DisableNameChecking -ErrorAction Stop }
    if ($null -ne $Sink) { Set-NtLogSink -Sink $Sink }
    try {
        & $Cmd @CmdArgs
    } catch {
        Write-NtLog -Level Error -Message ('{0}: {1}' -f $Cmd, $_.Exception.Message)
        $null
    }
}

# Starts a command from the given modules in a runspace. Returns a worker object, or $null if
# it could not be started. Poll it with Test-NtWorkerDone and collect with Complete-NtWorker.
function Start-NtWorker {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Runspace,
        [Parameter(Mandatory)][string[]]$Modules,
        [Parameter(Mandatory)][string]$Command,
        [hashtable]$Arguments = @{}
    )
    try {
        $ps = [powershell]::Create()
        $ps.Runspace = $Runspace
        [void]$ps.AddScript($script:WorkerBootstrap.ToString())
        [void]$ps.AddArgument($Modules)
        [void]$ps.AddArgument($Command)
        [void]$ps.AddArgument($Arguments)
        [void]$ps.AddArgument($script:LogSink)
        [pscustomobject]@{
            PS      = $ps
            Handle  = $ps.BeginInvoke()
            Started = Get-Date
            Command = $Command
        }
    } catch {
        Write-NtLog -Level Error -Message ('Could not start worker {0}: {1}' -f $Command, $_.Exception.Message)
        $null
    }
}

function Test-NtWorkerDone {
    [CmdletBinding()]
    param($Worker)
    ($null -ne $Worker) -and $Worker.Handle.IsCompleted
}

# Returns the worker's last output object, or $null if it failed. Always disposes the worker.
function Complete-NtWorker {
    [CmdletBinding()]
    param($Worker)
    if ($null -eq $Worker) { return $null }
    $result = $null
    try {
        $out = $Worker.PS.EndInvoke($Worker.Handle)
        $shown = 0
        foreach ($err in $Worker.PS.Streams.Error) {
            if ($shown -ge 3) { break }
            Write-NtLog -Level Warn -Message ('{0}: {1}' -f $Worker.Command, $err.ToString())
            $shown++
        }
        if ($null -ne $out -and $out.Count -gt 0) { $result = $out[$out.Count - 1] }
    } catch {
        Write-NtLog -Level Error -Message ('{0} failed: {1}' -f $Worker.Command, $_.Exception.Message)
    } finally {
        try { $Worker.PS.Dispose() } catch { }
    }
    $result
}

# ---- compiled types cache
# Add-Type compiles C# on every start (about 0.2-0.6 s each, ~25 of them). Add-NtType compiles once
# into %LOCALAPPDATA%\NetworkTool\typecache\<hash of the source>.dll and loads that file on later
# starts. A changed source gets a new file. When the tool runs as administrator it compiles in
# memory instead (an elevated process should not load DLLs from a folder the user can write to).
$script:TypeCacheDir = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'NetworkTool\typecache'
$script:IsAdminProc = $null
function Add-NtType {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Source, [string[]]$References = @())
    $names = @([regex]::Matches($Source, '(?m)^\s*public\s+(?:static\s+|sealed\s+|abstract\s+)*(?:class|struct|enum)\s+(\w+)') | ForEach-Object { $_.Groups[1].Value })
    if ($names.Count -gt 0 -and ($names[0] -as [type])) { return }
    if ($null -eq $script:IsAdminProc) {
        try { $script:IsAdminProc = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) } catch { $script:IsAdminProc = $true }
    }
    if (-not $script:IsAdminProc) {
        try {
            $sha = [System.Security.Cryptography.SHA256]::Create()
            $key = $Source + '|' + ($References -join ',') + '|' + $PSVersionTable.PSVersion.ToString() + '|' + [Environment]::Version.ToString()
            $hash = (-join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($key)) | Select-Object -First 12 | ForEach-Object { $_.ToString('x2') }))
            $dll = Join-Path $script:TypeCacheDir ('nt-' + $hash + '.dll')
            if (Test-Path -LiteralPath $dll) {
                try { Add-Type -Path $dll -ErrorAction Stop; if ($names.Count -eq 0 -or ($names[0] -as [type])) { return } } catch { }
            }
            if (-not (Test-Path -LiteralPath $script:TypeCacheDir)) { [void](New-Item -ItemType Directory -Path $script:TypeCacheDir -Force) }
            $tmp = Join-Path $script:TypeCacheDir ('nt-' + $hash + '.' + [Guid]::NewGuid().ToString('N').Substring(0, 8) + '.tmp.dll')
            $p = @{ TypeDefinition = $Source; OutputAssembly = $tmp; OutputType = 'Library'; ErrorAction = 'Stop' }
            if ($References.Count -gt 0) { $p.ReferencedAssemblies = $References }
            Add-Type @p
            try { Move-Item -LiteralPath $tmp -Destination $dll -Force -ErrorAction Stop } catch { $dll = $tmp }
            Add-Type -Path $dll -ErrorAction Stop
            if ($names.Count -eq 0 -or ($names[0] -as [type])) { return }
        } catch { }
    }
    $p2 = @{ TypeDefinition = $Source; ErrorAction = 'Stop' }
    if ($References.Count -gt 0) { $p2.ReferencedAssemblies = $References }
    Add-Type @p2
}

if (-not ('NtHttpPoolV2' -as [type])) {
    Add-NtType -Source @'
using System;
using System.Collections;
using System.Collections.Generic;
using System.Net;
using System.Reflection;
using System.Runtime.InteropServices;
// Closes the kept-alive web connections of this process (.NET keeps HTTP connections open for
// about 100 s in case they are needed again), and - with administrator rights - resets the
// process's remaining IPv4 TCP connections. Used when all monitoring is paused.
public static class NtHttpPoolV2 {
    static List<ServicePoint> Points() {
        List<ServicePoint> sps = new List<ServicePoint>();
        FieldInfo f = typeof(ServicePointManager).GetField("s_ServicePointTable", BindingFlags.Static | BindingFlags.NonPublic);
        Hashtable table = (f == null) ? null : f.GetValue(null) as Hashtable;
        if (table == null) return sps;
        lock (table) {
            foreach (DictionaryEntry e in table) {
                WeakReference wr = e.Value as WeakReference;
                ServicePoint sp = ((wr != null) ? wr.Target : e.Value) as ServicePoint;
                if (sp != null) sps.Add(sp);
            }
        }
        return sps;
    }

    // idleMs: how long unused connections stay open (1000 while paused, 100000 = .NET default)
    public static int CloseAll(int idleMs) {
        int n = 0;
        try {
            ServicePointManager.MaxServicePointIdleTime = idleMs;
            FieldInfo gf = typeof(ServicePoint).GetField("m_ConnectionGroupList", BindingFlags.Instance | BindingFlags.NonPublic);
            foreach (ServicePoint sp in Points()) {
                try { sp.MaxIdleTime = idleMs; } catch { }
                List<string> names = new List<string>();
                Hashtable groups = (gf == null) ? null : gf.GetValue(sp) as Hashtable;
                if (groups != null) { lock (groups) { foreach (DictionaryEntry g in groups) names.Add((g.Key as string) ?? ""); } }
                if (names.Count == 0) names.Add("");
                foreach (string nm in names) { try { if (sp.CloseConnectionGroup(nm)) n++; } catch { } }
            }
        } catch { }
        return n;
    }

    [DllImport("iphlpapi.dll")] static extern uint GetExtendedTcpTable(IntPtr table, ref int size, bool sort, int af, int cls, uint reserved);
    [DllImport("iphlpapi.dll")] static extern uint SetTcpEntry(IntPtr row);

    // Resets (closes) this process's established IPv4 TCP connections. Needs administrator rights;
    // returns how many were closed, or -1 when Windows refused (no rights).
    public static int ResetTcp(int pid) {
        int n = 0;
        int size = 0;
        GetExtendedTcpTable(IntPtr.Zero, ref size, false, 2, 5, 0);
        if (size <= 0) return 0;
        size += 4096;
        IntPtr buf = Marshal.AllocHGlobal(size);
        IntPtr row = Marshal.AllocHGlobal(20);
        try {
            if (GetExtendedTcpTable(buf, ref size, false, 2, 5, 0) != 0) return 0;
            int count = Marshal.ReadInt32(buf);
            for (int i = 0; i < count; i++) {
                IntPtr r = new IntPtr(buf.ToInt64() + 4 + (long)i * 24);
                if (Marshal.ReadInt32(r, 20) != pid) continue;
                int state = Marshal.ReadInt32(r, 0);
                if (state != 5 && state != 8) continue;           // ESTABLISHED, CLOSE_WAIT
                byte[] b = new byte[20];
                Marshal.Copy(r, b, 0, 20);
                BitConverter.GetBytes(12).CopyTo(b, 0);              // MIB_TCP_STATE_DELETE_TCB
                Marshal.Copy(b, 0, row, 20);
                uint rc = SetTcpEntry(row);
                if (rc == 0) n++; else if (rc == 5 || rc == 317) return (n > 0) ? n : -1;
            }
        } finally { Marshal.FreeHGlobal(buf); Marshal.FreeHGlobal(row); }
        return n;
    }
}
'@
}

# Closes the process's kept-alive web connections; -Paused keeps new idle ones short (1 s).
function Close-NtHttpPool { param([bool]$Paused = $true) try { [NtHttpPoolV2]::CloseAll($(if ($Paused) { 1000 } else { 100000 })) } catch { 0 } }

# Resets this process's remaining IPv4 TCP connections (administrator only; -1 = not allowed).
function Reset-NtOwnTcp { try { [NtHttpPoolV2]::ResetTcp($PID) } catch { -1 } }

# Runs a Windows command-line tool (netsh, ...) hidden and returns its output lines, always read
# with the OEM code page the tools write in. The same text whether the tool runs as the script
# (console) or as NETWORK_TOOL.exe (no console) - so Wi-Fi names with e.g. ae / oe / aa decode the
# same way everywhere - and no console window flashes up.
function Invoke-NtNative {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$File, [string]$Arguments = '', [int]$TimeoutMs = 10000)
    $p = $null
    try {
        $si = New-Object System.Diagnostics.ProcessStartInfo
        $si.FileName = $File
        $si.Arguments = $Arguments
        $si.UseShellExecute = $false
        $si.CreateNoWindow = $true
        $si.RedirectStandardOutput = $true
        $si.RedirectStandardError = $true
        try { $si.StandardOutputEncoding = [System.Text.Encoding]::GetEncoding([System.Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage) } catch { }
        $p = [System.Diagnostics.Process]::Start($si)
        $outTask = $p.StandardOutput.ReadToEndAsync()
        $errTask = $p.StandardError.ReadToEndAsync()
        if (-not $p.WaitForExit($TimeoutMs)) { try { $p.Kill() } catch { } }
        $txt = ''
        try { $txt = [string]$outTask.Result } catch { }
        try { $e = [string]$errTask.Result; if ($e.Trim() -ne '') { $txt += "`n" + $e } } catch { }
        @($txt -split "`r?`n")
    } catch { @() } finally { if ($null -ne $p) { try { $p.Dispose() } catch { } } }
}

# ---------------------------------------------------------------------------- safety helpers

# A web address that is safe to hand to Windows to open: http or https only (no file:, no
# programs, no \\server shares), no user:password@ part. -LanOnly: the host must be a local
# network address (for addresses learned from devices, e.g. a router's UPnP "admin page").
function Test-NtWebUrl {
    param([string]$Url, [switch]$LanOnly)
    if ([string]::IsNullOrWhiteSpace($Url)) { return $false }
    $u = $null
    if (-not [System.Uri]::TryCreate($Url.Trim(), [System.UriKind]::Absolute, [ref]$u)) { return $false }
    if ($u.Scheme -ne 'http' -and $u.Scheme -ne 'https') { return $false }
    if ($u.UserInfo -ne '' -or $u.Host -eq '') { return $false }
    if ($LanOnly) {
        $h = $u.Host.Trim('[', ']')
        if ($h -notmatch '^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|169\.254\.|fe80:|f[cd][0-9a-f]{2}:)') { return $false }
    }
    $true
}

# Opens a web address in the browser, only if Test-NtWebUrl accepts it.
function Open-NtWebUrl {
    param([string]$Url, [switch]$LanOnly)
    if (-not (Test-NtWebUrl -Url $Url -LanOnly:$LanOnly)) { Write-NtLog -Level Warn -Message ('Blocked opening an unsafe address: {0}' -f $Url); return $false }
    Start-Process ([System.Uri]$Url.Trim()).AbsoluteUri
    $true
}

# Parses XML from devices without DTDs (no entity tricks, no outside files). $null when refused.
function ConvertTo-NtXml {
    param([string]$Text)
    if ($Text -match '(?i)<!DOCTYPE|<!ENTITY') { return $null }
    $set = New-Object System.Xml.XmlReaderSettings
    $set.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
    $set.XmlResolver = $null
    $set.MaxCharactersInDocument = 4MB
    $doc = New-Object System.Xml.XmlDocument
    $doc.XmlResolver = $null
    $r = [System.Xml.XmlReader]::Create((New-Object System.IO.StringReader($Text)), $set)
    try { $doc.Load($r) } finally { $r.Close() }
    , $doc
}

# Random secret from the cryptographic generator (dashboard key).
function New-NtSecretKey {
    param([int]$Length = 16)
    $chars = 'abcdefghjkmnpqrstuvwxyz23456789'
    $rng = New-Object System.Security.Cryptography.RNGCryptoServiceProvider
    $b = New-Object byte[] ($Length * 2)
    $rng.GetBytes($b)
    $rng.Dispose()
    $sb = New-Object System.Text.StringBuilder
    foreach ($x in $b) { if ($sb.Length -ge $Length) { break }; if ($x -lt 248) { [void]$sb.Append($chars[$x % $chars.Length]) } }
    while ($sb.Length -lt $Length) { [void]$sb.Append('x') }
    $sb.ToString()
}

# Secrets in settings.json (webhook, tokens, passwords) are stored encrypted for this Windows user
# (DPAPI): "dpapi:<base64>". Another user or another PC cannot read them.
function Protect-NtSecret {
    param([string]$Value)
    if ([string]::IsNullOrEmpty($Value) -or $Value.StartsWith('dpapi:')) { return $Value }
    try {
        Add-Type -AssemblyName System.Security
        $enc = [System.Security.Cryptography.ProtectedData]::Protect([System.Text.Encoding]::UTF8.GetBytes($Value), $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
        return ('dpapi:' + [Convert]::ToBase64String($enc))
    } catch { return $Value }
}
function Unprotect-NtSecret {
    param([string]$Value)
    if ([string]::IsNullOrEmpty($Value) -or -not $Value.StartsWith('dpapi:')) { return $Value }
    try {
        Add-Type -AssemblyName System.Security
        $dec = [System.Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($Value.Substring(6)), $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
        return [System.Text.Encoding]::UTF8.GetString($dec)
    } catch { return '' }
}

# A spreadsheet cell that Excel will not run as a formula (device names come from the network).
function ConvertTo-NtCsvSafe {
    param($Value)
    $t = [string]$Value
    if ($t.Length -gt 0 -and '=+-@'.IndexOf($t[0]) -ge 0 -and $t -notmatch '^-?\d+([.,]\d+)?$') { return ("'" + $t) }
    if ($t.Length -gt 0 -and ($t[0] -eq "`t" -or $t[0] -eq "`r")) { return ("'" + $t) }
    $t
}

function Stop-NtWorker {
    [CmdletBinding()]
    param($Worker)
    if ($null -eq $Worker) { return }
    try { [void]$Worker.PS.BeginStop($null, $null) } catch { }
}

function Set-NtSyncStatus {
    [CmdletBinding()]
    param($Sync, [string]$Text)
    if ($null -ne $Sync) { try { $Sync.Status = $Text } catch { } }
}

# ---------------------------------------------------------------------------- null-safe accessors

# Reads a property or dictionary key. Never throws and never returns $null: a missing member
# or a $null value gives $Default. Wrap array results in @( ) at the call site.
function Get-NtProp {
    [CmdletBinding()]
    param($InputObject, [string]$Name, $Default = $null)
    if ($null -eq $InputObject -or [string]::IsNullOrEmpty($Name)) { return $Default }
    $value = $null
    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name)) { $value = $InputObject[$Name] }
    } else {
        $prop = $InputObject.PSObject.Properties[$Name]
        if ($null -ne $prop) { $value = $prop.Value }
    }
    if ($null -eq $value) { return $Default }
    $value
}

function ConvertTo-NtInt {
    [CmdletBinding()]
    param($Value, [int]$Default = 0)
    try {
        if ($null -eq $Value -or "$Value" -eq '') { return $Default }
        [int][Math]::Round([double]$Value)
    } catch {
        $Default
    }
}

function ConvertTo-NtString {
    [CmdletBinding()]
    param($Value, [string]$Default = '')
    if ($null -eq $Value) { return $Default }
    [string]$Value
}

# ---------------------------------------------------------------------------- IPv4 math

function Test-NtIPv4 {
    [CmdletBinding()]
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $false }
    if ($Text -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { return $false }
    foreach ($octet in $Text.Split('.')) { if ([int]$octet -gt 255) { return $false } }
    $true
}

function ConvertTo-NtIPLong {
    [CmdletBinding()]
    param([string]$IP)
    if (-not (Test-NtIPv4 $IP)) { return [long]-1 }
    $o = $IP.Split('.')
    ([long]$o[0] -shl 24) + ([long]$o[1] -shl 16) + ([long]$o[2] -shl 8) + [long]$o[3]
}

function ConvertFrom-NtIPLong {
    [CmdletBinding()]
    param([long]$Value)
    '{0}.{1}.{2}.{3}' -f (($Value -shr 24) -band 255), (($Value -shr 16) -band 255), (($Value -shr 8) -band 255), ($Value -band 255)
}

# ---------------------------------------------------------------------------- formatting

function Format-NtRate {
    [CmdletBinding()]
    param($BytesPerSecond)
    $b = 0.0
    try { $b = [double]$BytesPerSecond } catch { $b = 0.0 }
    if ($b -ge 1MB) { return ('{0:N1} MB/s' -f ($b / 1MB)) }
    if ($b -ge 1KB) { return ('{0:N0} KB/s' -f ($b / 1KB)) }
    '{0:N0} B/s' -f $b
}

function Get-NtOsHint {
    [CmdletBinding()]
    param([int]$Ttl = 0)
    if ($Ttl -le 0)   { return 'unknown' }
    if ($Ttl -le 64)  { return "Linux / macOS / iOS / Android (TTL $Ttl)" }
    if ($Ttl -le 128) { return "Windows (TTL $Ttl)" }
    "Network device (TTL $Ttl)"
}

# A set "locally administered" bit means a randomized MAC (typical for phones and tablets).
function Test-NtPrivateMac {
    [CmdletBinding()]
    param([string]$Mac)
    if ([string]::IsNullOrEmpty($Mac) -or $Mac.Length -lt 2) { return $false }
    $Mac.Substring(1, 1).ToUpper() -in '2', '6', 'A', 'E'
}

# ---------------------------------------------------------------------------- UI scale
# One zoom factor for the whole window (screen DPI x window size). Custom-drawn canvases apply it
# with Graphics.ScaleTransform and draw at "logical" size = pixels / scale; mouse positions are
# divided by it. Standard controls get scaled fonts and sizes from the main script.
$script:UiScale = 1.0
function Get-NtUiScale { [double]$script:UiScale }
function Set-NtUiScale { param([double]$Scale) if ($Scale -gt 0.3 -and $Scale -lt 6) { $script:UiScale = $Scale } }

# ---------------------------------------------------------------------------- live-resize paint cache
# Drawn pages are slow to render in PowerShell. Every paint renders the visible part into a
# bitmap and keeps it; while the window edge is being dragged ("busy") a page is re-rendered at
# most every 250 ms and shows the kept bitmap in between, so the window follows the mouse live.
$script:UiBusy = $false
$script:PaintCache = @{}
# a new colour theme: drawn pages must not reuse their old pictures
function Clear-NtPaintCache { foreach ($c in @($script:PaintCache.Values)) { try { $c.Bmp.Dispose() } catch { } }; $script:PaintCache.Clear() }
$script:PaintClock = [System.Diagnostics.Stopwatch]::StartNew()
function Set-NtUiBusy { param([bool]$Busy) $script:UiBusy = $Busy }
function Test-NtUiBusy { [bool]$script:UiBusy }

# $Draw gets a Graphics whose origin is the control's top-left corner (control pixels).
# Returns $true when it really rendered, $false when it showed the kept bitmap.
function Invoke-NtCachedPaint {
    param($Control, $Event, [scriptblock]$Draw)
    $vx = 0; $vy = 0; $vw = $Control.ClientSize.Width; $vh = $Control.ClientSize.Height
    $par = $Control.Parent
    if ($null -ne $par -and $par -is [System.Windows.Forms.ScrollableControl] -and $par.AutoScroll) {
        # only the part visible in the scrolling parent
        $vx = [Math]::Max(0, -$Control.Left); $vy = [Math]::Max(0, -$Control.Top)
        $vw = [Math]::Min($vw - $vx, $par.ClientSize.Width); $vh = [Math]::Min($vh - $vy, $par.ClientSize.Height)
    }
    if ($vw -lt 1 -or $vh -lt 1) { return $false }
    $key = $Control.GetHashCode()
    $c = $script:PaintCache[$key]
    $now = $script:PaintClock.ElapsedMilliseconds
    if ($script:UiBusy -and $null -ne $c) {
        # while a resize is dragged: the last picture, stretched to the new size (fast); the real
        # drawing follows when the mouse rests
        $gr = $Event.Graphics
        $gr.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::Low
        $gr.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighSpeed
        $gr.DrawImage($c.Bmp, (New-Object System.Drawing.Rectangle($vx, $vy, $vw, $vh)))
        return $false
    }
    $bmp = $null
    if ($null -ne $c -and $c.Bmp.Width -eq $vw -and $c.Bmp.Height -eq $vh) { $bmp = $c.Bmp }
    else {
        if ($null -ne $c) { try { $c.Bmp.Dispose() } catch { } }
        $bmp = New-Object System.Drawing.Bitmap($vw, $vh, [System.Drawing.Imaging.PixelFormat]::Format32bppPArgb)
    }
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.TranslateTransform([single](-$vx), [single](-$vy))
        & $Draw $g
    } finally { $g.Dispose() }
    $Event.Graphics.DrawImageUnscaled($bmp, $vx, $vy)
    $script:PaintCache[$key] = @{ Bmp = $bmp; X = $vx; Y = $vy; T = $script:PaintClock.ElapsedMilliseconds }
    # keep memory in check: at most 4 pages cached
    if ($script:PaintCache.Count -gt 4) {
        $old = @($script:PaintCache.Keys | Where-Object { $_ -ne $key } | Sort-Object { [long]$script:PaintCache[$_].T })[0]
        try { $script:PaintCache[$old].Bmp.Dispose() } catch { }
        $script:PaintCache.Remove($old)
    }
    $true
}

# The state the "saved network" pages should show: the network picked in the address bar's drop-down
# (a read-only copy of the state built from Data\Networks\<name>) or, normally, $State itself.
function Resolve-NtViewState {
    [CmdletBinding()]
    param($State)
    if ($null -ne $State -and $State -is [hashtable] -and $null -ne $State.Hooks -and $null -ne $State.Hooks.ViewState) {
        try { $v = & $State.Hooks.ViewState; if ($null -ne $v) { return $v } } catch { }
    }
    $State
}

Export-ModuleMember -Function Add-NtType, Clear-NtPaintCache, Resolve-NtViewState, Get-NtUiScale, Set-NtUiScale, Set-NtUiBusy, Test-NtUiBusy, Invoke-NtCachedPaint, New-NtLogSink, Set-NtLogSink, Get-NtLogSink, Write-NtLog, Get-NtLog, Get-NtLogVersion,
    Test-NtWebUrl, Open-NtWebUrl, ConvertTo-NtXml, New-NtSecretKey, Protect-NtSecret, Unprotect-NtSecret, ConvertTo-NtCsvSafe, Invoke-NtNative, Close-NtHttpPool, Reset-NtOwnTcp, Invoke-NtSafe, New-NtRunspace, Get-NtCoreModulePath, Start-NtWorker, Test-NtWorkerDone, Complete-NtWorker,
    Stop-NtWorker, Set-NtSyncStatus, Get-NtProp, ConvertTo-NtInt, ConvertTo-NtString, Test-NtIPv4,
    ConvertTo-NtIPLong, ConvertFrom-NtIPLong, Format-NtRate, Get-NtOsHint, Test-NtPrivateMac
