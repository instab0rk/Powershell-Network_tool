# NetTool.Extras2
# Workers for the second "daily IT" batch: IPv6 overview, Wi-Fi drop / roam log (Windows event
# log), captive portal and hotspot check, capture summary (.pcap / .pcapng), device security review
# (factory logins, old firmware / software), and the syslog listener for router logs. Read-only:
# nothing is changed on any device. ASCII only.

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Intel.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.ToolsEngine.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.Extras.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Monitor.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Checks.psm1') -DisableNameChecking

if (-not ('NtPcapV1' -as [type])) {
    Add-NtType -Source @'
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
    Add-NtType -Source @'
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

# ============================================================================ Wi-Fi roaming test

# Walk around while this runs: pings the router 4x a second and reads the Wi-Fi link every second.
# Logs which access point (BSSID), band and channel the PC is on, the signal, and for every switch
# of access point (handover) how long the connection stalled. $Sync.Spot = where you are now
# (set from the GUI). Writes every second to $LogFile (CSV). Live view in $Sync.Table.
function Invoke-NtToolRoam {
    [CmdletBinding()]
    param($Sync, [string]$Gateway = '', [string]$LogFile = '')
    $ping = New-Object System.Net.NetworkInformation.Ping
    $hist = New-Object System.Collections.ArrayList          # @(time, ok, ms) of the last ~60 s
    $hand = New-Object System.Collections.ArrayList
    $perAp = @{}
    $cur = $null; $since = Get-Date
    $pending = $null
    $start = Get-Date
    $lastWifi = [DateTime]::MinValue
    $w = $null
    $disc = 0
    if ($LogFile -ne '') { try { if (-not (Test-Path -LiteralPath $LogFile)) { [System.IO.File]::WriteAllText($LogFile, ('Time,Spot,SSID,BSSID,Band,Channel,Signal,RxMbps,TxMbps,PingMs' + [Environment]::NewLine)) } } catch { $LogFile = '' } }
    $sb = New-Object System.Text.StringBuilder
    while (-not $Sync.Cancel) {
        $now = Get-Date
        # ping the router (250 ms budget)
        $ok = $false; $ms = -1
        if ($Gateway -ne '') {
            try { $r = $ping.Send($Gateway, 250); if ([string]$r.Status -eq 'Success') { $ok = $true; $ms = [int]$r.RoundtripTime } } catch { }
        }
        [void]$hist.Add(@($now, $ok, $ms))
        while ($hist.Count -gt 0 -and ($now - [DateTime]$hist[0][0]).TotalSeconds -gt 60) { $hist.RemoveAt(0) }
        # Wi-Fi link once a second
        if (($now - $lastWifi).TotalMilliseconds -ge 950) {
            $lastWifi = $now
            try { $w = Get-NtWifiSummary (Get-NtWifiInfo) } catch { $w = $null }
            $b = ''
            if ($null -ne $w) { $b = ([string]$w.BSSID).ToLower() }
            if ($b -eq '') { if ($null -ne $cur) { $disc++ } }
            if ($b -ne '' -and $null -ne $cur -and $b -ne [string]$cur.Bssid) {
                $pending = @{ T = $now; From = $cur; To = @{ Bssid = $b; Band = [string]$w.Band; Channel = [int]$w.Channel; Signal = [int]$w.Signal }; Spot = [string]$Sync.Spot }
            }
            if ($b -ne '') {
                if ($null -eq $cur -or $b -ne [string]$cur.Bssid) { $since = $now }
                $cur = @{ Bssid = $b; Band = [string]$w.Band; Channel = [int]$w.Channel; Signal = [int]$w.Signal; Ssid = [string]$w.SSID }
                if (-not $perAp.ContainsKey($b)) { $perAp[$b] = @{ Sec = 0; SigSum = 0; Band = [string]$w.Band; Channel = [int]$w.Channel; Spots = @{} } }
                $pa = $perAp[$b]; $pa.Sec++; $pa.SigSum += [int]$w.Signal; if ([string]$Sync.Spot -ne '') { $pa.Spots[[string]$Sync.Spot] = $true }
            }
            if ($LogFile -ne '' -and $b -ne '') {
                try { [System.IO.File]::AppendAllText($LogFile, ('{0},"{1}","{2}",{3},{4},{5},{6},{7},{8},{9}{10}' -f $now.ToString('yyyy-MM-dd HH:mm:ss'), ([string]$Sync.Spot -replace '"', ''), ([string]$w.SSID -replace '"', ''), $b, $w.Band, $w.Channel, $w.Signal, $w.Rx, $w.Tx, $ms, [Environment]::NewLine)) } catch { }
            }
            # a handover is measured 3 s after it: longest run of failed pings around it
            if ($null -ne $pending -and ($now - [DateTime]$pending.T).TotalSeconds -ge 3) {
                $run = 0; $best = 0
                foreach ($h in $hist) {
                    $dt = ([DateTime]$h[0] - [DateTime]$pending.T).TotalSeconds
                    if ($dt -lt -4 -or $dt -gt 3) { continue }
                    if (-not [bool]$h[1]) { $run++; if ($run -gt $best) { $best = $run } } else { $run = 0 }
                }
                $pending.GapMs = $best * 250
                [void]$hand.Insert(0, $pending)
                $pending = $null
            }
            # live view
            [void]$sb.Clear()
            [void]$sb.AppendLine(('WI-FI ROAMING TEST   running {0:mm\:ss}   spot: {1}' -f ($now - $start), $(if ([string]$Sync.Spot -ne '') { $Sync.Spot } else { '(none - type where you are and press "Mark spot")' })))
            [void]$sb.AppendLine('Walk around slowly; the PC switches access point (handover) when another one is better. Stop when done.')
            [void]$sb.AppendLine('')
            if ($null -ne $cur -and $null -ne $w -and [string]$w.BSSID -ne '') {
                $bar = ('#' * [int]([Math]::Max(0, [int]$w.Signal) / 5)).PadRight(20, '.')
                [void]$sb.AppendLine(('NOW   {0}   AP {1}   {2} ch {3}   signal {4,3}% {5}   {6}/{7} Mbit/s   router ping {8}' -f $cur.Ssid, $cur.Bssid, $cur.Band, $cur.Channel, $w.Signal, $bar, $w.Rx, $w.Tx, $(if ($ok) { "$ms ms" } else { 'LOST' })))
                [void]$sb.AppendLine(('      on this access point for {0:N0} s' -f ($now - $since).TotalSeconds))
            } else { [void]$sb.AppendLine('NOW   not connected to Wi-Fi') }
            $lost = @($hist | Where-Object { ($now - [DateTime]$_[0]).TotalSeconds -le 10 -and -not [bool]$_[1] }).Count
            $all10 = @($hist | Where-Object { ($now - [DateTime]$_[0]).TotalSeconds -le 10 }).Count
            if ($all10 -gt 0 -and $Gateway -ne '') { [void]$sb.AppendLine(('      router pings lost in the last 10 s: {0} of {1}' -f $lost, $all10)) }
            [void]$sb.AppendLine('')
            [void]$sb.AppendLine(('HANDOVERS ({0})   disconnects: {1}' -f $hand.Count, $disc))
            if ($hand.Count -eq 0) { [void]$sb.AppendLine('  none yet') }
            foreach ($h in ($hand | Select-Object -First 25)) {
                $verdict = 'smooth'
                if ($h.GapMs -ge 1000) { $verdict = 'SLOW - calls / games would drop' } elseif ($h.GapMs -ge 250) { $verdict = 'short hiccup' }
                [void]$sb.AppendLine(('  {0}  {1,-14} {2} ({3} ch{4}, {5}%)  ->  {6} ({7} ch{8}, {9}%)   gap {10,5} ms  {11}' -f ([DateTime]$h.T).ToString('HH:mm:ss'), $(if ($h.Spot) { $h.Spot } else { '-' }), $h.From.Bssid, $h.From.Band, $h.From.Channel, $h.From.Signal, $h.To.Bssid, $h.To.Band, $h.To.Channel, $h.To.Signal, $h.GapMs, $verdict))
            }
            [void]$sb.AppendLine('')
            [void]$sb.AppendLine('ACCESS POINTS USED')
            foreach ($k in @($perAp.Keys | Sort-Object { -$perAp[$_].Sec })) {
                $pa = $perAp[$k]
                [void]$sb.AppendLine(('  {0}  {1} ch {2,-4} {3,5} s   avg signal {4,3}%   spots: {5}' -f $k, $pa.Band, $pa.Channel, $pa.Sec, [int]($pa.SigSum / [Math]::Max(1, $pa.Sec)), ((@($pa.Spots.Keys) -join ', '))))
            }
            [void]$sb.AppendLine('')
            [void]$sb.AppendLine('Tips: a handover gap above 1 s, or the PC clinging to a weak AP (signal < 40%) while a better one is near, points to roaming settings: turn on 802.11k/v/r ("fast roaming") on the mesh / access points, and try a higher "Roaming aggressiveness" in the Wi-Fi adapter''s advanced settings (Device Manager).')
            if ($LogFile -ne '') { [void]$sb.AppendLine(('Saved every second to {0}' -f $LogFile)) }
            $Sync.Table = $sb.ToString()
        }
        $left = 250 - [int]((Get-Date) - $now).TotalMilliseconds
        if ($left -gt 0) { Start-Sleep -Milliseconds $left }
    }
    $ping.Dispose()
}

# ============================================================================ VLAN / segmentation check

# From this PC: can devices of another network (e.g. the main LAN, seen from the guest / IoT
# network) be reached? Only ping and plain TCP connects to common service ports - nothing more.
# $Targets: "ip|name" lines.
function Invoke-NtToolSegment {
    [CmdletBinding()]
    param($Sync, [string[]]$Targets = @(), [string]$What = 'the other network')
    $ports = @(22, 23, 53, 80, 443, 445, 554, 1883, 3389, 5000, 8080, 8123, 8443, 9100)
    Write-NtToolLine $Sync ('SEGMENTATION CHECK: can this PC reach {0}?' -f $What)
    Write-NtToolLine $Sync ('Pings each address and tries TCP ports {0}. Nothing else is sent.' -f ($ports -join ', '))
    Write-NtToolLine $Sync ''
    $reach = 0; $n = 0
    $ping = New-Object System.Net.NetworkInformation.Ping
    try {
        foreach ($t in $Targets) {
            if ($Sync.Cancel) { return }
            $p = ([string]$t).Split('|')
            $ip = $p[0].Trim()
            if ($ip -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { continue }
            $n++
            $nm = $(if ($p.Count -gt 1) { $p[1].Trim() } else { '' })
            $pingOk = $false
            try { $pingOk = ([string]$ping.Send($ip, 700).Status -eq 'Success') } catch { }
            # all ports at once
            $conns = @()
            foreach ($port in $ports) {
                $c = New-Object System.Net.Sockets.TcpClient
                try { $iar = $c.BeginConnect($ip, $port, $null, $null); $conns += ,@($port, $c, $iar) } catch { $c.Close() }
            }
            Start-Sleep -Milliseconds 900
            $open = @()
            foreach ($x in $conns) { try { if ($x[2].IsCompleted -and $x[1].Connected) { $open += $x[0] } } catch { } finally { $x[1].Close() } }
            $hit = ($pingOk -or $open.Count -gt 0)
            if ($hit) { $reach++ }
            Write-NtToolLine $Sync ('  {0,-15} {1,-30} {2,-10} {3}' -f $ip, $(if ($nm.Length -gt 30) { $nm.Substring(0, 29) + '~' } else { $nm }), $(if ($hit) { 'REACHABLE' } else { 'blocked' }), $(if ($open.Count -gt 0) { 'open: ' + ($open -join ', ') } elseif ($pingOk) { 'answers ping' } else { '' }))
        }
    } finally { $ping.Dispose() }
    Write-NtToolLine $Sync ''
    if ($n -eq 0) { Write-NtToolLine $Sync 'Nothing to test - no addresses.'; return }
    if ($reach -eq 0) { Write-NtToolLine $Sync ('VERDICT: isolated. None of the {0} addresses answered from here.' -f $n) }
    else {
        Write-NtToolLine $Sync ('VERDICT: NOT isolated - {0} of {1} addresses can be reached from this network.' -f $reach, $n)
        Write-NtToolLine $Sync '  If this PC is on the guest or IoT network, those devices are exposed to everything on it. Turn on "guest isolation" / "AP isolation", or firewall rules between the VLANs in the router (allow only what is needed, e.g. Home Assistant -> IoT).'
    }
    Write-NtToolLine $Sync 'Note: "blocked" can also mean the device is off or has its own firewall; a reachable router address is normal for its own network.'
}

# ============================================================================ wake + check

# Sends Wake-on-LAN and waits until the device answers ping (or $WaitSec passes).
# $Sync.Result: 'up', 'already' or 'down'.
function Invoke-NtWakeAndVerify {
    [CmdletBinding()]
    param($Sync, [string]$Mac, [string]$IP = '', [string]$Name = '', [string[]]$Broadcasts = @(), [int]$WaitSec = 180)
    $who = $(if ($Name -ne '') { $Name } else { $Mac })
    $ping = New-Object System.Net.NetworkInformation.Ping
    try {
        if ($IP -ne '') {
            try { if ([string]$ping.Send($IP, 800).Status -eq 'Success') { Write-NtToolLine $Sync ('{0}  {1} ({2}) is already awake.' -f (Get-Date).ToString('HH:mm:ss'), $who, $IP); $Sync.Result = 'already'; return } } catch { }
        }
        try { Write-NtToolLine $Sync ('{0}  {1}' -f (Get-Date).ToString('HH:mm:ss'), (Send-NtWakeOnLan -Mac $Mac -Broadcasts $Broadcasts)) } catch { Write-NtToolLine $Sync ('ERROR: ' + $_.Exception.Message); $Sync.Result = 'down'; return }
        if ($IP -eq '') { Write-NtToolLine $Sync '  (no known IP address - cannot check that it woke up)'; $Sync.Result = 'sent'; return }
        Write-NtToolLine $Sync ('  waiting up to {0} s for {1} to answer...' -f $WaitSec, $IP)
        $t0 = Get-Date
        $resent = $false
        while (((Get-Date) - $t0).TotalSeconds -lt $WaitSec -and -not $Sync.Cancel) {
            try { if ([string]$ping.Send($IP, 900).Status -eq 'Success') { Write-NtToolLine $Sync ('{0}  {1} is up after {2:N0} s.' -f (Get-Date).ToString('HH:mm:ss'), $who, ((Get-Date) - $t0).TotalSeconds); $Sync.Result = 'up'; return } } catch { }
            if (-not $resent -and ((Get-Date) - $t0).TotalSeconds -ge 30) { $resent = $true; try { [void](Send-NtWakeOnLan -Mac $Mac -Broadcasts $Broadcasts) } catch { } }
            Start-Sleep -Milliseconds 1500
        }
        Write-NtToolLine $Sync ('{0}  {1} did NOT answer within {2} s. Check that Wake-on-LAN is enabled in its BIOS / network adapter, and that it is wired (most devices cannot wake over Wi-Fi).' -f (Get-Date).ToString('HH:mm:ss'), $who, $WaitSec)
        $Sync.Result = 'down'
    } finally { $ping.Dispose() }
}

# ============================================================================ switch port map (SNMP)

function ConvertFrom-NtOidMac {
    param([string]$Tail)
    $p = $Tail.Split('.')
    if ($p.Count -lt 6) { return '' }
    (($p[($p.Count - 6)..($p.Count - 1)] | ForEach-Object { '{0:X2}' -f [int]$_ }) -join '-')
}

# Which device is plugged into which port of a managed switch: port names, state, speed,
# description, errors, the MAC addresses the switch learned on each port (matched with known
# devices) and LLDP neighbours (uplinks). $Known: "MAC|name|ip" lines.
function Invoke-NtToolSwitchPorts {
    [CmdletBinding()]
    param($Sync, [string]$Target, [string]$Community = 'public', [string[]]$Known = @())
    Write-NtToolLine $Sync ('SWITCH PORT MAP  {0}  (SNMP v2c "{1}", read-only)' -f $Target, $Community)
    $sys = $null
    try { $sys = [NtSnmpV1]::Request($Target, $Community, [string[]]@('1.3.6.1.2.1.1.5.0', '1.3.6.1.2.1.1.1.0'), $false, 2500) } catch { }
    if ($null -eq $sys) { Write-NtToolLine $Sync 'No SNMP answer. Turn on SNMP (v2c, read-only) on the switch, or check the community name.'; return }
    Write-NtToolLine $Sync ('{0}  -  {1}' -f $sys[0][2], (([string]$sys[1][2]) -replace '\s+', ' '))
    Write-NtToolLine $Sync 'Reading ports and MAC table...'
    $names = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.31.1.1.1.1' 200
    if ($names.Count -eq 0) { $names = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.2.2.1.2' 200 }
    $alias = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.31.1.1.1.18' 200
    $oper = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.2.2.1.8' 200
    $speed = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.31.1.1.1.15' 200
    $inErr = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.2.2.1.14' 200
    $outErr = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.2.2.1.20' 200
    $iftype = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.2.2.1.3' 200
    if ($Sync.Cancel) { return }
    # bridge port -> ifIndex
    $bp = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.17.1.4.1.2' 200
    $toIf = { param($port) if ($bp.Contains([string]$port)) { [string]$bp[[string]$port] } else { [string]$port } }
    # learned MACs: Q-BRIDGE first (VLAN aware), else the old BRIDGE-MIB table
    $macs = @{}
    $q = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.17.7.1.2.2.1.2' 4000
    foreach ($k in $q.Keys) { $m = ConvertFrom-NtOidMac $k; if ($m -ne '' -and [string]$q[$k] -ne '0') { $macs[$m] = & $toIf $q[$k] } }
    if ($macs.Count -eq 0) {
        $d = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.17.4.3.1.2' 4000
        foreach ($k in $d.Keys) { $m = ConvertFrom-NtOidMac $k; if ($m -ne '' -and [string]$d[$k] -ne '0') { $macs[$m] = & $toIf $d[$k] } }
    }
    if ($Sync.Cancel) { return }
    # LLDP neighbours (other switches, access points)
    $lldp = @{}
    $ln = Get-NtSnmpColumn $Target $Community '1.0.8802.1.1.2.1.4.1.1.9' 200
    foreach ($k in $ln.Keys) { $pp = $k.Split('.'); if ($pp.Count -ge 3) { $lldp[(& $toIf $pp[1])] = [string]$ln[$k] } }
    $kn = @{}
    foreach ($line in $Known) { $p = ([string]$line).Split('|'); if ($p.Count -ge 2) { $kn[$p[0].ToUpper().Replace(':', '-')] = ('{0} ({1})' -f $p[1], $(if ($p.Count -gt 2) { $p[2] } else { '' })) } }
    $byIf = @{}
    foreach ($m in $macs.Keys) { $i = [string]$macs[$m]; if (-not $byIf.ContainsKey($i)) { $byIf[$i] = New-Object System.Collections.ArrayList }; [void]$byIf[$i].Add($m) }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync ('{0,-14} {1,-5} {2,9} {3,7}  {4,-22} {5}' -f 'PORT', 'STATE', 'SPEED', 'ERRORS', 'DESCRIPTION', 'CONNECTED')
    $shown = 0
    foreach ($idx in $names.Keys) {
        # physical ports only (ethernetCsmacd = 6, gigabit / 10G = 6 / 117)
        if ($iftype.Count -gt 0 -and [string]$iftype[$idx] -notin '6', '117', '62', '69') { continue }
        $st = switch ([string]$oper[$idx]) { '1' { 'up' } '2' { 'down' } default { '?' } }
        $sp = ''
        try { $v = [double]$speed[$idx]; if ($v -ge 1000) { $sp = ('{0:0.#} Gbps' -f ($v / 1000)) } elseif ($v -gt 0) { $sp = ('{0} Mbps' -f $v) } } catch { }
        $err = 0
        try { $err = [long]$inErr[$idx] + [long]$outErr[$idx] } catch { }
        $who = @()
        if ($lldp.ContainsKey([string]$idx)) { $who += ('LLDP: ' + $lldp[[string]$idx]) }
        $list = @()
        if ($byIf.ContainsKey([string]$idx)) { $list = @($byIf[[string]$idx]) }
        if ($list.Count -gt 4) { $who += ('{0} MACs - uplink or another switch / access point' -f $list.Count) }
        else { foreach ($m in $list) { if ($kn.ContainsKey($m)) { $who += $kn[$m] } else { $who += $m } } }
        $desc = [string]$alias[$idx]; if ($desc.Length -gt 22) { $desc = $desc.Substring(0, 21) + '~' }
        $nm = [string]$names[$idx]; if ($nm.Length -gt 14) { $nm = $nm.Substring(0, 13) + '~' }
        Write-NtToolLine $Sync ('{0,-14} {1,-5} {2,9} {3,7}  {4,-22} {5}' -f $nm, $st, $sp, $(if ($err -gt 0) { $err } else { '' }), $desc, ($who -join '; '))
        $shown++
    }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync ('{0} port(s), {1} learned MAC address(es).' -f $shown, $macs.Count)
    if ($macs.Count -eq 0) { Write-NtToolLine $Sync 'The switch did not share its MAC table (some cheap "smart" switches do not) - only port states are shown.' }
    Write-NtToolLine $Sync 'Errors on a port that keep rising = bad cable, bad connector or a duplex mismatch. 100 Mbps on a gigabit device = often a damaged cable (only 2 of 4 pairs work).'
}

# ============================================================================ PoE (SNMP, POWER-ETHERNET-MIB)

# Power over Ethernet state of a switch: total budget and use, and per port whether it delivers
# power, its class and (Cisco) the watts. Returns @{ Ok; Error; Name; BudgetW; UsedW; Ports }.
function Get-NtPoeData {
    [CmdletBinding()]
    param($Sync = $null, [string]$Target, [string]$Community = 'public')
    $r = @{ Ok = $false; Error = ''; Name = ''; BudgetW = -1; UsedW = -1; Ports = @(); Target = $Target }
    $sys = $null
    try { $sys = [NtSnmpV1]::Request($Target, $Community, [string[]]@('1.3.6.1.2.1.1.5.0'), $false, 2500) } catch { }
    if ($null -eq $sys) { $r.Error = 'no SNMP answer'; return $r }
    $r.Name = [string]$sys[0][2]
    $det = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.105.1.1.1.6' 200
    if ($det.Count -eq 0) { $r.Error = 'the switch does not report PoE (no POWER-ETHERNET-MIB)'; return $r }
    $cls = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.105.1.1.1.10' 200
    $bud = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.105.1.3.1.1.2' 8
    $use = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.105.1.3.1.1.4' 8
    try { if ($bud.Count -gt 0) { $r.BudgetW = [int](@($bud.Values)[0]) } } catch { }
    try { if ($use.Count -gt 0) { $r.UsedW = [int](@($use.Values)[0]) } } catch { }
    $mw = Get-NtSnmpColumn $Target $Community '1.3.6.1.4.1.9.9.402.1.2.1.10' 200      # Cisco: mW per port
    $names = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.31.1.1.1.1' 200
    $alias = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.31.1.1.1.18' 200
    $ports = @()
    foreach ($k in $det.Keys) {
        $port = ([string]$k).Split('.')[-1]
        $st = switch ([string]$det[$k]) { '1' { 'disabled' } '2' { 'searching' } '3' { 'delivering' } '4' { 'FAULT' } '5' { 'test' } '6' { 'FAULT (other)' } default { [string]$det[$k] } }
        $w = -1.0
        if ($mw.Contains([string]$k)) { try { $w = [double]$mw[[string]$k] / 1000 } catch { } }
        $nm = ''; if ($names.Contains($port)) { $nm = [string]$names[$port] }
        $al = ''; if ($alias.Contains($port)) { $al = [string]$alias[$port] }
        $ports += [pscustomobject]@{ Port = $port; Name = $nm; Alias = $al; Status = $st; Class = [string]$cls[$k]; Watts = $w }
    }
    $r.Ports = $ports
    $r.Ok = $true
    $r
}

function Invoke-NtToolPoe {
    [CmdletBinding()]
    param($Sync, [string]$Target, [string]$Community = 'public')
    Write-NtToolLine $Sync ('POE  {0}  (SNMP v2c "{1}", read-only)' -f $Target, $Community)
    $d = Get-NtPoeData -Target $Target -Community $Community
    if (-not $d.Ok) { Write-NtToolLine $Sync ('Could not read PoE: {0}.' -f $d.Error); return }
    Write-NtToolLine $Sync ('{0}   power used {1} of {2}' -f $d.Name, $(if ($d.UsedW -ge 0) { "$($d.UsedW) W" } else { '?' }), $(if ($d.BudgetW -ge 0) { "$($d.BudgetW) W" } else { '?' }))
    if ($d.BudgetW -gt 0 -and $d.UsedW -ge 0 -and $d.UsedW -ge 0.85 * $d.BudgetW) { Write-NtToolLine $Sync '  ! close to the power budget: new PoE devices may not start, or ports get shut off' }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync ('{0,-6} {1,-14} {2,-24} {3,-14} {4,-6} {5}' -f 'PORT', 'NAME', 'DESCRIPTION', 'POWER', 'CLASS', 'WATTS')
    foreach ($p in $d.Ports) {
        $al = [string]$p.Alias; if ($al.Length -gt 24) { $al = $al.Substring(0, 23) + '~' }
        Write-NtToolLine $Sync ('{0,-6} {1,-14} {2,-24} {3,-14} {4,-6} {5}' -f $p.Port, $p.Name, $al, $p.Status, $(if ([string]$p.Class -ne '') { 'class ' + ([int]$p.Class - 1) } else { '' }), $(if ($p.Watts -ge 0) { '{0:N1} W' -f $p.Watts } else { '' }))
    }
    $n = @($d.Ports | Where-Object { $_.Status -eq 'delivering' }).Count
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync ('{0} port(s) delivering power. "searching" = PoE on, nothing powered there; FAULT = overload or a broken device / cable.' -f $n)
    Write-NtToolLine $Sync 'Settings -> POE WATCH checks this switch regularly and alerts when a port stops delivering power (camera / access point lost power).'
}

# ============================================================================ DNS benchmark

# Which DNS service answers fastest from this connection? Your own DNS (router / ISP) against the
# big public ones: cached answers (popular names) and uncached lookups (random names the resolver
# has to look up from scratch). Plain DNS queries only.
function Invoke-NtToolDnsBench {
    [CmdletBinding()]
    param($Sync, [string[]]$OwnDns = @())
    $names = @('www.google.com', 'www.youtube.com', 'www.facebook.com', 'www.instagram.com', 'www.wikipedia.org', 'www.amazon.com', 'www.netflix.com',
        'www.microsoft.com', 'www.apple.com', 'www.vg.no', 'www.nrk.no', 'www.finn.no', 'www.dnb.no', 'www.reddit.com', 'www.twitch.tv',
        'open.spotify.com', 'github.com', 'www.cloudflare.com', 'outlook.office.com', 'web.whatsapp.com')
    $res = New-Object System.Collections.ArrayList
    foreach ($d in @($OwnDns | Where-Object { $_ -match '^\d{1,3}(\.\d{1,3}){3}$' } | Select-Object -Unique)) { [void]$res.Add(@($d, 'Your DNS (router / ISP)')) }
    foreach ($r in @(@('1.1.1.1', 'Cloudflare'), @('8.8.8.8', 'Google'), @('9.9.9.9', 'Quad9 (blocks malware)'), @('208.67.222.222', 'OpenDNS (Cisco)'), @('94.140.14.14', 'AdGuard (blocks ads)'))) {
        if (@($res | Where-Object { $_[0] -eq $r[0] }).Count -eq 0) { [void]$res.Add($r) }
    }
    $med = { param($a) $x = @($a | Sort-Object); if ($x.Count -eq 0) { return -1 }; [double]$x[[int][Math]::Floor($x.Count / 2)] }
    $rows = New-Object System.Collections.ArrayList
    $sb = New-Object System.Text.StringBuilder
    $draw = {
        [void]$sb.Clear()
        [void]$sb.AppendLine('DNS BENCHMARK  -  20 popular names (cached) and 6 random names (uncached) per DNS service')
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine(('{0,-16} {1,-26} {2,9} {3,10} {4,7}' -f 'SERVER', 'SERVICE', 'CACHED', 'UNCACHED', 'FAILED'))
        foreach ($r in $rows) {
            [void]$sb.AppendLine(('{0,-16} {1,-26} {2,9} {3,10} {4,7}' -f $r.Ip, $r.Name, $(if ($r.Cached -ge 0) { '{0:N0} ms' -f $r.Cached } else { '-' }), $(if ($r.Uncached -ge 0) { '{0:N0} ms' -f $r.Uncached } else { '-' }), $r.Fail))
        }
    }
    foreach ($r in $res) {
        if ($Sync.Cancel) { return }
        $row = [pscustomobject]@{ Ip = $r[0]; Name = $r[1]; Cached = -1.0; Uncached = -1.0; Fail = 0; Score = 99999.0 }
        [void]$rows.Add($row)
        & $draw; [void]$sb.AppendLine(''); [void]$sb.AppendLine(('testing {0} ...' -f $r[1])); $Sync.Table = $sb.ToString()
        # warm-up round fills the resolver's cache, the second round measures cached answers
        $cached = @()
        foreach ($n in $names) { [void](Invoke-NtDnsQuery -Server $r[0] -Name $n -TimeoutMs 1500) }
        foreach ($n in $names) {
            if ($Sync.Cancel) { return }
            $q = Invoke-NtDnsQuery -Server $r[0] -Name $n -TimeoutMs 1500
            if ($q.Ok) { $cached += [double]$q.Ms } else { $row.Fail++ }
        }
        $unc = @()
        for ($i = 0; $i -lt 6; $i++) {
            $rnd = ('nt{0}.example.com' -f ([Guid]::NewGuid().ToString('N').Substring(0, 12)))
            $q = Invoke-NtDnsQuery -Server $r[0] -Name $rnd -TimeoutMs 2500
            if ($q.Ok -or [string]$q.Error -like 'rcode*' -or [string]$q.Error -eq 'no answer') { $unc += [double]$q.Ms } else { $row.Fail++ }
        }
        $row.Cached = & $med $cached
        $row.Uncached = & $med $unc
        if ($row.Cached -ge 0) { $row.Score = $row.Cached + 0.3 * [Math]::Max(0, $row.Uncached) + 50 * $row.Fail }
    }
    & $draw
    [void]$sb.AppendLine('')
    $ok = @($rows | Where-Object { $_.Cached -ge 0 -and $_.Fail -le 3 } | Sort-Object Score)
    foreach ($bad in @($rows | Where-Object { $_.Fail -gt 3 })) { [void]$sb.AppendLine(('{0} ({1}) is unreliable from here: {2} of 26 lookups failed.' -f $bad.Name, $bad.Ip, $bad.Fail)) }
    if ($ok.Count -eq 0) { [void]$sb.AppendLine('No DNS service answered reliably - is the internet connection up? Some networks block outside DNS (port 53).') }
    else {
        $best = $ok[0]
        [void]$sb.AppendLine(('FASTEST: {0} ({1}) - {2:N0} ms cached, {3:N0} ms uncached.' -f $best.Name, $best.Ip, $best.Cached, $best.Uncached))
        $own = @($rows | Where-Object { $_.Name -like 'Your DNS*' -and $_.Cached -ge 0 -and $_.Fail -le 3 } | Sort-Object Score)
        if ($own.Count -gt 0) {
            $o = $own[0]
            if ($o.Ip -eq $best.Ip -or ($o.Score - $best.Score) -lt 8) { [void]$sb.AppendLine('Your current DNS is as good as the fastest - no need to change.') }
            else { [void]$sb.AppendLine(('Switching from your DNS ({0}) would save about {1:N0} ms per new lookup. Set it in the router (DHCP / DNS settings) so all devices get it, or per PC in the adapter settings.' -f $o.Ip, ([Math]::Max(0, $o.Score - $best.Score)))) }
        }
        [void]$sb.AppendLine('Speed is not everything: your router''s DNS may know local names, and Quad9 / AdGuard filter on purpose.')
    }
    $Sync.Table = $sb.ToString()
}

# ============================================================================ service board

# The built-in services: @(name, host) pairs (also used by the App connections tab).
function Get-NtServiceBoardList {
    @(
        @('Google', 'www.google.com'), @('YouTube', 'www.youtube.com'), @('Microsoft 365 / Outlook', 'outlook.office.com'), @('Teams', 'teams.microsoft.com'),
        @('Netflix', 'www.netflix.com'), @('Spotify', 'open.spotify.com'), @('Steam', 'store.steampowered.com'), @('PlayStation Network', 'my.account.sony.com'),
        @('Xbox network', 'xsts.auth.xboxlive.com'), @('Discord', 'discord.com'), @('Twitch', 'www.twitch.tv'), @('Apple iCloud', 'www.icloud.com'),
        @('WhatsApp', 'web.whatsapp.com'), @('Facebook', 'www.facebook.com'), @('Instagram', 'www.instagram.com'), @('GitHub', 'github.com'),
        @('Cloudflare', 'www.cloudflare.com'), @('BankID', 'www.bankid.no'), @('Vipps', 'vipps.no'), @('NRK', 'www.nrk.no'), @('Altinn', 'www.altinn.no'), @('Finn', 'www.finn.no'))
}

# Is it me or them? DNS, TCP connect (443) and an HTTPS answer for popular services. Any HTTP
# answer (also 403 / 404) counts as reachable. $Extra: "Name=host" items.
function Invoke-NtToolServiceBoard {
    [CmdletBinding()]
    param($Sync, [string[]]$Extra = @())
    $list = New-Object System.Collections.ArrayList
    foreach ($x in @(Get-NtServiceBoardList)) { [void]$list.Add($x) }
    foreach ($e in $Extra) { $p = ([string]$e).Split('='); if ($p.Count -eq 2 -and $p[1].Trim() -match '^[A-Za-z0-9\.\-]+$') { [void]$list.Add(@($p[0].Trim(), $p[1].Trim())) } }
    $rows = New-Object System.Collections.ArrayList
    $sb = New-Object System.Text.StringBuilder
    $draw = {
        [void]$sb.Clear()
        [void]$sb.AppendLine(('SERVICE BOARD  {0}   -  is it me or them?' -f (Get-Date).ToString('HH:mm:ss')))
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine(('{0,-24} {1,-6} {2,8} {3,9} {4,10}  {5}' -f 'SERVICE', 'STATE', 'DNS', 'CONNECT', 'HTTPS', 'NOTE'))
        foreach ($r in $rows) { [void]$sb.AppendLine(('{0,-24} {1,-6} {2,8} {3,9} {4,10}  {5}' -f $r.Name, $r.State, $r.Dns, $r.Tcp, $r.Http, $r.Note)) }
    }
    foreach ($svc in $list) {
        if ($Sync.Cancel) { return }
        $r = [pscustomobject]@{ Name = $svc[0]; Host = $svc[1]; State = '...'; Dns = ''; Tcp = ''; Http = ''; Note = ''; DnsOk = $false; Up = $false }
        [void]$rows.Add($r); & $draw; $Sync.Table = $sb.ToString()
        $ip = $null
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        try { $ip = @([System.Net.Dns]::GetHostAddresses($svc[1]) | Where-Object { $_.AddressFamily -eq 'InterNetwork' })[0]; $r.Dns = ('{0} ms' -f $sw.ElapsedMilliseconds); $r.DnsOk = ($null -ne $ip) } catch { $r.Dns = 'FAIL'; $r.Note = 'name not found' }
        if ($null -ne $ip) {
            $c = New-Object System.Net.Sockets.TcpClient
            try {
                $sw.Restart()
                $iar = $c.BeginConnect($ip, 443, $null, $null)
                if ($iar.AsyncWaitHandle.WaitOne(3000) -and $c.Connected) { $r.Tcp = ('{0} ms' -f $sw.ElapsedMilliseconds) } else { $r.Tcp = 'FAIL'; $r.Note = 'no connection on 443' }
            } catch { $r.Tcp = 'FAIL'; $r.Note = 'connection refused' } finally { $c.Close() }
            if ($r.Tcp -ne 'FAIL') {
                try {
                    $sw.Restart()
                    $req = [System.Net.HttpWebRequest]::Create(('https://{0}/' -f $svc[1]))
                    $req.Method = 'HEAD'; $req.Timeout = 5000; $req.AllowAutoRedirect = $false; $req.UserAgent = 'Mozilla/5.0 NetworkTool'
                    $code = 0
                    try { $resp = $req.GetResponse(); $code = [int]$resp.StatusCode; $resp.Close() }
                    catch [System.Net.WebException] { if ($null -ne $_.Exception.Response) { $code = [int]$_.Exception.Response.StatusCode; $_.Exception.Response.Close() } else { throw } }
                    $r.Http = ('{0} ms' -f $sw.ElapsedMilliseconds)
                    $r.Up = $true
                    if ($code -ge 500) { $r.Note = ('server error {0} - their problem' -f $code); $r.Up = $false }
                } catch { $r.Http = 'FAIL'; $r.Note = 'no HTTPS answer' }
            }
        }
        $r.State = $(if ($r.Up) { 'UP' } elseif ($r.DnsOk) { 'DOWN' } else { 'DOWN' })
    }
    & $draw
    [void]$sb.AppendLine('')
    $down = @($rows | Where-Object { -not $_.Up })
    $dnsFail = @($rows | Where-Object { -not $_.DnsOk })
    if ($down.Count -eq 0) { [void]$sb.AppendLine('VERDICT: everything answers - if an app still fails, it is the app or your account, not the connection.') }
    elseif ($dnsFail.Count -ge [Math]::Max(3, $rows.Count - 2)) { [void]$sb.AppendLine('VERDICT: it is YOU - names cannot be looked up. DNS is not working (router / DNS server). Try the DNS benchmark, or restart the router.') }
    elseif ($down.Count -ge [Math]::Max(3, $rows.Count - 2)) { [void]$sb.AppendLine('VERDICT: it is YOU - almost nothing answers. The internet connection is down (see Health and Events).') }
    else { [void]$sb.AppendLine(('VERDICT: it is THEM - your connection works, but {0} does not answer. Check their status page or downdetector.no.' -f ((@($down | ForEach-Object { $_.Name })) -join ', '))) }
    $Sync.Table = $sb.ToString()
}

# ============================================================================ public IP / country (VPN watch)

function Get-NtPublicGeo {
    [CmdletBinding()]
    param([int]$TimeoutSec = 6)
    $r = @{ Ok = $false; IP = ''; Country = ''; City = ''; Org = '' }
    try {
        $g = Invoke-RestMethod -Uri 'https://ipinfo.io/json' -TimeoutSec $TimeoutSec -ErrorAction Stop
        $r.IP = [string]$g.ip; $r.Country = [string]$g.country; $r.City = [string]$g.city; $r.Org = ([string]$g.org -replace '^AS\d+\s+', '')
        $r.Ok = ($r.IP -ne '')
    } catch { }
    $r
}

# ============================================================================ public Wi-Fi check

# Captive portal (login page) and the Windows network category of the connection.
function Get-NtPublicNetInfo {
    [CmdletBinding()]
    param()
    $r = @{ Captive = $false; CaptiveText = ''; Category = '' }
    try {
        $c = Test-NtCaptivePortal
        if ([string]$c.Status -eq 'warn') { $r.Captive = $true; $r.CaptiveText = [string]$c.Detail }
    } catch { }
    try {
        $p = @(Get-NetConnectionProfile -ErrorAction Stop | Where-Object { $_.IPv4Connectivity -eq 'Internet' -or $_.IPv4Connectivity -eq 'LocalNetwork' })
        if ($p.Count -gt 0) { $r.Category = [string]$p[0].NetworkCategory }
    } catch { }
    $r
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

Export-ModuleMember -Function Get-NtServiceBoardList, Invoke-NtToolDnsBench, Invoke-NtToolServiceBoard, Get-NtPublicGeo, Get-NtPublicNetInfo, Invoke-NtToolRoam, Invoke-NtToolSegment, Invoke-NtWakeAndVerify, ConvertFrom-NtOidMac, Invoke-NtToolSwitchPorts, Get-NtPoeData, Invoke-NtToolPoe, Test-NtDfPing, Find-NtPathMtu, Invoke-NtToolMtu, Enable-NtTls, Invoke-NtToolPcapView, Test-NtTcp6, Get-NtV6Kind, Invoke-NtToolIpv6, Get-NtEventData, Invoke-NtToolWifiLog, Invoke-NtToolHotspot, Get-NtKernelAge, Get-NtSoftwareHints, Invoke-NtToolDevReview, Invoke-NtSyslogListener
