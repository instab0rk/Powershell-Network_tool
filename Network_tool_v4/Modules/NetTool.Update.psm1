# NetTool.Update
# Update check and self-update. Two ways, picked automatically:
#   git      - the tool's folder is a git working copy (yours): "git fetch" shows how many commits
#              you are behind; updating is "git pull --ff-only" (your own git login is used)
#   release  - otherwise: the latest GitHub release of Settings -> UPDATES -> repository
#              (owner/name) is compared with this version; updating downloads it and replaces the
#              program files (Network_tool.ps1, Modules, Launcher, Build-Exe.ps1, README,
#              speed-servers.json). Data and Libs are never touched; the old files are kept in
#              Data\backups\code-<version>.
# Both run in a worker runspace. ASCII only.

Import-Module (Join-Path $PSScriptRoot 'NetTool.Core.psm1') -DisableNameChecking

$script:CodeItems = @('Network_tool.ps1', 'Modules', 'Launcher', 'Build-Exe.ps1', 'README.txt', 'speed-servers.json')

function Get-NtGitExe {
    $c = Get-Command git.exe -ErrorAction SilentlyContinue
    if ($null -ne $c) { return [string]$c.Source }
    foreach ($pf in @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:LOCALAPPDATA)) {
        if ([string]::IsNullOrEmpty($pf)) { continue }
        foreach ($sub in 'Git\cmd\git.exe', 'Programs\Git\cmd\git.exe') { $p = Join-Path $pf $sub; if (Test-Path -LiteralPath $p) { return $p } }
    }
    ''
}

function Invoke-NtGit {
    param([string]$Git, [string]$Root, [string]$Arguments, [int]$TimeoutMs = 60000)
    $env:GIT_TERMINAL_PROMPT = '0'          # never wait for a password prompt in the background
    @(Invoke-NtNative -File $Git -Arguments ('-C "{0}" {1}' -f $Root, $Arguments) -TimeoutMs $TimeoutMs | Where-Object { $_ -ne '' })
}

function ConvertTo-NtVersion {
    param([string]$Text)
    $t = ($Text -replace '^[vV]', '').Trim()
    $v = $null
    if ([System.Version]::TryParse($t, [ref]$v)) { return $v }
    $null
}

function Get-NtGitHubJson {
    param([string]$Url, [string]$Token = '')
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
    $h = @{ 'User-Agent' = 'NetworkTool-update'; 'Accept' = 'application/vnd.github+json' }
    if ($Token -ne '') { $h['Authorization'] = 'Bearer ' + $Token }
    Invoke-RestMethod -Uri $Url -Headers $h -TimeoutSec 20 -ErrorAction Stop
}

# Worker: is there an update? Returns @{ Mode; Available; Current; Latest; Behind; Log; Notes; ZipUrl; Dirty; Error }
function Get-NtUpdateInfo {
    [CmdletBinding()]
    param([string]$Root, [string]$Repo = '', [string]$Token = '', [string]$Current = '0.0.0')
    $r = @{ Mode = 'none'; Available = $false; Current = $Current; Latest = ''; Behind = 0; Log = @(); Notes = ''; ZipUrl = ''; Dirty = $false; Error = '' }
    $git = Get-NtGitExe
    if ((Test-Path -LiteralPath (Join-Path $Root '.git')) -and $git -ne '') {
        $r.Mode = 'git'
        [void](Invoke-NtGit $git $Root 'fetch --quiet')
        $up = @(Invoke-NtGit $git $Root 'rev-parse --abbrev-ref --symbolic-full-name "@{u}"')
        if ($up.Count -eq 0 -or ($up -join ' ') -match 'fatal|no upstream') { $r.Error = 'this branch has no upstream on GitHub (git push -u ...)'; return $r }
        $n = 0
        [void][int]::TryParse((@(Invoke-NtGit $git $Root 'rev-list --count "HEAD..@{u}"') -join '').Trim(), [ref]$n)
        $r.Behind = $n
        $r.Available = ($n -gt 0)
        $r.Latest = (@(Invoke-NtGit $git $Root 'rev-parse --short "@{u}"') -join '').Trim()
        $r.Current = (@(Invoke-NtGit $git $Root 'rev-parse --short HEAD') -join '').Trim()
        if ($n -gt 0) { $r.Log = @(Invoke-NtGit $git $Root 'log --oneline --no-decorate -n 12 "HEAD..@{u}"') }
        $r.Dirty = (@(Invoke-NtGit $git $Root 'status --porcelain --untracked-files=no').Count -gt 0)
        return $r
    }
    if ($Repo -notmatch '^[A-Za-z0-9_.\-]+/[A-Za-z0-9_.\-]+$') { $r.Error = 'no repository set (Settings -> UPDATES)'; return $r }
    $r.Mode = 'release'
    try {
        $rel = Get-NtGitHubJson ('https://api.github.com/repos/{0}/releases/latest' -f $Repo) $Token
        $r.Latest = [string]$rel.tag_name
        $r.Notes = [string]$rel.body
        $asset = @($rel.assets | Where-Object { [string]$_.name -like '*.zip' })[0]
        # a .zip attached to the release (via the API address, which also works for private
        # repositories), else GitHub's source zip of the tag
        $r.ZipUrl = $(if ($null -ne $asset) { [string]$asset.url } else { [string]$rel.zipball_url })
        $lv = ConvertTo-NtVersion $r.Latest
        $cv = ConvertTo-NtVersion $Current
        $r.Available = ($null -ne $lv -and $null -ne $cv -and $lv -gt $cv)
    } catch { $r.Error = ('GitHub: {0}' -f $_.Exception.Message) }
    $r
}

# Worker: apply. Returns @{ Ok; Message }.
function Invoke-NtUpdateApply {
    [CmdletBinding()]
    param([string]$Root, [string]$Mode, [string]$ZipUrl = '', [string]$Token = '', [string]$BackupDir = '', [string]$Current = '')
    $res = @{ Ok = $false; Message = '' }
    if ($Mode -eq 'git') {
        $git = Get-NtGitExe
        $out = @(Invoke-NtGit $git $Root 'pull --ff-only' 120000)
        $txt = ($out -join "`n")
        if ($txt -match '(?i)fatal|error|abort|conflict|not possible') { $res.Message = ('git pull did not finish: {0}' -f $txt); return $res }
        $res.Ok = $true; $res.Message = $txt
        return $res
    }
    if ($ZipUrl -notmatch '^https://(api\.github\.com|github\.com|objects\.githubusercontent\.com|codeload\.github\.com)/') { $res.Message = 'unexpected download address'; return $res }
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('nettool-update-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        [void](New-Item -ItemType Directory -Path $tmp -Force)
        $zip = Join-Path $tmp 'update.zip'
        $h = @{ 'User-Agent' = 'NetworkTool-update' }
        if ($Token -ne '') { $h['Authorization'] = 'Bearer ' + $Token }
        if ($ZipUrl -match '/releases/assets/\d+$') { $h['Accept'] = 'application/octet-stream' }
        Invoke-WebRequest -Uri $ZipUrl -Headers $h -OutFile $zip -UseBasicParsing -TimeoutSec 180 -ErrorAction Stop
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $ex = Join-Path $tmp 'x'
        [System.IO.Compression.ZipFile]::ExtractToDirectory($zip, $ex)
        # the program may sit in a sub folder of the zip (GitHub zipballs: owner-repo-sha\...)
        $src = @(Get-ChildItem -LiteralPath $ex -Recurse -Filter 'Network_tool.ps1' | Sort-Object { $_.FullName.Length })[0]
        if ($null -eq $src -or -not (Test-Path -LiteralPath (Join-Path $src.DirectoryName 'Modules'))) { $res.Message = 'the download does not contain Network_tool.ps1 and Modules'; return $res }
        $from = $src.DirectoryName
        # keep the current program files
        if ($BackupDir -ne '') {
            $bk = Join-Path $BackupDir ('code-{0}_{1}' -f ($Current -replace '[^\w.\-]', '_'), (Get-Date).ToString('yyyy-MM-dd_HHmm'))
            [void](New-Item -ItemType Directory -Path $bk -Force)
            foreach ($it in $script:CodeItems) { $p = Join-Path $Root $it; if (Test-Path -LiteralPath $p) { Copy-Item -LiteralPath $p -Destination $bk -Recurse -Force } }
        }
        foreach ($it in $script:CodeItems) {
            $s = Join-Path $from $it
            if (-not (Test-Path -LiteralPath $s)) { continue }
            $d = Join-Path $Root $it
            if ((Get-Item -LiteralPath $s).PSIsContainer) {
                if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force }
                Copy-Item -LiteralPath $s -Destination $d -Recurse -Force
            } else { Copy-Item -LiteralPath $s -Destination $d -Force }
        }
        Get-ChildItem -LiteralPath $Root -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notlike (Join-Path $Root 'Data*') } | Unblock-File -ErrorAction SilentlyContinue
        $res.Ok = $true; $res.Message = ('updated from {0}' -f $ZipUrl)
    } catch { $res.Message = $_.Exception.Message }
    finally { try { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue } catch { } }
    $res
}

Export-ModuleMember -Function Get-NtGitExe, ConvertTo-NtVersion, Get-NtUpdateInfo, Invoke-NtUpdateApply
