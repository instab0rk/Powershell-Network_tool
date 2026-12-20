# NetTool.AppIcon
# The tool's own icon (drawn in the theme colours), its taskbar identity and the window properties
# that make "Pin to taskbar" pin NETWORK_TOOL.exe with this icon. Also used by Build-Exe.ps1.
# ASCII only.

Add-Type -AssemblyName System.Drawing
Import-Module (Join-Path $PSScriptRoot 'NetTool.Core.psm1') -DisableNameChecking

if (-not ('NtIconV1' -as [type])) {
    Add-NtType -References @('System.Drawing') -Source @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
// The tool's icon, drawn in the theme colours: a dark rounded tile with a glowing border and a
// small network (router in the middle, three devices around it). Written as a multi-size .ico.
public static class NtIconV1 {
    static GraphicsPath Round(RectangleF r, float rad) {
        GraphicsPath p = new GraphicsPath();
        float d = rad * 2;
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }

    public static Bitmap Draw(int s, Color back, Color line, Color text, Color hi) {
        Bitmap b = new Bitmap(s, s, PixelFormat.Format32bppArgb);
        using (Graphics g = Graphics.FromImage(b)) {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.Clear(Color.Transparent);
            float k = s / 32f;
            float bw = Math.Max(1f, 1.6f * k);
            RectangleF tile = new RectangleF(bw / 2, bw / 2, s - bw, s - bw);
            using (GraphicsPath p = Round(tile, Math.Max(2f, 6f * k))) {
                using (SolidBrush br = new SolidBrush(back)) g.FillPath(br, p);
                using (Pen pn = new Pen(text, bw)) g.DrawPath(pn, p);
            }
            if (s >= 24) {
                // faint scanlines on the bigger sizes
                using (Pen sl = new Pen(Color.FromArgb(40, 0, 0, 0), 1)) for (int y = (int)(3 * k); y < s - 2 * k; y += Math.Max(2, (int)(3 * k))) g.DrawLine(sl, 2 * k, y, s - 2 * k, y);
            }
            PointF c = new PointF(16 * k, 17.5f * k);
            PointF[] n = { new PointF(16 * k, 7.5f * k), new PointF(7.5f * k, 24.5f * k), new PointF(24.5f * k, 24.5f * k) };
            using (Pen ln = new Pen(text, s <= 16 ? 1f : Math.Max(1f, 1.8f * k))) foreach (PointF q in n) g.DrawLine(ln, c, q);
            float rc = 4.2f * k, rn = 3.1f * k;
            if (s <= 16) { rc = 2.4f; rn = 1.9f; }
            else using (SolidBrush glow = new SolidBrush(Color.FromArgb(70, text))) g.FillEllipse(glow, c.X - rc * 1.6f, c.Y - rc * 1.6f, rc * 3.2f, rc * 3.2f);
            using (SolidBrush nb = new SolidBrush(text)) {
                g.FillEllipse(nb, c.X - rc, c.Y - rc, rc * 2, rc * 2);
                foreach (PointF q in n) g.FillEllipse(nb, q.X - rn, q.Y - rn, rn * 2, rn * 2);
            }
            using (SolidBrush hb = new SolidBrush(hi)) g.FillEllipse(hb, c.X - rc * 0.45f, c.Y - rc * 0.45f, rc * 0.9f, rc * 0.9f);
        }
        return b;
    }

    // ICO with PNG-compressed images (16, 20, 24, 32, 40, 48, 64, 256 px).
    public static byte[] BuildIco(Color back, Color line, Color text, Color hi) {
        int[] sizes = { 16, 20, 24, 32, 40, 48, 64, 256 };
        byte[][] pngs = new byte[sizes.Length][];
        for (int i = 0; i < sizes.Length; i++) {
            using (Bitmap bm = Draw(sizes[i], back, line, text, hi))
            using (MemoryStream ms = new MemoryStream()) { bm.Save(ms, ImageFormat.Png); pngs[i] = ms.ToArray(); }
        }
        using (MemoryStream o = new MemoryStream())
        using (BinaryWriter w = new BinaryWriter(o)) {
            w.Write((short)0); w.Write((short)1); w.Write((short)sizes.Length);
            int off = 6 + 16 * sizes.Length;
            for (int i = 0; i < sizes.Length; i++) {
                w.Write((byte)(sizes[i] >= 256 ? 0 : sizes[i])); w.Write((byte)(sizes[i] >= 256 ? 0 : sizes[i]));
                w.Write((byte)0); w.Write((byte)0); w.Write((short)1); w.Write((short)32);
                w.Write(pngs[i].Length); w.Write(off);
                off += pngs[i].Length;
            }
            foreach (byte[] p in pngs) w.Write(p);
            w.Flush();
            return o.ToArray();
        }
    }
}
'@
}

if (-not ('NtWinPropsV1' -as [type])) {
    Add-NtType -Source @'
using System;
using System.Runtime.InteropServices;
// Taskbar identity of the process and of one window. The window's relaunch properties tell
// Windows what to start when the taskbar button is pinned (the launcher exe and its icon), so the
// pin and the running window share one button.
public static class NtWinPropsV1 {
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string id);
    [DllImport("shell32.dll")] static extern int SHGetPropertyStoreForWindow(IntPtr hwnd, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] out IPropertyStore store);

    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPropertyStore {
        int GetCount(out uint count);
        int GetAt(uint i, out PropertyKey key);
        int GetValue(ref PropertyKey key, out PropVariant value);
        int SetValue(ref PropertyKey key, ref PropVariant value);
        int Commit();
    }
    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    struct PropertyKey { public Guid fmtid; public uint pid; public PropertyKey(Guid g, uint p) { fmtid = g; pid = p; } }
    [StructLayout(LayoutKind.Explicit)]
    struct PropVariant {
        [FieldOffset(0)] public ushort vt;
        [FieldOffset(8)] public IntPtr p;
        [FieldOffset(16)] public IntPtr pad;
    }
    static readonly Guid AppUserModel = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3");

    static void Set(IPropertyStore st, uint pid, string value) {
        PropertyKey k = new PropertyKey(AppUserModel, pid);
        PropVariant v = new PropVariant();
        if (value == null) { v.vt = 0; }
        else { v.vt = 31; v.p = Marshal.StringToCoTaskMemUni(value); }
        try { st.SetValue(ref k, ref v); }
        finally { if (v.p != IntPtr.Zero) Marshal.FreeCoTaskMem(v.p); }
    }

    // pid 2 RelaunchCommand, 3 RelaunchIconResource, 4 RelaunchDisplayNameResource, 5 ID
    public static string SetWindow(IntPtr hwnd, string id, string command, string iconResource, string displayName) {
        try {
            Guid iid = new Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99");
            IPropertyStore st;
            int hr = SHGetPropertyStoreForWindow(hwnd, ref iid, out st);
            if (hr != 0 || st == null) return "SHGetPropertyStoreForWindow failed: 0x" + hr.ToString("X8");
            try {
                if (!string.IsNullOrEmpty(command)) {
                    Set(st, 2, command);
                    Set(st, 3, iconResource);
                    Set(st, 4, displayName);
                }
                Set(st, 5, id);
                st.Commit();
            } finally { Marshal.ReleaseComObject(st); }
            return "";
        } catch (Exception ex) { return ex.Message; }
    }
}
'@
}

if (-not ('NtShortcutV1' -as [type])) {
    Add-NtType -Source @'
using System;
using System.Runtime.InteropServices;
using System.Text;
// A .lnk shortcut that also carries the taskbar identity (AppUserModel.ID), so a Start menu
// entry, its pin and the running window are one and the same app for Windows.
public static class NtShortcutV1 {
    [ComImport, Guid("00021401-0000-0000-C000-000000000046")] class CShellLink { }
    [ComImport, Guid("000214F9-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IShellLinkW {
        void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder f, int cch, IntPtr fd, uint flags);
        void GetIDList(out IntPtr pidl);
        void SetIDList(IntPtr pidl);
        void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder s, int cch);
        void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string s);
        void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder s, int cch);
        void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string s);
        void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder s, int cch);
        void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string s);
        void GetHotkey(out short k);
        void SetHotkey(short k);
        void GetShowCmd(out int c);
        void SetShowCmd(int c);
        void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder s, int cch, out int i);
        void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string s, int i);
        void SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string s, uint r);
        void Resolve(IntPtr hwnd, uint flags);
        void SetPath([MarshalAs(UnmanagedType.LPWStr)] string s);
    }
    [ComImport, Guid("0000010b-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPersistFile {
        void GetClassID(out Guid c);
        [PreserveSig] int IsDirty();
        void Load([MarshalAs(UnmanagedType.LPWStr)] string f, uint mode);
        void Save([MarshalAs(UnmanagedType.LPWStr)] string f, bool remember);
        void SaveCompleted([MarshalAs(UnmanagedType.LPWStr)] string f);
        void GetCurFile([MarshalAs(UnmanagedType.LPWStr)] out string f);
    }
    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPropertyStore {
        int GetCount(out uint count);
        int GetAt(uint i, out PropertyKey key);
        int GetValue(ref PropertyKey key, out PropVariant value);
        int SetValue(ref PropertyKey key, ref PropVariant value);
        int Commit();
    }
    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    struct PropertyKey { public Guid fmtid; public uint pid; }
    [StructLayout(LayoutKind.Explicit)]
    struct PropVariant {
        [FieldOffset(0)] public ushort vt;
        [FieldOffset(8)] public IntPtr p;
        [FieldOffset(16)] public IntPtr pad;
    }

    public static void Create(string lnk, string target, string args, string workDir, string icon, string appId, string description) {
        IShellLinkW sl = (IShellLinkW)new CShellLink();
        try {
            sl.SetPath(target);
            sl.SetArguments(args ?? "");
            sl.SetWorkingDirectory(workDir ?? "");
            sl.SetDescription(description ?? "");
            if (!string.IsNullOrEmpty(icon)) sl.SetIconLocation(icon, 0);
            if (!string.IsNullOrEmpty(appId)) {
                IPropertyStore ps = (IPropertyStore)sl;
                PropertyKey k = new PropertyKey();
                k.fmtid = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"); k.pid = 5;
                PropVariant v = new PropVariant();
                v.vt = 31; v.p = Marshal.StringToCoTaskMemUni(appId);
                try { ps.SetValue(ref k, ref v); ps.Commit(); }
                finally { Marshal.FreeCoTaskMem(v.p); }
            }
            ((IPersistFile)sl).Save(lnk, true);
        } finally { Marshal.ReleaseComObject(sl); }
    }
}
'@
}

$script:AppId = 'NetworkTool.LanTerminal'

function Get-NtAppId { $script:AppId }

# Writes the multi-size icon in the given colours (System.Drawing.Color) to $Path.
function New-NtAppIconFile {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Back, [Parameter(Mandatory)]$Line, [Parameter(Mandatory)]$Text, [Parameter(Mandatory)]$Hi)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
    [System.IO.File]::WriteAllBytes($Path, [NtIconV1]::BuildIco($Back, $Line, $Text, $Hi))
    $Path
}

function Set-NtProcessAppId {
    try { [void][NtWinPropsV1]::SetCurrentProcessExplicitAppUserModelID($script:AppId) } catch { }
}

# Taskbar identity and pin target of the main window. Run as NETWORK_TOOL.exe, or with the exe next
# to the script, a pinned button starts the exe (its icon); otherwise the script through PowerShell.
function Set-NtWindowTaskbarInfo {
    [CmdletBinding()]
    param([Parameter(Mandatory)][IntPtr]$Handle, [Parameter(Mandatory)][string]$Root, [string]$IconPath = '', [string]$ScriptPath = '', [string]$ExePath = '')
    $exe = $ExePath
    if ($exe -eq '') { $exe = Join-Path $Root 'NETWORK_TOOL.exe' }
    $cmd = ''; $ico = ''
    if (Test-Path -LiteralPath $exe) {
        $cmd = ('"{0}"' -f $exe)
        $ico = ('{0},0' -f $exe)
    } else {
        if ($ScriptPath -eq '') { $ScriptPath = Join-Path $Root 'Network_tool.ps1' }
        $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $cmd = ('"{0}" -STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{1}"' -f $ps, $ScriptPath)
        if ($IconPath -ne '') { $ico = ('{0},0' -f $IconPath) }
    }
    [NtWinPropsV1]::SetWindow($Handle, $script:AppId, $cmd, $ico, 'Network tool')
}

# Shortcut with the tool's taskbar identity (Start menu entry, startup shortcut).
function New-NtAppShortcut {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Target, [string]$Arguments = '', [string]$WorkDir = '', [string]$Icon = '', [string]$Description = 'Network tool')
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
    [NtShortcutV1]::Create($Path, $Target, $Arguments, $WorkDir, $Icon, $script:AppId, $Description)
    $Path
}

Export-ModuleMember -Function New-NtAppShortcut, Get-NtAppId, New-NtAppIconFile, Set-NtProcessAppId, Set-NtWindowTaskbarInfo
