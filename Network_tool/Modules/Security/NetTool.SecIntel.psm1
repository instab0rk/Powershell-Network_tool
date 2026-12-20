# NetTool.SecIntel
# Public security lists, downloaded into Data\intel and used only on this PC, so nothing about
# the LAN (device models, firmware, addresses) is ever sent anywhere. Every download is a plain
# HTTPS GET of a fixed address (no search terms, no IDs), only from the hosts below, only when
# you ask for it (or the daily update you switch on yourself). Unchanged lists are not fetched
# again (If-Modified-Since). Each file is checked for the expected format before it replaces the
# old one.
#
# Lists:
#   kev      CISA Known Exploited Vulnerabilities (vulnerabilities attacked in the wild)
#   eol      endoflife.date: end-of-life dates of products and versions
#   drop4/6  Spamhaus DROP: hijacked / criminal networks
#   feodo    abuse.ch Feodo Tracker: botnet command servers
#   firehol1 FireHOL level 1: well-known attackers (few false positives)
#   cve      (optional, large) the whole CVE list (CVEProject cvelistV5), turned into a small
#            local index: CVE id, vendor, product, score, date
# ASCII only.

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking

$script:IntelFeeds = [ordered]@{
    kev      = @{ Name = 'CISA known exploited vulnerabilities'; Url = 'https://www.cisa.gov/sites/default/files/feeds/known_exploited_vulnerabilities.json'; File = 'kev.json' }
    eol      = @{ Name = 'endoflife.date (end-of-life dates)'; Url = 'https://endoflife.date/api/v1/products/full'; File = 'eol.json' }
    drop4    = @{ Name = 'Spamhaus DROP (IPv4)'; Url = 'https://www.spamhaus.org/drop/drop_v4.json'; File = 'drop_v4.json' }
    drop6    = @{ Name = 'Spamhaus DROP (IPv6)'; Url = 'https://www.spamhaus.org/drop/drop_v6.json'; File = 'drop_v6.json' }
    feodo    = @{ Name = 'abuse.ch Feodo Tracker (botnet servers)'; Url = 'https://feodotracker.abuse.ch/downloads/ipblocklist.txt'; File = 'feodo.txt' }
    firehol1 = @{ Name = 'FireHOL level 1 (known attackers)'; Url = 'https://raw.githubusercontent.com/firehol/blocklist-ipsets/master/firehol_level1.netset'; File = 'firehol_level1.netset' }
}
$script:CveRelease = 'https://api.github.com/repos/CVEProject/cvelistV5/releases/latest'
$script:IntelHosts = @('www.cisa.gov', 'endoflife.date', 'www.spamhaus.org', 'feodotracker.abuse.ch', 'raw.githubusercontent.com', 'api.github.com', 'github.com',
    'objects.githubusercontent.com', 'release-assets.githubusercontent.com')

function Get-NtIntelFeeds { [CmdletBinding()] param() $script:IntelFeeds }

function Test-NtIntelHost {
    param([string]$Url)
    try {
        $u = [Uri]$Url
        if ($u.Scheme -ne 'https') { return $false }
        return ($script:IntelHosts -contains $u.Host.ToLowerInvariant())
    } catch { return $false }
}

function Get-NtIntelMeta {
    [CmdletBinding()]
    param([string]$Dir)
    $p = Join-Path $Dir 'meta.json'
    $m = @{}
    if (Test-Path -LiteralPath $p) {
        try {
            $o = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($pr in $o.PSObject.Properties) { $m[$pr.Name] = @{ Time = [string]$pr.Value.Time; Modified = [string]$pr.Value.Modified; Items = [int]$pr.Value.Items; Size = [long]$pr.Value.Size; Error = [string]$pr.Value.Error } }
        } catch { }
    }
    $m
}

function Save-NtIntelMeta {
    param([string]$Dir, [hashtable]$Meta)
    $o = [ordered]@{}
    foreach ($k in $Meta.Keys) { $o[$k] = [pscustomobject]$Meta[$k] }
    [IO.File]::WriteAllText((Join-Path $Dir 'meta.json'), ([pscustomobject]$o | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
}

# GET to a temp file. Returns @{ Status = 'new' | 'same' | 'error'; Path; Modified; Error }.
function Invoke-NtIntelGet {
    param([string]$Url, [string]$Since = '', [string]$Accept = '', [int]$TimeoutMs = 60000, $Sync = $null, [string]$Label = '')
    if (-not (Test-NtIntelHost $Url)) { return @{ Status = 'error'; Error = ('address not allowed: ' + $Url) } }
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
    $tmp = [IO.Path]::GetTempFileName()
    try {
        $req = [System.Net.HttpWebRequest]::Create($Url)
        $req.Timeout = $TimeoutMs
        $req.ReadWriteTimeout = $TimeoutMs
        $req.AllowAutoRedirect = $true
        $req.MaximumAutomaticRedirections = 5
        $req.UserAgent = 'NetworkTool-intel'
        $req.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate
        if ($Accept -ne '') { $req.Accept = $Accept }
        if ($Since -ne '') { try { $req.IfModifiedSince = [DateTime]::Parse($Since, [Globalization.CultureInfo]::InvariantCulture) } catch { } }
        $resp = $null
        try { $resp = $req.GetResponse() }
        catch [System.Net.WebException] {
            $r = $_.Exception.Response
            if ($null -ne $r -and [int]$r.StatusCode -eq 304) { $r.Close(); return @{ Status = 'same' } }
            throw
        }
        # redirects must stay on the allowed hosts too
        if (-not (Test-NtIntelHost ([string]$resp.ResponseUri))) { $resp.Close(); return @{ Status = 'error'; Error = ('redirected to a host that is not allowed: ' + $resp.ResponseUri.Host) } }
        $mod = ''
        try { $mod = $resp.Headers['Last-Modified'] } catch { }
        $total = [long]$resp.ContentLength
        $in = $resp.GetResponseStream()
        $out = [IO.File]::Create($tmp)
        try {
            $buf = New-Object byte[] 65536
            $got = [long]0
            $last = [DateTime]::MinValue
            while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                $out.Write($buf, 0, $n); $got += $n
                if ($null -ne $Sync -and ((Get-Date) - $last).TotalMilliseconds -gt 700) {
                    $last = Get-Date
                    $Sync.Status = $(if ($total -gt 0) { ('{0}: {1:N0} of {2:N0} MB' -f $Label, ($got / 1MB), ($total / 1MB)) } else { ('{0}: {1:N1} MB' -f $Label, ($got / 1MB)) })
                }
                if ($null -ne $Sync -and $Sync.Cancel) { throw 'stopped' }
            }
        } finally { $out.Close(); $in.Close(); $resp.Close() }
        @{ Status = 'new'; Path = $tmp; Modified = [string]$mod }
    } catch {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        @{ Status = 'error'; Error = $_.Exception.Message }
    }
}

# Checks a freshly downloaded list for the expected format; returns the number of entries
# (or throws).
function Test-NtIntelFile {
    param([string]$Key, [string]$Path)
    switch ($Key) {
        'kev' {
            $o = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
            $n = @($o.vulnerabilities).Count
            if ($n -lt 100 -or [string]@($o.vulnerabilities)[0].cveID -notmatch '^CVE-') { throw 'not the KEV catalog' }
            return $n
        }
        'eol' {
            $o = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
            $n = @($o.result).Count
            if ($n -lt 50 -or $null -eq @($o.result)[0].releases) { throw 'not the endoflife.date product list' }
            return $n
        }
        { $_ -eq 'drop4' -or $_ -eq 'drop6' } {
            $n = 0
            foreach ($l in [IO.File]::ReadLines($Path)) { if ($l -match '"cidr"\s*:\s*"[0-9a-fA-F:.]+/\d+"') { $n++ } }
            if ($n -lt 10) { throw 'not the DROP list' }
            return $n
        }
        default {
            $n = 0
            foreach ($l in [IO.File]::ReadLines($Path)) { $t = $l.Trim(); if ($t -ne '' -and -not $t.StartsWith('#') -and $t -match '^[0-9a-fA-F:.]+(/\d+)?$') { $n++ } }
            if ($n -lt 1) { throw 'no addresses in the list' }
            return $n
        }
    }
}

# Downloads / refreshes the lists. -Cve also fetches the whole CVE list (large) and builds the
# local index. Returns the new meta table.
function Update-NtIntelFeeds {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Dir, [string[]]$Only = @(), [bool]$Cve = $false, $Sync = $null)
    if (-not (Test-Path -LiteralPath $Dir)) { [void](New-Item -ItemType Directory -Path $Dir -Force) }
    $meta = Get-NtIntelMeta -Dir $Dir
    foreach ($k in @($script:IntelFeeds.Keys)) {
        if ($Only.Count -gt 0 -and $Only -notcontains $k) { continue }
        if ($null -ne $Sync -and $Sync.Cancel) { break }
        $f = $script:IntelFeeds[$k]
        if ($null -ne $Sync) { $Sync.Status = ('Downloading ' + $f.Name) }
        $dest = Join-Path $Dir $f.File
        $since = ''
        if ($meta.ContainsKey($k) -and (Test-Path -LiteralPath $dest)) { $since = [string]$meta[$k].Modified }
        $r = Invoke-NtIntelGet -Url $f.Url -Since $since -Sync $Sync -Label $f.Name
        if (-not $meta.ContainsKey($k)) { $meta[$k] = @{ Time = ''; Modified = ''; Items = 0; Size = 0; Error = '' } }
        if ($r.Status -eq 'same') { $meta[$k].Time = (Get-Date).ToString('o'); $meta[$k].Error = ''; continue }
        if ($r.Status -eq 'error') { $meta[$k].Error = [string]$r.Error; Write-NtLog -Level Warn -Message ('Intel list {0}: {1}' -f $k, $r.Error); continue }
        try {
            $n = Test-NtIntelFile -Key $k -Path $r.Path
            Move-Item -LiteralPath $r.Path -Destination $dest -Force
            $meta[$k] = @{ Time = (Get-Date).ToString('o'); Modified = [string]$r.Modified; Items = [int]$n; Size = [long](Get-Item -LiteralPath $dest).Length; Error = '' }
        } catch {
            Remove-Item -LiteralPath $r.Path -Force -ErrorAction SilentlyContinue
            $meta[$k].Error = ('download did not look right: ' + $_.Exception.Message)
        }
    }
    if ($Cve -and -not ($null -ne $Sync -and $Sync.Cancel)) {
        if (-not $meta.ContainsKey('cve')) { $meta['cve'] = @{ Time = ''; Modified = ''; Items = 0; Size = 0; Error = '' } }
        try {
            $n = Update-NtCveIndex -Dir $Dir -Sync $Sync
            if ($n -ge 0) { $meta['cve'] = @{ Time = (Get-Date).ToString('o'); Modified = ''; Items = [int]$n; Size = [long](Get-Item -LiteralPath (Join-Path $Dir 'cve-index.tsv')).Length; Error = '' } }
        } catch { $meta['cve'].Error = $_.Exception.Message; Write-NtLog -Level Warn -Message ('CVE list: ' + $_.Exception.Message) }
    }
    Save-NtIntelMeta -Dir $Dir -Meta $meta
    if ($null -ne $Sync) { $Sync.Status = 'Intel lists updated' }
    $meta
}

# The whole CVE list: the newest daily release of CVEProject/cvelistV5 (a zip of a zip of JSON
# files), read once and turned into cve-index.tsv: id, vendor, product, score, date - one line
# per affected product. The big download is deleted afterwards.
function Update-NtCveIndex {
    param([string]$Dir, $Sync)
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    if ($null -ne $Sync) { $Sync.Status = 'CVE list: looking for the newest release' }
    $rel = Invoke-NtIntelGet -Url $script:CveRelease -Accept 'application/vnd.github+json' -TimeoutMs 30000
    if ($rel.Status -ne 'new') { throw ('could not read the CVE release list: ' + [string]$rel.Error) }
    $json = Get-Content -LiteralPath $rel.Path -Raw -Encoding UTF8 | ConvertFrom-Json
    Remove-Item -LiteralPath $rel.Path -Force -ErrorAction SilentlyContinue
    $asset = @($json.assets | Where-Object { [string]$_.name -match '(?i)all_CVEs_at_midnight.*\.zip' }) | Select-Object -First 1
    if ($null -eq $asset) { throw 'no "all CVEs" file in the newest release' }
    $dl = Invoke-NtIntelGet -Url ([string]$asset.browser_download_url) -TimeoutMs 120000 -Sync $Sync -Label 'CVE list'
    if ($dl.Status -ne 'new') { throw ('download failed: ' + [string]$dl.Error) }
    $inner = $null
    $outFile = Join-Path $Dir 'cve-index.tmp'
    $w = New-Object System.IO.StreamWriter($outFile, $false, (New-Object System.Text.UTF8Encoding($false)))
    $count = 0
    try {
        $zip = [System.IO.Compression.ZipFile]::OpenRead($dl.Path)
        try {
            # the release is a zip that holds another zip (cves.zip); use it when it is there
            $src = $zip
            $nested = @($zip.Entries | Where-Object { $_.FullName -match '(?i)\.zip$' }) | Select-Object -First 1
            if ($null -ne $nested) {
                $inner = [IO.Path]::GetTempFileName()
                if ($null -ne $Sync) { $Sync.Status = 'CVE list: unpacking' }
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($nested, $inner, $true)
                $src = [System.IO.Compression.ZipFile]::OpenRead($inner)
            }
            try {
                $reId = [regex]'"cveId"\s*:\s*"(CVE-\d+-\d+)"'
                $rePub = [regex]'"datePublished"\s*:\s*"(\d{4}-\d{2}-\d{2})'
                $reAff = [regex]'"vendor"\s*:\s*"([^"]{1,80})"\s*,\s*"product"\s*:\s*"([^"]{1,120})"|"product"\s*:\s*"([^"]{1,120})"\s*,\s*"vendor"\s*:\s*"([^"]{1,80})"'
                $reScore = [regex]'"baseScore"\s*:\s*([0-9.]+)'
                $reState = [regex]'"state"\s*:\s*"REJECTED"'
                $total = $src.Entries.Count
                $i = 0
                foreach ($e in $src.Entries) {
                    $i++
                    if (-not $e.FullName.EndsWith('.json') -or $e.FullName -notmatch 'CVE-') { continue }
                    if ($null -ne $Sync -and ($i % 2000) -eq 0) {
                        $Sync.Status = ('CVE list: reading {0:N0} of {1:N0}' -f $i, $total)
                        if ($Sync.Cancel) { throw 'stopped' }
                    }
                    $sr = New-Object System.IO.StreamReader($e.Open())
                    try { $t = $sr.ReadToEnd() } finally { $sr.Close() }
                    if ($reState.IsMatch($t)) { continue }
                    $id = $reId.Match($t); if (-not $id.Success) { continue }
                    $pub = $rePub.Match($t)
                    $sc = 0.0
                    foreach ($m in $reScore.Matches($t)) { $v = 0.0; if ([double]::TryParse($m.Groups[1].Value, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$v) -and $v -gt $sc) { $sc = $v } }
                    $seen = @{}
                    foreach ($m in $reAff.Matches($t)) {
                        $ven = $m.Groups[1].Value; $prod = $m.Groups[2].Value
                        if ($ven -eq '') { $ven = $m.Groups[4].Value; $prod = $m.Groups[3].Value }
                        if ($ven -eq 'n/a' -and $prod -eq 'n/a') { continue }
                        $key = $ven + '|' + $prod
                        if ($seen.ContainsKey($key)) { continue }
                        $seen[$key] = $true
                        $w.WriteLine((@($id.Groups[1].Value, ($ven -replace '\s+', ' '), ($prod -replace '\s+', ' '), $sc.ToString('0.0', [Globalization.CultureInfo]::InvariantCulture), $pub.Groups[1].Value) -join "`t"))
                        $count++
                    }
                }
            } finally { if (-not [object]::ReferenceEquals($src, $zip)) { $src.Dispose() } }
        } finally { $zip.Dispose() }
    } finally {
        $w.Close()
        Remove-Item -LiteralPath $dl.Path -Force -ErrorAction SilentlyContinue
        if ($null -ne $inner) { Remove-Item -LiteralPath $inner -Force -ErrorAction SilentlyContinue }
    }
    if ($count -lt 1000) { Remove-Item -LiteralPath $outFile -Force -ErrorAction SilentlyContinue; throw 'the CVE file did not look right' }
    Move-Item -LiteralPath $outFile -Destination (Join-Path $Dir 'cve-index.tsv') -Force
    $count
}

# ---------------------------------------------------------------- reading the lists

function ConvertTo-NtNorm {
    param([string]$Text)
    ($Text.ToLowerInvariant() -replace '[^a-z0-9]', '')
}

# KEV entries: @{ Cve; Vendor; Product; Name; Added; Ransom; Action; VN (normalised vendor); PN }
function Get-NtKevList {
    [CmdletBinding()]
    param([string]$Dir)
    $p = Join-Path $Dir 'kev.json'
    if (-not (Test-Path -LiteralPath $p)) { return @() }
    $o = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json
    $list = New-Object System.Collections.ArrayList
    foreach ($v in @($o.vulnerabilities)) {
        [void]$list.Add(@{ Cve = [string]$v.cveID; Vendor = [string]$v.vendorProject; Product = [string]$v.product; Name = [string]$v.vulnerabilityName
            Added = [string]$v.dateAdded; Ransom = ([string]$v.knownRansomwareCampaignUse -eq 'Known'); Action = [string]$v.requiredAction
            VN = (ConvertTo-NtNorm ([string]$v.vendorProject)); PN = (ConvertTo-NtNorm ([string]$v.product)) })
    }
    $list.ToArray()
}

# endoflife.date products: @{ Name; Label; Category; Names (normalised names); Releases = @( @{ Name; Eol; IsEol; Latest } ) }
function Get-NtEolList {
    [CmdletBinding()]
    param([string]$Dir)
    $p = Join-Path $Dir 'eol.json'
    if (-not (Test-Path -LiteralPath $p)) { return @() }
    $o = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json
    $list = New-Object System.Collections.ArrayList
    foreach ($pr in @($o.result)) {
        $keys = New-Object System.Collections.ArrayList
        foreach ($k in @([string]$pr.label, [string]$pr.name) + @($pr.aliases)) { $n = ConvertTo-NtNorm ([string]$k); if ($n.Length -ge 5 -and -not $keys.Contains($n)) { [void]$keys.Add($n) } }
        $rels = New-Object System.Collections.ArrayList
        foreach ($r in @($pr.releases)) {
            [void]$rels.Add(@{ Name = [string]$r.name; Eol = [string]$r.eolFrom; IsEol = [bool]$r.isEol; Latest = $(try { [string]$r.latest.name } catch { '' }) })
        }
        [void]$list.Add(@{ Name = [string]$pr.name; Label = [string]$pr.label; Category = [string]$pr.category; Names = $keys.ToArray(); Releases = $rels.ToArray() })
    }
    $list.ToArray()
}

# IP block lists as sorted ranges. Returns @{ V4 = list of @{ S; E; List }; V6 = list of @{ Net(bytes); Bits; List } }
function Get-NtIpLists {
    [CmdletBinding()]
    param([string]$Dir)
    $v4 = New-Object System.Collections.ArrayList
    $v6 = New-Object System.Collections.ArrayList
    $add = {
        param([string]$Cidr, [string]$Name)
        $parts = $Cidr.Split('/')
        $ip = $null
        if (-not [System.Net.IPAddress]::TryParse($parts[0], [ref]$ip)) { return }
        $bits = $(if ($parts.Count -gt 1) { [int]$parts[1] } elseif ($ip.AddressFamily -eq 'InterNetwork') { 32 } else { 128 })
        if ($ip.AddressFamily -eq 'InterNetwork') {
            $b = $ip.GetAddressBytes(); [Array]::Reverse($b)
            $n = [BitConverter]::ToUInt32($b, 0)
            $all = [uint64]4294967295
            $mask = $(if ($bits -eq 0) { [uint64]0 } else { (($all -shl (32 - $bits)) -band $all) })
            $s = [uint32]([uint64]$n -band $mask)
            $e = [uint32]([uint64]$s + ($all -shr $bits))
            [void]$v4.Add(@{ S = $s; E = $e; List = $Name })
        } else {
            [void]$v6.Add(@{ Net = $ip.GetAddressBytes(); Bits = $bits; List = $Name })
        }
    }
    foreach ($k in 'drop4', 'drop6') {
        $p = Join-Path $Dir $script:IntelFeeds[$k].File
        if (-not (Test-Path -LiteralPath $p)) { continue }
        foreach ($l in [IO.File]::ReadLines($p)) { $m = [regex]::Match($l, '"cidr"\s*:\s*"([0-9a-fA-F:.]+/\d+)"'); if ($m.Success) { & $add $m.Groups[1].Value 'Spamhaus DROP' } }
    }
    foreach ($k in 'feodo', 'firehol1') {
        $p = Join-Path $Dir $script:IntelFeeds[$k].File
        if (-not (Test-Path -LiteralPath $p)) { continue }
        $nm = $(if ($k -eq 'feodo') { 'abuse.ch Feodo (botnet server)' } else { 'FireHOL level 1' })
        foreach ($l in [IO.File]::ReadLines($p)) { $t = $l.Trim(); if ($t -ne '' -and -not $t.StartsWith('#') -and $t -match '^[0-9a-fA-F:.]+(/\d+)?$') { & $add $t $nm } }
    }
    @{ V4 = $v4.ToArray(); V6 = $v6.ToArray() }
}

# Private, loopback, link-local, CGNAT, multicast and reserved space is never checked (FireHOL
# level 1 lists those "bogons" too).
function Test-NtPublicIp {
    [CmdletBinding()]
    param([string]$Ip)
    $a = $null
    if (-not [System.Net.IPAddress]::TryParse($Ip, [ref]$a)) { return $false }
    if ($a.AddressFamily -eq 'InterNetwork') {
        $b = $a.GetAddressBytes()
        if ($b[0] -eq 10 -or $b[0] -eq 127 -or $b[0] -eq 0 -or $b[0] -ge 224) { return $false }
        if ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) { return $false }
        if ($b[0] -eq 192 -and $b[1] -eq 168) { return $false }
        if ($b[0] -eq 169 -and $b[1] -eq 254) { return $false }
        if ($b[0] -eq 100 -and $b[1] -ge 64 -and $b[1] -le 127) { return $false }
        return $true
    }
    if ($a.IsIPv6LinkLocal -or $a.IsIPv6SiteLocal -or $a.IsIPv6Multicast -or [System.Net.IPAddress]::IsLoopback($a)) { return $false }
    $b = $a.GetAddressBytes()
    if (($b[0] -band 0xFE) -eq 0xFC) { return $false }
    if ($a.IsIPv4MappedToIPv6) { return (Test-NtPublicIp $a.MapToIPv4().ToString()) }
    $true
}

# Which lists contain this address (names, empty when none).
function Find-NtIpInLists {
    [CmdletBinding()]
    param($Lists, [string]$Ip)
    $hits = New-Object System.Collections.ArrayList
    $a = $null
    if (-not [System.Net.IPAddress]::TryParse($Ip, [ref]$a)) { return @() }
    if ($a.IsIPv4MappedToIPv6) { $a = $a.MapToIPv4() }
    if ($a.AddressFamily -eq 'InterNetwork') {
        $b = $a.GetAddressBytes(); [Array]::Reverse($b)
        $n = [BitConverter]::ToUInt32($b, 0)
        foreach ($r in $Lists.V4) { if ($n -ge $r.S -and $n -le $r.E -and -not $hits.Contains($r.List)) { [void]$hits.Add($r.List) } }
    } else {
        $ab = $a.GetAddressBytes()
        foreach ($r in $Lists.V6) {
            $ok = $true
            $full = [int][Math]::Floor($r.Bits / 8); $rest = $r.Bits % 8
            for ($i = 0; $i -lt $full -and $ok; $i++) { if ($ab[$i] -ne $r.Net[$i]) { $ok = $false } }
            if ($ok -and $rest -gt 0) { $m = [byte]((0xFF -shl (8 - $rest)) -band 0xFF); if (($ab[$full] -band $m) -ne ($r.Net[$full] -band $m)) { $ok = $false } }
            if ($ok -and -not $hits.Contains($r.List)) { [void]$hits.Add($r.List) }
        }
    }
    $hits.ToArray()
}

# CVEs in the local index for these (vendor, product) pairs. $Pairs: @( @{ V = normalised vendor; P = normalised product } )
# Returns a table "V|P" -> @{ Hits; Max; Top = @(ids) }.
function Find-NtCves {
    [CmdletBinding()]
    param([string]$Dir, $Pairs)
    $res = @{}
    $p = Join-Path $Dir 'cve-index.tsv'
    if (-not (Test-Path -LiteralPath $p) -or @($Pairs).Count -eq 0) { return $res }
    $byVendor = @{}
    foreach ($x in $Pairs) { if (-not $byVendor.ContainsKey($x.V)) { $byVendor[$x.V] = New-Object System.Collections.ArrayList }; [void]$byVendor[$x.V].Add($x.P) }
    foreach ($l in [IO.File]::ReadLines($p)) {
        $f = $l.Split("`t")
        if ($f.Count -lt 5) { continue }
        $vn = ConvertTo-NtNorm $f[1]
        if (-not $byVendor.ContainsKey($vn)) { continue }
        $pn = ConvertTo-NtNorm $f[2]
        if ($pn.Length -lt 3) { continue }
        foreach ($want in $byVendor[$vn]) {
            if ($want.Length -lt 3) { continue }
            if ($pn -eq $want -or ($pn.Length -ge 4 -and $want.Contains($pn)) -or ($want.Length -ge 4 -and $pn.Contains($want))) {
                $key = $vn + '|' + $want
                if (-not $res.ContainsKey($key)) { $res[$key] = @{ Hits = 0; Max = 0.0; Top = (New-Object System.Collections.ArrayList) } }
                $e = $res[$key]
                $e.Hits++
                $sc = 0.0; [void][double]::TryParse($f[3], [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$sc)
                if ($sc -gt $e.Max) { $e.Max = $sc }
                if ($sc -ge 7.0 -and $e.Top.Count -lt 8) { [void]$e.Top.Add(('{0} ({1})' -f $f[0], $f[3])) }
            }
        }
    }
    $res
}

Export-ModuleMember -Function Get-NtIntelFeeds, Get-NtIntelMeta, Update-NtIntelFeeds, Get-NtKevList, Get-NtEolList, Get-NtIpLists, Test-NtPublicIp, Find-NtIpInLists, Find-NtCves, ConvertTo-NtNorm
