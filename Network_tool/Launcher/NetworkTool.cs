// NETWORK_TOOL.exe - the Network tool as one program. Build it with Build-Exe.ps1, which packs
// Network_tool.ps1, the Modules folder and speed-servers.json into the exe.
//
// At start the packed files are unpacked once to %LOCALAPPDATA%\NetworkTool\app\<version> and the
// script runs inside this process (Windows PowerShell 5.1 engine, no powershell.exe, no console).
// Data, Libs and settings are read from the folder the exe is in, so with the exe next to
// Network_tool.ps1 the exe and the script share the same Data folder. Arguments are passed on,
// e.g.  NETWORK_TOOL.exe -StartMinimized   or   NETWORK_TOOL.exe -Interval 15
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
using System.Drawing;
using System.Security.AccessControl;
using System.Security.Principal;

[assembly: AssemblyTitle("Network tool")]
[assembly: AssemblyProduct("Network tool")]
[assembly: AssemblyDescription("LAN monitor (Network_tool.ps1 packed as a program)")]
[assembly: AssemblyVersion("1.0.0.0")]

public static class NetworkToolHost {
    const string Payload = "NetworkTool.payload.zip";

    // ---- splash: shown at once on its own thread, closed by the script when the window is up
    static Form splash;
    static Label splashText;
    static readonly ManualResetEvent splashReady = new ManualResetEvent(false);

    static void StartSplash(string exe) {
        Thread t = new Thread(delegate () {
            try {
                Color back = Color.FromArgb(12, 7, 0), text = Color.FromArgb(255, 176, 0), sub = Color.FromArgb(194, 127, 0);
                Form f = new Form();
                f.FormBorderStyle = FormBorderStyle.None;
                f.StartPosition = FormStartPosition.CenterScreen;
                f.Size = new Size(460, 150);
                f.BackColor = back;
                f.ShowInTaskbar = false;
                f.TopMost = true;
                f.Text = "Network tool";
                f.Paint += delegate (object o, PaintEventArgs e) { using (Pen p = new Pen(text, 2)) e.Graphics.DrawRectangle(p, 1, 1, f.ClientSize.Width - 3, f.ClientSize.Height - 3); };
                try {
                    Icon ic = Icon.ExtractAssociatedIcon(exe);
                    if (ic != null) {
                        PictureBox pb = new PictureBox();
                        pb.Image = new Icon(ic, 64, 64).ToBitmap();
                        pb.SizeMode = PictureBoxSizeMode.Zoom;
                        pb.SetBounds(22, 40, 64, 64);
                        f.Controls.Add(pb);
                    }
                } catch { }
                Label title = new Label();
                title.Text = "> NETWORK_TOOL";
                title.Font = new Font("Consolas", 16f, FontStyle.Bold);
                title.ForeColor = text;
                title.AutoSize = true;
                title.Location = new Point(104, 38);
                splashText = new Label();
                splashText.Text = "starting...";
                splashText.Font = new Font("Consolas", 9.5f);
                splashText.ForeColor = sub;
                splashText.AutoSize = false;
                splashText.SetBounds(106, 76, 340, 40);
                f.Controls.Add(title);
                f.Controls.Add(splashText);
                f.Shown += delegate { splashReady.Set(); };
                splash = f;
                Application.Run(f);
            } catch { splashReady.Set(); }
        });
        t.SetApartmentState(ApartmentState.STA);
        t.IsBackground = true;
        t.Start();
        splashReady.WaitOne(1500);
    }

    // Called by the script (through PowerShell) while it loads, and when its window is shown.
    public static void SetSplashText(string text) {
        Form f = splash;
        if (f == null || !f.IsHandleCreated) return;
        try { f.BeginInvoke((MethodInvoker)delegate { if (splashText != null) splashText.Text = text; }); } catch { }
    }

    public static void CloseSplash() {
        Form f = splash;
        splash = null;
        if (f == null) return;
        try { f.BeginInvoke((MethodInvoker)delegate { f.Close(); }); } catch { }
    }

    static void Fail(string dir, string text) {
        try { File.AppendAllText(Path.Combine(dir, "Data\\exe-errors.log"), DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + text + "\r\n\r\n"); } catch { }
        MessageBox.Show(text, "Network tool", MessageBoxButtons.OK, MessageBoxIcon.Error);
    }

    static bool IsAdmin() {
        try { return new WindowsPrincipal(WindowsIdentity.GetCurrent()).IsInRole(WindowsBuiltInRole.Administrator); } catch { return false; }
    }

    static void Extract(byte[] zip, string dir) {
        using (MemoryStream ms = new MemoryStream(zip))
        using (ZipArchive za = new ZipArchive(ms, ZipArchiveMode.Read)) {
            foreach (ZipArchiveEntry e in za.Entries) {
                string rel = e.FullName.Replace('/', '\\');
                if (rel.Contains("..") || Path.IsPathRooted(rel)) continue;
                string dest = Path.Combine(dir, rel);
                if (rel.EndsWith("\\")) { Directory.CreateDirectory(dest); continue; }
                Directory.CreateDirectory(Path.GetDirectoryName(dest));
                using (Stream i = e.Open()) using (FileStream o = File.Create(dest)) i.CopyTo(o);
            }
        }
    }

    // True when every packed file is on disk exactly as packed (nothing changed it since).
    static bool Verify(byte[] zip, string dir) {
        try {
            using (MemoryStream ms = new MemoryStream(zip))
            using (ZipArchive za = new ZipArchive(ms, ZipArchiveMode.Read))
            using (SHA256 sha = SHA256.Create()) {
                foreach (ZipArchiveEntry e in za.Entries) {
                    string rel = e.FullName.Replace('/', '\\');
                    if (rel.EndsWith("\\") || rel.Contains("..")) continue;
                    string f = Path.Combine(dir, rel);
                    if (!File.Exists(f)) return false;
                    byte[] a, b;
                    using (Stream i = e.Open()) a = sha.ComputeHash(i);
                    using (FileStream fs = File.OpenRead(f)) b = sha.ComputeHash(fs);
                    if (Convert.ToBase64String(a) != Convert.ToBase64String(b)) return false;
                }
            }
            return true;
        } catch { return false; }
    }

    // Unpacks the packed files once per version (folder name = hash of the packed files) and checks
    // them against the packed copy at every start; anything changed on disk is replaced.
    // Run as administrator, the files go to a fresh folder under ProgramData that only
    // administrators can change, so nothing running as the normal user can slip code into the
    // elevated tool.
    static string Unpack() {
        Assembly me = Assembly.GetExecutingAssembly();
        byte[] zip;
        using (Stream s = me.GetManifestResourceStream(Payload)) {
            if (s == null) throw new Exception("this exe holds no packed script (build it with Build-Exe.ps1)");
            using (MemoryStream ms = new MemoryStream()) { s.CopyTo(ms); zip = ms.ToArray(); }
        }
        string hash;
        using (SHA256 sha = SHA256.Create()) hash = BitConverter.ToString(sha.ComputeHash(zip)).Replace("-", "").Substring(0, 16).ToLowerInvariant();

        if (IsAdmin()) {
            string pd = Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData);
            foreach (string old in Directory.GetDirectories(pd, "NetworkTool-admin-*")) { try { Directory.Delete(old, true); } catch { } }
            string dir = Path.Combine(pd, "NetworkTool-admin-" + Guid.NewGuid().ToString("N").Substring(0, 12));
            DirectorySecurity ds = new DirectorySecurity();
            ds.SetAccessRuleProtection(true, false);
            InheritanceFlags inh = InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit;
            ds.AddAccessRule(new FileSystemAccessRule(new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null), FileSystemRights.FullControl, inh, PropagationFlags.None, AccessControlType.Allow));
            ds.AddAccessRule(new FileSystemAccessRule(new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null), FileSystemRights.FullControl, inh, PropagationFlags.None, AccessControlType.Allow));
            ds.AddAccessRule(new FileSystemAccessRule(new SecurityIdentifier(WellKnownSidType.BuiltinUsersSid, null), FileSystemRights.ReadAndExecute, inh, PropagationFlags.None, AccessControlType.Allow));
            Directory.CreateDirectory(dir, ds);
            Extract(zip, dir);
            return dir;
        }

        string baseDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "NetworkTool\\app");
        string target = Path.Combine(baseDir, hash);
        if (File.Exists(Path.Combine(target, ".complete"))) {
            if (Verify(zip, target)) return target;
            try { Directory.Delete(target, true); } catch { }          // changed on disk: unpack again
        }
        Directory.CreateDirectory(baseDir);
        string tmp = target + ".tmp" + System.Diagnostics.Process.GetCurrentProcess().Id;
        if (Directory.Exists(tmp)) Directory.Delete(tmp, true);
        Directory.CreateDirectory(tmp);
        Extract(zip, tmp);
        File.WriteAllText(Path.Combine(tmp, ".complete"), hash);
        try {
            if (Directory.Exists(target)) Directory.Delete(target, true);
            Directory.Move(tmp, target);
        } catch {
            // another copy unpacked the same version at the same moment
            if (!File.Exists(Path.Combine(target, ".complete"))) throw;
            try { Directory.Delete(tmp, true); } catch { }
        }
        if (!Verify(zip, target)) throw new Exception("the unpacked files do not match the packed ones");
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
        bool quiet = false;
        foreach (string a in args) if (a.Equals("-StartMinimized", StringComparison.OrdinalIgnoreCase)) quiet = true;
        if (!quiet) StartSplash(exe);
        string app;
        try { app = Unpack(); }
        catch (Exception ex) { CloseSplash(); Fail(dir, "Could not unpack the tool: " + ex.Message); return 1; }
        SetSplashText("starting the PowerShell engine...");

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
            CloseSplash();
            string msg = ex.Message;
            RuntimeException re = ex as RuntimeException;
            if (re != null && re.ErrorRecord != null && re.ErrorRecord.InvocationInfo != null) msg += "\r\n\r\n" + re.ErrorRecord.InvocationInfo.PositionMessage;
            Fail(dir, "The Network tool stopped with an error:\r\n\r\n" + msg);
            code = 1;
        }
        CloseSplash();
        // worker threads of the tool must not keep the process alive after the window closed
        Environment.Exit(code);
        return code;
    }
}
