// NetworkTool.exe - the Network tool as one program. Build it with Build-Exe.ps1, which packs
// Network_tool.ps1, the Modules folder and speed-servers.json into the exe.
//
// At start the packed files are unpacked once to %LOCALAPPDATA%\NetworkTool\app\<version> and the
// script runs inside this process (Windows PowerShell 5.1 engine, no powershell.exe, no console).
// Data, Libs and settings are read from the folder the exe is in, so with the exe next to
// Network_tool.ps1 the exe and the script share the same Data folder. Arguments are passed on,
// e.g.  NetworkTool.exe -StartMinimized   or   NetworkTool.exe -Interval 15
// ASCII only.
using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Windows.Forms;

[assembly: AssemblyTitle("Network tool")]
[assembly: AssemblyProduct("Network tool")]
[assembly: AssemblyDescription("LAN monitor (Network_tool.ps1 packed as a program)")]
[assembly: AssemblyVersion("1.0.0.0")]

static class NetworkToolHost {
    const string Payload = "NetworkTool.payload.zip";

    static void Fail(string dir, string text) {
        try { File.AppendAllText(Path.Combine(dir, "Data\\exe-errors.log"), DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + text + "\r\n\r\n"); } catch { }
        MessageBox.Show(text, "Network tool", MessageBoxButtons.OK, MessageBoxIcon.Error);
    }

    // Unpacks the packed files once per version (folder name = hash of the packed files).
    static string Unpack() {
        Assembly me = Assembly.GetExecutingAssembly();
        byte[] zip;
        using (Stream s = me.GetManifestResourceStream(Payload)) {
            if (s == null) throw new Exception("this exe holds no packed script (build it with Build-Exe.ps1)");
            using (MemoryStream ms = new MemoryStream()) { s.CopyTo(ms); zip = ms.ToArray(); }
        }
        string hash;
        using (SHA256 sha = SHA256.Create()) hash = BitConverter.ToString(sha.ComputeHash(zip)).Replace("-", "").Substring(0, 16).ToLowerInvariant();
        string baseDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "NetworkTool\\app");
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
                if (rel.Contains("..")) continue;
                string dest = Path.Combine(tmp, rel);
                if (rel.EndsWith("\\")) { Directory.CreateDirectory(dest); continue; }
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
        return target;
    }

    // "-Name value" / "-Switch" pairs as given on the command line
    static void AddArgs(PowerShell ps, string[] args) {
        for (int i = 0; i < args.Length; i++) {
            string a = args[i];
            if (a.StartsWith("-") && a.Length > 1) {
                string name = a.Substring(1);
                int colon = name.IndexOf(':');
                if (colon > 0) { ps.AddParameter(name.Substring(0, colon), name.Substring(colon + 1)); continue; }
                if (i + 1 < args.Length && !(args[i + 1].StartsWith("-") && args[i + 1].Length > 1 && !char.IsDigit(args[i + 1][1]))) { ps.AddParameter(name, args[i + 1]); i++; }
                else ps.AddParameter(name);
            } else ps.AddArgument(a);
        }
    }

    [STAThread]
    static int Main(string[] args) {
        string exe = Assembly.GetExecutingAssembly().Location;
        string dir = Path.GetDirectoryName(exe);
        string app;
        try { app = Unpack(); }
        catch (Exception ex) { Fail(dir, "Could not unpack the tool: " + ex.Message); return 1; }

        // the script reads Data / Libs from the exe's folder, and the packed (local) files run
        // whatever the machine's script policy is - for this process only
        Environment.SetEnvironmentVariable("NETTOOL_EXE", exe);
        Environment.SetEnvironmentVariable("NETTOOL_APPCACHE", app);
        Environment.SetEnvironmentVariable("PSExecutionPolicyPreference", "Bypass");
        Directory.SetCurrentDirectory(dir);

        int code = 0;
        try {
            InitialSessionState iss = InitialSessionState.CreateDefault();
            iss.ApartmentState = ApartmentState.STA;
            iss.ThreadOptions = PSThreadOptions.UseCurrentThread;
            using (Runspace rs = RunspaceFactory.CreateRunspace(iss)) {
                rs.ApartmentState = ApartmentState.STA;
                rs.ThreadOptions = PSThreadOptions.UseCurrentThread;
                rs.Open();
                using (PowerShell ps = PowerShell.Create()) {
                    ps.Runspace = rs;
                    ps.AddCommand(Path.Combine(app, "Network_tool.ps1"));
                    ps.AddParameter("Detached");
                    AddArgs(ps, args);
                    ps.Invoke();
                }
            }
        } catch (Exception ex) {
            string msg = ex.Message;
            RuntimeException re = ex as RuntimeException;
            if (re != null && re.ErrorRecord != null && re.ErrorRecord.InvocationInfo != null) msg += "\r\n\r\n" + re.ErrorRecord.InvocationInfo.PositionMessage;
            Fail(dir, "The Network tool stopped with an error:\r\n\r\n" + msg);
            code = 1;
        }
        // worker threads of the tool must not keep the process alive after the window closed
        Environment.Exit(code);
        return code;
    }
}
