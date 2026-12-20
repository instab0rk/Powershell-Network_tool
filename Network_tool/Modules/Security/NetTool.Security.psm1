# NetTool.Security
# The security audit: read-only checks of this PC, the Wi-Fi, the devices on the LAN, their web
# admin pages, the network settings handed out by the router, and matches against the local
# intel lists (NetTool.SecIntel). Nothing logs in, guesses passwords or changes anything.
# Online, only fixed test names are looked up (DNSSEC / rebinding tests); everything about your
# devices is compared on this PC against lists in Data\intel.
# Runs in a background runspace (Invoke-NtSecurityAudit, Get-NtSecSnapshot). ASCII only.

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.SecIntel.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Network\NetTool.Checks.psm1') -DisableNameChecking

if (-not ('NtWlanSecV1' -as [type])) {
    Add-NtType -Source @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public class NtWifiBssV1 {
    public string Ssid = ""; public string Bssid = ""; public int Rssi; public uint FreqKhz;
    public bool Wps; public int WpsState; public bool WpsLocked; public int Pmf; public string Akm = ""; public bool Privacy;
}
public class NtWifiNetV1 {
    public string Ssid = ""; public string Iface = ""; public int Auth; public int Cipher; public bool Secure; public bool Connected; public uint Signal;
    public List<NtWifiBssV1> Bss = new List<NtWifiBssV1>();
}
// Reads the Wi-Fi networks around (security type, WPS, protected management frames) through the
// Windows WLAN API. Read-only; Scan=true only asks Windows to refresh its list first.
public static class NtWlanSecV1 {
    [DllImport("wlanapi.dll")] static extern uint WlanOpenHandle(uint ver, IntPtr r, out uint neg, out IntPtr h);
    [DllImport("wlanapi.dll")] static extern uint WlanCloseHandle(IntPtr h, IntPtr r);
    [DllImport("wlanapi.dll")] static extern uint WlanEnumInterfaces(IntPtr h, IntPtr r, out IntPtr list);
    [DllImport("wlanapi.dll")] static extern uint WlanGetAvailableNetworkList(IntPtr h, ref Guid g, uint flags, IntPtr r, out IntPtr list);
    [DllImport("wlanapi.dll")] static extern uint WlanGetNetworkBssList(IntPtr h, ref Guid g, IntPtr ssid, int bssType, bool sec, IntPtr r, out IntPtr list);
    [DllImport("wlanapi.dll")] static extern uint WlanScan(IntPtr h, ref Guid g, IntPtr ssid, IntPtr ie, IntPtr r);
    [DllImport("wlanapi.dll")] static extern void WlanFreeMemory(IntPtr p);

    static string ReadSsid(IntPtr p) {
        int len = Marshal.ReadInt32(p);
        if (len < 0 || len > 32) len = 0;
        byte[] b = new byte[len];
        Marshal.Copy(IntPtr.Add(p, 4), b, 0, len);
        return Encoding.UTF8.GetString(b);
    }

    public static string LastError = "";

    public static List<NtWifiNetV1> Read(bool scan) {
        LastError = "";
        List<NtWifiNetV1> res = new List<NtWifiNetV1>();
        IntPtr h; uint neg;
        uint rc = WlanOpenHandle(2, IntPtr.Zero, out neg, out h);
        if (rc != 0) { LastError = "no Wi-Fi service (" + rc + ")"; return res; }
        try {
            IntPtr il;
            if (WlanEnumInterfaces(h, IntPtr.Zero, out il) != 0) { LastError = "no Wi-Fi adapter"; return res; }
            try {
                int n = Marshal.ReadInt32(il);
                for (int i = 0; i < n; i++) {
                    IntPtr ip = IntPtr.Add(il, 8 + i * 532);
                    byte[] gb = new byte[16]; Marshal.Copy(ip, gb, 0, 16);
                    Guid g = new Guid(gb);
                    string desc = Marshal.PtrToStringUni(IntPtr.Add(ip, 16), 256).TrimEnd('\0');
                    if (scan) { WlanScan(h, ref g, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero); }
                    if (scan) Thread.Sleep(4000);
                    IntPtr nl;
                    rc = WlanGetAvailableNetworkList(h, ref g, 0, IntPtr.Zero, out nl);
                    if (rc != 0) { LastError = (rc == 5 ? "access denied - Windows needs Location permission for Wi-Fi details" : "network list error " + rc); continue; }
                    Dictionary<string, NtWifiNetV1> bySsid = new Dictionary<string, NtWifiNetV1>();
                    try {
                        int nn = Marshal.ReadInt32(nl);
                        for (int k = 0; k < nn; k++) {
                            IntPtr e = IntPtr.Add(nl, 8 + k * 628);
                            NtWifiNetV1 w = new NtWifiNetV1();
                            w.Iface = desc;
                            w.Ssid = ReadSsid(IntPtr.Add(e, 512));
                            w.Signal = (uint)Marshal.ReadInt32(e, 604);
                            w.Secure = Marshal.ReadInt32(e, 608) != 0;
                            w.Auth = Marshal.ReadInt32(e, 612);
                            w.Cipher = Marshal.ReadInt32(e, 616);
                            w.Connected = (Marshal.ReadInt32(e, 620) & 1) != 0;
                            string key = w.Ssid + "|" + w.Auth + "|" + w.Cipher;
                            if (bySsid.ContainsKey(key)) { if (w.Connected) bySsid[key].Connected = true; continue; }
                            bySsid[key] = w;
                            res.Add(w);
                        }
                    } finally { WlanFreeMemory(nl); }
                    IntPtr bl;
                    if (WlanGetNetworkBssList(h, ref g, IntPtr.Zero, 3, false, IntPtr.Zero, out bl) == 0) {
                        try {
                            int nb = Marshal.ReadInt32(bl, 4);
                            for (int k = 0; k < nb; k++) {
                                IntPtr e = IntPtr.Add(bl, 8 + k * 360);
                                NtWifiBssV1 b = new NtWifiBssV1();
                                b.Ssid = ReadSsid(e);
                                byte[] mac = new byte[6]; Marshal.Copy(IntPtr.Add(e, 40), mac, 0, 6);
                                b.Bssid = BitConverter.ToString(mac).Replace('-', ':');
                                b.Rssi = Marshal.ReadInt32(e, 56);
                                b.Privacy = (Marshal.ReadInt16(e, 88) & 0x10) != 0;
                                b.FreqKhz = (uint)Marshal.ReadInt32(e, 92);
                                int ieOff = Marshal.ReadInt32(e, 352), ieSize = Marshal.ReadInt32(e, 356);
                                if (ieSize > 0 && ieSize < 8192) {
                                    byte[] ie = new byte[ieSize]; Marshal.Copy(IntPtr.Add(e, ieOff), ie, 0, ieSize);
                                    ParseIes(ie, b);
                                }
                                foreach (NtWifiNetV1 w in res) { if (w.Ssid == b.Ssid && w.Iface == desc && b.Ssid != "") { w.Bss.Add(b); break; } }
                            }
                        } finally { WlanFreeMemory(bl); }
                    }
                }
            } finally { WlanFreeMemory(il); }
        } finally { WlanCloseHandle(h, IntPtr.Zero); }
        return res;
    }

    static void ParseIes(byte[] ie, NtWifiBssV1 b) {
        int p = 0;
        while (p + 2 <= ie.Length) {
            int id = ie[p], len = ie[p + 1];
            if (p + 2 + len > ie.Length) break;
            int d = p + 2;
            if (id == 48 && len >= 2) {
                // RSN: version, group cipher, pairwise ciphers, AKMs, capabilities
                int q = d + 2;
                if (q + 4 <= d + len) q += 4;
                if (q + 2 <= d + len) { int pc = ie[q] | (ie[q + 1] << 8); q += 2 + 4 * pc; }
                if (q + 2 <= d + len) {
                    int ac = ie[q] | (ie[q + 1] << 8); q += 2;
                    List<string> ak = new List<string>();
                    for (int a = 0; a < ac && q + 4 <= d + len; a++, q += 4) {
                        if (ie[q] == 0x00 && ie[q + 1] == 0x0F && ie[q + 2] == 0xAC) {
                            switch (ie[q + 3]) {
                                case 1: case 3: case 5: ak.Add("802.1X"); break;
                                case 2: case 4: case 6: ak.Add("PSK"); break;
                                case 8: case 9: case 24: ak.Add("SAE"); break;
                                case 12: case 13: ak.Add("802.1X-192"); break;
                                case 18: ak.Add("OWE"); break;
                                default: ak.Add("AKM" + ie[q + 3]); break;
                            }
                        }
                    }
                    b.Akm = string.Join("+", ak.ToArray());
                }
                if (q + 2 <= d + len) {
                    int cap = ie[q] | (ie[q + 1] << 8);
                    b.Pmf = (cap & 0x40) != 0 ? 2 : ((cap & 0x80) != 0 ? 1 : 0);
                }
            } else if (id == 221 && len >= 4 && ie[d] == 0x00 && ie[d + 1] == 0x50 && ie[d + 2] == 0xF2 && ie[d + 3] == 0x04) {
                // WPS: attributes are type(2) length(2) value, big endian
                b.Wps = true;
                int q = d + 4;
                while (q + 4 <= d + len) {
                    int t = (ie[q] << 8) | ie[q + 1], l = (ie[q + 2] << 8) | ie[q + 3];
                    if (q + 4 + l > d + len) break;
                    if (t == 0x1044 && l >= 1) b.WpsState = ie[q + 4];
                    if (t == 0x1057 && l >= 1) b.WpsLocked = ie[q + 4] != 0;
                    q += 4 + l;
                }
            }
            p += 2 + len;
        }
    }
}

// Web admin page probes: one GET without following redirects (login form over plain HTTP?) and
// a TLS handshake that only reads the certificate. Nothing is logged in to.
public class NtWebProbeV1 {
    public string Error = ""; public int Status; public string Location = ""; public string Server = ""; public bool PasswordForm; public string Title = "";
}
public class NtTlsInfoV1 {
    public string Error = ""; public string Protocol = ""; public string Subject = ""; public string Issuer = "";
    public DateTime NotAfter; public DateTime NotBefore; public string SigAlg = ""; public int KeyBits; public bool SelfSigned; public string KeyAlg = "";
}
public static class NtSecProbeV1 {
    public static NtWebProbeV1 Http(string url, int timeoutMs) {
        NtWebProbeV1 r = new NtWebProbeV1();
        try {
            System.Net.HttpWebRequest req = (System.Net.HttpWebRequest)System.Net.WebRequest.Create(url);
            req.Timeout = timeoutMs; req.ReadWriteTimeout = timeoutMs;
            req.AllowAutoRedirect = false;
            req.UserAgent = "Mozilla/5.0 NetworkTool";
            req.ServerCertificateValidationCallback = delegate { return true; };
            System.Net.HttpWebResponse resp;
            try { resp = (System.Net.HttpWebResponse)req.GetResponse(); }
            catch (System.Net.WebException we) { resp = we.Response as System.Net.HttpWebResponse; if (resp == null) { r.Error = we.Status.ToString(); return r; } }
            using (resp) {
                r.Status = (int)resp.StatusCode;
                r.Location = resp.Headers["Location"] ?? "";
                r.Server = resp.Headers["Server"] ?? "";
                using (System.IO.Stream s = resp.GetResponseStream()) {
                    byte[] buf = new byte[131072]; int got = 0, n;
                    while (got < buf.Length && (n = s.Read(buf, got, buf.Length - got)) > 0) got += n;
                    string html = Encoding.UTF8.GetString(buf, 0, got);
                    r.PasswordForm = System.Text.RegularExpressions.Regex.IsMatch(html, "type\\s*=\\s*[\"']?password", System.Text.RegularExpressions.RegexOptions.IgnoreCase);
                    System.Text.RegularExpressions.Match m = System.Text.RegularExpressions.Regex.Match(html, "<title[^>]*>(.*?)</title>", System.Text.RegularExpressions.RegexOptions.IgnoreCase | System.Text.RegularExpressions.RegexOptions.Singleline);
                    if (m.Success) { r.Title = System.Net.WebUtility.HtmlDecode(System.Text.RegularExpressions.Regex.Replace(m.Groups[1].Value, "\\s+", " ")).Trim(); if (r.Title.Length > 80) r.Title = r.Title.Substring(0, 80); }
                }
            }
        } catch (Exception ex) { r.Error = ex.Message; }
        return r;
    }

    public static NtTlsInfoV1 Tls(string host, int port, int protocols, int timeoutMs) {
        NtTlsInfoV1 r = new NtTlsInfoV1();
        System.Net.Sockets.TcpClient c = new System.Net.Sockets.TcpClient();
        try {
            IAsyncResult ar = c.BeginConnect(host, port, null, null);
            if (!ar.AsyncWaitHandle.WaitOne(timeoutMs)) { r.Error = "timeout"; return r; }
            c.EndConnect(ar);
            c.ReceiveTimeout = timeoutMs; c.SendTimeout = timeoutMs;
            System.Security.Cryptography.X509Certificates.X509Certificate2 cert = null;
            using (System.Net.Security.SslStream s = new System.Net.Security.SslStream(c.GetStream(), false,
                (o, ce, ch, e) => { if (ce != null) cert = new System.Security.Cryptography.X509Certificates.X509Certificate2(ce); return true; })) {
                s.AuthenticateAsClient(host, null, (System.Security.Authentication.SslProtocols)protocols, false);
                r.Protocol = s.SslProtocol.ToString();
            }
            if (cert != null) {
                r.Subject = cert.Subject; r.Issuer = cert.Issuer;
                r.NotAfter = cert.NotAfter; r.NotBefore = cert.NotBefore;
                r.SigAlg = cert.SignatureAlgorithm.FriendlyName ?? "";
                r.SelfSigned = cert.Subject == cert.Issuer;
                r.KeyAlg = cert.PublicKey.Oid.FriendlyName ?? "";
                try { r.KeyBits = cert.PublicKey.Key.KeySize; } catch { r.KeyBits = 0; }
            }
        } catch (Exception ex) { r.Error = ex.InnerException != null ? ex.InnerException.Message : ex.Message; }
        finally { c.Close(); }
        return r;
    }
}
'@
}

# ---------------------------------------------------------------- findings

# One finding. Sev: bad | warn | info | ok. Key stays the same between audits (for "what changed").
function New-NtFinding {
    param([string]$Key, [string]$Cat, [string]$Sev, [string]$Title, [string]$Detail = '', [string]$Fix = '')
    [pscustomobject]@{ Key = $Key; Cat = $Cat; Sev = $Sev; Title = $Title; Detail = $Detail; Fix = $Fix }
}

function Get-NtSecScore {
    [CmdletBinding()]
    param($Findings)
    $bad = @($Findings | Where-Object { $_.Sev -eq 'bad' }).Count
    $warn = @($Findings | Where-Object { $_.Sev -eq 'warn' }).Count
    [int][Math]::Max(0, 100 - 12 * $bad - 4 * $warn)
}

# ---------------------------------------------------------------- 2: this PC (extra hardening)
function Test-NtPcHardening {
    [CmdletBinding()]
    param()
    $out = New-Object System.Collections.ArrayList
    $cat = 'This PC'
    # LLMNR and NetBIOS name answers: others on the LAN can pretend to be a name you look up and
    # catch the login hash (Responder-style attacks)
    try {
        $v = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient' -Name EnableMulticast -ErrorAction Stop
        if ([int]$v.EnableMulticast -eq 0) { [void]$out.Add((New-NtFinding 'pc:llmnr' $cat 'ok' 'LLMNR name lookups: off')) }
        else { throw 'on' }
    } catch {
        [void]$out.Add((New-NtFinding 'pc:llmnr' $cat 'warn' 'LLMNR name lookups: on' 'When a name cannot be found in DNS, Windows asks the whole LAN. Any device can answer and try to catch your login (a common attack on shared networks).' 'Turn it off: Group Policy "Turn off multicast name resolution" = Enabled, or registry HKLM\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient EnableMulticast = 0 (DWORD).'))
    }
    try {
        $on = @()
        foreach ($a in @(Get-CimInstance -ClassName Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=True' -ErrorAction Stop)) {
            if ([int]$a.TcpipNetbiosOptions -ne 2) { $on += [string]$a.Description }
        }
        if ($on.Count -gt 0) { [void]$out.Add((New-NtFinding 'pc:netbios' $cat 'warn' ('NetBIOS over TCP/IP: on ({0} adapter(s))' -f $on.Count) (($on -join '; ') + '. Like LLMNR, NetBIOS name answers can be spoofed by others on the LAN.') 'Adapter > Properties > IPv4 > Advanced > WINS > "Disable NetBIOS over TCP/IP" (not needed on modern networks).')) }
        else { [void]$out.Add((New-NtFinding 'pc:netbios' $cat 'ok' 'NetBIOS over TCP/IP: off')) }
    } catch { }
    # WPAD: automatic proxy discovery can be hijacked on a LAN
    try {
        $ad = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings\Connections' -Name DefaultConnectionSettings -ErrorAction Stop
        $flags = [int]$ad.DefaultConnectionSettings[8]
        if (($flags -band 8) -ne 0) { [void]$out.Add((New-NtFinding 'pc:wpad' $cat 'info' 'Automatic proxy detection (WPAD): on' 'Windows looks for a proxy configuration on the network. On an untrusted network another device could offer one and see your web traffic (HTTPS stays protected).' 'Settings > Network & internet > Proxy > "Automatically detect settings" off, unless your workplace needs it.')) }
        else { [void]$out.Add((New-NtFinding 'pc:wpad' $cat 'ok' 'Automatic proxy detection (WPAD): off')) }
    } catch { }
    # Remote Desktop with Network Level Authentication
    try {
        $deny = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -Name fDenyTSConnections -ErrorAction Stop).fDenyTSConnections
        if ([int]$deny -eq 0) {
            $nla = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' -Name UserAuthentication -ErrorAction Stop).UserAuthentication
            if ([int]$nla -ne 1) { [void]$out.Add((New-NtFinding 'pc:rdpnla' $cat 'bad' 'Remote Desktop without Network Level Authentication' 'Remote Desktop is on and shows the login screen before anyone has signed in, which exposes it to more attacks.' 'System > Remote Desktop > Advanced settings: tick "Require devices to use Network Level Authentication".')) }
        }
    } catch { }
    # services that are rarely needed and widen the attack surface
    foreach ($svc in @(@('RemoteRegistry', 'Remote Registry'), @('TlntSvr', 'Telnet server'), @('SNMP', 'SNMP service'), @('sshd', 'OpenSSH server'))) {
        try {
            $s = Get-Service -Name $svc[0] -ErrorAction Stop
            if ([string]$s.Status -eq 'Running') {
                $sev = $(if ($svc[0] -eq 'sshd') { 'info' } else { 'warn' })
                [void]$out.Add((New-NtFinding ('pc:svc:' + $svc[0]) $cat $sev ('{0} is running' -f $svc[1]) 'Lets other machines on the network reach this PC through this service.' ('If you do not use it: services.msc > ' + $svc[1] + ' > stop and set to Disabled.')))
            }
        } catch { }
    }
    # shared folders (other than the hidden admin shares)
    try {
        $sh = @(Get-SmbShare -ErrorAction Stop | Where-Object { -not ([string]$_.Name).EndsWith('$') })
        if ($sh.Count -gt 0) { [void]$out.Add((New-NtFinding 'pc:shares' $cat 'info' ('Shared folders: {0}' -f (($sh | ForEach-Object { $_.Name }) -join ', ')) 'Others on the network can reach these folders (with permission).' 'Remove shares you do not need: Computer Management > Shared Folders > Shares.')) }
        else { [void]$out.Add((New-NtFinding 'pc:shares' $cat 'ok' 'No shared folders')) }
    } catch { }
    # inbound firewall rules that let anything in on public networks (not Windows' own rules)
    try {
        $rules = @(Get-NetFirewallRule -Direction Inbound -Action Allow -Enabled True -ErrorAction Stop | Where-Object {
                ([string]$_.Profile -match 'Public|Any') -and ([string]$_.Group -eq '' -or -not ([string]$_.Group).StartsWith('@'))
            })
        $open = New-Object System.Collections.ArrayList
        foreach ($r in $rules) {
            try {
                $af = $r | Get-NetFirewallAddressFilter -ErrorAction Stop
                if ([string]$af.RemoteAddress -eq 'Any') { [void]$open.Add([string]$r.DisplayName) }
            } catch { }
            if ($open.Count -ge 25) { break }
        }
        if ($open.Count -gt 0) {
            $names = @($open | Select-Object -Unique)
            $show = ($names | Select-Object -First 8) -join '; '
            [void]$out.Add((New-NtFinding 'pc:fwrules' $cat 'info' ('{0} firewall rule(s) let anything in on public networks' -f $names.Count) ('Added by programs or by you: ' + $show) 'Windows Security > Firewall > Advanced settings > Inbound rules: remove or limit (Profile: Private, Scope: Local subnet) the ones you do not need.'))
        }
    } catch { }
    $out.ToArray()
}

# ---------------------------------------------------------------- 3: Wi-Fi security
function Get-NtAuthName {
    param([int]$Auth, [int]$Cipher)
    $a = switch ($Auth) { 1 { 'Open' } 2 { 'WEP (shared key)' } 3 { 'WPA-Enterprise' } 4 { 'WPA-Personal' } 5 { 'WPA' } 6 { 'WPA2-Enterprise' } 7 { 'WPA2-Personal' } 8 { 'WPA3-Enterprise 192' } 9 { 'WPA3-Personal' } 10 { 'Enhanced Open (OWE)' } 11 { 'WPA3-Enterprise' } default { 'type ' + $Auth } }
    if ($Auth -eq 1 -and ($Cipher -eq 1 -or $Cipher -eq 5 -or $Cipher -eq 257)) { $a = 'WEP' }
    if ($Cipher -eq 2) { $a += ' / TKIP' }
    $a
}

# 0 = none / broken, 1 = old, 2 = good, 3 = best
function Get-NtAuthLevel {
    param([int]$Auth, [int]$Cipher)
    if ($Auth -eq 1 -and ($Cipher -eq 1 -or $Cipher -eq 5 -or $Cipher -eq 257)) { return 0 }
    if ($Auth -eq 1 -or $Auth -eq 2) { return 0 }
    if ($Auth -eq 10) { return 1 }
    if ($Auth -in 3, 4, 5 -or $Cipher -eq 2) { return 1 }
    if ($Auth -in 6, 7) { return 2 }
    3
}

function Test-NtWifiSecurity {
    [CmdletBinding()]
    param([bool]$Scan = $true)
    $out = New-Object System.Collections.ArrayList
    $cat = 'Wi-Fi'
    $nets = @()
    try { $nets = @([NtWlanSecV1]::Read($Scan)) } catch { }
    if ($nets.Count -eq 0) {
        $why = [string][NtWlanSecV1]::LastError
        if ($why -ne 'no Wi-Fi adapter' -and $why -notlike 'no Wi-Fi service*') {
            [void]$out.Add((New-NtFinding 'wifi:read' $cat 'info' 'Wi-Fi security could not be read' $why 'Windows 11 needs Location permission for Wi-Fi details: Settings > Privacy & security > Location > on, incl. "Let desktop apps access your location".'))
        }
        return $out.ToArray()
    }
    $mine = @($nets | Where-Object { $_.Connected })
    foreach ($m in $mine) {
        $name = $(if ($m.Ssid -ne '') { $m.Ssid } else { '(hidden name)' })
        $lvl = Get-NtAuthLevel $m.Auth $m.Cipher
        $an = Get-NtAuthName $m.Auth $m.Cipher
        $sae = @($m.Bss | Where-Object { $_.Akm -match 'SAE' }).Count -gt 0
        switch ($lvl) {
            0 { [void]$out.Add((New-NtFinding ('wifi:auth:' + $name) $cat 'bad' ('Your Wi-Fi "{0}" uses {1}' -f $name, $an) 'Open or WEP Wi-Fi can be read by anyone nearby (WEP is cracked in minutes).' 'Switch the router to WPA2-Personal (AES) or WPA3-Personal and set a long password.')) }
            1 { [void]$out.Add((New-NtFinding ('wifi:auth:' + $name) $cat 'bad' ('Your Wi-Fi "{0}" uses outdated security: {1}' -f $name, $an) 'WPA (version 1) and TKIP have known weaknesses.' 'Set the router to WPA2 (AES/CCMP only) or WPA3.')) }
            2 {
                if ($sae) { [void]$out.Add((New-NtFinding ('wifi:auth:' + $name) $cat 'ok' ('Your Wi-Fi "{0}": {1} (WPA3 also offered)' -f $name, $an))) }
                else { [void]$out.Add((New-NtFinding ('wifi:auth:' + $name) $cat 'info' ('Your Wi-Fi "{0}": {1}' -f $name, $an) 'Good. WPA3 is stronger against password guessing if all your devices support it.' 'If the router offers it: WPA2/WPA3 mixed (transition) mode.')) }
            }
            default { [void]$out.Add((New-NtFinding ('wifi:auth:' + $name) $cat 'ok' ('Your Wi-Fi "{0}": {1}' -f $name, $an))) }
        }
        $wps = @($m.Bss | Where-Object { $_.Wps -and -not $_.WpsLocked })
        if ($wps.Count -gt 0) {
            [void]$out.Add((New-NtFinding ('wifi:wps:' + $name) $cat 'warn' ('WPS is switched on for "{0}"' -f $name) ('Access point(s) {0} announce Wi-Fi Protected Setup. Its PIN method can be guessed by an attacker in range on many routers.' -f (($wps | ForEach-Object { $_.Bssid }) -join ', ')) 'Turn WPS off in the router''s Wi-Fi settings (you can still type the password on new devices).'))
        }
        $nopmf = @($m.Bss | Where-Object { $_.Pmf -eq 0 -and $_.Akm -ne '' })
        if ($nopmf.Count -gt 0 -and $lvl -ge 2) {
            [void]$out.Add((New-NtFinding ('wifi:pmf:' + $name) $cat 'info' ('"{0}" does not protect management frames (802.11w / PMF)' -f $name) 'Anyone nearby can send fake "disconnect" frames and kick devices off the Wi-Fi (also used to catch the password handshake).' 'Turn on "Protected Management Frames" (optional / capable) in the router, or use WPA3 which requires it.'))
        }
        # the same name with weaker security next to yours: evil twin / downgrade
        $twins = @($nets | Where-Object { -not $_.Connected -and $_.Ssid -eq $m.Ssid -and $_.Ssid -ne '' -and (Get-NtAuthLevel $_.Auth $_.Cipher) -lt $lvl })
        foreach ($t in $twins) {
            [void]$out.Add((New-NtFinding ('wifi:twin:' + $name) $cat 'bad' ('A network with your name "{0}" uses weaker security ({1})' -f $name, (Get-NtAuthName $t.Auth $t.Cipher)) ('Access point(s): ' + (($t.Bss | ForEach-Object { $_.Bssid }) -join ', ') + '. This can be a fake copy (evil twin) waiting for devices to connect without the protection of your real network.') 'If it is not one of your own access points, do not connect to it; tell devices to forget and re-join your network, and look for the device in range.'))
        }
    }
    $open = @($nets | Where-Object { -not $_.Connected -and (Get-NtAuthLevel $_.Auth $_.Cipher) -eq 0 -and $_.Ssid -ne '' })
    if ($open.Count -gt 0) {
        [void]$out.Add((New-NtFinding 'wifi:nearbyopen' $cat 'info' ('{0} open / WEP network(s) nearby' -f $open.Count) (($open | Select-Object -First 10 | ForEach-Object { $_.Ssid }) -join ', ') 'Make sure your devices do not join these by themselves: Settings > Wi-Fi > Manage known networks.'))
    }
    $out.ToArray()
}

# ---------------------------------------------------------------- devices on the LAN
# $Devices lines: ip|mac|name|vendor|model|upnpServer|ports,csv|role|type
function ConvertFrom-NtDeviceLines {
    param([string[]]$Lines)
    $list = New-Object System.Collections.ArrayList
    foreach ($line in $Lines) {
        $f = ([string]$line).Split('|')
        if ($f.Count -lt 9) { continue }
        $ports = [int[]]@($f[6].Split(',') | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ })
        [void]$list.Add(@{ IP = $f[0]; Mac = $f[1]; Name = $f[2]; Vendor = $f[3]; Model = $f[4]; Server = $f[5]; Ports = $ports; Role = $f[7]; Type = $f[8]; Web = '' })
    }
    $list.ToArray()
}

$script:RiskPorts = @(
    @(23, 'bad', 'Telnet', 'Logins travel unencrypted, and Telnet is the favourite way in for IoT malware such as Mirai.', 'Turn Telnet off in the device''s settings and update its firmware; use SSH or the web page instead.'),
    @(2323, 'bad', 'Telnet (alternative port)', 'A second Telnet service, often left by the factory.', 'Turn it off or update the firmware; if you cannot, keep the device on a separate (guest / IoT) network.'),
    @(5555, 'bad', 'Android debug (ADB)', 'Anyone on the network can control this Android / TV device.', 'Turn off "USB / network debugging" in the device''s developer options.'),
    @(2375, 'bad', 'Docker API without encryption', 'Anyone on the network can run programs on this machine.', 'Do not expose the Docker API on TCP, or protect it with TLS (port 2376).'),
    @(21, 'warn', 'FTP', 'Files and passwords travel unencrypted.', 'Use SFTP / SMB with encryption, or turn FTP off.'),
    @(3389, 'warn', 'Remote Desktop', 'Remote logins are possible from the network.', 'Turn it off if not needed; never forward it on the router.'),
    @(5900, 'warn', 'VNC remote control', 'Remote control of the screen; often with weak or no password.', 'Turn it off, or set a strong password and limit it to your own PC.'),
    @(6379, 'warn', 'Redis database', 'Often runs without a password.', 'Bind it to localhost or set a password (requirepass).'),
    @(27017, 'warn', 'MongoDB database', 'Often runs without a password.', 'Enable authentication or bind it to localhost.'),
    @(9200, 'warn', 'Elasticsearch', 'Often readable by anyone on the network.', 'Enable security / passwords or bind it to localhost.'),
    @(11211, 'warn', 'Memcached', 'No authentication.', 'Bind it to localhost.'),
    @(1883, 'info', 'MQTT without encryption', 'Smart-home messages travel unencrypted on the LAN.', 'Use MQTT over TLS (8883) and require a password.'),
    @(554, 'info', 'RTSP video stream', 'Camera stream; some cameras show it without a password.', 'Make sure the stream needs a password; keep cameras on a separate network.'),
    @(7547, 'info', 'TR-069 remote management', 'The ISP''s remote management service answers on the LAN.', 'Usually managed by the ISP; keep the router firmware up to date.')
)

function Test-NtDevicePorts {
    param($Devices)
    $out = New-Object System.Collections.ArrayList
    foreach ($d in $Devices) {
        if ($d.Role -eq 'This PC') { continue }
        $who = ('{0} ({1})' -f $(if ($d.Name -ne '') { $d.Name } else { $d.IP }), $d.IP)
        foreach ($rp in $script:RiskPorts) {
            if ($d.Ports -contains [int]$rp[0]) {
                [void]$out.Add((New-NtFinding ('port:{0}:{1}' -f $d.IP, $rp[0]) 'Devices' $rp[1] ('{0}: {1} open (port {2})' -f $who, $rp[2], $rp[0]) ('{0} {1}' -f $rp[3], $(if ($d.Vendor -ne '') { '(' + $d.Vendor + ' ' + $d.Model + ')' } else { '' })).Trim() $rp[4]))
            }
        }
    }
    $out.ToArray()
}

# ---------------------------------------------------------------- 5: web admin pages
function Test-NtWebAdmin {
    param($Devices, $Sync = $null)
    $out = New-Object System.Collections.ArrayList
    $n = 0
    foreach ($d in $Devices) {
        if ($d.Role -eq 'This PC') { continue }
        $who = ('{0} ({1})' -f $(if ($d.Name -ne '') { $d.Name } else { $d.IP }), $d.IP)
        $texts = New-Object System.Collections.ArrayList
        foreach ($p in @(80, 8080, 8000)) {
            if (-not ($d.Ports -contains $p)) { continue }
            if ($null -ne $Sync) { $Sync.Status = ('Checking web page of {0}:{1}' -f $d.IP, $p) }
            $r = [NtSecProbeV1]::Http(('http://{0}:{1}/' -f $d.IP, $p), 3000)
            if ($r.Error -ne '') { continue }
            [void]$texts.Add($r.Server); [void]$texts.Add($r.Title)
            $toHttps = ($r.Status -ge 300 -and $r.Status -lt 400 -and $r.Location -match '^(?i)https://')
            if ($r.PasswordForm -and -not $toHttps) {
                [void]$out.Add((New-NtFinding ('web:http:{0}:{1}' -f $d.IP, $p) 'Web admin' 'warn' ('{0}: login page over plain HTTP (port {1})' -f $who, $p) ('"{0}" asks for a password without encryption: anyone who can see the traffic on the network can read it.' -f $r.Title) 'Use the device''s HTTPS address if it has one and turn off the HTTP login; otherwise only log in from a cable / trusted network.'))
            }
        }
        foreach ($p in @(443, 8443)) {
            if (-not ($d.Ports -contains $p)) { continue }
            if ($null -ne $Sync) { $Sync.Status = ('Checking certificate of {0}:{1}' -f $d.IP, $p) }
            $t = [NtSecProbeV1]::Tls($d.IP, $p, 0, 3000)
            if ($t.Error -ne '' -or $t.Subject -eq '') { continue }
            [void]$texts.Add($t.Subject)
            $issues = New-Object System.Collections.ArrayList
            $sev = 'info'
            if ($t.NotAfter -lt (Get-Date)) { [void]$issues.Add(('certificate expired on {0:yyyy-MM-dd}' -f $t.NotAfter)); $sev = 'warn' }
            if ($t.SigAlg -match '(?i)sha1|md5') { [void]$issues.Add(('weak signature ({0})' -f $t.SigAlg)); $sev = 'warn' }
            if ($t.KeyAlg -match '(?i)RSA' -and $t.KeyBits -gt 0 -and $t.KeyBits -lt 2048) { [void]$issues.Add(('short RSA key ({0} bits)' -f $t.KeyBits)); $sev = 'warn' }
            if ($t.Protocol -match 'Ssl|Tls$|Tls11') { [void]$issues.Add(('old protocol {0}' -f $t.Protocol)); $sev = 'warn' }
            # does it still accept TLS 1.0 / 1.1? (fails on PCs where Windows itself has them off)
            foreach ($old in @(@(192, 'TLS 1.0'), @(768, 'TLS 1.1'))) {
                $o = [NtSecProbeV1]::Tls($d.IP, $p, [int]$old[0], 2500)
                if ($o.Error -eq '' -and $o.Protocol -ne '') { [void]$issues.Add(('still accepts {0}' -f $old[1])); if ($sev -eq 'info') { $sev = 'warn' } }
            }
            if ($t.SelfSigned -and $issues.Count -eq 0) { continue }   # self-signed alone is normal for home devices
            if ($issues.Count -gt 0) {
                [void]$out.Add((New-NtFinding ('web:tls:{0}:{1}' -f $d.IP, $p) 'Web admin' $sev ('{0}: HTTPS on port {1}: {2}' -f $who, $p, ($issues -join ', ')) ('Certificate: {0}, issued by {1}, valid to {2:yyyy-MM-dd}.' -f $t.Subject, $t.Issuer, $t.NotAfter) 'Update the device firmware (newer firmware usually brings TLS 1.2+ and a new certificate).'))
            }
        }
        $d.Web = ($texts -join ' ')
        $n++
    }
    $out.ToArray()
}

# ---------------------------------------------------------------- 4: known vulnerabilities
$script:GenericProducts = @('multipleproducts', 'multiplerouters', 'multipledevices', 'routers', 'firmware', 'multiple', 'devices', 'products', 'router')
$script:NetTypes = 'router|access point|mesh|nas|storage|camera|printer|switch|server|smart|tv|media|iot|nvr|dvr|firewall'

function Get-NtVendorKeys {
    param([string]$Vendor)
    $full = ConvertTo-NtNorm $Vendor
    $first = ConvertTo-NtNorm ((($Vendor -replace '[,.]', ' ').Trim() -split '\s+')[0])
    @{ Full = $full; First = $first }
}

function Test-NtVendorMatch {
    param($Keys, [string]$VN)
    if ($VN.Length -lt 3 -or $Keys.Full -eq '') { return $false }
    if ($Keys.Full.StartsWith($VN)) { return $true }
    if ($Keys.First.Length -ge 4 -and $VN.StartsWith($Keys.First)) { return $true }
    $false
}

function Test-NtVulnerabilities {
    param($Devices, [string]$IntelDir)
    $out = New-Object System.Collections.ArrayList
    $cat = 'Vulnerabilities'
    $kev = @(Get-NtKevList -Dir $IntelDir)
    $eol = @(Get-NtEolList -Dir $IntelDir)
    if ($kev.Count -eq 0 -and $eol.Count -eq 0) {
        [void]$out.Add((New-NtFinding 'vuln:nolists' $cat 'info' 'Vulnerability lists not downloaded yet' 'The known-exploited and end-of-life checks compare your devices with lists stored on this PC.' 'Press "Update intel lists" in the Security tab.'))
        return $out.ToArray()
    }
    $pairs = New-Object System.Collections.ArrayList
    foreach ($d in $Devices) {
        if ($d.Role -eq 'This PC') { continue }
        $who = ('{0} ({1})' -f $(if ($d.Name -ne '') { $d.Name } else { $d.IP }), $d.IP)
        $vk = Get-NtVendorKeys $d.Vendor
        $model = ConvertTo-NtNorm $d.Model
        $isNet = (([string]$d.Type + ' ' + [string]$d.Role) -match ('(?i)' + $script:NetTypes))
        # CISA KEV: product matches the model -> may be affected; vendor only -> reminder
        $hits = New-Object System.Collections.ArrayList
        $vendorOnly = 0
        foreach ($k in $kev) {
            if (-not (Test-NtVendorMatch $vk $k.VN)) { continue }
            if ($k.PN.Length -ge 4 -and $script:GenericProducts -notcontains $k.PN -and $model.Length -ge 4 -and ($model.Contains($k.PN) -or ($model.Length -ge 5 -and $k.PN.Contains($model)))) { [void]$hits.Add($k) }
            else { $vendorOnly++ }
        }
        foreach ($h in ($hits | Select-Object -First 6)) {
            $eolNote = $(if ($h.Action -match '(?i)end-of-life|end of life|discontinue') { ' CISA says the product is end-of-life: replace it.' } else { '' })
            [void]$out.Add((New-NtFinding ('kev:{0}:{1}' -f $d.IP, $h.Cve) $cat 'bad' ('{0}: {1} - actively exploited ({2})' -f $who, $h.Cve, $h.Name) (('{0} {1} matches "{2} {3}" in CISA''s list of vulnerabilities that attackers use (added {4}){5}.{6}' -f $d.Vendor, $d.Model, $h.Vendor, $h.Product, $h.Added, $(if ($h.Ransom) { ', also used by ransomware' } else { '' }), $eolNote)) ('Check the firmware version against the maker''s advisory for {0} and update. Required action from CISA: {1}' -f $h.Cve, $h.Action)))
        }
        if ($hits.Count -eq 0 -and $vendorOnly -gt 0 -and $isNet) {
            [void]$out.Add((New-NtFinding ('kevv:{0}' -f $d.IP) $cat 'info' ('{0}: the maker has {1} actively exploited vulnerabilities on record' -f $who, $vendorOnly) ('None matched this model ({0} {1}) by name, but the maker''s products are a known target.' -f $d.Vendor, $d.Model) 'Keep the firmware up to date (turn on automatic updates if the device has them).'))
        }
        # endoflife.date: product name in what the device tells about itself + a version
        $text = ('{0} {1} {2} {3}' -f $d.Vendor, $d.Model, $d.Server, $d.Web)
        $norm = ConvertTo-NtNorm $text
        $vers = @([regex]::Matches($text, '\d+(\.\d+)+') | ForEach-Object { $_.Value })
        foreach ($p in $eol) {
            if ($p.Category -notin 'device', 'os', 'server-app') { continue }
            $hit = $false
            foreach ($key in $p.Names) { if ($norm.Contains($key)) { $hit = $true; break } }
            if (-not $hit) { continue }
            $best = $null
            foreach ($r in $p.Releases) {
                $rn = [string]$r.Name
                if ($rn -eq '') { continue }
                foreach ($v in $vers) { if ($v -eq $rn -or $v.StartsWith($rn + '.')) { if ($null -eq $best -or $rn.Length -gt ([string]$best.Name).Length) { $best = $r } } }
            }
            if ($null -ne $best -and $best.IsEol) {
                [void]$out.Add((New-NtFinding ('eol:{0}:{1}' -f $d.IP, $p.Name) $cat 'warn' ('{0}: {1} {2} is end-of-life' -f $who, $p.Label, $best.Name) ('No more security updates since {0} (endoflife.date). Seen in: {1}' -f $(if ($best.Eol) { $best.Eol } else { 'its end date' }), $text.Trim()) $(if ($best.Latest) { 'Update to a supported version (newest: ' + $best.Latest + ') or replace the device.' } else { 'Update to a supported version or replace the device.' })))
            }
        }
        if ($vk.Full -ne '' -and $model.Length -ge 4) { [void]$pairs.Add(@{ Key = $d.IP; Full = $vk.Full; First = $vk.First; P = $model; Who = $who; Text = ('{0} {1}' -f $d.Vendor, $d.Model) }) }
    }
    # the full CVE list (optional download): published vulnerabilities that name the model
    if ($pairs.Count -gt 0 -and (Test-Path -LiteralPath (Join-Path $IntelDir 'cve-index.tsv'))) {
        $res = Find-NtCvesForDevices -Dir $IntelDir -Pairs $pairs.ToArray()
        foreach ($p in $pairs) {
            if (-not $res.ContainsKey($p.Key)) { continue }
            $e = $res[$p.Key]
            $sev = $(if ($e.Max -ge 9.0) { 'warn' } else { 'info' })
            [void]$out.Add((New-NtFinding ('cve:{0}' -f $p.Key) $cat $sev ('{0}: {1} published vulnerabilities mention this model (highest score {2})' -f $p.Who, $e.Hits, $e.Max.ToString('0.0', [Globalization.CultureInfo]::InvariantCulture)) (('{0}. Serious ones: {1}' -f $p.Text, $(if ($e.Top.Count -gt 0) { ($e.Top -join ', ') } else { 'none of 7.0 or more' }))) 'Not every one applies to your firmware version: check the maker''s security advisories and install the newest firmware.'))
        }
    }
    $out.ToArray()
}

# The CVE index against the devices: vendor (full or first word) + model.
function Find-NtCvesForDevices {
    param([string]$Dir, $Pairs)
    $res = @{}
    $p = Join-Path $Dir 'cve-index.tsv'
    foreach ($l in [IO.File]::ReadLines($p)) {
        $f = $l.Split("`t")
        if ($f.Count -lt 5) { continue }
        $vn = ConvertTo-NtNorm $f[1]
        if ($vn.Length -lt 3) { continue }
        $pn = $null
        foreach ($x in $Pairs) {
            if (-not ($x.Full.StartsWith($vn) -or ($x.First.Length -ge 4 -and $vn.StartsWith($x.First)))) { continue }
            if ($null -eq $pn) { $pn = ConvertTo-NtNorm $f[2] }
            if ($pn.Length -lt 4 -or $script:GenericProducts -contains $pn) { continue }
            if (-not ($x.P.Contains($pn) -or ($x.P.Length -ge 5 -and $pn.Contains($x.P)))) { continue }
            if (-not $res.ContainsKey($x.Key)) { $res[$x.Key] = @{ Hits = 0; Max = 0.0; Top = (New-Object System.Collections.ArrayList) } }
            $e = $res[$x.Key]
            $e.Hits++
            $sc = 0.0; [void][double]::TryParse($f[3], [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$sc)
            if ($sc -gt $e.Max) { $e.Max = $sc }
            if ($sc -ge 7.0 -and $e.Top.Count -lt 6) { [void]$e.Top.Add(('{0} ({1})' -f $f[0], $f[3])) }
        }
    }
    $res
}

# ---------------------------------------------------------------- 6: DNS extras (fixed test names only)
function Test-NtDnsExtras {
    param([string[]]$Servers)
    $out = New-Object System.Collections.ArrayList
    $cat = 'DNS'
    $noVal = New-Object System.Collections.ArrayList
    $rebind = New-Object System.Collections.ArrayList
    $tested = 0
    foreach ($srv in ($Servers | Select-Object -Unique)) {
        if ([string]$srv -notmatch '^\d+\.\d+\.\d+\.\d+$') { continue }
        # dnssec-failed.org is signed wrongly on purpose: a validating resolver refuses it
        $r = Invoke-NtDnsLookupA -Server $srv -Name 'dnssec-failed.org'
        if ($null -eq $r) { continue }
        if ([bool]$r.Ok -and @($r.IPs).Count -gt 0) { [void]$noVal.Add($srv); $tested++ }
        elseif ([int]$r.Rcode -eq 2) { $tested++ }
        # a public name that points to a private address (fixed test address, not yours)
        $b = Invoke-NtDnsLookupA -Server $srv -Name '192.168.99.99.nip.io'
        if ($null -ne $b -and [bool]$b.Ok -and @($b.IPs) -contains '192.168.99.99') { [void]$rebind.Add($srv) }
    }
    if ($tested -gt 0) {
        if ($noVal.Count -gt 0) { [void]$out.Add((New-NtFinding 'dns:dnssec' $cat 'info' ('DNS does not check DNSSEC signatures ({0})' -f ($noVal -join ', ')) 'Forged answers for signed domains would not be caught by your DNS resolver.' 'Optional: use a validating resolver (for example 1.1.1.1, 9.9.9.9 or 8.8.8.8) in the router''s DHCP / WAN DNS settings.')) }
        else { [void]$out.Add((New-NtFinding 'dns:dnssec' $cat 'ok' 'DNS checks DNSSEC signatures')) }
    }
    if ($rebind.Count -gt 0) { [void]$out.Add((New-NtFinding 'dns:rebind' $cat 'info' 'No DNS-rebinding protection' ('{0} return private (LAN) addresses for internet names. A malicious web page can use this to reach devices on your LAN from your browser.' -f ($rebind -join ', ')) 'If the router has "DNS rebind protection", turn it on (common in OpenWrt, pfSense, AVM, ASUS).')) }
    $out.ToArray()
}

# ---------------------------------------------------------------- 9: reputation (local lists)
function Test-NtReputation {
    param([string]$PublicIP, [string]$IntelDir)
    $out = New-Object System.Collections.ArrayList
    $cat = 'Reputation'
    $lists = Get-NtIpLists -Dir $IntelDir
    if (@($lists.V4).Count + @($lists.V6).Count -eq 0) {
        [void]$out.Add((New-NtFinding 'rep:nolists' $cat 'info' 'Block lists not downloaded yet' 'Your public address and this PC''s connections are checked against lists stored on this PC.' 'Press "Update intel lists" in the Security tab.'))
        return $out.ToArray()
    }
    if ($PublicIP -ne '' -and (Test-NtPublicIp $PublicIP)) {
        $h = @(Find-NtIpInLists -Lists $lists -Ip $PublicIP)
        if ($h.Count -gt 0) { [void]$out.Add((New-NtFinding 'rep:public' $cat 'bad' ('Your public address {0} is on a block list: {1}' -f $PublicIP, ($h -join ', ')) 'A device on your network may be infected and attacking or spamming others, or the address was used by someone else before you.' 'Look for unknown devices and unusual traffic; restart the router to get a new address if your ISP allows it, and tell your ISP.')) }
        else { [void]$out.Add((New-NtFinding 'rep:public' $cat 'ok' ('Your public address {0} is on none of the block lists' -f $PublicIP))) }
    }
    try {
        $bad = New-Object System.Collections.ArrayList
        $seen = @{}
        foreach ($c in @(Get-NetTCPConnection -State Established, SynSent -ErrorAction Stop)) {
            $ra = [string]$c.RemoteAddress
            if ($seen.ContainsKey($ra) -or -not (Test-NtPublicIp $ra)) { continue }
            $seen[$ra] = $true
            $h = @(Find-NtIpInLists -Lists $lists -Ip $ra)
            if ($h.Count -gt 0) {
                $pn = ''
                try { $pn = (Get-Process -Id $c.OwningProcess -ErrorAction Stop).ProcessName } catch { $pn = 'PID ' + $c.OwningProcess }
                [void]$bad.Add(('{0}:{1} by {2} ({3})' -f $ra, $c.RemotePort, $pn, ($h -join ', ')))
            }
        }
        if ($bad.Count -gt 0) { [void]$out.Add((New-NtFinding 'rep:conns' $cat 'bad' ('This PC is connected to {0} listed address(es)' -f $bad.Count) ($bad -join '; ') 'Check the program named; run a full Microsoft Defender scan (or Defender Offline scan).')) }
        else { [void]$out.Add((New-NtFinding 'rep:conns' $cat 'ok' ('None of this PC''s {0} internet connections go to listed addresses' -f $seen.Count))) }
    } catch { }
    $out.ToArray()
}

# ---------------------------------------------------------------- 8 + 10: settings handed out by the network
# Snapshot of what the network tells this PC: IPv6 routers and prefixes, DNS servers, DHCP
# server, gateway (+ MAC) and domain. Compared with the saved baseline of the network.
function Get-NtSecSnapshot {
    [CmdletBinding()]
    param()
    $s = @{ V6Routers = @(); V6Prefixes = @(); Dns = @(); Dhcp = @(); Gateway = ''; GwMac = ''; Domain = ''; Time = (Get-Date).ToString('o') }
    try {
        $s.V6Routers = @(Get-NetRoute -AddressFamily IPv6 -DestinationPrefix '::/0' -ErrorAction Stop | Where-Object { [string]$_.NextHop -ne '::' } | ForEach-Object { [string]$_.NextHop } | Sort-Object -Unique)
    } catch { }
    try {
        $s.V6Prefixes = @(Get-NetIPAddress -AddressFamily IPv6 -ErrorAction Stop | Where-Object { [string]$_.PrefixOrigin -eq 'RouterAdvertisement' } | ForEach-Object {
                $g = ([string]$_.IPAddress).Split(':'); (($g | Select-Object -First 4) -join ':') + '::/' + $_.PrefixLength } | Sort-Object -Unique)
    } catch { }
    try {
        foreach ($c in @(Get-NetIPConfiguration -ErrorAction Stop | Where-Object { $null -ne $_.IPv4DefaultGateway })) {
            $gw = [string]@($c.IPv4DefaultGateway)[0].NextHop
            if ($s.Gateway -eq '') { $s.Gateway = $gw }
            $s.Dns = @($s.Dns + @($c.DNSServer | Where-Object { [string]$_.AddressFamily -eq '2' -or $_.AddressFamily -eq 'IPv4' } | ForEach-Object { @($_.ServerAddresses) }) | Where-Object { $_ } | Sort-Object -Unique)
            try { $s.Dhcp = @($s.Dhcp + @((Get-CimInstance -ClassName Win32_NetworkAdapterConfiguration -Filter ('InterfaceIndex={0}' -f $c.InterfaceIndex) -ErrorAction Stop).DHCPServer) | Where-Object { $_ } | Sort-Object -Unique) } catch { }
            try { $n = Get-NetNeighbor -IPAddress $gw -ErrorAction Stop | Select-Object -First 1; if ($null -ne $n) { $s.GwMac = ([string]$n.LinkLayerAddress).ToUpperInvariant() } } catch { }
            try { $d = Get-DnsClient -InterfaceIndex $c.InterfaceIndex -ErrorAction Stop; if ([string]$d.ConnectionSpecificSuffix -ne '') { $s.Domain = [string]$d.ConnectionSpecificSuffix } } catch { }
        }
    } catch { }
    $s
}

# Differences with the baseline as findings (category "Changes").
function Compare-NtSecBaseline {
    [CmdletBinding()]
    param($Base, $Now)
    $out = New-Object System.Collections.ArrayList
    $cat = 'Changes'
    if ($null -eq $Base) { return $out.ToArray() }
    $j = { param($a) (@($a) | Where-Object { $_ } | Sort-Object -Unique) -join ', ' }
    $newR = @(@($Now.V6Routers) | Where-Object { $_ -and @($Base.V6Routers) -notcontains $_ })
    if ($newR.Count -gt 0) {
        $sev = $(if (@($Base.V6Routers).Count -gt 0) { 'bad' } else { 'warn' })
        [void]$out.Add((New-NtFinding ('chg:v6router:' + ($newR -join ',')) $cat $sev ('New IPv6 router on the network: {0}' -f ($newR -join ', ')) ('Before: {0}. A device that announces itself as an IPv6 router can take over traffic of all devices (rogue router advertisement), even on a network that only uses IPv4.' -f $(if (@($Base.V6Routers).Count -gt 0) { & $j $Base.V6Routers } else { 'none' })) 'If your router did not just get IPv6 turned on: find the device with that link-local address (Tools > IPv6 overview) and unplug it. Accept the change in the Security tab if it is expected.'))
    }
    if (@($Now.V6Routers).Count -gt 1) {
        [void]$out.Add((New-NtFinding 'chg:v6multi' $cat 'warn' ('{0} IPv6 routers announce themselves' -f @($Now.V6Routers).Count) (& $j $Now.V6Routers) 'Normally there is one. Check that each of them is one of your routers / mesh points.'))
    }
    $newP = @(@($Now.V6Prefixes) | Where-Object { $_ -and @($Base.V6Prefixes) -notcontains $_ })
    if ($newP.Count -gt 0 -and @($Base.V6Prefixes).Count -gt 0) {
        [void]$out.Add((New-NtFinding ('chg:v6prefix:' + ($newP -join ',')) $cat 'info' ('New IPv6 prefix: {0}' -f ($newP -join ', ')) ('Before: ' + (& $j $Base.V6Prefixes) + '. Usually the ISP changed it; combined with a new router it can mean a rogue one.') 'Accept it in the Security tab when it is expected.'))
    }
    if ((& $j $Now.Dns) -ne (& $j $Base.Dns) -and @($Now.Dns).Count -gt 0) {
        [void]$out.Add((New-NtFinding ('chg:dns:' + (& $j $Now.Dns)) $cat 'bad' ('DNS servers changed: {0}' -f (& $j $Now.Dns)) ('Before: {0}. Router malware often changes the DNS servers to send you to fake pages.' -f (& $j $Base.Dns)) 'If you did not change them: log in to the router, check the DNS / DHCP settings, change its password and update its firmware. Accept the change in the Security tab if it was you.'))
    }
    if ((& $j $Now.Dhcp) -ne (& $j $Base.Dhcp) -and @($Now.Dhcp).Count -gt 0 -and @($Base.Dhcp).Count -gt 0) {
        [void]$out.Add((New-NtFinding ('chg:dhcp:' + (& $j $Now.Dhcp)) $cat 'bad' ('Another DHCP server answers: {0}' -f (& $j $Now.Dhcp)) ('Before: {0}. A second DHCP server can hand out its own gateway and DNS (rogue DHCP).' -f (& $j $Base.Dhcp)) 'Find the device with that address and switch its DHCP server off, or accept the change if you replaced the router.'))
    }
    if ($Now.GwMac -ne '' -and $Base.GwMac -ne '' -and $Now.GwMac -ne $Base.GwMac -and $Now.Gateway -eq $Base.Gateway) {
        [void]$out.Add((New-NtFinding ('chg:gwmac:' + $Now.GwMac) $cat 'bad' ('The router''s hardware address changed: {0} -> {1}' -f $Base.GwMac, $Now.GwMac) 'Same router address, different device: a new router, or another device pretending to be the router (ARP spoofing).' 'If you did not replace the router: see the ARP guard alerts and the LAN details tab for the device with the new MAC.'))
    }
    if ($Now.Domain -ne $Base.Domain -and $Now.Domain -ne '' -and $Base.Domain -ne '') {
        [void]$out.Add((New-NtFinding ('chg:domain:' + $Now.Domain) $cat 'info' ('DNS domain changed: {0} -> {1}' -f $Base.Domain, $Now.Domain) 'The network now hands out another search domain.' 'Accept it if expected.'))
    }
    $out.ToArray()
}

# ---------------------------------------------------------------- 7: approved devices
function Test-NtApproved {
    param($Devices, [string[]]$Approved)
    $out = New-Object System.Collections.ArrayList
    $cat = 'Devices'
    $rand = New-Object System.Collections.ArrayList
    $unknown = New-Object System.Collections.ArrayList
    foreach ($d in $Devices) {
        $mac = ([string]$d.Mac).ToUpperInvariant()
        if ($mac -match '^[0-9A-F]([26AE])') { [void]$rand.Add(('{0} ({1})' -f $(if ($d.Name) { $d.Name } else { $d.IP }), $mac)) }
        if ($d.Role -eq 'This PC' -or $mac -eq '') { continue }
        if ($Approved.Count -gt 0 -and $Approved -notcontains $mac) { [void]$unknown.Add($d) }
    }
    if ($Approved.Count -eq 0) {
        [void]$out.Add((New-NtFinding 'dev:approve' $cat 'info' 'No devices approved yet' 'Approve the devices you know, and the tool tells you when an unknown one joins.' 'Security tab > "Approve all current devices", or right-click a device in LAN details > "Approve device".'))
    } else {
        foreach ($d in ($unknown | Select-Object -First 20)) {
            [void]$out.Add((New-NtFinding ('dev:unknown:' + ([string]$d.Mac).ToUpperInvariant()) $cat 'warn' ('Unknown device: {0} ({1}, {2})' -f $(if ($d.Name) { $d.Name } else { $d.IP }), $d.IP, $d.Mac) ('{0} {1}' -f $d.Vendor, $d.Type).Trim() 'If you know it: approve it (right-click in LAN details). If not: find it (vendor, ports, when it appeared) and change the Wi-Fi password if needed.'))
        }
        if ($unknown.Count -eq 0) { [void]$out.Add((New-NtFinding 'dev:unknown' $cat 'ok' 'All devices on the network are approved')) }
    }
    if ($rand.Count -gt 0) {
        [void]$out.Add((New-NtFinding 'dev:random' $cat 'info' ('{0} device(s) use a random (private) MAC address' -f $rand.Count) (($rand | Select-Object -First 12) -join ', ') 'Normal for phones and laptops (privacy). Their MAC can change, so they may show up as "new" again; on your own network you can turn the private address off per network on the device.'))
    }
    $out.ToArray()
}

# ---------------------------------------------------------------- 1: the audit
function Convert-NtCheckToFinding {
    param($C)
    $sev = [string]$C.Status
    if ($sev -notin 'bad', 'warn', 'info', 'ok') { $sev = 'info' }
    $k = [string]$C.Key
    $cat = $(if ($k -like 'pc*') { 'This PC' } elseif ($k -like 'dns*' -or $k -eq 'nxdomain') { 'DNS' } else { 'Network' })
    $t = [string]$C.Name
    if ([string]$C.Value -ne '') { $t += ': ' + [string]$C.Value }
    New-NtFinding ('chk:' + $k) $cat $sev $t ([string]$C.Detail) ''
}

function Invoke-NtSecurityAudit {
    [CmdletBinding()]
    param(
        [string[]]$Devices = @(), [string[]]$DnsServers = @(), [string]$Gateway = '', [string]$ProbeHost = '1.1.1.1', [string]$IgdLocation = '',
        [string]$PublicIP = '', [string]$Mac = '', [string]$IntelDir = '', [string[]]$Approved = @(), $Baseline = $null, [string[]]$PortMaps = @(),
        [bool]$WifiScan = $true, $Sync = $null
    )
    $all = New-Object System.Collections.ArrayList
    $step = {
        param([string]$Text, [scriptblock]$Do)
        if ($null -ne $Sync) { $Sync.Status = $Text; if ($Sync.Cancel) { return } }
        try { foreach ($f in @(& $Do)) { if ($null -ne $f) { [void]$all.Add($f) } } }
        catch { Write-NtLog -Level Warn -Message ('Security audit, {0}: {1}' -f $Text, $_.Exception.Message) }
    }
    $devs = @(ConvertFrom-NtDeviceLines $Devices)
    & $step 'Network checks (DNS, DHCP, IPv6, this PC)' {
        $r = Invoke-NtNetChecks -DnsServers $DnsServers -Gateway $Gateway -ProbeHost $ProbeHost -IgdLocation $IgdLocation -PublicIP $PublicIP -Mac $Mac -DoMtu $false -DoDhcp $true
        foreach ($c in @($r.Items)) { Convert-NtCheckToFinding $c }
    }
    & $step 'This PC: hardening' { Test-NtPcHardening }
    & $step 'Wi-Fi security (scanning)' { Test-NtWifiSecurity -Scan $WifiScan }
    & $step 'DNS: DNSSEC and rebinding' { Test-NtDnsExtras -Servers $DnsServers }
    & $step 'Devices: risky services' { Test-NtDevicePorts -Devices $devs }
    & $step 'Devices: web admin pages' { Test-NtWebAdmin -Devices $devs -Sync $Sync }
    & $step 'Devices: known vulnerabilities (local lists)' { Test-NtVulnerabilities -Devices $devs -IntelDir $IntelDir }
    & $step 'Devices: approved list' { Test-NtApproved -Devices $devs -Approved $Approved }
    if ($PortMaps.Count -gt 0) {
        [void]$all.Add((New-NtFinding 'net:upnpmaps' 'Network' 'warn' ('The router has {0} automatic (UPnP) port forward(s)' -f $PortMaps.Count) (($PortMaps | Select-Object -First 10) -join '; ') 'Each one opens a door from the internet to a device. Remove the ones you do not recognise in the router, and turn UPnP off if you do not need it (game consoles often do).'))
    }
    & $step 'Reputation (local block lists)' { Test-NtReputation -PublicIP $PublicIP -IntelDir $IntelDir }
    $snap = $null
    & $step 'Network settings (IPv6 routers, DNS, DHCP)' {
        $script:LastSnap = Get-NtSecSnapshot
        Compare-NtSecBaseline -Base $Baseline -Now $script:LastSnap
    }
    $snap = $script:LastSnap
    $order = @{ bad = 0; warn = 1; info = 2; ok = 3 }
    $sorted = @($all | Sort-Object @{ Expression = { $order[[string]$_.Sev] } }, Cat, Title)
    if ($null -ne $Sync) { $Sync.Status = 'Audit done' }
    [pscustomobject]@{ Findings = $sorted; Score = (Get-NtSecScore $sorted); Snapshot = $snap; Time = (Get-Date).ToString('o'); Devices = $devs.Count }
}

Export-ModuleMember -Function Invoke-NtSecurityAudit, Get-NtSecSnapshot, Compare-NtSecBaseline, Get-NtSecScore, New-NtFinding, Test-NtWifiSecurity, Test-NtPcHardening
