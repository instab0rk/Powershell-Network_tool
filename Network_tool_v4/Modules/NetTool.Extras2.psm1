# NetTool.Extras2
# Workers for the second "daily IT" batch: IPv6 overview, Wi-Fi drop / roam log (Windows event
# log), captive portal and hotspot check, capture summary (.pcap / .pcapng), device security review
# (factory logins, old firmware / software), and the syslog listener for router logs. Read-only:
# nothing is changed on any device. ASCII only.

Import-Module (Join-Path $PSScriptRoot 'NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Intel.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.ToolsEngine.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Extras.psm1') -DisableNameChecking

if (-not ('NtPcapV1' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
// Reads a .pcap / .pcapng capture and returns a plain-text summary: top talkers, protocols, ports,
// DNS names asked for, TLS server names (SNI) and HTTP hosts. Read-only, no payload is kept.
public static class NtPcapV1 {
    class Acc { public long Pk; public long By; }
    static Dictionary<string, Acc> proto, talk, conv, ports;
    static Dictionary<string, int> dns, sni, http;
    static long pkts, bytes; static double t0 = -1, t1 = -1; static int skipped;

    static void Add(Dictionary<string, Acc> d, string k, int len) { Acc a; if (!d.TryGetValue(k, out a)) { a = new Acc(); d[k] = a; } a.Pk++; a.By += len; }
    static void Cnt(Dictionary<string, int> d, string k) { if (string.IsNullOrEmpty(k)) return; int v; d.TryGetValue(k, out v); d[k] = v + 1; }
    static ushort U16(byte[] b, int o) { return (ushort)((b[o] << 8) | b[o + 1]); }

    public static string Summarize(string path, int maxPackets) {
        proto = new Dictionary<string, Acc>(); talk = new Dictionary<string, Acc>(); conv = new Dictionary<string, Acc>(); ports = new Dictionary<string, Acc>();
        dns = new Dictionary<string, int>(); sni = new Dictionary<string, int>(); http = new Dictionary<string, int>();
        pkts = 0; bytes = 0; t0 = -1; t1 = -1; skipped = 0;
        byte[] all;
        using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite)) {
            long n = Math.Min(fs.Length, 512L * 1024 * 1024);
            all = new byte[n];
            int got = 0;
            while (got < n) { int r = fs.Read(all, got, (int)Math.Min(n - got, 1 << 20)); if (r <= 0) break; got += r; }
        }
        if (all.Length < 24) return "File too short to be a capture.";
        uint magic = BitConverter.ToUInt32(all, 0);
        if (magic == 0x0A0D0D0A) ReadNg(all, maxPackets);
        else if (magic == 0xA1B2C3D4 || magic == 0xA1B23C4D || magic == 0xD4C3B2A1 || magic == 0x4D3CB2A1) ReadClassic(all, maxPackets);
        else return "Not a pcap / pcapng file.";
        return Report(path);
    }

    static uint R32(byte[] b, int o, bool be) { return be ? (uint)((b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3]) : BitConverter.ToUInt32(b, o); }
    static ushort R16(byte[] b, int o, bool be) { return be ? (ushort)((b[o] << 8) | b[o + 1]) : BitConverter.ToUInt16(b, o); }

    static void ReadClassic(byte[] b, int max) {
        uint m = BitConverter.ToUInt32(b, 0);
        bool be = (m == 0xD4C3B2A1 || m == 0x4D3CB2A1);
        bool nano = (m == 0xA1B23C4D || m == 0x4D3CB2A1);
        int link = (int)R32(b, 20, be);
        int o = 24;
        while (o + 16 <= b.Length && pkts < max) {
            double ts = R32(b, o, be) + R32(b, o + 4, be) / (nano ? 1e9 : 1e6);
            int incl = (int)R32(b, o + 8, be), orig = (int)R32(b, o + 12, be);
            o += 16;
            if (incl < 0 || o + incl > b.Length) break;
            Packet(b, o, incl, orig, link, ts);
            o += incl;
        }
    }

    static void ReadNg(byte[] b, int max) {
        int o = 0;
        bool be = false;
        List<int> links = new List<int>(); List<double> res = new List<double>();
        while (o + 12 <= b.Length && pkts < max) {
            uint type = R32(b, o, be);
            if (type == 0x0A0D0D0A) { be = BitConverter.ToUInt32(b, o + 8) != 0x1A2B3C4D; links.Clear(); res.Clear(); }
            int len = (int)R32(b, o + 4, be);
            if (len < 12 || o + len > b.Length) break;
            if (type == 1) {
                links.Add(R16(b, o + 8, be));
                double r = 1e-6;
                int p = o + 16;
                while (p + 4 <= o + len - 4) {
                    int code = R16(b, p, be), ol = R16(b, p + 2, be);
                    if (code == 0) break;
                    if (code == 9 && ol >= 1) { byte v = b[p + 4]; r = (v & 0x80) != 0 ? Math.Pow(2, -(v & 0x7F)) : Math.Pow(10, -v); }
                    p += 4 + ((ol + 3) & ~3);
                }
                res.Add(r);
            } else if (type == 6) {
                int ifc = (int)R32(b, o + 8, be);
                ulong ts = ((ulong)R32(b, o + 12, be) << 32) | R32(b, o + 16, be);
                int cap = (int)R32(b, o + 20, be), orig = (int)R32(b, o + 24, be);
                int link = ifc < links.Count ? links[ifc] : 1;
                double r = ifc < res.Count ? res[ifc] : 1e-6;
                if (o + 28 + cap <= b.Length) Packet(b, o + 28, cap, orig, link, ts * r);
            } else if (type == 3) {
                int orig = (int)R32(b, o + 8, be);
                Packet(b, o + 12, Math.Min(orig, len - 16), orig, links.Count > 0 ? links[0] : 1, -1);
            }
            o += len;
        }
    }

    static void Packet(byte[] b, int o, int cap, int orig, int link, double ts) {
        pkts++; bytes += orig;
        if (ts >= 0) { if (t0 < 0 || ts < t0) t0 = ts; if (ts > t1) t1 = ts; }
        int end = o + cap;
        int et; int p;
        if (link == 1) {
            if (cap < 14) { skipped++; return; }
            et = U16(b, o + 12); p = o + 14;
            while ((et == 0x8100 || et == 0x88A8) && p + 4 <= end) { et = U16(b, p + 2); p += 4; }
        } else if (link == 101 || link == 12) { p = o; et = cap > 0 && (b[o] >> 4) == 6 ? 0x86DD : 0x0800; }
        else if (link == 228) { p = o; et = 0x0800; }
        else if (link == 229) { p = o; et = 0x86DD; }
        else if (link == 113) { if (cap < 16) { skipped++; return; } et = U16(b, o + 14); p = o + 16; }
        else { Add(proto, "other link type " + link, orig); return; }
        if (et == 0x0806) { Add(proto, "ARP", orig); return; }
        string src, dst; int ip, l4;
        if (et == 0x0800 && p + 20 <= end) {
            int ihl = (b[p] & 15) * 4; ip = b[p + 9];
            src = string.Format("{0}.{1}.{2}.{3}", b[p + 12], b[p + 13], b[p + 14], b[p + 15]);
            dst = string.Format("{0}.{1}.{2}.{3}", b[p + 16], b[p + 17], b[p + 18], b[p + 19]);
            l4 = p + ihl;
            int frag = U16(b, p + 6) & 0x1FFF;
            if (frag != 0) { Add(proto, "IPv4 fragment", orig); return; }
        } else if (et == 0x86DD && p + 40 <= end) {
            ip = b[p + 6];
            src = V6(b, p + 8); dst = V6(b, p + 24);
            l4 = p + 40;
            int guard = 0;
            while ((ip == 0 || ip == 43 || ip == 60) && l4 + 8 <= end && guard++ < 4) { ip = b[l4]; l4 += (b[l4 + 1] + 1) * 8; }
        } else { Add(proto, et == 0x88CC ? "LLDP" : ("ethertype 0x" + et.ToString("X4")), orig); return; }
        string v = et == 0x0800 ? "IPv4 " : "IPv6 ";
        Add(talk, src + " (sent)", orig);
        Add(talk, dst + " (received)", orig);
        string a = string.CompareOrdinal(src, dst) < 0 ? src + "  <->  " + dst : dst + "  <->  " + src;
        Add(conv, a, orig);
        if ((ip == 6 || ip == 17) && l4 + 8 <= end) {
            int sp = U16(b, l4), dp = U16(b, l4 + 2);
            string pn = ip == 6 ? "TCP" : "UDP";
            Add(proto, v + pn, orig);
            int svc = Math.Min(sp, dp);
            if (sp >= 49152 && dp < 49152) svc = dp; else if (dp >= 49152 && sp < 49152) svc = sp;
            Add(ports, pn + " " + svc, orig);
            int pay = ip == 6 ? l4 + ((b[l4 + 12] >> 4) * 4) : l4 + 8;
            if (pay > end) return;
            if (ip == 17 && (dp == 53 || dp == 5353) && pay + 12 <= end && (b[pay + 2] & 0x80) == 0) Cnt(dns, DnsName(b, pay + 12, end));
            if (ip == 6 && pay + 6 <= end && b[pay] == 0x16 && b[pay + 1] == 3 && b[pay + 5] == 1) Cnt(sni, Sni(b, pay, end));
            if (ip == 6 && pay + 16 <= end && (b[pay] == 'G' || b[pay] == 'P' || b[pay] == 'H')) Cnt(http, HttpHost(b, pay, end));
        } else if (ip == 1) Add(proto, v + "ICMP", orig);
        else if (ip == 58) Add(proto, v + "ICMPv6", orig);
        else if (ip == 2) Add(proto, v + "IGMP", orig);
        else Add(proto, v + "protocol " + ip, orig);
    }

    static string V6(byte[] b, int o) {
        byte[] x = new byte[16]; Array.Copy(b, o, x, 0, 16);
        return new System.Net.IPAddress(x).ToString();
    }

    static string DnsName(byte[] b, int o, int end) {
        StringBuilder sb = new StringBuilder();
        int guard = 0;
        while (o < end && guard++ < 64) {
            int l = b[o];
            if (l == 0 || l > 63 || o + 1 + l > end) break;
            if (sb.Length > 0) sb.Append('.');
            sb.Append(Encoding.ASCII.GetString(b, o + 1, l));
            o += 1 + l;
        }
        return sb.ToString().ToLowerInvariant();
    }

    static string Sni(byte[] b, int o, int end) {
        try {
            int p = o + 5;                         // handshake
            if (b[p] != 1) return null;
            p += 4 + 2 + 32;                       // type+len, version, random
            p += 1 + b[p];                         // session id
            p += 2 + U16(b, p);                    // cipher suites
            p += 1 + b[p];                         // compression
            int extEnd = p + 2 + U16(b, p); p += 2;
            if (extEnd > end) extEnd = end;
            while (p + 4 <= extEnd) {
                int t = U16(b, p), l = U16(b, p + 2);
                if (t == 0 && p + 9 <= extEnd) { int nl = U16(b, p + 7); if (p + 9 + nl <= end) return Encoding.ASCII.GetString(b, p + 9, nl).ToLowerInvariant(); }
                p += 4 + l;
            }
        } catch { }
        return null;
    }

    static string HttpHost(byte[] b, int o, int end) {
        int n = Math.Min(end - o, 2048);
        string s = Encoding.ASCII.GetString(b, o, n);
        if (!(s.StartsWith("GET ") || s.StartsWith("POST ") || s.StartsWith("HEAD ") || s.StartsWith("PUT "))) return null;
        int i = s.IndexOf("\r\nHost:", StringComparison.OrdinalIgnoreCase);
        if (i < 0) return null;
        int j = s.IndexOf("\r\n", i + 7);
        return (j > i ? s.Substring(i + 7, j - i - 7) : s.Substring(i + 7)).Trim().ToLowerInvariant();
    }

    static string Sz(long v) { if (v >= 1L << 30) return (v / 1073741824.0).ToString("0.0") + " GB"; if (v >= 1L << 20) return (v / 1048576.0).ToString("0.0") + " MB"; if (v >= 1024) return (v / 1024.0).ToString("0") + " KB"; return v + " B"; }

    static void Top(StringBuilder sb, string title, Dictionary<string, Acc> d, int n) {
        sb.AppendLine(title);
        List<KeyValuePair<string, Acc>> l = new List<KeyValuePair<string, Acc>>(d);
        l.Sort((x, y) => y.Value.By.CompareTo(x.Value.By));
        for (int i = 0; i < l.Count && i < n; i++) { var kv = l[i];
            sb.AppendLine(string.Format("  {0,-52} {1,10} {2,8} pkts  {3,5:0.0} %", kv.Key, Sz(kv.Value.By), kv.Value.Pk, bytes > 0 ? 100.0 * kv.Value.By / bytes : 0)); }
        if (d.Count == 0) sb.AppendLine("  (none)");
        sb.AppendLine();
    }
    static void TopN(StringBuilder sb, string title, Dictionary<string, int> d, int n) {
        sb.AppendLine(title + " (" + d.Count + ")");
        List<KeyValuePair<string, int>> l = new List<KeyValuePair<string, int>>(d);
        l.Sort((x, y) => y.Value.CompareTo(x.Value));
        for (int i = 0; i < l.Count && i < n; i++) sb.AppendLine(string.Format("  {0,6}x  {1}", l[i].Value, l[i].Key));
        if (d.Count == 0) sb.AppendLine("  (none seen)");
        sb.AppendLine();
    }

    static string Report(string path) {
        StringBuilder sb = new StringBuilder();
        double dur = (t0 >= 0 && t1 >= t0) ? t1 - t0 : 0;
        sb.AppendLine("CAPTURE SUMMARY  " + Path.GetFileName(path));
        sb.AppendLine(string.Format("{0} packets, {1}, {2:0.0} s{3}", pkts, Sz(bytes), dur, dur > 0 ? string.Format(" (average {0:0.00} Mbit/s)", bytes * 8 / dur / 1e6) : ""));
        if (t0 > 0) sb.AppendLine("From " + new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddSeconds(t0).ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss") + " to " + new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddSeconds(t1).ToLocalTime().ToString("HH:mm:ss"));
        sb.AppendLine();
        Top(sb, "PROTOCOLS", proto, 15);
        Top(sb, "TOP CONVERSATIONS", conv, 15);
        Top(sb, "TOP ADDRESSES", talk, 15);
        Top(sb, "TOP PORTS (service side)", ports, 15);
        TopN(sb, "DNS NAMES LOOKED UP", dns, 40);
        TopN(sb, "HTTPS SERVER NAMES (TLS SNI)", sni, 40);
        TopN(sb, "PLAIN HTTP HOSTS (unencrypted!)", http, 20);
        return sb.ToString();
    }
}

'@
}

if (-not ('NtHttpProbeV1' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Net;
using System.Text;
using System.Text.RegularExpressions;
// Reads the first part of a device's web page without checking its certificate (home devices use
// self-signed ones): status, Server header, page title, login realm. Nothing is sent but a GET.
public static class NtHttpProbeV1 {
    public static string[] Get(string url, int timeoutMs) {
        string status = "", server = "", title = "", realm = "", powered = "";
        try {
            HttpWebRequest req = (HttpWebRequest)WebRequest.Create(url);
            req.Timeout = timeoutMs; req.ReadWriteTimeout = timeoutMs;
            req.AllowAutoRedirect = true; req.MaximumAutomaticRedirections = 3;
            req.UserAgent = "Mozilla/5.0 NetworkTool";
            req.ServerCertificateValidationCallback = delegate { return true; };
            HttpWebResponse resp;
            try { resp = (HttpWebResponse)req.GetResponse(); }
            catch (WebException we) { resp = we.Response as HttpWebResponse; if (resp == null) return new string[] { "error: " + we.Status, "", "", "", "" }; }
            using (resp) {
                status = ((int)resp.StatusCode).ToString();
                server = resp.Headers["Server"] ?? "";
                powered = resp.Headers["X-Powered-By"] ?? "";
                realm = resp.Headers["WWW-Authenticate"] ?? "";
                using (Stream s = resp.GetResponseStream()) {
                    byte[] buf = new byte[65536]; int got = 0, r;
                    while (got < buf.Length && (r = s.Read(buf, got, buf.Length - got)) > 0) got += r;
                    string html = Encoding.UTF8.GetString(buf, 0, got);
                    Match m = Regex.Match(html, "<title[^>]*>(.*?)</title>", RegexOptions.IgnoreCase | RegexOptions.Singleline);
                    if (m.Success) title = WebUtility.HtmlDecode(Regex.Replace(m.Groups[1].Value, "\\s+", " ")).Trim();
                }
            }
        } catch (Exception ex) { return new string[] { "error: " + ex.Message, server, title, realm, powered }; }
        if (title.Length > 80) title = title.Substring(0, 80);
        return new string[] { status, server, title, realm, powered };
    }
}

'@
}

function Enable-NtTls {
    try { [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls -bor [System.Net.SecurityProtocolType]::Tls11 -bor [System.Net.SecurityProtocolType]::Tls12 } catch { }
}

# ============================================================================ capture summary

function Invoke-NtToolPcapView {
    [CmdletBinding()]
    param($Sync, [string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { Write-NtToolLine $Sync ('File not found: ' + $Path); return }
    Write-NtToolLine $Sync ('Reading {0} ...' -f $Path)
    try {
        $txt = [NtPcapV1]::Summarize($Path, 5000000)
        foreach ($l in ($txt -split "`r?`n")) { Write-NtToolLine $Sync $l }
        Write-NtToolLine $Sync 'Plain HTTP hosts are unencrypted: anyone on the path can read that traffic. SNI names show which HTTPS sites were opened (the content stays encrypted).'
    } catch { Write-NtToolLine $Sync ('ERROR: ' + $_.Exception.Message) }
}

# ============================================================================ IPv6 overview

function Test-NtTcp6 {
    param([string]$IP, [int]$Port = 443, [int]$TimeoutMs = 2500)
    $c = $null
    try {
        $c = New-Object System.Net.Sockets.TcpClient([System.Net.Sockets.AddressFamily]::InterNetworkV6)
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $iar = $c.BeginConnect([System.Net.IPAddress]::Parse($IP), $Port, $null, $null)
        if ($iar.AsyncWaitHandle.WaitOne($TimeoutMs) -and $c.Connected) { return [int]$sw.ElapsedMilliseconds }
        return -1
    } catch { return -1 } finally { if ($null -ne $c) { $c.Close() } }
}

function Get-NtV6Kind {
    param([string]$Addr)
    $a = $Addr.ToLower()
    if ($a.StartsWith('fe80')) { return 'link-local' }
    if ($a -match '^f[cd]') { return 'local (ULA)' }
    if ($a -match '^[23]') { return 'global' }
    if ($a -eq '::1') { return 'loopback' }
    'other'
}

# $MacNames: MAC (AA-BB-..) -> device name, to show which devices use IPv6.
function Invoke-NtToolIpv6 {
    [CmdletBinding()]
    param($Sync, [hashtable]$MacNames = @{})
    Enable-NtTls
    $issues = New-Object System.Collections.ArrayList
    Write-NtToolLine $Sync 'IPV6 OVERVIEW'
    Write-NtToolLine $Sync ''
    $up = @{}
    try { foreach ($a in @(Get-NetAdapter -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' })) { $up[[int]$a.ifIndex] = $a } } catch { }
    $addrs = @()
    try { $addrs = @(Get-NetIPAddress -AddressFamily IPv6 -ErrorAction Stop | Where-Object { $up.ContainsKey([int]$_.InterfaceIndex) }) } catch { Write-NtToolLine $Sync ('Cannot read IPv6 addresses: ' + $_.Exception.Message) }
    $hasGlobal = $false
    $temp = $false
    $prefixes = @{}
    Write-NtToolLine $Sync 'THIS PC'
    foreach ($g in @($addrs | Group-Object InterfaceAlias)) {
        Write-NtToolLine $Sync ('  {0}' -f $g.Name)
        foreach ($a in @($g.Group | Sort-Object { Get-NtV6Kind ([string]$_.IPAddress) })) {
            $ip = ([string]$a.IPAddress) -replace '%\d+$', ''
            $kind = Get-NtV6Kind $ip
            $how = [string]$a.PrefixOrigin
            if ([string]$a.SuffixOrigin -eq 'Random') { $how += ', temporary (privacy)'; $temp = $true }
            if ([string]$a.AddressState -ne 'Preferred') { $how += ', ' + [string]$a.AddressState }
            Write-NtToolLine $Sync ('    {0,-42} /{1,-3} {2,-12} {3}' -f $ip, $a.PrefixLength, $kind, $how)
            if ($kind -eq 'global') {
                $hasGlobal = $true
                try {
                    $bytes = [System.Net.IPAddress]::Parse($ip).GetAddressBytes()
                    $pre = (0..3 | ForEach-Object { '{0:x}' -f ([int]$bytes[$_ * 2] * 256 + [int]$bytes[$_ * 2 + 1]) }) -join ':'
                    $prefixes[$pre + '::/64'] = $true
                } catch { }
            }
        }
    }
    if ($addrs.Count -eq 0) { Write-NtToolLine $Sync '    (no IPv6 addresses)' }
    Write-NtToolLine $Sync ''
    if ($prefixes.Count -gt 0) { Write-NtToolLine $Sync ('Prefix from your ISP (via the router): {0}' -f (@($prefixes.Keys) -join ', ')) }
    $routes = @()
    try { $routes = @(Get-NetRoute -AddressFamily IPv6 -DestinationPrefix '::/0' -ErrorAction Stop | Where-Object { $up.ContainsKey([int]$_.InterfaceIndex) }) } catch { }
    if ($routes.Count -gt 0) { foreach ($r in $routes) { Write-NtToolLine $Sync ('Default route: via {0} on {1} (metric {2})' -f $r.NextHop, $r.InterfaceAlias, $r.RouteMetric) } }
    else { Write-NtToolLine $Sync 'Default route: none (the router does not announce IPv6, or IPv6 is off)' }
    $dns6 = @()
    try { $dns6 = @(Get-DnsClientServerAddress -AddressFamily IPv6 -ErrorAction Stop | Where-Object { $up.ContainsKey([int]$_.InterfaceIndex) } | ForEach-Object { $_.ServerAddresses } | Where-Object { $_ -and $_ -notmatch '^fec0:0:0:ffff::' } | Select-Object -Unique) } catch { }
    Write-NtToolLine $Sync ('IPv6 DNS servers: {0}' -f $(if ($dns6.Count -gt 0) { $dns6 -join ', ' } else { 'none (DNS goes over IPv4 - fine)' }))
    try {
        $pp = Get-NetIPv6Protocol -ErrorAction Stop
        Write-NtToolLine $Sync ('Privacy addresses: {0}   random interface IDs: {1}' -f $pp.UseTemporaryAddresses, $pp.RandomizeIdentifiers)
        if ([string]$pp.UseTemporaryAddresses -eq 'Disabled' -and $hasGlobal) { [void]$issues.Add('Privacy (temporary) addresses are off: websites can recognise this PC by its fixed IPv6 address.') }
    } catch { }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync 'CONNECTIVITY'
    $t1 = Test-NtTcp6 '2606:4700:4700::1111' 443
    $t2 = Test-NtTcp6 '2001:4860:4860::8888' 443
    Write-NtToolLine $Sync ('  Cloudflare over IPv6: {0}' -f $(if ($t1 -ge 0) { "OK ($t1 ms)" } else { 'no' }))
    Write-NtToolLine $Sync ('  Google over IPv6:     {0}' -f $(if ($t2 -ge 0) { "OK ($t2 ms)" } else { 'no' }))
    $pub6 = ''
    try {
        $req = [System.Net.HttpWebRequest]::Create('https://api64.ipify.org')
        $req.Timeout = 6000
        $resp = $req.GetResponse()
        try { $pub6 = (New-Object System.IO.StreamReader($resp.GetResponseStream())).ReadToEnd().Trim() } finally { $resp.Close() }
    } catch { }
    if ($pub6 -match ':') { Write-NtToolLine $Sync ('  Websites see you as:  {0} (IPv6 is used for browsing)' -f $pub6) }
    elseif ($pub6 -ne '') { Write-NtToolLine $Sync ('  Websites see you as:  {0} (IPv4 - IPv6 is not used)' -f $pub6) }
    $works = ($t1 -ge 0 -or $t2 -ge 0)
    if ($hasGlobal -and -not $works) { [void]$issues.Add('This PC has a global IPv6 address but cannot reach the internet over IPv6: apps may wait for IPv6 before falling back to IPv4 (slow page loads). Check the router''s IPv6 / firewall settings.') }
    if (-not $hasGlobal -and $routes.Count -gt 0) { [void]$issues.Add('The router announces an IPv6 route but this PC got no global address (DHCPv6 / SLAAC problem).') }
    if (-not $hasGlobal -and $routes.Count -eq 0) { [void]$issues.Add('No IPv6 here. Not a problem - everything works over IPv4. If your ISP offers IPv6, it can be turned on in the router.') }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync 'DEVICES USING IPV6 ON THE LAN'
    $nb = @()
    try { $nb = @(Get-NetNeighbor -AddressFamily IPv6 -ErrorAction Stop | Where-Object { $up.ContainsKey([int]$_.InterfaceIndex) -and [string]$_.IPAddress -notmatch '^ff' -and [string]$_.State -notin 'Unreachable', 'Incomplete' -and [string]$_.LinkLayerAddress -match '^([0-9A-Fa-f]{2}-){5}[0-9A-Fa-f]{2}$' -and [string]$_.LinkLayerAddress -ne '00-00-00-00-00-00' }) } catch { }
    $byMac = @{}
    foreach ($n in $nb) {
        $mac = ([string]$n.LinkLayerAddress).ToUpper()
        if (-not $byMac.ContainsKey($mac)) { $byMac[$mac] = New-Object System.Collections.ArrayList }
        [void]$byMac[$mac].Add(([string]$n.IPAddress -replace '%\d+$', ''))
    }
    if ($byMac.Count -eq 0) { Write-NtToolLine $Sync '  none seen yet (devices appear here after they talk IPv6 with this PC)' }
    foreach ($mac in @($byMac.Keys | Sort-Object)) {
        $nm = ''
        if ($MacNames.ContainsKey($mac)) { $nm = [string]$MacNames[$mac] }
        $kinds = @($byMac[$mac] | ForEach-Object { Get-NtV6Kind $_ } | Select-Object -Unique) -join ', '
        Write-NtToolLine $Sync ('  {0}  {1,-28} {2}' -f $mac, $(if ($nm) { $nm } else { '(unknown)' }), $kinds)
    }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync 'VERDICT'
    if ($issues.Count -eq 0) { Write-NtToolLine $Sync '  IPv6 works end to end.' }
    foreach ($i in $issues) { Write-NtToolLine $Sync ('  - ' + $i) }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync 'Note: devices with global IPv6 addresses are reachable from the internet only if the router''s IPv6 firewall allows it - most routers block incoming IPv6 by default.'
}

# ============================================================================ Wi-Fi drop / roam log

function Get-NtEventData {
    param($Event)
    $h = @{}
    try {
        $x = [xml]$Event.ToXml()
        foreach ($d in @($x.Event.EventData.Data)) { if ($null -ne $d -and $d.Name) { $h[[string]$d.Name] = [string]$d.'#text' } }
    } catch { }
    $h
}

# Disconnects, failed connects and access point changes from the WLAN AutoConfig event log.
function Invoke-NtToolWifiLog {
    [CmdletBinding()]
    param($Sync, [int]$Days = 7)
    Write-NtToolLine $Sync ('WI-FI CONNECTION LOG (last {0} days, from Windows'' WLAN event log)' -f $Days)
    $ev = @()
    try {
        $ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-WLAN-AutoConfig/Operational'; Id = 8001, 8002, 8003, 11004, 11005, 11010; StartTime = (Get-Date).AddDays(-$Days) } -ErrorAction Stop)
    } catch {
        if ($_.Exception.Message -match 'No events') { Write-NtToolLine $Sync 'No Wi-Fi events in this period (not on Wi-Fi, or the log was cleared).'; return }
        Write-NtToolLine $Sync ('Could not read the log: ' + $_.Exception.Message); return
    }
    $rows = New-Object System.Collections.ArrayList
    foreach ($e in $ev) {
        $d = Get-NtEventData $e
        $what = switch ([int]$e.Id) { 8001 { 'connected' } 8002 { 'FAILED to connect' } 8003 { 'DISCONNECTED' } 11004 { 'security stopped' } 11005 { 'security OK' } 11010 { 'security started' } default { [string]$e.Id } }
        $reason = ''
        foreach ($k in 'Reason', 'FailureReason') { if ($d.ContainsKey($k) -and [string]$d[$k] -ne '') { $reason = [string]$d[$k] } }
        [void]$rows.Add([pscustomobject]@{ T = $e.TimeCreated; Id = [int]$e.Id; What = $what; Ssid = [string]$d['SSID']; Bssid = ([string]$d['BSSID']).ToLower(); Reason = $reason })
    }
    $drops = @($rows | Where-Object { $_.Id -eq 8003 })
    $fails = @($rows | Where-Object { $_.Id -eq 8002 })
    $conns = @($rows | Where-Object { $_.Id -eq 8001 })
    Write-NtToolLine $Sync ('{0} connects, {1} disconnects, {2} failed connects' -f $conns.Count, $drops.Count, $fails.Count)
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync 'PER DAY (disconnects / failed)'
    for ($i = 0; $i -lt $Days; $i++) {
        $day = (Get-Date).Date.AddDays(-$i)
        $dn = @($drops | Where-Object { $_.T.Date -eq $day }).Count
        $fn = @($fails | Where-Object { $_.T.Date -eq $day }).Count
        Write-NtToolLine $Sync ('  {0}  {1,3} / {2,-3} {3}' -f $day.ToString('ddd dd.MM', [Globalization.CultureInfo]::InvariantCulture), $dn, $fn, ('#' * [Math]::Min(60, $dn + $fn)))
    }
    if ($drops.Count + $fails.Count -gt 0) {
        Write-NtToolLine $Sync ''
        Write-NtToolLine $Sync 'BY HOUR OF DAY (all days)'
        for ($h = 0; $h -lt 24; $h++) {
            $n = @($drops + $fails | Where-Object { $_.T.Hour -eq $h }).Count
            if ($n -gt 0) { Write-NtToolLine $Sync ('  {0:00}:00  {1,3} {2}' -f $h, $n, ('#' * [Math]::Min(60, $n))) }
        }
        Write-NtToolLine $Sync ''
        Write-NtToolLine $Sync 'REASONS'
        foreach ($g in @($drops + $fails | Group-Object Reason | Sort-Object Count -Descending | Select-Object -First 8)) {
            $r = [string]$g.Name; if ($r -eq '') { $r = '(no reason given)' }
            Write-NtToolLine $Sync ('  {0,4}x  {1}' -f $g.Count, $r)
        }
    }
    $aps = @($conns | Where-Object { $_.Bssid -ne '' } | Group-Object Bssid | Sort-Object Count -Descending)
    if ($aps.Count -gt 0) {
        Write-NtToolLine $Sync ''
        Write-NtToolLine $Sync 'ACCESS POINTS CONNECTED TO (BSSID = one radio of one access point)'
        foreach ($g in $aps) { Write-NtToolLine $Sync ('  {0}  {1,4}x  {2}' -f $g.Name, $g.Count, (@($g.Group | ForEach-Object { $_.Ssid } | Select-Object -Unique) -join ', ')) }
    }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync 'LATEST EVENTS'
    foreach ($r in ($rows | Sort-Object T -Descending | Select-Object -First 60)) {
        $extra = ''
        if ($r.Reason -ne '') { $extra = '  - ' + $r.Reason }
        Write-NtToolLine $Sync ('  {0}  {1,-18} {2,-24} {3}{4}' -f $r.T.ToString('dd.MM HH:mm:ss'), $r.What, $r.Ssid, $r.Bssid, $extra)
    }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync 'Hints: many disconnects at the same hours = interference or a router schedule; "roaming" between BSSIDs = the PC switches access points (fine if it stays connected); failures with "authentication" reasons = password / security mismatch.'
}

# ============================================================================ captive portal / hotspot check

function Invoke-NtToolHotspot {
    [CmdletBinding()]
    param($Sync, [int]$LanDevices = 0, [string]$Gateway = '')
    Enable-NtTls
    Write-NtToolLine $Sync 'HOTSPOT CHECK (hotels, trains, cafes, guest networks)'
    Write-NtToolLine $Sync ''
    # 1. captive portal
    $portal = ''
    $state = 'unknown'
    try {
        $req = [System.Net.HttpWebRequest]::Create('http://www.msftconnecttest.com/connecttest.txt')
        $req.AllowAutoRedirect = $false
        $req.Timeout = 6000
        $resp = $null
        try { $resp = $req.GetResponse() } catch [System.Net.WebException] { $resp = $_.Exception.Response }
        if ($null -ne $resp) {
            try {
                $code = [int]$resp.StatusCode
                $body = (New-Object System.IO.StreamReader($resp.GetResponseStream())).ReadToEnd()
                if ($code -eq 200 -and $body.Trim() -eq 'Microsoft Connect Test') { $state = 'open' }
                elseif ($code -ge 300 -and $code -lt 400) { $state = 'portal'; $portal = [string]$resp.Headers['Location'] }
                else {
                    $state = 'portal'
                    $m = [regex]::Match($body, '(?i)(?:url=|href=")(https?://[^"''\s>]+)')
                    if ($m.Success) { $portal = $m.Groups[1].Value }
                }
            } finally { $resp.Close() }
        } else { $state = 'offline' }
    } catch { $state = 'offline' }
    switch ($state) {
        'open'    { Write-NtToolLine $Sync 'Login page (captive portal): none - the internet is open.' }
        'portal'  {
            if ($portal -eq '') { $portal = 'http://www.msftconnecttest.com/redirect' }
            Write-NtToolLine $Sync ('Login page (captive portal): YES - {0}' -f $portal)
            Write-NtToolLine $Sync '  Opening it in your browser. Accept the terms / log in, then run this check again.'
            $Sync.Result = $portal
        }
        default   { Write-NtToolLine $Sync 'Login page (captive portal): could not tell - no internet at all, or HTTP is blocked.' }
    }
    Write-NtToolLine $Sync ''
    # 2. DNS
    Write-NtToolLine $Sync 'DNS'
    $sysOk = $false
    try { $sysOk = @([System.Net.Dns]::GetHostAddresses('www.microsoft.com')).Count -gt 0 } catch { }
    Write-NtToolLine $Sync ('  Network''s DNS:              {0}' -f $(if ($sysOk) { 'works' } else { 'FAILS' }))
    $d1 = Resolve-NtDnsA -Server '1.1.1.1' -Name 'www.microsoft.com' -TimeoutMs 2500
    Write-NtToolLine $Sync ('  Own DNS (UDP 53 to 1.1.1.1): {0}' -f $(if ($d1.Ok -and @($d1.Ips).Count -gt 0) { 'allowed' } else { 'BLOCKED (only the network''s DNS works)' }))
    $doh = ''
    try {
        $req = [System.Net.HttpWebRequest]::Create('https://cloudflare-dns.com/dns-query?name=example.com&type=A')
        $req.Accept = 'application/dns-json'; $req.Timeout = 6000
        $resp = $req.GetResponse(); try { $doh = (New-Object System.IO.StreamReader($resp.GetResponseStream())).ReadToEnd() } finally { $resp.Close() }
    } catch { }
    Write-NtToolLine $Sync ('  DNS over HTTPS:              {0}' -f $(if ($doh -match '"Answer"') { 'works' } else { 'blocked or no internet' }))
    Write-NtToolLine $Sync ''
    # 3. outbound ports (portquiz.net answers on every TCP port)
    Write-NtToolLine $Sync 'OUTGOING PORTS (TCP, tested against portquiz.net)'
    $ports = @(@(22, 'SSH'), @(53, 'DNS over TCP'), @(80, 'web'), @(443, 'web (HTTPS), SSTP / OpenVPN-TCP VPNs'), @(587, 'mail sending'), @(993, 'mail (IMAP)'), @(1194, 'OpenVPN'), @(1723, 'PPTP VPN'), @(3389, 'Remote Desktop'), @(5060, 'SIP phones'), @(8080, 'web alt'), @(8443, 'web alt'))
    $blocked = @()
    $base = Test-NtTcpOpen 'portquiz.net' 80 2500
    if (-not $base) { Write-NtToolLine $Sync '  portquiz.net not reachable - skipping the port test.' }
    else {
        foreach ($p in $ports) {
            if ($Sync.Cancel) { return }
            $ok = Test-NtTcpOpen 'portquiz.net' ([int]$p[0]) 2500
            if (-not $ok) { $blocked += $p[0] }
            Write-NtToolLine $Sync ('  {0,-6} {1,-8} {2}' -f $p[0], $(if ($ok) { 'open' } else { 'BLOCKED' }), $p[1])
        }
    }
    # 4. UDP (STUN): needed by WireGuard, IKEv2, QUIC, video calls
    $udpOk = $false
    try {
        $u = New-Object System.Net.Sockets.UdpClient
        try { $st = Invoke-NtStun -Udp $u -Server 'stun.l.google.com' -Port 19302 -TimeoutMs 2500; $udpOk = [bool]$st.Ok } finally { $u.Close() }
    } catch { }
    Write-NtToolLine $Sync ('  UDP    {0,-8} video calls, games, WireGuard / IKEv2 VPNs, QUIC' -f $(if ($udpOk) { 'open' } else { 'BLOCKED' }))
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync 'VPN OUTLOOK'
    if ($udpOk) { Write-NtToolLine $Sync '  WireGuard / IKEv2 (UDP) should work.' } else { Write-NtToolLine $Sync '  UDP is blocked: WireGuard / IKEv2 VPNs will not connect - use a VPN over TCP 443 (OpenVPN-TCP, SSTP, or the VPN app''s "stealth" / TCP mode).' }
    if ($blocked -contains 443) { Write-NtToolLine $Sync '  Even TCP 443 is blocked to outside servers: log in on the portal first.' }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync 'OTHER DEVICES'
    Write-NtToolLine $Sync ('  {0} other device(s) visible on this network.{1}' -f $LanDevices, $(if ($LanDevices -le 1) { ' Looks like client isolation (good on public Wi-Fi: other guests cannot reach you).' } else { ' Other guests can see this PC: keep file sharing off and the network set to "Public" in Windows.' }))
}

# ============================================================================ device security review

# year range of a Linux kernel series (for the age hint)
function Get-NtKernelAge {
    param([int]$Major, [int]$Minor)
    if ($Major -eq 2 -and $Minor -le 4) { return 'Linux 2.4 (2001-2004): ancient' }
    if ($Major -eq 2) { return 'Linux 2.6 (2004-2011): very old' }
    if ($Major -eq 3) { return 'Linux 3.x (2011-2015): old' }
    if ($Major -eq 4) { return 'Linux 4.x (2015-2019): getting old' }
    if ($Major -eq 5) { return 'Linux 5.x (2019-2022)' }
    if ($Major -ge 6) { return 'Linux 6.x (2022 or newer)' }
    ''
}

# Age hints from software names and versions in Server headers, UPnP and SNMP texts.
function Get-NtSoftwareHints {
    param([string]$Text)
    $h = New-Object System.Collections.ArrayList
    $m = [regex]::Match($Text, '(?i)Linux[/ ](\d+)\.(\d+)')
    if ($m.Success) { $k = Get-NtKernelAge ([int]$m.Groups[1].Value) ([int]$m.Groups[2].Value); if ($k) { [void]$h.Add($k) } }
    $m = [regex]::Match($Text, '(?i)MiniUPnPd/(\d+)\.(\d+)')
    if ($m.Success) {
        $v = [double]('{0}.{1}' -f $m.Groups[1].Value, $m.Groups[2].Value)
        if ($v -lt 1.9) { [void]$h.Add(('MiniUPnPd {0} (before 2014): old, had known security bugs' -f $v)) } elseif ($v -lt 2.1) { [void]$h.Add(('MiniUPnPd {0} (2014-2018)' -f $v)) }
    }
    if ($Text -match '(?i)RomPager/4\.0') { [void]$h.Add('RomPager 4.0x: very old web server ("Misfortune Cookie" bug, 2014) - update or replace') }
    if ($Text -match '(?i)\bBoa/0\.9') { [void]$h.Add('Boa web server: abandoned since 2005') }
    if ($Text -match '(?i)mini_httpd/1\.(1\d)\b') { [void]$h.Add('mini_httpd 1.1x: old embedded web server') }
    if ($Text -match '(?i)thttpd/2\.2') { [void]$h.Add('thttpd 2.2x: old embedded web server') }
    if ($Text -match '(?i)GoAhead') { [void]$h.Add('GoAhead embedded web server: often old firmware, check for updates') }
    $m = [regex]::Match($Text, '(?i)lighttpd/1\.4\.(\d+)')
    if ($m.Success -and [int]$m.Groups[1].Value -lt 50) { [void]$h.Add(('lighttpd 1.4.{0} (before 2018)' -f $m.Groups[1].Value)) }
    if ($Text -match '(?i)Apache/2\.2') { [void]$h.Add('Apache 2.2: end of life since 2017') }
    $m = [regex]::Match($Text, '(?i)nginx/1\.(\d+)')
    if ($m.Success -and [int]$m.Groups[1].Value -lt 14) { [void]$h.Add(('nginx 1.{0} (before 2018)' -f $m.Groups[1].Value)) }
    if ($Text -match '(?i)OpenSSL/(0\.9|1\.0)') { [void]$h.Add('OpenSSL 1.0 or older: end of life') }
    $years = @([regex]::Matches($Text, '\b(19[9]\d|20[0-2]\d)\b') | ForEach-Object { [int]$_.Value } | Where-Object { $_ -le (Get-Date).Year } | Sort-Object -Unique)
    if ($years.Count -gt 0) { [void]$h.Add(('build / copyright year seen: {0}' -f ($years[-1]))) }
    $h.ToArray()
}

# $Devices: "ip|name|vendor|model|upnpServer|ports,csv|role" per device.
function Invoke-NtToolDevReview {
    [CmdletBinding()]
    param($Sync, [string[]]$Devices = @(), [string]$Community = 'public')
    Enable-NtTls
    Write-NtToolLine $Sync 'DEVICE SECURITY REVIEW  (factory logins, old firmware / software)'
    Write-NtToolLine $Sync 'Read-only: reads each device''s web page header and title and its SNMP description. Nothing logs in.'
    Write-NtToolLine $Sync ''
    $flagged = 0
    foreach ($line in $Devices) {
        if ($Sync.Cancel) { return }
        $f = ([string]$line).Split('|')
        if ($f.Count -lt 7) { continue }
        $ip = $f[0]; $name = $f[1]; $vendor = $f[2]; $model = $f[3]; $upSrv = $f[4]; $role = $f[6]
        $ports = [int[]]@($f[5].Split(',') | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ })
        if ($role -eq 'This PC') { continue }
        $texts = New-Object System.Collections.ArrayList
        [void]$texts.Add($upSrv); [void]$texts.Add($model)
        $web = ''
        foreach ($p in @(80, 443, 8080, 8443, 8000)) {
            if (-not ($ports -contains $p)) { continue }
            $url = '{0}://{1}:{2}/' -f $(if ($p -eq 443 -or $p -eq 8443) { 'https' } else { 'http' }), $ip, $p
            $r = [NtHttpProbeV1]::Get($url, 4000)
            if ([string]$r[0] -notlike 'error*') {
                [void]$texts.Add([string]$r[1]); [void]$texts.Add([string]$r[2]); [void]$texts.Add([string]$r[3]); [void]$texts.Add([string]$r[4])
                $bits = @(); if ($r[2]) { $bits += ('"{0}"' -f $r[2]) }; if ($r[1]) { $bits += ('server ' + $r[1]) }
                if ($web -eq '') { $web = ('{0} {1}' -f $url, ($bits -join ', ')).Trim() }
            }
        }
        $snmp = ''
        try {
            $s = [NtSnmpV1]::Request($ip, $Community, [string[]]@('1.3.6.1.2.1.1.1.0'), $false, 600)
            if ($null -ne $s -and $s.Count -gt 0 -and [string]$s[0][1] -eq 'String') { $snmp = ([string]$s[0][2] -replace '\s+', ' '); [void]$texts.Add($snmp) }
        } catch { }
        $all = ($texts -join ' ')
        $login = Get-NtDefaultLoginHint -Vendor $vendor -Model $all -Ports $ports -Role $role
        $age = @(Get-NtSoftwareHints $all)
        $notes = @()
        if ($ports -contains 23) { $notes += 'Telnet open (unencrypted logins)' }
        if (($ports -contains 80) -and -not ($ports -contains 443) -and $web -ne '') { $notes += 'admin page over plain HTTP only' }
        if ($snmp -ne '' -and $Community -eq 'public') { $notes += 'SNMP answers to "public"' }
        if ($login -eq '' -and $age.Count -eq 0 -and $notes.Count -eq 0 -and $web -eq '' -and $snmp -eq '') { continue }
        $bad = ($login -ne '' -or $age.Count -gt 0 -or $notes.Count -gt 0)
        if ($bad) { $flagged++ }
        Write-NtToolLine $Sync ('{0}  {1}  {2}' -f $(if ($bad) { '[!]' } else { '[ ]' }), $ip, $name)
        if ($vendor -or $model) { Write-NtToolLine $Sync ('      device:   {0} {1}' -f $vendor, $model) }
        if ($web) { Write-NtToolLine $Sync ('      web:      ' + $web) }
        if ($upSrv) { Write-NtToolLine $Sync ('      UPnP:     ' + $upSrv) }
        if ($snmp) { $sd = $snmp; if ($sd.Length -gt 110) { $sd = $sd.Substring(0, 109) + '~' }; Write-NtToolLine $Sync ('      SNMP:     ' + $sd) }
        if ($login) { Write-NtToolLine $Sync ('      LOGIN:    {0} - make sure the factory password was changed' -f $login) }
        foreach ($a in $age) { Write-NtToolLine $Sync ('      AGE:      ' + $a) }
        foreach ($n in $notes) { Write-NtToolLine $Sync ('      NOTE:     ' + $n) }
        Write-NtToolLine $Sync ''
    }
    Write-NtToolLine $Sync ('{0} device(s) worth a look.' -f $flagged)
    Write-NtToolLine $Sync 'What to do: log in to the device yourself, change any factory password, and look for a firmware update in its admin page or on the maker''s support site. A device that gets no updates any more is best kept on a guest / IoT network.'
}

# ============================================================================ MTU / fragmentation finder

# One "don't fragment" ping with a payload of $Size bytes: 'ok', 'big' (too big for the path) or
# 'lost' (no answer). Tries twice so one lost packet is not taken for "too big".
function Test-NtDfPing {
    param([string]$Target, [int]$Size, [int]$TimeoutMs = 1500)
    $p = New-Object System.Net.NetworkInformation.Ping
    try {
        $buf = New-Object byte[] $Size
        $opt = New-Object System.Net.NetworkInformation.PingOptions(64, $true)
        $res = 'lost'
        for ($i = 0; $i -lt 2; $i++) {
            try {
                $r = $p.Send($Target, $TimeoutMs, $buf, $opt)
                $st = [string]$r.Status
                if ($st -eq 'Success') { return 'ok' }
                if ($st -eq 'PacketTooBig') { $res = 'big'; break }
            } catch { }
        }
        $res
    } finally { $p.Dispose() }
}

# Largest ping payload that gets through without being split, found by halving the range.
# Returns @{ Mtu; Payload; Note } (Mtu 0 = target does not answer ping).
function Find-NtPathMtu {
    param([string]$Target, $Sync)
    if ((Test-NtDfPing $Target 64) -ne 'ok') { return @{ Mtu = 0; Payload = 0; Note = 'does not answer ping' } }
    if ((Test-NtDfPing $Target 1472) -eq 'ok') { return @{ Mtu = 1500; Payload = 1472; Note = '' } }
    $lo = 64; $hi = 1472
    $sawBig = $false
    while ($hi - $lo -gt 1) {
        if ($null -ne $Sync -and $Sync.Cancel) { break }
        $mid = [int](($lo + $hi) / 2)
        $r = Test-NtDfPing $Target $mid
        if ($r -eq 'ok') { $lo = $mid } else { $hi = $mid; if ($r -eq 'big') { $sawBig = $true } }
    }
    $note = ''
    if (-not $sawBig) { $note = 'big packets were silently dropped (no "too big" message): a black hole router, the classic cause of pages that hang' }
    @{ Mtu = $lo + 28; Payload = $lo; Note = $note }
}

function Invoke-NtToolMtu {
    [CmdletBinding()]
    param($Sync, [string]$Gateway = '', [string]$Extra = '')
    Write-NtToolLine $Sync 'MTU / FRAGMENTATION FINDER'
    Write-NtToolLine $Sync 'Sends "don''t fragment" pings of different sizes to find the biggest packet that gets through in one piece.'
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync 'THIS PC (interface MTU)'
    try {
        foreach ($i in @(Get-NetIPInterface -AddressFamily IPv4 -ConnectionState Connected -ErrorAction Stop | Where-Object { $_.InterfaceAlias -notmatch 'Loopback' } | Sort-Object InterfaceMetric)) {
            Write-NtToolLine $Sync ('  {0,-32} {1,5}{2}' -f $i.InterfaceAlias, $i.NlMtu, $(if ([int]$i.NlMtu -lt 1500) { '   (smaller than normal: VPN, tunnel or PPPoE adapter)' } else { '' }))
        }
    } catch { Write-NtToolLine $Sync ('  could not read: ' + $_.Exception.Message) }
    Write-NtToolLine $Sync ''
    $targets = @()
    if ($Gateway -match '^\d{1,3}(\.\d{1,3}){3}$') { $targets += ,@($Gateway, 'Router') }
    $targets += ,@('1.1.1.1', 'Internet (Cloudflare)')
    $targets += ,@('8.8.8.8', 'Internet (Google)')
    if ($Extra -ne '') { $targets += ,@($Extra, $Extra) }
    Write-NtToolLine $Sync 'PATH MTU (largest packet in one piece)'
    $inet = 0
    $holes = $false
    foreach ($t in $targets) {
        if ($Sync.Cancel) { return }
        $r = Find-NtPathMtu ([string]$t[0]) $Sync
        if ($r.Mtu -eq 0) { Write-NtToolLine $Sync ('  {0,-24} {1,-16} {2}' -f $t[1], $t[0], 'no answer to ping - skipped'); continue }
        $what = switch ($r.Mtu) {
            1500 { 'normal Ethernet size' }
            1492 { 'PPPoE (fibre / DSL login) - normal for that' }
            default {
                if ($r.Mtu -ge 1480) { 'slightly reduced (tunnel or PPPoE variant)' }
                elseif ($r.Mtu -ge 1400) { 'reduced: VPN or tunnel on the way' }
                else { 'small: VPN, mobile network or a misconfigured router' }
            }
        }
        Write-NtToolLine $Sync ('  {0,-24} {1,-16} MTU {2,4}  (ping payload {3})  {4}' -f $t[1], $t[0], $r.Mtu, $r.Payload, $what)
        if ($r.Note) { Write-NtToolLine $Sync ('      ! ' + $r.Note); $holes = $true }
        if ([string]$t[1] -like 'Internet*' -and ($inet -eq 0 -or $r.Mtu -lt $inet)) { $inet = $r.Mtu }
    }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync 'VERDICT'
    if ($inet -eq 0) { Write-NtToolLine $Sync '  Could not measure the internet path (ping blocked?).' }
    elseif ($inet -ge 1500) { Write-NtToolLine $Sync '  Full 1500 bytes all the way: nothing to fix.' }
    else {
        Write-NtToolLine $Sync ('  Packets bigger than {0} bytes are split or dropped on the way to the internet.' -f $inet)
        Write-NtToolLine $Sync ('  - Usually harmless when the router does "MSS clamping" (most do); if some sites or VPNs hang or stall, set the router''s WAN MTU to {0}, or the VPN adapter''s MTU to about {1}.' -f $inet, ($inet - 80))
        Write-NtToolLine $Sync ('  - Windows: netsh interface ipv4 set subinterface "<adapter>" mtu={0} store=persistent  (admin; undo with mtu=1500)' -f $inet)
    }
    if ($holes) { Write-NtToolLine $Sync '  - A "black hole" (big packets dropped without a message) makes some pages, downloads or VPNs stall: lowering the MTU as above works around it.' }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync 'MTU = biggest IP packet; ping payload = MTU - 28 bytes of IP and ICMP headers. Games, VoIP and VPNs are the usual victims of a too-small or broken MTU.'
}

# ============================================================================ syslog listener

# Runs until $Sync.Cancel: receives syslog messages (UDP) and queues "ip|text" lines.
function Invoke-NtSyslogListener {
    [CmdletBinding()]
    param($Sync, [int]$Port = 514)
    $u = $null
    try {
        $u = New-Object System.Net.Sockets.UdpClient($Port)
        $u.Client.ReceiveTimeout = 1000
        $Sync.Status = ('listening on UDP {0}' -f $Port)
        while (-not $Sync.Cancel) {
            $ep = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any, 0)
            $b = $null
            try { $b = $u.Receive([ref]$ep) } catch { continue }
            if ($null -eq $b -or $b.Length -eq 0) { continue }
            $txt = [System.Text.Encoding]::UTF8.GetString($b, 0, [Math]::Min($b.Length, 2048))
            [void]$Sync.Queue.Add(('{0}|{1}' -f $ep.Address.ToString(), $txt))
            while ($Sync.Queue.Count -gt 2000) { $Sync.Queue.RemoveAt(0) }
        }
    } catch {
        $Sync.Status = ('ERROR: ' + $_.Exception.Message)
    } finally { if ($null -ne $u) { try { $u.Close() } catch { } } }
}

Export-ModuleMember -Function Test-NtDfPing, Find-NtPathMtu, Invoke-NtToolMtu, Enable-NtTls, Invoke-NtToolPcapView, Test-NtTcp6, Get-NtV6Kind, Invoke-NtToolIpv6, Get-NtEventData, Invoke-NtToolWifiLog, Invoke-NtToolHotspot, Get-NtKernelAge, Get-NtSoftwareHints, Invoke-NtToolDevReview, Invoke-NtSyslogListener
