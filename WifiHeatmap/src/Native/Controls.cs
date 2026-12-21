// Small window helpers that PowerShell cannot do itself. C# 5, ASCII only.
using System;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Windows.Forms;

namespace WifiMap {

public class KeyCommandArgs : EventArgs { public Keys Keys; public bool Handled; }

// Main window: every key press is offered to PowerShell first (shortcuts work in every tab).
public class AppForm : Form {
    public event EventHandler<KeyCommandArgs> KeyCommand;
    public AppForm() { DoubleBuffered = true; }
    protected override bool ProcessCmdKey(ref Message msg, Keys keyData) {
        EventHandler<KeyCommandArgs> h = KeyCommand;
        if (h != null) { KeyCommandArgs a = new KeyCommandArgs(); a.Keys = keyData; h(this, a); if (a.Handled) return true; }
        return base.ProcessCmdKey(ref msg, keyData);
    }
}

// Flicker-free drawing area that can have the keyboard focus (for the mouse wheel).
public class Canvas : Control {
    public Canvas() {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.Selectable, true);
    }
}

public class MenuColors : ProfessionalColorTable {
    public Color Back, Line, Hover;
    public MenuColors() { UseSystemColors = false; }
    public override Color ToolStripDropDownBackground { get { return Back; } }
    public override Color ImageMarginGradientBegin { get { return Back; } }
    public override Color ImageMarginGradientMiddle { get { return Back; } }
    public override Color ImageMarginGradientEnd { get { return Back; } }
    public override Color MenuBorder { get { return Line; } }
    public override Color MenuItemBorder { get { return Line; } }
    public override Color MenuItemSelected { get { return Hover; } }
    public override Color MenuItemSelectedGradientBegin { get { return Hover; } }
    public override Color MenuItemSelectedGradientEnd { get { return Hover; } }
    public override Color SeparatorDark { get { return Line; } }
    public override Color SeparatorLight { get { return Back; } }
    public override Color CheckBackground { get { return Hover; } }
    public override Color CheckSelectedBackground { get { return Hover; } }
    public override Color CheckPressedBackground { get { return Hover; } }
    public override Color ButtonSelectedBorder { get { return Line; } }
}

public static class Win {
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [DllImport("uxtheme.dll", CharSet = CharSet.Unicode)] static extern int SetWindowTheme(IntPtr h, string app, string id);
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int attr, ref int v, int size);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] static extern int SetCurrentProcessExplicitAppUserModelID(string id);
    [DllImport("kernel32.dll")] static extern uint SetThreadExecutionState(uint f);
    public static void DpiAware() { try { SetProcessDPIAware(); } catch { } }
    public static void AppId(string id) { try { SetCurrentProcessExplicitAppUserModelID(id); } catch { } }
    public static void Scrollbars(IntPtr h, bool dark) { try { SetWindowTheme(h, dark ? "DarkMode_Explorer" : "Explorer", null); } catch { } }
    public static void TitleBar(IntPtr h, bool dark) { int v = dark ? 1 : 0; try { DwmSetWindowAttribute(h, 20, ref v, 4); } catch { } }
    // Keeps the screen and the PC awake while a walk is being measured.
    public static void KeepAwake(bool on) { try { SetThreadExecutionState(on ? 0x80000003u : 0x80000000u); } catch { } }
}
}
