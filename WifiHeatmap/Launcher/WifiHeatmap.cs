// WifiHeatmap.exe. Build it with Build-Exe.ps1, which packs the script and the src folder inside.
//
//   WifiHeatmap.exe            the script next to the exe if it is there, else the packed copy
//   WifiHeatmap.exe -Packed    always the packed copy
//   WifiHeatmap.exe -Script    always the script next to the exe (WifiHeatmap.ps1)
//   Other arguments go to the script, for example  WifiHeatmap.exe -Demo
//
// Either way the script runs inside this process, on the Windows PowerShell engine of this PC, and
// reads and writes the Data folder next to the exe. The packed copy is unpacked once per build to
// %LOCALAPPDATA%\WifiHeatmap\app\<version>. C# 5, ASCII only.
using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using System.Security.Cryptography;
using System.Threading;
using System.Windows.Forms;

[assembly: AssemblyTitle("WiFi Heatmap")]
[assembly: AssemblyProduct("WiFi Heatmap")]
[assembly: AssemblyVersion("1.0.0.0")]

static class WifiHeatmapHost {
    const string Payload = "WifiHeatmap.payload.zip";
    const string ScriptName = "WifiHeatmap.ps1";

    static void Fail(string text) { MessageBox.Show(text, "WiFi Heatmap", MessageBoxButtons.OK, MessageBoxIcon.Error); }

    static string Unpack() {
        byte[] zip;
        using (Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream(Payload)) {
            if (s == null) throw new Exception("This exe has no packed script. Build it with Build-Exe.ps1.");
            using (MemoryStream ms = new MemoryStream()) { s.CopyTo(ms); zip = ms.ToArray(); }
        }
        string hash;
        using (SHA256 sha = SHA256.Create()) hash = BitConverter.ToString(sha.ComputeHash(zip)).Replace("-", "").Substring(0, 16).ToLowerInvariant();
        string baseDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "WifiHeatmap\\app");
        string target = Path.Combine(baseDir, hash);
        if (File.Exists(Path.Combine(target, ".complete"))) return target;
        Directory.CreateDirectory(baseDir);
        string tmp = target + ".tmp" + System.Diagnostics.Process.GetCurrentProcess().Id;
        if (Directory.Exists(tmp)) Directory.Delete(tmp, true);
        Directory.CreateDirectory(tmp);
        using (MemoryStream ms = new MemoryStream(zip))
        using (ZipArchive za = new ZipArchive(ms, ZipArchiveMode.Read)) {
            foreach (ZipArchiveEntry e in za.Entries) {
                string rel = e.FullName.Replace('/', '\\');
                if (rel.Contains("..") || rel.EndsWith("\\")) continue;
                string dest = Path.Combine(tmp, rel);
                Directory.CreateDirectory(Path.GetDirectoryName(dest));
                using (Stream i = e.Open()) using (FileStream o = File.Create(dest)) i.CopyTo(o);
            }
        }
        File.WriteAllText(Path.Combine(tmp, ".complete"), hash);
        try {
            if (Directory.Exists(target)) Directory.Delete(target, true);
            Directory.Move(tmp, target);
        } catch {
            // another copy unpacked the same version at the same moment
            if (!File.Exists(Path.Combine(target, ".complete"))) throw;
            try { Directory.Delete(tmp, true); } catch { }
        }
        // older versions are not needed any more
        foreach (string d in Directory.GetDirectories(baseDir)) if (!string.Equals(d, target, StringComparison.OrdinalIgnoreCase)) { try { Directory.Delete(d, true); } catch { } }
        return target;
    }

    [STAThread]
    static int Main(string[] args) {
        string exe = System.Diagnostics.Process.GetCurrentProcess().MainModule.FileName;
        string dir = Path.GetDirectoryName(exe);
        bool packed = false, script = false; List<string> rest = new List<string>();
        foreach (string a in args) {
            if (string.Equals(a, "-Packed", StringComparison.OrdinalIgnoreCase)) packed = true;
            else if (string.Equals(a, "-Script", StringComparison.OrdinalIgnoreCase)) script = true;
            else rest.Add(a);
        }
        string app = dir;
        bool loose = File.Exists(Path.Combine(dir, ScriptName)) && Directory.Exists(Path.Combine(dir, "src"));
        if (script && !loose) { Fail(ScriptName + " and its src folder are not next to this exe:\r\n" + dir); return 1; }
        if (packed || !loose) {
            try { app = Unpack(); } catch (Exception ex) { Fail("Could not unpack the tool: " + ex.Message); return 1; }
        }
        // Data stays next to the exe. The script policy is set for this process only.
        Environment.SetEnvironmentVariable("WIFIHEATMAP_EXE", exe);
        Environment.SetEnvironmentVariable("PSExecutionPolicyPreference", "Bypass");
        int code = 0;
        try {
            InitialSessionState iss = InitialSessionState.CreateDefault();
            using (Runspace rs = RunspaceFactory.CreateRunspace(iss)) {
                rs.ApartmentState = ApartmentState.STA;
                rs.ThreadOptions = PSThreadOptions.UseCurrentThread;
                rs.Open();
                Runspace.DefaultRunspace = rs;              // event handlers of the window run here
                using (PowerShell ps = PowerShell.Create()) {
                    ps.Runspace = rs;
                    ps.AddCommand(Path.Combine(app, ScriptName)).AddParameter("Detached");
                    foreach (string a in rest) if (a.StartsWith("-") && a.Length > 1) ps.AddParameter(a.Substring(1));
                    ps.Invoke();
                }
            }
        } catch (Exception ex) {
            string msg = ex.Message; RuntimeException re = ex as RuntimeException;
            if (re != null && re.ErrorRecord != null && re.ErrorRecord.InvocationInfo != null) msg += "\r\n\r\n" + re.ErrorRecord.InvocationInfo.PositionMessage;
            Fail("WiFi Heatmap stopped with an error:\r\n\r\n" + msg); code = 1;
        }
        Environment.Exit(code);
        return code;
    }
}
