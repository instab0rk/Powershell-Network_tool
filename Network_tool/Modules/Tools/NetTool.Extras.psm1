# NetTool.Extras
# Tools added in the "daily IT" batch. Worker functions (run in tool runspaces, stream lines into
# $Sync.Lines): diagnostics bundle, open file shares, DNS filtering test, internet exposure
# (Shodan InternetDB), SNMP reader / finder, programs using the network. Plus the QR encoder used
# by the Wi-Fi QR tool. Everything is read-only: nothing is changed on other devices. ASCII only.

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'NetTool.ToolsEngine.psm1') -DisableNameChecking

if (-not ('NtQrV1' -as [type])) {
    Add-NtType -Source @'
using System;
using System.Collections.Generic;
using System.Text;
// Minimal QR code encoder: byte mode, error correction level M, versions 1-10 (up to 213 bytes).
public static class NtQrV1 {
    static readonly int[] EcLen = { 0, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26 };
    static readonly int[,] Blocks = { {0,0,0,0}, {1,16,0,0}, {1,28,0,0}, {1,44,0,0}, {2,32,0,0}, {2,43,0,0}, {4,27,0,0}, {4,31,0,0}, {2,38,2,39}, {3,36,2,37}, {4,43,1,44} };
    static readonly int[][] Align = { new int[0], new int[0], new int[]{6,18}, new int[]{6,22}, new int[]{6,26}, new int[]{6,30}, new int[]{6,34}, new int[]{6,22,38}, new int[]{6,24,42}, new int[]{6,26,46}, new int[]{6,28,50} };

    // Returns the module matrix (true = dark), or null when the text is too long.
    public static bool[,] Encode(string text) {
        byte[] data = Encoding.UTF8.GetBytes(text);
        int ver = 0;
        for (int v = 1; v <= 10; v++) {
            int cap = Blocks[v,0] * Blocks[v,1] + Blocks[v,2] * Blocks[v,3];
            int bits = 4 + (v < 10 ? 8 : 16) + data.Length * 8;
            if (bits <= cap * 8) { ver = v; break; }
        }
        if (ver == 0) return null;
        int dataCw = Blocks[ver,0] * Blocks[ver,1] + Blocks[ver,2] * Blocks[ver,3];
        // bit stream
        List<bool> bs = new List<bool>();
        Action<int,int> put = (val, n) => { for (int i = n - 1; i >= 0; i--) bs.Add(((val >> i) & 1) != 0); };
        put(4, 4);
        put(data.Length, ver < 10 ? 8 : 16);
        foreach (byte b in data) put(b, 8);
        int capBits = dataCw * 8;
        put(0, Math.Min(4, capBits - bs.Count));
        while (bs.Count % 8 != 0) bs.Add(false);
        for (int pad = 0xEC; bs.Count < capBits; pad ^= 0xEC ^ 0x11) put(pad, 8);
        byte[] cw = new byte[dataCw];
        for (int i = 0; i < bs.Count; i++) if (bs[i]) cw[i >> 3] |= (byte)(1 << (7 - (i & 7)));
        // blocks + error correction, interleaved
        int ecl = EcLen[ver];
        List<byte[]> dBlocks = new List<byte[]>();
        List<byte[]> eBlocks = new List<byte[]>();
        byte[] gen = RsGenerator(ecl);
        int k = 0;
        for (int g = 0; g < 2; g++) {
            for (int b = 0; b < Blocks[ver, g * 2]; b++) {
                int len = Blocks[ver, g * 2 + 1];
                byte[] d = new byte[len];
                Array.Copy(cw, k, d, 0, len); k += len;
                dBlocks.Add(d);
                eBlocks.Add(RsRemainder(d, gen));
            }
        }
        List<byte> all = new List<byte>();
        int maxD = 0; foreach (byte[] d in dBlocks) maxD = Math.Max(maxD, d.Length);
        for (int i = 0; i < maxD; i++) foreach (byte[] d in dBlocks) if (i < d.Length) all.Add(d[i]);
        for (int i = 0; i < ecl; i++) foreach (byte[] e in eBlocks) all.Add(e[i]);
        // matrix
        int size = ver * 4 + 17;
        bool[,] m = new bool[size, size];
        bool[,] fn = new bool[size, size];
        Action<int,int,bool> setF = (x, y, dark) => { m[y, x] = dark; fn[y, x] = true; };
        for (int i = 0; i < size; i++) { setF(6, i, i % 2 == 0); setF(i, 6, i % 2 == 0); }
        int[][] fp = { new int[]{3,3}, new int[]{size-4,3}, new int[]{3,size-4} };
        foreach (int[] c in fp) {
            for (int dy = -4; dy <= 4; dy++) for (int dx = -4; dx <= 4; dx++) {
                int x = c[0] + dx, y = c[1] + dy;
                if (x < 0 || y < 0 || x >= size || y >= size) continue;
                int dist = Math.Max(Math.Abs(dx), Math.Abs(dy));
                setF(x, y, dist != 2 && dist != 4);
            }
        }
        int[] al = Align[ver];
        for (int i = 0; i < al.Length; i++) for (int j = 0; j < al.Length; j++) {
            if ((i == 0 && j == 0) || (i == 0 && j == al.Length - 1) || (i == al.Length - 1 && j == 0)) continue;
            for (int dy = -2; dy <= 2; dy++) for (int dx = -2; dx <= 2; dx++)
                setF(al[i] + dx, al[j] + dy, Math.Max(Math.Abs(dx), Math.Abs(dy)) != 1);
        }
        DrawFormat(m, fn, size, 0, true);
        if (ver >= 7) {
            int rem = ver;
            for (int i = 0; i < 12; i++) rem = (rem << 1) ^ ((rem >> 11) * 0x1F25);
            int vbits = (ver << 12) | rem;
            for (int i = 0; i < 18; i++) {
                bool bit = ((vbits >> i) & 1) != 0;
                int a = size - 11 + i % 3, b = i / 3;
                setF(a, b, bit); setF(b, a, bit);
            }
        }
        // data placement (zigzag)
        int bitIdx = 0, total = all.Count * 8;
        for (int right = size - 1; right >= 1; right -= 2) {
            if (right == 6) right = 5;
            for (int vert = 0; vert < size; vert++) {
                for (int j = 0; j < 2; j++) {
                    int x = right - j;
                    bool upward = ((right + 1) & 2) == 0;
                    int y = upward ? size - 1 - vert : vert;
                    if (!fn[y, x] && bitIdx < total) {
                        m[y, x] = ((all[bitIdx >> 3] >> (7 - (bitIdx & 7))) & 1) != 0;
                        bitIdx++;
                    }
                }
            }
        }
        // choose the mask with the lowest penalty
        int best = 0; long bestPen = long.MaxValue;
        for (int mask = 0; mask < 8; mask++) {
            ApplyMask(m, fn, size, mask);
            DrawFormat(m, fn, size, mask, false);
            long pen = Penalty(m, size);
            if (pen < bestPen) { bestPen = pen; best = mask; }
            ApplyMask(m, fn, size, mask);
        }
        ApplyMask(m, fn, size, best);
        DrawFormat(m, fn, size, best, false);
        return m;
    }

    static void DrawFormat(bool[,] m, bool[,] fn, int size, int mask, bool markFn) {
        int data = (0 << 3) | mask;            // level M = 00
        int rem = data;
        for (int i = 0; i < 10; i++) rem = (rem << 1) ^ ((rem >> 9) * 0x537);
        int bits = ((data << 10) | rem) ^ 0x5412;
        Action<int,int,bool> s = (x, y, d) => { m[y, x] = d; if (markFn) fn[y, x] = true; };
        for (int i = 0; i <= 5; i++) s(8, i, ((bits >> i) & 1) != 0);
        s(8, 7, ((bits >> 6) & 1) != 0);
        s(8, 8, ((bits >> 7) & 1) != 0);
        s(7, 8, ((bits >> 8) & 1) != 0);
        for (int i = 9; i < 15; i++) s(14 - i, 8, ((bits >> i) & 1) != 0);
        for (int i = 0; i < 8; i++) s(size - 1 - i, 8, ((bits >> i) & 1) != 0);
        for (int i = 8; i < 15; i++) s(8, size - 15 + i, ((bits >> i) & 1) != 0);
        s(8, size - 8, true);                  // dark module
    }

    static void ApplyMask(bool[,] m, bool[,] fn, int size, int mask) {
        for (int y = 0; y < size; y++) for (int x = 0; x < size; x++) {
            if (fn[y, x]) continue;
            bool inv;
            switch (mask) {
                case 0: inv = (x + y) % 2 == 0; break;
                case 1: inv = y % 2 == 0; break;
                case 2: inv = x % 3 == 0; break;
                case 3: inv = (x + y) % 3 == 0; break;
                case 4: inv = (x / 3 + y / 2) % 2 == 0; break;
                case 5: inv = x * y % 2 + x * y % 3 == 0; break;
                case 6: inv = (x * y % 2 + x * y % 3) % 2 == 0; break;
                default: inv = ((x + y) % 2 + x * y % 3) % 2 == 0; break;
            }
            if (inv) m[y, x] = !m[y, x];
        }
    }

    static long Penalty(bool[,] m, int size) {
        long pen = 0;
        for (int pass = 0; pass < 2; pass++) {
            for (int a = 0; a < size; a++) {
                int run = 1;
                for (int b = 1; b < size; b++) {
                    bool cur = pass == 0 ? m[a, b] : m[b, a];
                    bool prev = pass == 0 ? m[a, b - 1] : m[b - 1, a];
                    if (cur == prev) { run++; if (run == 5) pen += 3; else if (run > 5) pen++; }
                    else run = 1;
                }
                // finder-like patterns 1:1:3:1:1 with 4 light modules on a side
                for (int b = 0; b + 10 < size; b++) {
                    bool[] p = new bool[11];
                    for (int i = 0; i < 11; i++) p[i] = pass == 0 ? m[a, b + i] : m[b + i, a];
                    bool f1 = p[0] && !p[1] && p[2] && p[3] && p[4] && !p[5] && p[6] && !p[7] && !p[8] && !p[9] && !p[10];
                    bool f2 = !p[0] && !p[1] && !p[2] && !p[3] && p[4] && !p[5] && p[6] && p[7] && p[8] && !p[9] && p[10];
                    if (f1 || f2) pen += 40;
                }
            }
        }
        for (int y = 0; y < size - 1; y++) for (int x = 0; x < size - 1; x++) {
            bool c = m[y, x];
            if (c == m[y, x + 1] && c == m[y + 1, x] && c == m[y + 1, x + 1]) pen += 3;
        }
        int dark = 0;
        for (int y = 0; y < size; y++) for (int x = 0; x < size; x++) if (m[y, x]) dark++;
        int totalM = size * size;
        int kk = (Math.Abs(dark * 20 - totalM * 10) + totalM - 1) / totalM - 1;
        if (kk > 0) pen += kk * 10;
        return pen;
    }

    static int GfMul(int x, int y) {
        int z = 0;
        for (int i = 7; i >= 0; i--) { z = (z << 1) ^ ((z >> 7) * 0x11D); z ^= ((y >> i) & 1) * x; }
        return z & 0xFF;
    }

    static byte[] RsGenerator(int degree) {
        byte[] r = new byte[degree];
        r[degree - 1] = 1;
        int root = 1;
        for (int i = 0; i < degree; i++) {
            for (int j = 0; j < degree; j++) {
                r[j] = (byte)GfMul(r[j], root);
                if (j + 1 < degree) r[j] ^= r[j + 1];
            }
            root = GfMul(root, 0x02);
        }
        return r;
    }

    static byte[] RsRemainder(byte[] data, byte[] gen) {
        byte[] r = new byte[gen.Length];
        foreach (byte b in data) {
            int factor = b ^ r[0];
            Array.Copy(r, 1, r, 0, r.Length - 1);
            r[r.Length - 1] = 0;
            for (int i = 0; i < r.Length; i++) r[i] ^= (byte)GfMul(gen[i], factor);
        }
        return r;
    }
}

'@
}

if (-not ('NtSnmpV1' -as [type])) {
    Add-NtType -Source @'
using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Sockets;
using System.Text;
// Read-only SNMP v2c client: GET, GETNEXT and a bounded walk. Values come back as text.
public static class NtSnmpV1 {
    static void Len(List<byte> o, int n) {
        if (n < 128) { o.Add((byte)n); return; }
        if (n < 256) { o.Add(0x81); o.Add((byte)n); return; }
        o.Add(0x82); o.Add((byte)(n >> 8)); o.Add((byte)n);
    }
    static byte[] Tlv(byte tag, byte[] v) { List<byte> o = new List<byte>(); o.Add(tag); Len(o, v.Length); o.AddRange(v); return o.ToArray(); }
    static byte[] Cat(params byte[][] parts) { List<byte> o = new List<byte>(); foreach (byte[] p in parts) o.AddRange(p); return o.ToArray(); }
    static byte[] Int(long v) {
        List<byte> b = new List<byte>();
        do { b.Insert(0, (byte)(v & 0xFF)); v >>= 8; } while (v != 0 && v != -1);
        if ((b[0] & 0x80) != 0 && v == 0) b.Insert(0, 0);
        return Tlv(0x02, b.ToArray());
    }
    static byte[] Oid(string oid) {
        string[] p = oid.Trim('.').Split('.');
        List<byte> o = new List<byte>();
        o.Add((byte)(int.Parse(p[0]) * 40 + int.Parse(p[1])));
        for (int i = 2; i < p.Length; i++) {
            long v = long.Parse(p[i]);
            List<byte> t = new List<byte>();
            t.Insert(0, (byte)(v & 0x7F)); v >>= 7;
            while (v > 0) { t.Insert(0, (byte)(0x80 | (v & 0x7F))); v >>= 7; }
            o.AddRange(t);
        }
        return Tlv(0x06, o.ToArray());
    }

    static int ReadLen(byte[] b, ref int i) {
        int n = b[i++];
        if (n < 128) return n;
        int c = n & 0x7F; n = 0;
        for (int k = 0; k < c; k++) n = (n << 8) | b[i++];
        return n;
    }
    static string OidText(byte[] b, int s, int n) {
        StringBuilder sb = new StringBuilder();
        sb.Append(b[s] / 40).Append('.').Append(b[s] % 40);
        long v = 0;
        for (int i = s + 1; i < s + n; i++) {
            v = (v << 7) | (uint)(b[i] & 0x7F);
            if ((b[i] & 0x80) == 0) { sb.Append('.').Append(v); v = 0; }
        }
        return sb.ToString();
    }
    static string Value(byte tag, byte[] b, int s, int n) {
        switch (tag) {
            case 0x02: { long v = (n > 0 && (b[s] & 0x80) != 0) ? -1 : 0; for (int i = 0; i < n; i++) v = (v << 8) | b[s + i]; return v.ToString(); }
            case 0x41: case 0x42: case 0x43: case 0x46: { ulong v = 0; for (int i = 0; i < n; i++) v = (v << 8) | b[s + i]; return v.ToString(); }
            case 0x04: {
                bool text = true;
                for (int i = 0; i < n; i++) { byte c = b[s + i]; if ((c < 32 || c > 126) && c != 9 && c != 10 && c != 13 && !(c == 0 && i == n - 1)) { text = false; break; } }
                if (text) return Encoding.ASCII.GetString(b, s, n).TrimEnd('\0');
                StringBuilder sb = new StringBuilder();
                for (int i = 0; i < n; i++) { if (i > 0) sb.Append(n == 6 ? ":" : " "); sb.Append(b[s + i].ToString("X2")); }
                return sb.ToString();
            }
            case 0x06: return OidText(b, s, n);
            case 0x40: return n == 4 ? string.Format("{0}.{1}.{2}.{3}", b[s], b[s + 1], b[s + 2], b[s + 3]) : "";
            case 0x05: return "";
            case 0x80: return "(no such object)";
            case 0x81: return "(no such instance)";
            case 0x82: return "(end of MIB)";
        }
        return "(type 0x" + tag.ToString("X2") + ")";
    }
    static string TypeName(byte tag) {
        switch (tag) { case 0x02: return "Integer"; case 0x04: return "String"; case 0x06: return "OID"; case 0x40: return "IpAddress"; case 0x41: return "Counter32"; case 0x42: return "Gauge32"; case 0x43: return "TimeTicks"; case 0x46: return "Counter64"; case 0x05: return "Null"; }
        return tag >= 0x80 ? "Missing" : "Other";
    }

    // Each result: { oid, type, value }. Returns null on timeout; throws on a malformed answer.
    public static List<string[]> Request(string host, string community, string[] oids, bool next, int timeoutMs) {
        int reqId = new Random().Next(1, int.MaxValue);
        List<byte> vbs = new List<byte>();
        foreach (string o in oids) vbs.AddRange(Tlv(0x30, Cat(Oid(o), new byte[] { 0x05, 0x00 })));
        byte[] pdu = Tlv((byte)(next ? 0xA1 : 0xA0), Cat(Int(reqId), Int(0), Int(0), Tlv(0x30, vbs.ToArray())));
        byte[] msg = Tlv(0x30, Cat(Int(1), Tlv(0x04, Encoding.ASCII.GetBytes(community)), pdu));
        using (UdpClient udp = new UdpClient()) {
            udp.Client.ReceiveTimeout = timeoutMs;
            udp.Connect(host, 161);
            udp.Send(msg, msg.Length);
            IPEndPoint ep = new IPEndPoint(IPAddress.Any, 0);
            byte[] r;
            try { r = udp.Receive(ref ep); } catch (SocketException) { return null; }
            return Parse(r, reqId);
        }
    }

    static List<string[]> Parse(byte[] b, int reqId) {
        List<string[]> res = new List<string[]>();
        int i = 0;
        if (b[i++] != 0x30) throw new Exception("not SNMP"); ReadLen(b, ref i);
        if (b[i++] != 0x02) throw new Exception("bad version"); int n = ReadLen(b, ref i); i += n;
        if (b[i++] != 0x04) throw new Exception("bad community"); n = ReadLen(b, ref i); i += n;
        if (b[i++] != 0xA2) throw new Exception("not a response"); ReadLen(b, ref i);
        i++; n = ReadLen(b, ref i); i += n;                        // request id
        i++; n = ReadLen(b, ref i); int errStatus = 0; for (int k = 0; k < n; k++) errStatus = (errStatus << 8) | b[i + k]; i += n;
        i++; n = ReadLen(b, ref i); i += n;                        // error index
        if (errStatus != 0) { res.Add(new string[] { "", "Error", "error status " + errStatus }); return res; }
        if (b[i++] != 0x30) throw new Exception("bad varbind list"); int end = ReadLen(b, ref i) + i;
        while (i < end) {
            i++; ReadLen(b, ref i);                                 // varbind sequence
            i++; n = ReadLen(b, ref i); string oid = OidText(b, i, n); i += n;
            byte tag = b[i++]; n = ReadLen(b, ref i);
            res.Add(new string[] { oid, TypeName(tag), Value(tag, b, i, n) });
            i += n;
        }
        return res;
    }

    // GETNEXT from root while still under it (at most max rows).
    public static List<string[]> Walk(string host, string community, string root, int max, int timeoutMs) {
        List<string[]> res = new List<string[]>();
        string cur = root;
        string prefix = root.Trim('.') + ".";
        for (int k = 0; k < max; k++) {
            List<string[]> r = Request(host, community, new string[] { cur }, true, timeoutMs);
            if (r == null || r.Count == 0) break;
            string[] v = r[0];
            if (v[1] == "Missing" || v[1] == "Error" || !v[0].StartsWith(prefix)) break;
            res.Add(v);
            cur = v[0];
        }
        return res;
    }
}

'@
}

if (-not ('NtTcpStatsV1' -as [type])) {
    Add-NtType -Source @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
// IPv4 TCP connections with their owning process, and per-connection byte counters (TCP
// extended statistics). Turning the counters on needs administrator rights.
public static class NtTcpStatsV1 {
    [StructLayout(LayoutKind.Sequential)]
    struct RowPid { public uint State, LocalAddr, LocalPort, RemoteAddr, RemotePort, Pid; }
    [StructLayout(LayoutKind.Sequential)]
    struct Row { public uint State, LocalAddr, LocalPort, RemoteAddr, RemotePort; }

    [DllImport("iphlpapi.dll")]
    static extern uint GetExtendedTcpTable(IntPtr table, ref int size, bool sort, int af, int tableClass, uint reserved);
    [DllImport("iphlpapi.dll")]
    static extern uint SetPerTcpConnectionEStats(ref Row row, int type, IntPtr rw, uint rwVer, uint rwSize, uint offset);
    [DllImport("iphlpapi.dll")]
    static extern uint GetPerTcpConnectionEStats(ref Row row, int type, IntPtr rw, uint rwVer, uint rwSize, IntPtr ros, uint rosVer, uint rosSize, IntPtr rod, uint rodVer, uint rodSize);

    static string Ip(uint a) { return string.Format("{0}.{1}.{2}.{3}", a & 0xFF, (a >> 8) & 0xFF, (a >> 16) & 0xFF, (a >> 24) & 0xFF); }
    static int Port(uint p) { return (int)(((p & 0xFF) << 8) | ((p >> 8) & 0xFF)); }

    // One string per connection: "pid|localIp|localPort|remoteIp|remotePort|state|bytesIn|bytesOut|statsOk".
    // enable: try to switch the byte counters on (admin); bytes are -1 when not available.
    public static List<string> Snapshot(bool enable) {
        List<string> res = new List<string>();
        int size = 0;
        GetExtendedTcpTable(IntPtr.Zero, ref size, false, 2, 5, 0);
        IntPtr buf = Marshal.AllocHGlobal(size + 4096);
        IntPtr rw = Marshal.AllocHGlobal(8);
        IntPtr rod = Marshal.AllocHGlobal(128);
        try {
            size += 4096;
            if (GetExtendedTcpTable(buf, ref size, false, 2, 5, 0) != 0) return res;
            int n = Marshal.ReadInt32(buf);
            int rowSize = Marshal.SizeOf(typeof(RowPid));
            for (int i = 0; i < n; i++) {
                RowPid r = (RowPid)Marshal.PtrToStructure(new IntPtr(buf.ToInt64() + 4 + (long)i * rowSize), typeof(RowPid));
                if (r.State != 5) continue;                               // established only
                Row row = new Row { State = r.State, LocalAddr = r.LocalAddr, LocalPort = r.LocalPort, RemoteAddr = r.RemoteAddr, RemotePort = r.RemotePort };
                long bin = -1, bout = -1;
                if (enable) {
                    Marshal.WriteByte(rw, 0, 1);
                    SetPerTcpConnectionEStats(ref row, 1, rw, 0, 1, 0);       // TcpConnectionEstatsData, EnableCollection = TRUE
                }
                for (int k = 0; k < 128; k++) Marshal.WriteByte(rod, k, 0);
                uint st = GetPerTcpConnectionEStats(ref row, 1, IntPtr.Zero, 0, 0, IntPtr.Zero, 0, 0, rod, 0, 96);
                if (st == 0) { bout = Marshal.ReadInt64(rod, 0); bin = Marshal.ReadInt64(rod, 16); }
                res.Add(string.Format("{0}|{1}|{2}|{3}|{4}|{5}|{6}|{7}", r.Pid, Ip(r.LocalAddr), Port(r.LocalPort), Ip(r.RemoteAddr), Port(r.RemotePort), r.State, bin, bout));
            }
        } finally { Marshal.FreeHGlobal(buf); Marshal.FreeHGlobal(rw); Marshal.FreeHGlobal(rod); }
        return res;
    }
}

'@
}

# ============================================================================ helpers

# Starts a command line (cmd.exe); returns @{ Proc; Task } so several can run at once.
function Start-NtCmd {
    param([string]$Command)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = Join-Path $env:SystemRoot 'System32\cmd.exe'
    $psi.Arguments = '/d /s /c "(' + $Command + ') 2>&1"'
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.CreateNoWindow = $true
    try { $psi.StandardOutputEncoding = [System.Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage) } catch { }
    $p = [System.Diagnostics.Process]::Start($psi)
    @{ Proc = $p; Task = $p.StandardOutput.ReadToEndAsync(); Command = $Command }
}

# Waits for a started command; kills it after the deadline. Returns its text.
function Wait-NtCmd {
    param($Run, [DateTime]$Deadline)
    $left = [int]($Deadline - (Get-Date)).TotalMilliseconds
    if ($left -lt 100) { $left = 100 }
    $txt = ''
    if ($Run.Task.Wait($left)) { $txt = [string]$Run.Task.Result }
    else {
        try { & (Join-Path $env:SystemRoot 'System32\taskkill.exe') /T /F /PID $Run.Proc.Id 2>&1 | Out-Null } catch { }
        $txt = '(stopped: took too long)'
    }
    try { $Run.Proc.Dispose() } catch { }
    $txt
}

# Runs one command line and returns its text (timeout in seconds).
function Get-NtCmdText {
    param([string]$Command, [int]$TimeoutSec = 30)
    try { $r = Start-NtCmd $Command; return (Wait-NtCmd $r (Get-Date).AddSeconds($TimeoutSec)) } catch { return ('ERROR: ' + $_.Exception.Message) }
}

# ============================================================================ 1. diagnostics bundle

# Collects command output and data files into a zip. $Summary: text from the GUI side. $Files:
# data files to copy (name -> path). $Gateway: router IP for the ping test.
function Invoke-NtToolDiag {
    [CmdletBinding()]
    param($Sync, [string]$ZipPath, [string]$Summary = '', [hashtable]$Files = @{}, [string]$Gateway = '')
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('nettool-diag-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    [void](New-Item -ItemType Directory -Path $tmp -Force)
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    try {
        [System.IO.File]::WriteAllText((Join-Path $tmp '00-summary.txt'), $Summary, $utf8)
        $cmds = [ordered]@{
            'ipconfig-all.txt'         = 'ipconfig /all'
            'route-print.txt'          = 'route print'
            'arp.txt'                  = 'arp -a'
            'dns-lookups.txt'          = 'nslookup www.google.com & nslookup www.nrk.no & nslookup microsoft.com'
            'ping-internet.txt'        = 'ping -n 20 1.1.1.1'
            'ping-google.txt'          = 'ping -n 10 www.google.com'
            'tracert-internet.txt'     = 'tracert -d -h 20 -w 800 1.1.1.1'
            'wifi-interfaces.txt'      = 'netsh wlan show interfaces'
            'wifi-drivers.txt'         = 'netsh wlan show drivers'
            'proxy.txt'                = 'netsh winhttp show proxy'
            'ip-config.txt'            = 'netsh interface ipv4 show config'
            'netstat-stats.txt'        = 'netstat -e -s'
        }
        if ($Gateway -match '^\d{1,3}(\.\d{1,3}){3}$') { $cmds['ping-router.txt'] = ('ping -n 20 {0}' -f $Gateway) }
        Write-NtToolLine $Sync ('Running {0} commands at the same time (about a minute)...' -f $cmds.Count)
        $runs = @{}
        foreach ($k in $cmds.Keys) { try { $runs[$k] = Start-NtCmd $cmds[$k] } catch { Write-NtToolLine $Sync ('  could not run {0}: {1}' -f $cmds[$k], $_.Exception.Message) } }
        $deadline = (Get-Date).AddSeconds(120)
        foreach ($k in $cmds.Keys) {
            if (-not $runs.ContainsKey($k)) { continue }
            if ($Sync.Cancel) { $deadline = Get-Date }
            $txt = Wait-NtCmd $runs[$k] $deadline
            [System.IO.File]::WriteAllText((Join-Path $tmp $k), ('> ' + $cmds[$k] + "`r`n`r`n" + $txt), $utf8)
            Write-NtToolLine $Sync ('  done: {0}' -f $cmds[$k])
        }
        try {
            $ps = (Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction Stop | Where-Object { $_.ServerAddresses } | Format-Table -AutoSize InterfaceAlias, ServerAddresses | Out-String -Width 200)
            [System.IO.File]::WriteAllText((Join-Path $tmp 'dns-servers.txt'), $ps, $utf8)
        } catch { }
        try {
            $ps = (Get-NetAdapter -ErrorAction Stop | Format-Table -AutoSize Name, InterfaceDescription, Status, LinkSpeed, MacAddress, DriverVersion | Out-String -Width 220)
            [System.IO.File]::WriteAllText((Join-Path $tmp 'adapters.txt'), $ps, $utf8)
        } catch { }
        $dataDir = Join-Path $tmp 'data'
        [void](New-Item -ItemType Directory -Path $dataDir -Force)
        foreach ($k in @($Files.Keys)) {
            $src = [string]$Files[$k]
            if ($src -eq '' -or -not (Test-Path -LiteralPath $src)) { continue }
            try {
                $fi = Get-Item -LiteralPath $src
                if ($fi.Length -gt 2MB) {
                    # only the end of big logs
                    $fs = New-Object System.IO.FileStream($src, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
                    try { [void]$fs.Seek(-2MB, [System.IO.SeekOrigin]::End); $buf = New-Object byte[] (2MB); $n = $fs.Read($buf, 0, $buf.Length) } finally { $fs.Dispose() }
                    $out = New-Object byte[] $n
                    [Array]::Copy($buf, $out, $n)
                    [System.IO.File]::WriteAllBytes((Join-Path $dataDir $k), $out)
                } else {
                    $fs = New-Object System.IO.FileStream($src, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
                    try { $dst = [System.IO.File]::Create((Join-Path $dataDir $k)); try { $fs.CopyTo($dst) } finally { $dst.Dispose() } } finally { $fs.Dispose() }
                }
            } catch { Write-NtToolLine $Sync ('  skipped {0}: {1}' -f $k, $_.Exception.Message) }
        }
        if (Test-Path -LiteralPath $ZipPath) { Remove-Item -LiteralPath $ZipPath -Force }
        [System.IO.Compression.ZipFile]::CreateFromDirectory($tmp, $ZipPath)
        $kb = [int]((Get-Item -LiteralPath $ZipPath).Length / 1KB)
        Write-NtToolLine $Sync ''
        Write-NtToolLine $Sync ('Bundle saved: {0} ({1} KB)' -f $ZipPath, $kb)
        Write-NtToolLine $Sync 'It contains IP and MAC addresses of this network - send it only to people you would show your router to.'
        $Sync.Result = $ZipPath
    } catch {
        Write-NtToolLine $Sync ('ERROR: ' + $_.Exception.Message)
    } finally {
        try { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    }
}

# ============================================================================ 12. shared folders on the LAN

function Test-NtTcpOpen {
    param([string]$IP, [int]$Port, [int]$TimeoutMs = 400)
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $iar = $c.BeginConnect($IP, $Port, $null, $null)
        if ($iar.AsyncWaitHandle.WaitOne($TimeoutMs) -and $c.Connected) { return $true }
        return $false
    } catch { return $false } finally { $c.Close() }
}

# Lists the shares of every device that answers on port 445 (SMB) and checks whether this PC can
# open them with your Windows login or as guest. Nothing is written anywhere.
function Invoke-NtToolShares {
    [CmdletBinding()]
    param($Sync, [string[]]$Hosts = @())
    Write-NtToolLine $Sync 'SHARED FOLDERS ON THE LAN'
    Write-NtToolLine $Sync ''
    $targets = @()
    foreach ($h in $Hosts) { $p = ([string]$h).Split('|'); if ($p[0] -ne '') { $targets += ,@($p[0], $(if ($p.Count -gt 1) { $p[1] } else { '' })) } }
    Write-NtToolLine $Sync ('Checking {0} devices for file sharing (port 445)...' -f $targets.Count)
    $smb = @()
    foreach ($t in $targets) {
        if ($Sync.Cancel) { return }
        if (Test-NtTcpOpen $t[0] 445 500) { $smb += ,$t }
    }
    if ($smb.Count -eq 0) { Write-NtToolLine $Sync 'No device shares files over SMB (port 445 closed everywhere).'; return }
    Write-NtToolLine $Sync ('{0} device(s) offer file sharing.' -f $smb.Count)
    $open = 0
    foreach ($t in $smb) {
        if ($Sync.Cancel) { return }
        Write-NtToolLine $Sync ''
        Write-NtToolLine $Sync ('{0}  {1}' -f $t[0], $t[1])
        $txt = Get-NtCmdText ('net view \\{0} /all' -f $t[0]) 15
        $shares = @()
        $inTable = $false
        foreach ($line in ($txt -split "`r?`n")) {
            if ($line -match '^-{5,}') { $inTable = $true; continue }
            if (-not $inTable) { continue }
            if ($line.Trim() -eq '') { continue }
            if ($line -match '^(\S(?:.*?\S)?)\s{2,}(\S+)') { $shares += ,@($Matches[1], $Matches[2]) }
        }
        if ($shares.Count -eq 0) {
            $why = (($txt -split "`r?`n") | Where-Object { $_.Trim() -ne '' } | Select-Object -First 2) -join ' '
            Write-NtToolLine $Sync ('  no share list: {0}' -f $why.Trim())
            continue
        }
        foreach ($s in $shares) {
            $name = [string]$s[0]; $type = [string]$s[1]
            $note = ''
            if ($name -match '\$$') { $note = 'admin share' }
            $access = ''
            if ($type -match '^(Disk|Disque|Datentr|Disco|Schijf)') {
                $path = '\\{0}\{1}' -f $t[0], $name
                try {
                    $first = @(Get-ChildItem -LiteralPath $path -Force -ErrorAction Stop | Select-Object -First 1)
                    $access = 'THIS PC CAN READ IT'
                    $open++
                } catch { $access = 'no access' }
            }
            Write-NtToolLine $Sync ('  {0,-24} {1,-8} {2} {3}' -f $name, $type, $access, $note)
        }
    }
    Write-NtToolLine $Sync ''
    if ($open -gt 0) {
        Write-NtToolLine $Sync ('{0} share(s) can be opened from this PC. Fine for your own NAS; but a share that anyone on the Wi-Fi can read (guests, smart TVs, a hacked gadget) should get a password.' -f $open)
    } else { Write-NtToolLine $Sync 'No share could be opened from this PC.' }
    Write-NtToolLine $Sync '"Can read" means with your Windows login (or as guest): it shows what this PC reaches, which can be more than an outsider would.'
}

# ============================================================================ 13. DNS filtering test

# A record lookup over UDP straight to one server. Returns @{ Ok; Rcode; Ips; Error }.
function Resolve-NtDnsA {
    param([string]$Server, [string]$Name, [int]$TimeoutMs = 2000)
    $udp = $null
    try {
        $id = Get-Random -Minimum 1 -Maximum 65535
        $b = New-Object 'System.Collections.Generic.List[byte]'
        foreach ($v in @(($id -shr 8), ($id -band 255), 1, 0, 0, 1, 0, 0, 0, 0, 0, 0)) { $b.Add([byte]$v) }
        foreach ($label in $Name.Split('.')) { if ($label -eq '') { continue }; $b.Add([byte]$label.Length); $b.AddRange([byte[]][System.Text.Encoding]::ASCII.GetBytes($label)) }
        foreach ($v in 0, 0, 1, 0, 1) { $b.Add([byte]$v) }
        $q = $b.ToArray()
        $udp = New-Object System.Net.Sockets.UdpClient
        $udp.Client.ReceiveTimeout = $TimeoutMs
        $udp.Connect($Server, 53)
        [void]$udp.Send($q, $q.Length)
        $ep = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any, 0)
        $r = $udp.Receive([ref]$ep)
        $rcode = [int]$r[3] -band 15
        $qd = [int]$r[4] * 256 + [int]$r[5]
        $an = [int]$r[6] * 256 + [int]$r[7]
        $i = 12
        $skip = {
            param([byte[]]$buf, [int]$pos)
            while ($pos -lt $buf.Length) {
                $l = [int]$buf[$pos]
                if ($l -eq 0) { return ($pos + 1) }
                if (($l -band 0xC0) -eq 0xC0) { return ($pos + 2) }
                $pos += $l + 1
            }
            $pos
        }
        for ($k = 0; $k -lt $qd; $k++) { $i = & $skip $r $i; $i += 4 }
        $ips = @()
        for ($k = 0; $k -lt $an -and $i -lt $r.Length; $k++) {
            $i = & $skip $r $i
            $type = [int]$r[$i] * 256 + [int]$r[$i + 1]
            $rdl = [int]$r[$i + 8] * 256 + [int]$r[$i + 9]
            $i += 10
            if ($type -eq 1 -and $rdl -eq 4) { $ips += ('{0}.{1}.{2}.{3}' -f $r[$i], $r[$i + 1], $r[$i + 2], $r[$i + 3]) }
            $i += $rdl
        }
        @{ Ok = $true; Rcode = $rcode; Ips = $ips; Error = '' }
    } catch {
        @{ Ok = $false; Rcode = -1; Ips = @(); Error = 'no answer' }
    } finally { if ($null -ne $udp) { try { $udp.Close() } catch { } } }
}

# Asks your DNS servers for known test domains (ads, trackers, malware / phishing test sites) and
# compares with an unfiltered resolver, to see what your DNS (router, Pi-hole, AdGuard, ...) blocks.
function Invoke-NtToolDnsFilter {
    [CmdletBinding()]
    param($Sync, [string[]]$Servers = @())
    $tests = @(
        @('Ads', 'doubleclick.net'),
        @('Ads', 'pagead2.googlesyndication.com'),
        @('Ads', 'adservice.google.com'),
        @('Trackers', 'google-analytics.com'),
        @('Trackers', 'bat.bing.com'),
        @('Trackers', 'pixel.facebook.com'),
        @('Phishing test', 'internetbadguys.com'),
        @('Malware test', 'examplemalwaredomain.com'),
        @('Malware test', 'malware.wicar.org'),
        @('Normal (should work)', 'www.nrk.no'),
        @('Normal (should work)', 'www.microsoft.com')
    )
    $ref = '1.1.1.1'
    $Servers = @($Servers | Where-Object { [string]$_ -match '^\d{1,3}(\.\d{1,3}){3}$' } | Select-Object -Unique)
    if ($Servers.Count -eq 0) { Write-NtToolLine $Sync 'No IPv4 DNS server found on this PC.'; return }
    Write-NtToolLine $Sync 'DNS FILTERING TEST'
    Write-NtToolLine $Sync ('Your DNS server(s): {0}    unfiltered reference: {1} (Cloudflare)' -f ($Servers -join ', '), $ref)
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync ('{0,-22} {1,-32} {2,-22} {3}' -f 'CATEGORY', 'DOMAIN', 'YOUR DNS', 'RESULT')
    $blocked = @{}
    $total = @{}
    foreach ($t in $tests) {
        if ($Sync.Cancel) { return }
        $cat = [string]$t[0]; $dom = [string]$t[1]
        $base = Resolve-NtDnsA -Server $ref -Name $dom
        $mine = $null
        foreach ($s in $Servers) { $mine = Resolve-NtDnsA -Server $s -Name $dom; if ($mine.Ok) { break } }
        $show = ''; $res = ''
        $isBlock = $false
        if (-not $mine.Ok) { $show = 'no answer'; $res = '?' }
        elseif ($mine.Rcode -eq 3) { $show = 'does not exist'; $isBlock = ($base.Ok -and $base.Rcode -eq 0 -and @($base.Ips).Count -gt 0) }
        elseif ($mine.Rcode -eq 5) { $show = 'refused'; $isBlock = $true }
        elseif (@($mine.Ips).Count -eq 0) { $show = 'empty answer'; $isBlock = ($base.Ok -and @($base.Ips).Count -gt 0) }
        else {
            $show = (@($mine.Ips) | Select-Object -First 1)
            foreach ($ip in @($mine.Ips)) { if ($ip -match '^(0\.|127\.|10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)') { $isBlock = $true } }
            # OpenDNS / Umbrella style block pages answer with their own address
            if (-not $isBlock -and $base.Ok -and @($base.Ips).Count -gt 0 -and $cat -match 'test') {
                $same = $false
                foreach ($ip in @($mine.Ips)) { if (@($base.Ips) -contains $ip) { $same = $true } }
                if (-not $same) { $isBlock = $true; $show += ' (other address)' }
            }
        }
        if ($res -eq '') {
            if ($cat -like 'Normal*') { $res = $(if ($isBlock) { 'BLOCKED - too strict?' } else { 'works' }) }
            elseif ($isBlock) { $res = 'blocked' }
            elseif ($base.Ok -and $base.Rcode -eq 3) { $res = '(gone everywhere - not a useful test)' }
            else { $res = 'NOT blocked' }
        }
        if ($cat -notlike 'Normal*') {
            if (-not $total.ContainsKey($cat)) { $total[$cat] = 0; $blocked[$cat] = 0 }
            if ($res -notlike '(gone*') { $total[$cat]++ }
            if ($isBlock) { $blocked[$cat]++ }
        }
        Write-NtToolLine $Sync ('{0,-22} {1,-32} {2,-22} {3}' -f $cat, $dom, $show, $res)
    }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync 'SUMMARY'
    foreach ($c in @($total.Keys | Sort-Object)) {
        $v = 'not filtered'
        if ([int]$total[$c] -gt 0 -and [int]$blocked[$c] -ge [int]$total[$c]) { $v = 'filtered' }
        elseif ([int]$blocked[$c] -gt 0) { $v = 'partly filtered' }
        Write-NtToolLine $Sync ('  {0,-16} {1} ({2} of {3} test domains blocked)' -f $c, $v, $blocked[$c], $total[$c])
    }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync 'Want filtering? Point the router''s DNS at a filtering service (e.g. Quad9 9.9.9.9, Cloudflare for Families 1.1.1.2, AdGuard DNS) or run Pi-hole / AdGuard Home.'
    Write-NtToolLine $Sync 'Browsers using "secure DNS" (DNS over HTTPS) can go around the router''s filter.'
}

# ============================================================================ 11. what the internet sees

# Looks up the public IP in Shodan's free InternetDB (what internet-wide scanners have seen open).
function Invoke-NtToolExposure {
    [CmdletBinding()]
    param($Sync, [string]$PublicIP = '', [string[]]$Forwards = @())
    Write-NtToolLine $Sync 'WHAT THE INTERNET SEES'
    if ($PublicIP -eq '') {
        $PublicIP = Get-NtHttpText 'https://api.ipify.org' 6000
        if ($PublicIP -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { Write-NtToolLine $Sync 'Could not find your public IP address.'; return }
    }
    Write-NtToolLine $Sync ('Public IP: {0}' -f $PublicIP)
    Write-NtToolLine $Sync 'Source: Shodan InternetDB (internetdb.shodan.io) - results of Shodan''s regular internet-wide scans, can be days or weeks old.'
    Write-NtToolLine $Sync ''
    $txt = ''
    $code = 0
    try {
        $req = [System.Net.HttpWebRequest]::Create('https://internetdb.shodan.io/' + $PublicIP)
        $req.Timeout = 10000
        $req.UserAgent = 'Mozilla/5.0 NetworkTool'
        $resp = $req.GetResponse()
        try { $txt = (New-Object System.IO.StreamReader($resp.GetResponseStream())).ReadToEnd(); $code = [int]$resp.StatusCode } finally { $resp.Close() }
    } catch [System.Net.WebException] {
        if ($null -ne $_.Exception.Response) { $code = [int]$_.Exception.Response.StatusCode } else { Write-NtToolLine $Sync ('ERROR: ' + $_.Exception.Message); return }
    } catch { Write-NtToolLine $Sync ('ERROR: ' + $_.Exception.Message); return }
    if ($code -eq 404) {
        Write-NtToolLine $Sync 'Nothing known: Shodan has not seen any open port on this address. That is what you want.'
    } elseif ($code -ne 200) {
        Write-NtToolLine $Sync ('InternetDB answered with HTTP {0}. Try again later.' -f $code); return
    } else {
        $o = $txt | ConvertFrom-Json
        $ports = @($o.ports | ForEach-Object { [int]$_ } | Sort-Object)
        if ($ports.Count -eq 0) { Write-NtToolLine $Sync 'No open ports seen.' }
        else {
            Write-NtToolLine $Sync ('OPEN PORTS seen from the internet: {0}' -f ($ports -join ', '))
            $risky = @{ 21 = 'FTP'; 22 = 'SSH'; 23 = 'Telnet (unencrypted!)'; 80 = 'web (HTTP)'; 443 = 'web (HTTPS)'; 445 = 'Windows file sharing - should NEVER be open to the internet'; 1900 = 'UPnP'; 3389 = 'Remote Desktop - a favourite target'; 5900 = 'VNC'; 7547 = 'TR-069 (ISP router management)'; 8080 = 'web admin / proxy'; 8443 = 'web admin'; 32400 = 'Plex'; 554 = 'camera stream (RTSP)'; 37777 = 'Dahua camera / DVR'; 8000 = 'camera / DVR'; 1723 = 'PPTP VPN (outdated)'; 500 = 'IPsec VPN'; 51820 = 'WireGuard'; 1194 = 'OpenVPN' }
            foreach ($p in $ports) {
                $what = ''
                if ($risky.ContainsKey($p)) { $what = [string]$risky[$p] }
                Write-NtToolLine $Sync ('  {0,-6} {1}' -f $p, $what)
            }
        }
        $hn = @($o.hostnames | Where-Object { $_ })
        if ($hn.Count -gt 0) { Write-NtToolLine $Sync ('Host names: {0}' -f ($hn -join ', ')) }
        $tags = @($o.tags | Where-Object { $_ })
        if ($tags.Count -gt 0) { Write-NtToolLine $Sync ('Tags: {0}' -f ($tags -join ', ')) }
        $cpes = @($o.cpes | Where-Object { $_ })
        if ($cpes.Count -gt 0) { Write-NtToolLine $Sync ('Software seen: {0}' -f ($cpes -join ', ')) }
        $vulns = @($o.vulns | Where-Object { $_ })
        if ($vulns.Count -gt 0) {
            Write-NtToolLine $Sync ''
            Write-NtToolLine $Sync ('KNOWN VULNERABILITIES ({0}) for the software seen - update the device behind these ports:' -f $vulns.Count)
            foreach ($v in ($vulns | Select-Object -First 30)) { Write-NtToolLine $Sync ('  {0}   https://nvd.nist.gov/vuln/detail/{0}' -f $v) }
            if ($vulns.Count -gt 30) { Write-NtToolLine $Sync ('  ... and {0} more' -f ($vulns.Count - 30)) }
        } else { Write-NtToolLine $Sync 'No known vulnerabilities listed.' }
    }
    Write-NtToolLine $Sync ''
    if (@($Forwards).Count -gt 0) {
        Write-NtToolLine $Sync 'Port forwards your router reports over UPnP (these are open on purpose or by an app):'
        foreach ($f in $Forwards) { Write-NtToolLine $Sync ('  ' + $f) }
    } else { Write-NtToolLine $Sync 'Your router reports no UPnP port forwards (or UPnP is off).' }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync 'Behind carrier-grade NAT or a shared IP (mobile, some fibre), the result is about the ISP''s address, not only yours.'
}

# ============================================================================ 14. SNMP

$script:SnmpBase = [ordered]@{
    'System'      = '1.3.6.1.2.1.1.1.0'
    'Name'        = '1.3.6.1.2.1.1.5.0'
    'Location'    = '1.3.6.1.2.1.1.6.0'
    'Contact'     = '1.3.6.1.2.1.1.4.0'
    'Uptime'      = '1.3.6.1.2.1.1.3.0'
    'Object ID'   = '1.3.6.1.2.1.1.2.0'
}

function Format-NtTicks {
    param([string]$Ticks)
    try { $ts = [TimeSpan]::FromMilliseconds([double]$Ticks * 10); return ('{0} d {1:00}:{2:00}' -f [int]$ts.TotalDays, $ts.Hours, $ts.Minutes) } catch { return $Ticks }
}

function Get-NtSnmpColumn {
    param([string]$Target, [string]$Community, [string]$Oid, [int]$Max = 64)
    $map = [ordered]@{}
    $rows = $null
    try { $rows = [NtSnmpV1]::Walk($Target, $Community, $Oid, $Max, 1500) } catch { return $map }
    foreach ($r in $rows) { $idx = ([string]$r[0]).Substring($Oid.Length + 1); $map[$idx] = [string]$r[2] }
    $map
}

# Reads what a device tells over SNMP v2c: system info, interfaces with traffic and errors,
# storage (NAS / PCs) and printer supplies (toner / ink).
function Invoke-NtToolSnmp {
    [CmdletBinding()]
    param($Sync, [string]$Target, [string]$Community = 'public')
    Write-NtToolLine $Sync ('SNMP  {0}  (community "{1}", v2c, read-only)' -f $Target, $Community)
    Write-NtToolLine $Sync ''
    $res = $null
    try { $res = [NtSnmpV1]::Request($Target, $Community, [string[]]@($script:SnmpBase.Values), $false, 2500) } catch { Write-NtToolLine $Sync ('ERROR: ' + $_.Exception.Message); return }
    if ($null -eq $res) {
        Write-NtToolLine $Sync 'No answer. Either SNMP is off on this device (common, and fine), the community name is different, or a firewall drops UDP 161.'
        return
    }
    $i = 0
    foreach ($k in $script:SnmpBase.Keys) {
        if ($i -lt $res.Count) {
            $v = [string]$res[$i][2]
            if ($k -eq 'Uptime') { $v = Format-NtTicks $v }
            Write-NtToolLine $Sync ('{0,-10} {1}' -f $k, $v)
        }
        $i++
    }
    if ($Sync.Cancel) { return }
    # interfaces
    $descr = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.2.2.1.2' 48
    if ($descr.Count -gt 0) {
        $oper = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.2.2.1.8' 48
        $speed = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.2.2.1.5' 48
        $inO = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.2.2.1.10' 48
        $outO = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.2.2.1.16' 48
        $inE = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.2.2.1.14' 48
        $outE = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.2.2.1.20' 48
        Write-NtToolLine $Sync ''
        Write-NtToolLine $Sync ('INTERFACES ({0})' -f $descr.Count)
        Write-NtToolLine $Sync ('  {0,-34} {1,-6} {2,10} {3,12} {4,12} {5,10}' -f 'NAME', 'STATE', 'SPEED', 'IN', 'OUT', 'ERRORS')
        foreach ($idx in $descr.Keys) {
            $st = switch ([string]$oper[$idx]) { '1' { 'up' } '2' { 'down' } default { [string]$oper[$idx] } }
            $sp = ''
            try { $bps = [double]$speed[$idx]; if ($bps -ge 1e9) { $sp = ('{0:0.#} Gbps' -f ($bps / 1e9)) } elseif ($bps -gt 0) { $sp = ('{0:0} Mbps' -f ($bps / 1e6)) } } catch { }
            $fmt = { param($v) try { $x = [double]$v; if ($x -ge 1GB) { '{0:0.0} GB' -f ($x / 1GB) } elseif ($x -ge 1MB) { '{0:0.0} MB' -f ($x / 1MB) } else { '{0:0} KB' -f ($x / 1KB) } } catch { '' } }
            $err = ''
            try { $e = [long]$inE[$idx] + [long]$outE[$idx]; if ($e -gt 0) { $err = [string]$e } } catch { }
            $nm = [string]$descr[$idx]; if ($nm.Length -gt 34) { $nm = $nm.Substring(0, 33) + '~' }
            Write-NtToolLine $Sync ('  {0,-34} {1,-6} {2,10} {3,12} {4,12} {5,10}' -f $nm, $st, $sp, (& $fmt $inO[$idx]), (& $fmt $outO[$idx]), $err)
        }
    }
    if ($Sync.Cancel) { return }
    # storage (HOST-RESOURCES-MIB)
    $sDescr = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.25.2.3.1.3' 40
    if ($sDescr.Count -gt 0) {
        $unit = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.25.2.3.1.4' 40
        $size = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.25.2.3.1.5' 40
        $used = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.25.2.3.1.6' 40
        Write-NtToolLine $Sync ''
        Write-NtToolLine $Sync 'STORAGE'
        foreach ($idx in $sDescr.Keys) {
            try {
                $u = [double]$unit[$idx]; $tot = [double]$size[$idx] * $u; $us = [double]$used[$idx] * $u
                if ($tot -le 0) { continue }
                $pct = 100.0 * $us / $tot
                $warn = ''; if ($pct -ge 90) { $warn = '  <- almost full' }
                $nm = [string]$sDescr[$idx]; if ($nm.Length -gt 40) { $nm = $nm.Substring(0, 39) + '~' }
                Write-NtToolLine $Sync ('  {0,-40} {1,8:0.0} GB of {2,8:0.0} GB  {3,3:0} %{4}' -f $nm, ($us / 1GB), ($tot / 1GB), $pct, $warn)
            } catch { }
        }
    }
    if ($Sync.Cancel) { return }
    # printer supplies (Printer-MIB)
    $pDescr = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.43.11.1.1.6' 32
    if ($pDescr.Count -gt 0) {
        $pMax = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.43.11.1.1.8' 32
        $pLvl = Get-NtSnmpColumn $Target $Community '1.3.6.1.2.1.43.11.1.1.9' 32
        Write-NtToolLine $Sync ''
        Write-NtToolLine $Sync 'PRINTER SUPPLIES'
        foreach ($idx in $pDescr.Keys) {
            $lv = [string]$pLvl[$idx]; $mx = [string]$pMax[$idx]
            $txt = $lv
            try {
                $l = [double]$lv; $m = [double]$mx
                if ($l -eq -3) { $txt = 'some left' } elseif ($l -eq -2) { $txt = 'unknown' } elseif ($m -gt 0 -and $l -ge 0) {
                    $pct = 100.0 * $l / $m
                    $txt = ('{0:0} %' -f $pct)
                    if ($pct -le 10) { $txt += '  <- order a new one' }
                }
            } catch { }
            Write-NtToolLine $Sync ('  {0,-44} {1}' -f ([string]$pDescr[$idx]), $txt)
        }
        $st = $null
        try { $st = [NtSnmpV1]::Request($Target, $Community, [string[]]@('1.3.6.1.2.1.25.3.5.1.1.1'), $false, 2000) } catch { }
        if ($null -ne $st -and $st.Count -gt 0 -and [string]$st[0][1] -eq 'Integer') {
            $ps = switch ([string]$st[0][2]) { '1' { 'other' } '3' { 'idle' } '4' { 'printing' } '5' { 'warming up' } default { 'unknown' } }
            Write-NtToolLine $Sync ('  Printer state: {0}' -f $ps)
        }
    }
    Write-NtToolLine $Sync ''
    Write-NtToolLine $Sync 'Tip: if SNMP answers to "public" and you do not use it, turn it off on the device or change the community name.'
}

# Asks every device for its SNMP system description with one community name.
function Invoke-NtToolSnmpScan {
    [CmdletBinding()]
    param($Sync, [string[]]$Hosts = @(), [string]$Community = 'public')
    Write-NtToolLine $Sync ('Looking for SNMP on {0} devices (community "{1}")...' -f @($Hosts).Count, $Community)
    $found = 0
    foreach ($h in $Hosts) {
        if ($Sync.Cancel) { return }
        $p = ([string]$h).Split('|')
        $ip = $p[0]
        $r = $null
        try { $r = [NtSnmpV1]::Request($ip, $Community, [string[]]@('1.3.6.1.2.1.1.1.0', '1.3.6.1.2.1.1.5.0'), $false, 700) } catch { }
        if ($null -ne $r -and $r.Count -ge 1 -and [string]$r[0][1] -ne 'Error') {
            $found++
            $d = ([string]$r[0][2] -replace '\s+', ' ')
            if ($d.Length -gt 90) { $d = $d.Substring(0, 89) + '~' }
            $nm = ''; if ($r.Count -ge 2) { $nm = [string]$r[1][2] }
            Write-NtToolLine $Sync ('  {0,-15} {1,-20} {2}' -f $ip, $nm, $d)
        }
    }
    Write-NtToolLine $Sync ''
    if ($found -eq 0) { Write-NtToolLine $Sync 'No device answered.' } else { Write-NtToolLine $Sync ('{0} device(s) answer SNMP. Pick one above and press "Read device" for details.' -f $found) }
}

# ============================================================================ 6. programs using the network

# Live table (every 2 s) of programs with TCP connections: connections, remote countries and,
# when running as administrator, bytes in / out per second. Runs until Stop.
function Invoke-NtToolApps {
    [CmdletBinding()]
    param($Sync)
    $admin = Test-NtIsAdmin
    $asn = @{}
    $prev = @{}
    $tot = @{}
    $prevT = Get-Date
    $round = 0
    while (-not $Sync.Cancel) {
        $round++
        $rows = $null
        try { $rows = [NtTcpStatsV1]::Snapshot($admin) } catch { $Sync.Table = ('ERROR: ' + $_.Exception.Message); return }
        $now = Get-Date
        $dt = [Math]::Max(0.5, ($now - $prevT).TotalSeconds)
        $prevT = $now
        $names = @{}
        foreach ($p in @(Get-Process -ErrorAction SilentlyContinue)) { $names[[int]$p.Id] = [string]$p.ProcessName }
        $agg = @{}
        $newIps = @()
        $cur = @{}
        foreach ($line in $rows) {
            $f = ([string]$line).Split('|')
            $procId = [int]$f[0]; $rip = $f[3]; $rport = $f[4]
            if ($rip -match '^(127\.|0\.)') { continue }
            $nm = 'pid ' + $procId
            if ($names.ContainsKey($procId)) { $nm = $names[$procId] }
            if ($procId -eq 4) { $nm = 'System' }
            if (-not $agg.ContainsKey($nm)) { $agg[$nm] = @{ Conns = 0; In = 0.0; Out = 0.0; Cc = @{}; Hosts = @{}; Pids = @{} } }
            $a = $agg[$nm]
            $a.Conns++
            $a.Pids[$procId] = $true
            $a.Hosts[$rip] = $true
            $key = '{0}|{1}|{2}|{3}' -f $f[1], $f[2], $rip, $rport
            $bin = [long]$f[6]; $bout = [long]$f[7]
            if ($bin -ge 0) {
                $cur[$key] = @($bin, $bout)
                if ($prev.ContainsKey($key)) {
                    $di = $bin - [long]$prev[$key][0]; $do = $bout - [long]$prev[$key][1]
                    if ($di -gt 0) { $a.In += $di }
                    if ($do -gt 0) { $a.Out += $do }
                }
            }
            if ($rip -notmatch '^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|169\.254\.)' -and -not $asn.ContainsKey($rip)) { $newIps += $rip }
        }
        $prev = $cur
        if ($newIps.Count -gt 0) {
            $look = @($newIps | Select-Object -Unique | Select-Object -First 200)
            foreach ($ip in $look) { $asn[$ip] = $null }
            try {
                $m = Get-NtBulkAsn -IPs $look
                foreach ($k in @($m.Keys)) { $asn[$k] = $m[$k] }
            } catch { }
        }
        foreach ($nm in @($agg.Keys)) {
            if (-not $tot.ContainsKey($nm)) { $tot[$nm] = @(0.0, 0.0) }
            $tot[$nm] = @(([double]$tot[$nm][0] + $agg[$nm].In), ([double]$tot[$nm][1] + $agg[$nm].Out))
            foreach ($ip in @($agg[$nm].Hosts.Keys)) {
                $cc = 'LAN'
                if ($asn.ContainsKey($ip)) { if ($null -ne $asn[$ip] -and [string]$asn[$ip].Cc -ne '') { $cc = [string]$asn[$ip].Cc } else { $cc = '?' } }
                elseif ($ip -notmatch '^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|169\.254\.)') { $cc = '?' }
                $agg[$nm].Cc[$cc] = $true
            }
        }
        $fmt = { param([double]$b) if ($b -ge 1MB) { '{0:0.0} MB' -f ($b / 1MB) } elseif ($b -ge 1KB) { '{0:0} KB' -f ($b / 1KB) } else { '{0:0} B' -f $b } }
        $sb = New-Object System.Text.StringBuilder
        [void]$sb.AppendLine(('PROGRAMS USING THE NETWORK   {0}   (TCP, IPv4; refreshed every 2 s)' -f $now.ToString('HH:mm:ss')))
        if ($admin) { [void]$sb.AppendLine('Bytes are counted from when you pressed Start. UDP traffic (video calls, QUIC / YouTube, games) is not included.') }
        else { [void]$sb.AppendLine('Run the tool as administrator to see bytes per program (Windows only gives those to admins). Connections and countries work without.') }
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine(('{0,-26} {1,5} {2,6} {3,11} {4,11} {5,10} {6,10}  {7}' -f 'PROGRAM', 'CONN', 'HOSTS', 'DOWN/s', 'UP/s', 'DOWN tot', 'UP tot', 'COUNTRIES'))
        $order = @($agg.Keys | Sort-Object @{ Expression = { $agg[$_].In + $agg[$_].Out } ; Descending = $true }, @{ Expression = { $agg[$_].Conns }; Descending = $true })
        foreach ($nm in $order) {
            $a = $agg[$nm]
            $show = $nm; if ($show.Length -gt 26) { $show = $show.Substring(0, 25) + '~' }
            $ccs = (@($a.Cc.Keys | Sort-Object) -join ' ')
            if ($admin) {
                [void]$sb.AppendLine(('{0,-26} {1,5} {2,6} {3,11} {4,11} {5,10} {6,10}  {7}' -f $show, $a.Conns, $a.Hosts.Count, ((& $fmt ($a.In / $dt)) + ''), ((& $fmt ($a.Out / $dt)) + ''), (& $fmt $tot[$nm][0]), (& $fmt $tot[$nm][1]), $ccs))
            } else {
                [void]$sb.AppendLine(('{0,-26} {1,5} {2,6} {3,11} {4,11} {5,10} {6,10}  {7}' -f $show, $a.Conns, $a.Hosts.Count, '-', '-', '-', '-', $ccs))
            }
        }
        if ($order.Count -eq 0) { [void]$sb.AppendLine('(no open TCP connections)') }
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('COUNTRIES: two-letter codes of where the other end is registered (via Team Cymru). "?" = still looking / unknown.')
        $Sync.Table = $sb.ToString()
        for ($w = 0; $w -lt 20 -and -not $Sync.Cancel; $w++) { Start-Sleep -Milliseconds 100 }
    }
}

# ============================================================================ 15. Wi-Fi QR code

# WIFI: payload as phones expect it (special characters escaped).
function Get-NtWifiQrText {
    [CmdletBinding()]
    param([string]$Ssid, [string]$Password, [string]$Security = 'WPA', [bool]$Hidden = $false)
    $esc = { param($s) ([string]$s) -replace '([\\;,:"])', '\$1' }
    if ($Password -eq '') { $Security = 'nopass' }
    $t = 'WIFI:T:{0};S:{1};' -f $Security, (& $esc $Ssid)
    if ($Security -ne 'nopass') { $t += ('P:{0};' -f (& $esc $Password)) }
    if ($Hidden) { $t += 'H:true;' }
    $t + ';'
}

# QR code as a black-on-white bitmap ($null if the text is too long).
function New-NtQrBitmap {
    [CmdletBinding()]
    param([string]$Text, [int]$Pixels = 360)
    $m = [NtQrV1]::Encode($Text)
    if ($null -eq $m) { return $null }
    $n = $m.GetLength(0)
    $quiet = 4
    $cell = [Math]::Max(2, [int][Math]::Floor($Pixels / ($n + 2 * $quiet)))
    $size = ($n + 2 * $quiet) * $cell
    $bmp = New-Object System.Drawing.Bitmap($size, $size)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.Clear([System.Drawing.Color]::White)
        for ($y = 0; $y -lt $n; $y++) {
            for ($x = 0; $x -lt $n; $x++) {
                if ($m[$y, $x]) { $g.FillRectangle([System.Drawing.Brushes]::Black, ($x + $quiet) * $cell, ($y + $quiet) * $cell, $cell, $cell) }
            }
        }
    } finally { $g.Dispose() }
    $bmp
}

# Saved Wi-Fi profiles on this PC (names).
function Get-NtWifiProfiles {
    [CmdletBinding()]
    param()
    $out = @()
    foreach ($line in @((Get-NtCmdText 'netsh wlan show profiles' 15) -split "`r?`n")) {
        if ($line -match '^\s+[^:]+?\s*:\s*(\S.*)$' -and $line -match ':') {
            $v = $Matches[1].Trim()
            if ($v -ne '' -and $line -notmatch '^\s+(<|---)') { $out += $v }
        }
    }
    @($out | Select-Object -Unique)
}

# Password and security of one saved profile: @{ Key; Auth; Error }. key=clear needs admin on
# most Windows versions.
function Get-NtWifiProfileKey {
    [CmdletBinding()]
    param([string]$Name)
    $r = @{ Key = ''; Auth = ''; Error = '' }
    if ($Name -match '"') { $r.Error = 'bad name'; return $r }
    $lines = @((Get-NtCmdText ('netsh wlan show profile name="{0}" key=clear' -f $Name) 15) -split "`r?`n")
    foreach ($line in $lines) {
        if ($line -match '^\s+(Key Content|N.kkelinnhold|Schl.sselinhalt|Contenu de la cl.|Nyckelinneh.ll|N.gleindhold)\s*:\s*(.*)$') { $r.Key = $Matches[2].Trim() }
        if ($line -match '^\s+(Authentication|Godkjenning|Autentisering|Authentifizierung)\s*:\s*(.*)$' -and $r.Auth -eq '') { $r.Auth = $Matches[2].Trim() }
    }
    if ($r.Key -eq '') { $r.Error = 'Windows did not show the password (it usually needs administrator rights) - type it in instead.' }
    $r
}

Export-ModuleMember -Function Start-NtCmd, Wait-NtCmd, Get-NtCmdText, Invoke-NtToolDiag, Test-NtTcpOpen, Invoke-NtToolShares, Resolve-NtDnsA, Invoke-NtToolDnsFilter, Invoke-NtToolExposure, Format-NtTicks, Get-NtSnmpColumn, Invoke-NtToolSnmp, Invoke-NtToolSnmpScan, Invoke-NtToolApps, Get-NtWifiQrText, New-NtQrBitmap, Get-NtWifiProfiles, Get-NtWifiProfileKey
