// Reads Wi-Fi signals through wlanapi.dll (part of Windows). C# 5, ASCII only.
// A background thread asks Windows for fresh scans and puts the results in a queue that the
// PowerShell window empties. Nothing here connects to, or sends anything to, a network.
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace WifiMap {

public class ApReading {
    public string Bssid = "";
    public string Ssid = "";
    public int Rssi;            // dBm
    public int FreqMHz;
    public int Channel;
    public string Band = "";    // "2.4", "5", "6"
    public string Security = "";
    public int WidthMHz = 20;
}

public class LinkInfo {
    public bool Connected;
    public string Ssid = "";
    public string Bssid = "";
    public int Rssi;
    public int TxMbps;
    public int RxMbps;
}

public class ScanResult {
    public DateTime Start;      // UTC
    public DateTime End;        // UTC
    public bool Full;           // true: list of all access points. false: only the connected one
    public List<ApReading> Readings = new List<ApReading>();
    public DateTime Middle { get { return Start + TimeSpan.FromTicks((End - Start).Ticks / 2); } }
}

public class AdapterInfo { public Guid Id; public string Name = ""; }

public class WlanScanner : IDisposable {
    delegate void NotifyCallback(IntPtr data, IntPtr ctx);
    [DllImport("wlanapi.dll")] static extern int WlanOpenHandle(uint ver, IntPtr res, out uint neg, out IntPtr h);
    [DllImport("wlanapi.dll")] static extern int WlanCloseHandle(IntPtr h, IntPtr res);
    [DllImport("wlanapi.dll")] static extern int WlanEnumInterfaces(IntPtr h, IntPtr res, out IntPtr list);
    [DllImport("wlanapi.dll")] static extern int WlanScan(IntPtr h, ref Guid g, IntPtr ssid, IntPtr ie, IntPtr res);
    [DllImport("wlanapi.dll")] static extern int WlanGetNetworkBssList(IntPtr h, ref Guid g, IntPtr ssid, int bssType, bool sec, IntPtr res, out IntPtr list);
    [DllImport("wlanapi.dll")] static extern int WlanQueryInterface(IntPtr h, ref Guid g, int op, IntPtr res, out int size, out IntPtr data, IntPtr type);
    [DllImport("wlanapi.dll")] static extern int WlanRegisterNotification(IntPtr h, uint src, bool ignoreDup, NotifyCallback cb, IntPtr ctx, IntPtr res, out uint prev);
    [DllImport("wlanapi.dll")] static extern void WlanFreeMemory(IntPtr p);

    IntPtr handle = IntPtr.Zero;
    Guid iface;
    bool haveIface;
    NotifyCallback callback;                       // kept so it is not garbage collected
    readonly AutoResetEvent scanDone = new AutoResetEvent(false);
    readonly ManualResetEvent stop = new ManualResetEvent(false);
    readonly object gate = new object();
    Thread scanThread, linkThread;
    public readonly ConcurrentQueue<ScanResult> Results = new ConcurrentQueue<ScanResult>();
    public volatile LinkInfo Link = new LinkInfo();
    public volatile string Error = "";             // "", "none", "denied", "off", or free text
    public volatile ScanResult LastScan;
    public volatile bool Running;
    public volatile int PauseMs = 300;             // rest between two scans
    public string AdapterName = "";
    public Guid WantedAdapter = Guid.Empty;

    static string Explain(int rc) {
        if (rc == 5) return "denied";
        if (rc == 1062) return "service";
        if (rc == unchecked((int)0x80342002)) return "off";
        return "Windows error " + rc;
    }

    public static int FreqToChannel(int f) {
        if (f == 2484) return 14;
        if (f >= 2412 && f <= 2472) return (f - 2407) / 5;
        if (f == 5935) return 2;
        if (f >= 5950 && f <= 7125) return (f - 5950) / 5;
        if (f >= 5000 && f < 5950) return (f - 5000) / 5;
        return 0;
    }
    public static string FreqToBand(int f) {
        if (f >= 2400 && f < 2500) return "2.4";
        if (f >= 5925 && f <= 7125) return "6";
        if (f >= 4900 && f < 5925) return "5";
        return "?";
    }

    static string Mac(IntPtr p) {
        byte[] b = new byte[6]; Marshal.Copy(p, b, 0, 6);
        return BitConverter.ToString(b).Replace('-', ':');
    }
    static string ReadSsid(IntPtr p) {
        int n = Marshal.ReadInt32(p);
        if (n <= 0 || n > 32) return "";
        byte[] b = new byte[n]; Marshal.Copy(IntPtr.Add(p, 4), b, 0, n);
        return Encoding.UTF8.GetString(b).TrimEnd('\0');
    }

    // Security and channel width from the information elements the access point broadcasts.
    public static void ParseIes(byte[] ie, bool privacy, ApReading r) {
        bool rsn = false, wpa = false; string akm = "";
        for (int i = 0; i + 2 <= ie.Length; ) {
            int id = ie[i], len = ie[i + 1], d = i + 2;
            if (d + len > ie.Length) break;
            if (id == 48 && len >= 8) {
                rsn = true;
                int p = d + 6;                                  // version(2) + group cipher(4)
                int n = ie[p] | (ie[p + 1] << 8); p += 2 + n * 4;
                if (p + 2 <= d + len) {
                    int m = ie[p] | (ie[p + 1] << 8); p += 2;
                    bool psk = false, sae = false, ent = false, owe = false;
                    for (int k = 0; k < m && p + 4 <= d + len; k++, p += 4) {
                        int t = ie[p + 3];
                        if (t == 2 || t == 4 || t == 6) psk = true;
                        else if (t == 8 || t == 9 || t == 24 || t == 25) sae = true;
                        else if (t == 18) owe = true;
                        else if (t == 1 || t == 3 || t == 5 || t == 11 || t == 12 || t == 13) ent = true;
                    }
                    akm = ent ? "Enterprise" : (sae && psk ? "WPA2/WPA3" : (sae ? "WPA3" : (owe ? "OWE" : "WPA2")));
                }
            } else if (id == 221 && len >= 4 && ie[d] == 0 && ie[d + 1] == 0x50 && ie[d + 2] == 0xF2 && ie[d + 3] == 1) wpa = true;
            else if (id == 61 && len >= 2 && (ie[d + 1] & 3) != 0) { if (r.WidthMHz < 40) r.WidthMHz = 40; }
            else if (id == 192 && len >= 3 && ie[d] >= 1) {
                int diff = Math.Abs(ie[d + 2] - ie[d + 1]);
                r.WidthMHz = (ie[d] == 2 || (ie[d + 2] != 0 && diff == 8)) ? 160 : 80;
            }
            i = d + len;
        }
        r.Security = rsn ? (akm == "" ? "WPA2" : akm) : (wpa ? "WPA" : (privacy ? "WEP" : "Open"));
    }

    int Open() {
        if (handle != IntPtr.Zero) return 0;
        uint neg; int rc = WlanOpenHandle(2, IntPtr.Zero, out neg, out handle);
        if (rc != 0) { handle = IntPtr.Zero; return rc; }
        callback = OnNotify; uint prev;
        WlanRegisterNotification(handle, 8, false, callback, IntPtr.Zero, IntPtr.Zero, out prev);   // 8 = ACM
        return 0;
    }
    void OnNotify(IntPtr data, IntPtr ctx) {
        try {
            int code = Marshal.ReadInt32(data, 4);          // 7 scan complete, 8 scan failed
            if (code == 7 || code == 8) scanDone.Set();
        } catch { }
    }

    public List<AdapterInfo> GetAdapters() {
        List<AdapterInfo> res = new List<AdapterInfo>();
        lock (gate) {
            try {
                if (Open() != 0) return res;
                IntPtr l; if (WlanEnumInterfaces(handle, IntPtr.Zero, out l) != 0) return res;
                try {
                    int n = Marshal.ReadInt32(l);
                    for (int i = 0; i < n; i++) {
                        IntPtr e = IntPtr.Add(l, 8 + i * 532);
                        AdapterInfo a = new AdapterInfo();
                        a.Id = (Guid)Marshal.PtrToStructure(e, typeof(Guid));
                        a.Name = Marshal.PtrToStringUni(IntPtr.Add(e, 16));
                        res.Add(a);
                    }
                } finally { WlanFreeMemory(l); }
            } catch { }
        }
        return res;
    }

    bool PickInterface() {
        int rc;
        lock (gate) rc = Open();
        if (rc != 0) { Error = Explain(rc); return false; }
        List<AdapterInfo> all = GetAdapters();
        if (all.Count == 0) { haveIface = false; Error = "none"; return false; }
        AdapterInfo use = all[0];
        foreach (AdapterInfo a in all) if (a.Id == WantedAdapter) use = a;
        iface = use.Id; AdapterName = use.Name; haveIface = true;
        return true;
    }

    // One full scan: ask for it, wait until Windows says it is done (4-5 s at most), read the list.
    ScanResult ScanOnce() {
        ScanResult s = new ScanResult();
        scanDone.Reset();
        s.Start = DateTime.UtcNow;
        Guid g = iface;
        int rc = WlanScan(handle, ref g, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
        if (rc != 0) { Error = Explain(rc); return null; }
        WaitHandle.WaitAny(new WaitHandle[] { scanDone, stop }, 5000);
        IntPtr l; rc = WlanGetNetworkBssList(handle, ref g, IntPtr.Zero, 3, false, IntPtr.Zero, out l);
        if (rc != 0) { Error = Explain(rc); return null; }
        s.End = DateTime.UtcNow; s.Full = true;
        try {
            int n = Marshal.ReadInt32(l, 4);
            // Windows keeps access points in the list for a while after they are out of reach. Leave
            // out those heard much earlier than the newest one. Comparing them with each other, not
            // with the PC clock, works whatever kind of clock the driver uses.
            long newest = 0;
            for (int i = 0; i < n; i++) newest = Math.Max(newest, Marshal.ReadInt64(IntPtr.Add(l, 8 + i * 360), 80));
            for (int i = 0; i < n; i++) {
                IntPtr e = IntPtr.Add(l, 8 + i * 360);
                if (newest - Marshal.ReadInt64(e, 80) > TimeSpan.TicksPerSecond * 12) continue;
                ApReading r = new ApReading();
                r.Ssid = ReadSsid(e);
                r.Bssid = Mac(IntPtr.Add(e, 40));
                r.Rssi = Marshal.ReadInt32(e, 56);
                if (r.Rssi >= 0 || r.Rssi < -120) continue;
                r.FreqMHz = Marshal.ReadInt32(e, 92) / 1000;
                r.Channel = FreqToChannel(r.FreqMHz);
                r.Band = FreqToBand(r.FreqMHz);
                int off = Marshal.ReadInt32(e, 352), size = Marshal.ReadInt32(e, 356);
                bool priv = (Marshal.ReadInt16(e, 88) & 0x10) != 0;
                byte[] ie = new byte[0];
                if (size > 0 && size < 8192) { ie = new byte[size]; Marshal.Copy(IntPtr.Add(e, off), ie, 0, size); }
                try { ParseIes(ie, priv, r); } catch { }
                s.Readings.Add(r);
            }
        } finally { WlanFreeMemory(l); }
        Error = "";
        return s;
    }

    LinkInfo ReadLink() {
        LinkInfo k = new LinkInfo();
        IntPtr p; int size; Guid g = iface;
        if (WlanQueryInterface(handle, ref g, 7, IntPtr.Zero, out size, out p, IntPtr.Zero) != 0) return k;
        try {
            k.Connected = Marshal.ReadInt32(p) == 1;
            k.Ssid = ReadSsid(IntPtr.Add(p, 520));
            k.Bssid = Mac(IntPtr.Add(p, 560));
            k.Rssi = Marshal.ReadInt32(p, 576) / 2 - 100;       // quality %, replaced below if possible
            k.RxMbps = Marshal.ReadInt32(p, 580) / 1000;
            k.TxMbps = Marshal.ReadInt32(p, 584) / 1000;
        } finally { WlanFreeMemory(p); }
        if (WlanQueryInterface(handle, ref g, 0x10000102, IntPtr.Zero, out size, out p, IntPtr.Zero) == 0) {
            try { int v = Marshal.ReadInt32(p); if (v < 0 && v > -120) k.Rssi = v; } finally { WlanFreeMemory(p); }
        }
        return k;
    }

    void ScanLoop() {
        while (!stop.WaitOne(0)) {
            try {
                if (!haveIface && !PickInterface()) { stop.WaitOne(3000); continue; }
                ScanResult s = ScanOnce();
                if (s == null) { haveIface = false; stop.WaitOne(2000); continue; }
                LastScan = s; Results.Enqueue(s);
            } catch (DllNotFoundException) { Error = "none"; stop.WaitOne(3000); }   // Windows without Wi-Fi support
            catch (Exception ex) { Error = ex.Message; stop.WaitOne(3000); }
            stop.WaitOne(PauseMs);
        }
    }
    void LinkLoop() {
        while (!stop.WaitOne(500)) {
            try {
                if (!haveIface) { Link = new LinkInfo(); continue; }
                DateTime t = DateTime.UtcNow;
                LinkInfo k = ReadLink(); Link = k;
                if (k.Connected) {
                    ScanResult s = new ScanResult(); s.Start = t; s.End = DateTime.UtcNow;
                    ApReading r = new ApReading(); r.Ssid = k.Ssid; r.Bssid = k.Bssid; r.Rssi = k.Rssi;
                    ScanResult last = LastScan;             // band and width come from the full scan
                    if (last != null) foreach (ApReading q in last.Readings) if (q.Bssid == k.Bssid) { r.FreqMHz = q.FreqMHz; r.Channel = q.Channel; r.Band = q.Band; r.WidthMHz = q.WidthMHz; }
                    s.Readings.Add(r); Results.Enqueue(s);
                }
            } catch { }
        }
    }

    public void Start() {
        if (Running) return;
        Running = true; stop.Reset();
        scanThread = new Thread(ScanLoop); scanThread.IsBackground = true; scanThread.Start();
        linkThread = new Thread(LinkLoop); linkThread.IsBackground = true; linkThread.Start();
    }
    public void Stop() {
        if (!Running) return;
        stop.Set();
        if (scanThread != null) scanThread.Join(6000);
        if (linkThread != null) linkThread.Join(2000);
        Running = false; haveIface = false; Error = "";
    }
    public void Dispose() {
        Stop();
        lock (gate) { if (handle != IntPtr.Zero) { WlanCloseHandle(handle, IntPtr.Zero); handle = IntPtr.Zero; } }
    }
}
}
