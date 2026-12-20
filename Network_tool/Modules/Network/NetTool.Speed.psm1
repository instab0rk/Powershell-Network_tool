# NetTool.Speed
# Test engine: idle latency + jitter, download, upload (with latency under load), then a
# packet-loss / jitter test against the internet host and the gateway.
# Invoke-NtSpeedSuite runs in a background runspace and reports through a shared hashtable.
# ASCII only.
#
# Method (no third-party speed-test client):
#   - Download / upload: several parallel HTTP(S) streams to public test servers. Before each
#     phase every known server is probed in parallel; the fastest ones that answer are tried in
#     order, so a blocked server (HTTP 403, timeout, ...) just means the next one is used.
#     The first part of each phase is warm-up and is left out of the result.
#   - Latency, jitter, loss: ICMP echo (ping). Jitter is the mean absolute difference between
#     consecutive replies. Resolution is 1 ms (Windows ping reports whole milliseconds).
#   - Upload counts bytes handed to the network stack, so very short tests can read a little high.
#
# Servers come from speed-servers.json next to Network_tool.ps1 when that file exists,
# otherwise from the built-in list below.

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking

$script:SpeedModules = @(
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1'),
    (Join-Path $PSScriptRoot 'NetTool.Speed.psm1')
)

$script:SpeedEngineSource = @'
using System;
using System.IO;
using System.Net;
using System.Threading;

public class NtSpeedTestV2
{
    private const string BrowserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36";

    private long bytes;
    private volatile bool stop;
    private int running;
    private string error = "";
    private readonly object errLock = new object();

    public long Bytes { get { return Interlocked.Read(ref bytes); } }
    public int Running { get { return Interlocked.CompareExchange(ref running, 0, 0); } }
    public string Error { get { lock (errLock) { return error; } } }

    public void Stop() { stop = true; }

    private void SetError(string message)
    {
        if (stop) { return; }
        lock (errLock) { if (error.Length == 0) { error = message; } }
    }

    private static string Bust(string url)
    {
        string sep = url.IndexOf('?') >= 0 ? "&" : "?";
        return url + sep + "r=" + Guid.NewGuid().ToString("N");
    }

    private static HttpWebRequest MakeRequest(string url, string method, int timeoutMs)
    {
        HttpWebRequest req = (HttpWebRequest)WebRequest.Create(Bust(url));
        req.Method = method;
        req.UserAgent = BrowserAgent;
        req.Accept = "*/*";
        req.Timeout = timeoutMs;
        req.ReadWriteTimeout = timeoutMs;
        req.KeepAlive = true;
        req.Headers[HttpRequestHeader.CacheControl] = "no-cache";
        if (url.IndexOf("speed.cloudflare.com", StringComparison.OrdinalIgnoreCase) >= 0)
        {
            req.Referer = "https://speed.cloudflare.com/";
            req.Headers["Origin"] = "https://speed.cloudflare.com";
        }
        return req;
    }

    // Checks every URL in parallel. Result per URL: "OK|<ms to first byte>" or "ERR|<reason>".
    public static string[] ProbeAll(string[] urls, bool post, int timeoutMs)
    {
        ServicePointManager.DefaultConnectionLimit = 128;
        ServicePointManager.Expect100Continue = false;
        string[] results = new string[urls.Length];
        Thread[] threads = new Thread[urls.Length];
        for (int i = 0; i < urls.Length; i++)
        {
            int idx = i;
            results[idx] = "ERR|timeout";
            threads[i] = new Thread(delegate() { results[idx] = ProbeOne(urls[idx], post, timeoutMs); });
            threads[i].IsBackground = true;
            threads[i].Start();
        }
        DateTime end = DateTime.UtcNow.AddMilliseconds(timeoutMs + 1000);
        for (int i = 0; i < threads.Length; i++)
        {
            int left = (int)(end - DateTime.UtcNow).TotalMilliseconds;
            if (left < 1) { left = 1; }
            threads[i].Join(left);
        }
        return results;
    }

    private static string ProbeOne(string url, bool post, int timeoutMs)
    {
        try
        {
            System.Diagnostics.Stopwatch sw = System.Diagnostics.Stopwatch.StartNew();
            HttpWebRequest req = MakeRequest(url, post ? "POST" : "GET", timeoutMs);
            if (post)
            {
                byte[] body = new byte[2048];
                req.ContentType = "application/octet-stream";
                req.ContentLength = body.Length;
                using (Stream rs = req.GetRequestStream()) { rs.Write(body, 0, body.Length); }
            }
            using (HttpWebResponse resp = (HttpWebResponse)req.GetResponse())
            {
                if (!post)
                {
                    using (Stream s = resp.GetResponseStream())
                    {
                        byte[] b = new byte[1];
                        s.Read(b, 0, 1);
                    }
                    req.Abort();
                }
                return "OK|" + sw.ElapsedMilliseconds;
            }
        }
        catch (WebException ex)
        {
            HttpWebResponse r = ex.Response as HttpWebResponse;
            if (r != null) { return "ERR|HTTP " + (int)r.StatusCode; }
            return "ERR|" + ex.Message;
        }
        catch (Exception ex2)
        {
            return "ERR|" + ex2.Message;
        }
    }

    public void Start(bool upload, string url, int streams)
    {
        ServicePointManager.DefaultConnectionLimit = 128;
        ServicePointManager.Expect100Continue = false;
        for (int i = 0; i < streams; i++)
        {
            Interlocked.Increment(ref running);
            Thread t = new Thread(delegate()
            {
                try
                {
                    if (upload) { UpLoop(url); } else { DownLoop(url); }
                }
                catch (Exception ex) { SetError(ex.Message); }
                finally { Interlocked.Decrement(ref running); }
            });
            t.IsBackground = true;
            t.Start();
        }
    }

    private void DownLoop(string url)
    {
        byte[] buf = new byte[65536];
        while (!stop)
        {
            HttpWebRequest req = MakeRequest(url, "GET", 15000);
            using (HttpWebResponse resp = (HttpWebResponse)req.GetResponse())
            using (Stream s = resp.GetResponseStream())
            {
                int n;
                while (!stop && (n = s.Read(buf, 0, buf.Length)) > 0)
                {
                    Interlocked.Add(ref bytes, n);
                }
                if (stop) { req.Abort(); }
            }
        }
    }

    private void UpLoop(string url)
    {
        byte[] chunk = new byte[65536];
        new Random().NextBytes(chunk);
        const int total = 8 * 1024 * 1024;
        while (!stop)
        {
            HttpWebRequest req = MakeRequest(url, "POST", 15000);
            req.ContentType = "application/octet-stream";
            req.ContentLength = total;
            req.AllowWriteStreamBuffering = false;
            using (Stream rs = req.GetRequestStream())
            {
                int sent = 0;
                while (sent < total && !stop)
                {
                    int n = Math.Min(chunk.Length, total - sent);
                    rs.Write(chunk, 0, n);
                    sent += n;
                    Interlocked.Add(ref bytes, n);
                }
                if (stop) { req.Abort(); return; }
            }
            using (WebResponse resp = req.GetResponse()) { }
        }
    }
}
'@

function Initialize-NtSpeedEngine {
    [CmdletBinding()]
    param()
    if ('NtSpeedTestV2' -as [type]) { return $true }
    try {
        Add-NtType -Source $script:SpeedEngineSource
        return $true
    } catch {
        Write-NtLog -Level Error -Message ('Could not compile the speed engine: {0}' -f $_.Exception.Message)
        return $false
    }
}

# ---------------------------------------------------------------------------- servers

# Each server: @{ Name; Down; Up }. Down or Up may be '' when a server only supports one direction.
# Uses speed-servers.json (next to Network_tool.ps1) when present, else the built-in list.
function Get-NtSpeedServers {
    [CmdletBinding()]
    param()
    $list = New-Object System.Collections.ArrayList

    $file = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'speed-servers.json'
    if (Test-Path -LiteralPath $file) {
        try {
            $json = Get-Content -LiteralPath $file -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            foreach ($item in @($json)) {
                foreach ($s in @($item)) {
                    $name = [string](Get-NtProp $s 'name' '')
                    $down = [string](Get-NtProp $s 'down' '')
                    $up   = [string](Get-NtProp $s 'up' '')
                    if ($name -and ($down -or $up)) { [void]$list.Add(@{ Name = $name; Down = $down; Up = $up }) }
                }
            }
        } catch {
            Write-NtLog -Level Warn -Message ('speed-servers.json could not be read ({0}); using the built-in list.' -f $_.Exception.Message)
        }
    }

    if ($list.Count -eq 0) {
        [void]$list.Add(@{ Name = 'Cloudflare'; Down = 'https://speed.cloudflare.com/__down?bytes=100000000'; Up = 'https://speed.cloudflare.com/__up' })
        [void]$list.Add(@{ Name = 'Tele2 (Sweden)'; Down = 'http://speedtest.tele2.net/100MB.zip'; Up = 'http://speedtest.tele2.net/upload.php' })
        [void]$list.Add(@{ Name = 'Hetzner Helsinki'; Down = 'https://hel1-speed.hetzner.com/100MB.bin'; Up = '' })
        [void]$list.Add(@{ Name = 'Hetzner Falkenstein'; Down = 'https://fsn1-speed.hetzner.com/100MB.bin'; Up = '' })
        [void]$list.Add(@{ Name = 'Hetzner Nuremberg'; Down = 'https://nbg1-speed.hetzner.com/100MB.bin'; Up = '' })
        [void]$list.Add(@{ Name = 'OVH'; Down = 'http://proof.ovh.net/files/100Mb.dat'; Up = '' })
        [void]$list.Add(@{ Name = 'Vultr Frankfurt'; Down = 'https://fra-de-ping.vultr.com/vultr.com.100MB.bin'; Up = '' })
        [void]$list.Add(@{ Name = 'ThinkBroadband'; Down = 'http://ipv4.download.thinkbroadband.com/100MB.zip'; Up = '' })
    }
    $list.ToArray()
}

# Probes every server for the given direction in parallel and returns the ones that answered,
# fastest first. Emits nothing when none answered (wrap the call in @( ) ).
function Get-NtWorkingServers {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Servers,
        [Parameter(Mandatory)][ValidateSet('Down', 'Up')][string]$Kind,
        [int]$TimeoutMs = 4000
    )
    $cands = @($Servers | Where-Object { [string](Get-NtProp $_ $Kind '') -ne '' })
    if ($cands.Count -eq 0) { return }

    $urls = New-Object System.Collections.ArrayList
    foreach ($c in $cands) { [void]$urls.Add([string]$c[$Kind]) }
    $res = [NtSpeedTestV2]::ProbeAll([string[]]$urls.ToArray(), ($Kind -eq 'Up'), $TimeoutMs)

    $ok = New-Object System.Collections.ArrayList
    for ($i = 0; $i -lt $cands.Count; $i++) {
        $text = [string]$res[$i]
        $name = [string]$cands[$i].Name
        if ($text.StartsWith('OK|')) {
            $ms = ConvertTo-NtInt $text.Substring(3) 9999
            [void]$ok.Add(@{ Server = $cands[$i]; Ms = $ms })
            Write-NtLog ('{0} server {1}: reachable, {2} ms' -f $Kind.ToLower(), $name, $ms)
        } else {
            $why = $text
            if ($text.StartsWith('ERR|')) { $why = $text.Substring(4) }
            Write-NtLog -Level Warn -Message ('{0} server {1}: {2}' -f $Kind.ToLower(), $name, $why)
        }
    }
    $sorted = @($ok | Sort-Object { $_.Ms })
    foreach ($o in $sorted) { $o.Server }
}

# ---------------------------------------------------------------------------- shared progress object

function New-NtSpeedSync {
    [CmdletBinding()]
    param()
    [hashtable]::Synchronized(@{
        Stage    = 'idle'        # idle | latency | download | upload | loss | done | cancelled | error
        Message  = 'Ready'
        Progress = 0.0
        Cancel   = $false
        LiveMbps = 0.0
        Down     = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
        Up       = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
        Result   = $null
    })
}

# ---------------------------------------------------------------------------- latency maths

# Rtts: numbers in ms, -1 = lost. Always returns a complete stats object, also for an empty list.
function Get-NtLatencyStats {
    [CmdletBinding()]
    param($Rtts)
    $list = @($Rtts | Where-Object { $null -ne $_ })
    $received = New-Object System.Collections.ArrayList
    $prev = $null
    $jsum = 0.0
    $jn = 0
    $burst = 0
    $maxBurst = 0
    foreach ($r in $list) {
        $v = [double]$r
        if ($v -lt 0) {
            $burst++
            if ($burst -gt $maxBurst) { $maxBurst = $burst }
            continue
        }
        $burst = 0
        [void]$received.Add($v)
        if ($null -ne $prev) { $jsum += [Math]::Abs($v - $prev); $jn++ }
        $prev = $v
    }

    $sent = $list.Count
    $got = $received.Count
    $min = 0.0; $avg = 0.0; $max = 0.0; $sd = 0.0; $jitter = 0.0
    if ($got -gt 0) {
        $m = $received | Measure-Object -Minimum -Maximum -Average
        $min = [double]$m.Minimum
        $max = [double]$m.Maximum
        $avg = [double]$m.Average
        $acc = 0.0
        foreach ($v in $received) { $acc += ($v - $avg) * ($v - $avg) }
        $sd = [Math]::Sqrt($acc / $got)
    }
    if ($jn -gt 0) { $jitter = $jsum / $jn }
    $loss = 0.0
    if ($sent -gt 0) { $loss = 100.0 * ($sent - $got) / $sent }

    [pscustomobject]@{
        Sent     = $sent
        Received = $got
        Lost     = ($sent - $got)
        LossPct  = [Math]::Round($loss, 2)
        Min      = [Math]::Round($min, 2)
        Avg      = [Math]::Round($avg, 2)
        Max      = [Math]::Round($max, 2)
        Jitter   = [Math]::Round($jitter, 2)
        StdDev   = [Math]::Round($sd, 2)
        MaxBurst = $maxBurst
    }
}

# Bufferbloat grade from how much latency rises under load.
function Get-NtBloatGrade {
    [CmdletBinding()]
    param([double]$IncreaseMs)
    if ($IncreaseMs -lt 5)   { return 'A+' }
    if ($IncreaseMs -lt 30)  { return 'A' }
    if ($IncreaseMs -lt 60)  { return 'B' }
    if ($IncreaseMs -lt 200) { return 'C' }
    if ($IncreaseMs -lt 400) { return 'D' }
    'F'
}

# What the measured connection is good for. Returns an array of @{ Use; Level (good|fair|poor); Why }.
# Rules of thumb (vendor guidance for calls / streaming, common gaming thresholds).
function Get-NtQualityVerdicts {
    [CmdletBinding()]
    param($Result)
    $out = New-Object System.Collections.ArrayList
    if ($null -eq $Result) { return , $out.ToArray() }
    $num = { param($v, $def); if ($null -eq $v) { return $def }; try { [double]$v } catch { $def } }
    $down = & $num (Get-NtProp (Get-NtProp $Result 'Down' $null) 'Mbps' $null) -1
    $up = & $num (Get-NtProp (Get-NtProp $Result 'Up' $null) 'Mbps' $null) -1
    $idle = & $num (Get-NtProp (Get-NtProp $Result 'Idle' $null) 'Avg' $null) -1
    $lossObj = Get-NtProp (Get-NtProp $Result 'Loss' $null) 'Internet' $null
    $loss = & $num (Get-NtProp $lossObj 'LossPct' $null) -1
    $jit = & $num (Get-NtProp $lossObj 'Jitter' $null) -1
    if ($jit -lt 0) { $jit = & $num (Get-NtProp (Get-NtProp $Result 'Idle' $null) 'Jitter' $null) -1 }
    $bloat = & $num (Get-NtProp (Get-NtProp $Result 'Bloat' $null) 'IncreaseMs' $null) -1
    $loaded = & $num (Get-NtProp (Get-NtProp $Result 'Bloat' $null) 'LoadedMs' $null) -1
    if ($down -lt 0 -and $idle -lt 0) { return , $out.ToArray() }
    $lossKnown = ($loss -ge 0)
    if (-not $lossKnown) { $loss = 0 }
    if ($jit -lt 0) { $jit = 0 }

    $add = {
        param($use, $good, $fair, $why)
        $lvl = 'poor'
        if ($good) { $lvl = 'good' } elseif ($fair) { $lvl = 'fair' }
        [void]$out.Add([pscustomobject]@{ Use = $use; Level = $lvl; Why = $why })
    }
    $worstLat = [Math]::Max($idle, $loaded)
    & $add 'Video calls' ($down -ge 4 -and $up -ge 3 -and $worstLat -lt 150 -and $jit -lt 30 -and $loss -lt 1) `
        ($down -ge 1.5 -and $up -ge 1 -and $worstLat -lt 300 -and $jit -lt 50 -and $loss -lt 3) `
        ('{0:N0}/{1:N0} Mbps, {2:N0} ms worst latency, {3:N1} ms jitter, {4:N1} % loss' -f $down, $up, $worstLat, $jit, $loss)
    $bl = $bloat; if ($bl -lt 0) { $bl = 0 }
    & $add 'Online gaming' ($idle -ge 0 -and $idle -lt 40 -and $jit -lt 10 -and $loss -lt 0.5 -and $bl -lt 30) `
        ($idle -ge 0 -and $idle -lt 80 -and $jit -lt 25 -and $loss -lt 2 -and $bl -lt 100) `
        ('ping {0:N0} ms, jitter {1:N1} ms, +{2:N0} ms under load, {3:N1} % loss' -f $idle, $jit, $bl, $loss)
    & $add '4K streaming' ($down -ge 25 -and $loss -lt 2) ($down -ge 15 -and $loss -lt 5) ('{0:N0} Mbps down (4K needs about 25)' -f $down)
    & $add 'HD streaming' ($down -ge 8 -and $loss -lt 2) ($down -ge 5) ('{0:N0} Mbps down (HD needs about 5-8)' -f $down)
    & $add 'Browsing' ($down -ge 10 -and $idle -lt 100) ($down -ge 3 -and $idle -lt 250) ('{0:N0} Mbps, {1:N0} ms ping' -f $down, $idle)
    & $add 'Uploads / backup' ($up -ge 20) ($up -ge 5) ('{0:N0} Mbps up' -f $up)
    , $out.ToArray()
}

# One ICMP echo. Returns the round trip in ms, or -1 when there was no reply.
function Send-NtPing {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Ping, [Parameter(Mandatory)][string]$Target, [int]$TimeoutMs = 1000)
    try {
        $r = $Ping.Send($Target, $TimeoutMs)
        if ([string]$r.Status -eq 'Success') { return [double]$r.RoundtripTime }
    } catch { }
    -1.0
}

# Sends Count pings to every target, one round per interval. Returns @{ target = ArrayList of rtts }.
function Invoke-NtPingSeries {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$Targets,
        [int]$Count = 20,
        [int]$IntervalMs = 100,
        [Parameter(Mandatory)]$Sync,
        [double]$From = 0,
        [double]$To = 10,
        [int]$TimeoutMs = 800
    )
    $series = @{}
    foreach ($t in $Targets) { $series[$t] = New-Object System.Collections.ArrayList }
    $ping = New-Object System.Net.NetworkInformation.Ping
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        for ($i = 0; $i -lt $Count; $i++) {
            if ($Sync.Cancel) { break }
            $tickStart = $sw.ElapsedMilliseconds
            foreach ($t in $Targets) {
                [void]$series[$t].Add((Send-NtPing -Ping $ping -Target $t -TimeoutMs $TimeoutMs))
            }
            $Sync.Progress = $From + ($To - $From) * (($i + 1) / [double]$Count)
            $wait = $IntervalMs - ($sw.ElapsedMilliseconds - $tickStart)
            if ($wait -gt 0) { Start-Sleep -Milliseconds ([int]$wait) }
        }
    } finally {
        try { $ping.Dispose() } catch { }
    }
    $series
}

# ---------------------------------------------------------------------------- transfer phase

# Runs one download or upload phase against one URL. Returns @{ Mbps; Bytes; Error; Loaded } (never $null).
function Invoke-NtTransferPhase {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Sync,
        [bool]$Upload,
        [Parameter(Mandatory)][string]$Url,
        [int]$Streams = 4,
        [int]$Seconds = 10,
        [string]$PingTarget = '',
        [double]$From = 0,
        [double]$To = 100
    )
    $out = @{ Mbps = 0.0; Bytes = [long]0; Error = ''; Loaded = (Get-NtLatencyStats @()); Server = ''; Tried = @() }
    $samples = $Sync.Down
    if ($Upload) { $samples = $Sync.Up }
    $test = New-Object NtSpeedTestV2
    $ping = New-Object System.Net.NetworkInformation.Ping
    $rtts = New-Object System.Collections.ArrayList
    try {
        $test.Start($Upload, $Url, $Streams)
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $limit = [double]($Seconds * 1000)
        $warm = [Math]::Min(2000, [int]($limit * 0.25))
        $lastB = [long]0
        $lastMs = [long]0
        $warmB = [long]-1
        $warmMs = [long]0
        $tick = 0

        while ($sw.ElapsedMilliseconds -lt $limit -and -not $Sync.Cancel) {
            Start-Sleep -Milliseconds 250
            $ms = [long]$sw.ElapsedMilliseconds
            $b = [long]$test.Bytes
            $dt = ($ms - $lastMs) / 1000.0
            if ($dt -gt 0) {
                $inst = (($b - $lastB) * 8.0) / 1000000.0 / $dt
                [void]$samples.Add([double]$inst)
                $Sync.LiveMbps = [double]$inst
            }
            $lastB = $b
            $lastMs = $ms
            if ($warmB -lt 0 -and $ms -ge $warm) { $warmB = $b; $warmMs = $ms }
            if ($PingTarget -and (($tick % 2) -eq 1)) {
                [void]$rtts.Add((Send-NtPing -Ping $ping -Target $PingTarget -TimeoutMs 500))
            }
            $tick++
            $Sync.Progress = $From + ($To - $From) * [Math]::Min(1.0, $ms / $limit)
            if ($test.Running -eq 0) { break }       # every stream ended (error)
        }

        $ms = [long]$sw.ElapsedMilliseconds
        $b = [long]$test.Bytes
        $test.Stop()
        $out.Bytes = $b
        if ($warmB -ge 0 -and ($ms - $warmMs) -gt 500) {
            $out.Mbps = (($b - $warmB) * 8.0) / 1000000.0 / (($ms - $warmMs) / 1000.0)
        } elseif ($ms -gt 0) {
            $out.Mbps = ($b * 8.0) / 1000000.0 / ($ms / 1000.0)
        }
        $out.Error = [string]$test.Error
        if ($b -le 0 -and -not $out.Error) { $out.Error = 'no data received' }
        $out.Loaded = Get-NtLatencyStats $rtts

        $w = 0
        while ($test.Running -gt 0 -and $w -lt 20) { Start-Sleep -Milliseconds 50; $w++ }
    } catch {
        $out.Error = $_.Exception.Message
        Write-NtLog -Level Error -Message ('Transfer phase failed: {0}' -f $_.Exception.Message)
        try { $test.Stop() } catch { }
    } finally {
        try { $ping.Dispose() } catch { }
    }
    $Sync.LiveMbps = 0.0
    $out
}

# Picks the best reachable servers for the direction and runs the phase on them, moving on to
# the next server when a transfer delivers no data. Returns a phase result plus Server and Tried.
function Invoke-NtTransferWithFallback {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Sync,
        [bool]$Upload,
        [Parameter(Mandatory)][object[]]$Servers,
        [int]$Streams = 4,
        [int]$Seconds = 10,
        [string]$PingTarget = '',
        [double]$From = 0,
        [double]$To = 100,
        [int]$MaxAttempts = 3
    )
    $kind = 'Down'
    $label = 'download'
    $samples = $Sync.Down
    if ($Upload) { $kind = 'Up'; $label = 'upload'; $samples = $Sync.Up }

    $Sync.Message = ('Choosing {0} server ...' -f $label)
    $cands = @(Get-NtWorkingServers -Servers $Servers -Kind $kind)
    $tried = New-Object System.Collections.ArrayList

    if ($cands.Count -eq 0) {
        $none = @{
            Mbps = 0.0; Bytes = [long]0; Loaded = (Get-NtLatencyStats @()); Server = ''; Tried = @()
            Error = ('No {0} test server answered (all blocked or offline). See the Log tab.' -f $label)
        }
        Write-NtLog -Level Error -Message $none.Error
        return $none
    }

    $out = $null
    $attempts = [Math]::Min($MaxAttempts, $cands.Count)
    for ($i = 0; $i -lt $attempts; $i++) {
        if ($Sync.Cancel) { break }
        $srv = $cands[$i]
        $name = [string]$srv.Name
        $Sync.Message = ('Measuring {0} speed via {1} ...' -f $label, $name)
        $samples.Clear()
        $out = Invoke-NtTransferPhase -Sync $Sync -Upload $Upload -Url ([string]$srv[$kind]) -Streams $Streams `
            -Seconds $Seconds -PingTarget $PingTarget -From $From -To $To
        $out.Server = $name
        [void]$tried.Add($name)
        if ($out.Bytes -gt 0) { break }
        Write-NtLog -Level Warn -Message ('{0} via {1} failed: {2}' -f $label, $name, $out.Error)
    }

    if ($null -eq $out) {
        $out = @{ Mbps = 0.0; Bytes = [long]0; Error = 'cancelled'; Loaded = (Get-NtLatencyStats @()); Server = ''; Tried = @() }
    }
    $out.Tried = $tried.ToArray()
    $out
}

# ---------------------------------------------------------------------------- the whole suite

function Invoke-NtSpeedSuite {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Sync, [hashtable]$Options = @{})

    $probe     = [string](Get-NtProp $Options 'ProbeHost' '1.1.1.1')
    $gw        = [string](Get-NtProp $Options 'GwIP' '')
    $downSecs  = ConvertTo-NtInt (Get-NtProp $Options 'DownSecs' 10) 10
    $upSecs    = ConvertTo-NtInt (Get-NtProp $Options 'UpSecs' 10) 10
    $idleCount = ConvertTo-NtInt (Get-NtProp $Options 'IdleCount' 20) 20
    $lossCount = ConvertTo-NtInt (Get-NtProp $Options 'LossCount' 100) 100
    $lossGap   = ConvertTo-NtInt (Get-NtProp $Options 'LossIntervalMs' 100) 100
    $downStr   = ConvertTo-NtInt (Get-NtProp $Options 'DownStreams' 6) 6
    $upStr     = ConvertTo-NtInt (Get-NtProp $Options 'UpStreams' 4) 4

    $result = [hashtable]::Synchronized(@{
        Time = (Get-Date); Target = $probe; Gateway = $gw
        Idle = $null; Down = $null; Up = $null; Loss = $null; Bloat = $null
    })
    $Sync.Result = $result

    try {
        if (-not (Initialize-NtSpeedEngine)) {
            $Sync.Stage = 'error'
            $Sync.Message = 'Could not start the speed engine (see Log tab).'
            return $false
        }
        try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
        $servers = @(Get-NtSpeedServers)

        # 1. idle latency and jitter
        $Sync.Stage = 'latency'
        $Sync.Message = 'Measuring idle latency and jitter ...'
        $s = Invoke-NtPingSeries -Targets @($probe) -Count $idleCount -IntervalMs 100 -Sync $Sync -From 0 -To 10
        $result.Idle = Get-NtLatencyStats $s[$probe]
        if ($Sync.Cancel) { $Sync.Stage = 'cancelled'; $Sync.Message = 'Cancelled'; return $false }

        # 2. download
        $Sync.Stage = 'download'
        $d = Invoke-NtTransferWithFallback -Sync $Sync -Upload $false -Servers $servers -Streams $downStr -Seconds $downSecs `
            -PingTarget $probe -From 10 -To 40
        $result.Down = $d
        if ($Sync.Cancel) { $Sync.Stage = 'cancelled'; $Sync.Message = 'Cancelled'; return $false }

        # 3. upload
        $Sync.Stage = 'upload'
        $u = Invoke-NtTransferWithFallback -Sync $Sync -Upload $true -Servers $servers -Streams $upStr -Seconds $upSecs `
            -PingTarget $probe -From 40 -To 70
        $result.Up = $u
        if ($Sync.Cancel) { $Sync.Stage = 'cancelled'; $Sync.Message = 'Cancelled'; return $false }

        # bufferbloat: how much latency rises while the line is full (download and upload separately;
        # the overall grade is the worse of the two)
        $idleAvg = [double]$result.Idle.Avg
        if ($result.Idle.Received -gt 0) {
            $bl = @{ IdleMs = [Math]::Round($idleAvg, 1); DownMs = -1.0; UpMs = -1.0; DownInc = -1.0; UpInc = -1.0; DownGrade = ''; UpGrade = ''
                     IncreaseMs = 0.0; LoadedMs = 0.0; Grade = '' }
            if ($d.Loaded.Received -gt 0) {
                $bl.DownMs = [Math]::Round([double]$d.Loaded.Avg, 1)
                $bl.DownInc = [Math]::Round([Math]::Max(0.0, [double]$d.Loaded.Avg - $idleAvg), 1)
                $bl.DownGrade = Get-NtBloatGrade $bl.DownInc
            }
            if ($u.Loaded.Received -gt 0) {
                $bl.UpMs = [Math]::Round([double]$u.Loaded.Avg, 1)
                $bl.UpInc = [Math]::Round([Math]::Max(0.0, [double]$u.Loaded.Avg - $idleAvg), 1)
                $bl.UpGrade = Get-NtBloatGrade $bl.UpInc
            }
            $inc = [Math]::Max([double]$bl.DownInc, [double]$bl.UpInc)
            if ($inc -ge 0) {
                $bl.IncreaseMs = $inc
                $bl.LoadedMs = [Math]::Max([double]$bl.DownMs, [double]$bl.UpMs)
                $bl.Grade = Get-NtBloatGrade $inc
                $result.Bloat = $bl
            }
        }

        # 4. packet loss and jitter: internet host and (when known) the gateway, side by side
        $Sync.Stage = 'loss'
        $Sync.Message = 'Measuring packet loss and jitter ...'
        $targets = @($probe)
        if ($gw -and $gw -ne $probe) { $targets += $gw }
        $series = Invoke-NtPingSeries -Targets $targets -Count $lossCount -IntervalMs $lossGap -Sync $Sync -From 70 -To 100
        $loss = @{ Internet = (Get-NtLatencyStats $series[$probe]); Gateway = $null; Count = $lossCount; IntervalMs = $lossGap }
        if ($targets.Count -gt 1) { $loss.Gateway = Get-NtLatencyStats $series[$gw] }
        $result.Loss = $loss

        if ($Sync.Cancel) { $Sync.Stage = 'cancelled'; $Sync.Message = 'Cancelled (partial results kept)'; return $false }
        $Sync.Progress = 100.0
        $Sync.Stage = 'done'
        $Sync.Message = 'Finished {0}' -f (Get-Date -Format 'HH:mm:ss')
        $true
    } catch {
        Write-NtLog -Level Error -Message ('Speed suite failed: {0}' -f $_.Exception.Message)
        $Sync.Stage = 'error'
        $Sync.Message = 'Test failed: ' + $_.Exception.Message
        $false
    }
}

Export-ModuleMember -Function Initialize-NtSpeedEngine, Get-NtSpeedServers, Get-NtWorkingServers, New-NtSpeedSync,
    Get-NtLatencyStats, Get-NtBloatGrade, Get-NtQualityVerdicts, Send-NtPing, Invoke-NtPingSeries, Invoke-NtTransferPhase,
    Invoke-NtTransferWithFallback, Invoke-NtSpeedSuite
