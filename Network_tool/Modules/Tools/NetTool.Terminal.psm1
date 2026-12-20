# NetTool.Terminal
# "Terminal" tab: PowerShell prompts inside the tool, in the tool's colour theme. Every terminal
# tab is its own PowerShell 5.1 session (own variables and folder) that runs in the background,
# so a long command never freezes the window. Output, errors, warnings and Write-Host appear in
# the order they come. Interactive input (Read-Host, password prompts, programs that wait for
# typing) is not supported. Commands run with the same rights as the tool. ASCII only.
#
# Keys (the window wires Ctrl+Enter / Ctrl+N / Ctrl+W / Ctrl+Tab through its key filter):
# Looks like a console: one screen, the prompt and the cursor follow the last output (starting
# at the top), prompt and typed commands in bold theme colours, the cursor in the theme colour.
#   Enter run   Up/Down history   Tab / Shift+Tab complete   Ctrl+C stop (or copy a selection)
#   Esc clear the line   cls / clear empties the screen   exit closes the tab

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Theme.psm1') -DisableNameChecking
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Render.psm1') -DisableNameChecking

# The cursor in the theme colour. Windows draws the caret by XOR-ing a bitmap onto the screen,
# so the bitmap gets (wanted colour XOR background) to show exactly the wanted colour.
if (-not ('NtCaretV1' -as [type])) {
    Add-NtType -References @('System.Drawing') -Source @'
using System;
using System.Drawing;
using System.Runtime.InteropServices;
public static class NtCaretV1 {
    [DllImport("user32.dll")] static extern bool CreateCaret(IntPtr hWnd, IntPtr hBitmap, int w, int h);
    [DllImport("user32.dll")] static extern bool ShowCaret(IntPtr hWnd);
    static IntPtr bmp = IntPtr.Zero; static int key = 0;
    public static void Apply(IntPtr hwnd, Color want, Color back, int w, int h) {
        int k = want.ToArgb() ^ (back.ToArgb() << 1) ^ (w << 20) ^ h;
        if (bmp == IntPtr.Zero || k != key) {
            Color x = Color.FromArgb(want.R ^ back.R, want.G ^ back.G, want.B ^ back.B);
            using (Bitmap b = new Bitmap(w, h)) {
                using (Graphics g = Graphics.FromImage(b)) { g.Clear(x); }
                bmp = b.GetHbitmap(); key = k;
            }
        }
        CreateCaret(hwnd, bmp, w, h);
        ShowCaret(hwnd);
    }
}
'@
}

$script:Term = @{ Page = $null; Strip = $null; Body = $null; Empty = $null; Sessions = (New-Object System.Collections.ArrayList); Active = $null; Next = 1; Timer = $null; ClosedAll = $false }

# Runs in the terminal's own session. The command is parsed there, run in the global scope
# (variables and functions stay for the next command), and every stream is merged in order;
# the non-output streams get a marker (char 1 + letter) so the window can colour them.
$script:TermWrapper = @'
param($__ntCmd, $__ntWidth)
$__ntM = [string][char]1
function __ntErr($r) {
    $msg = [string]$r
    $cmd = ''
    try { $cmd = [string]$r.InvocationInfo.MyCommand.Name } catch { }
    if ($cmd -ne '' -and $cmd -ne 'Write-Error' -and $cmd -notlike '*__nt*') { $msg = $cmd + ' : ' + $msg }
    $lines = @($msg -split "`r?`n")
    try {
        $ii = $r.InvocationInfo
        if ($null -ne $ii -and [string]$ii.Line -ne '' -and [string]$ii.Line -notmatch '__nt') { $lines += ('At line:{0} char:{1}' -f $ii.ScriptLineNumber, $ii.OffsetInLine) }
    } catch { }
    foreach ($__ntL in $lines) { $__ntM + 'E' + $__ntL }
}
try {
    try { $__ntSb = [ScriptBlock]::Create($__ntCmd) }
    catch { $__ntP = $_.Exception; if ($null -ne $__ntP.InnerException) { $__ntP = $__ntP.InnerException }; foreach ($__ntL in ([string]$__ntP.Message -split "`r?`n")) { $__ntM + 'E' + $__ntL }; return }
    . $__ntSb 2>&1 3>&1 4>&1 6>&1 | ForEach-Object {
        if ($_ -is [System.Management.Automation.ErrorRecord]) { __ntErr $_ }
        elseif ($_ -is [System.Management.Automation.WarningRecord]) { $__ntM + 'W' + 'WARNING: ' + $_.Message }
        elseif ($_ -is [System.Management.Automation.VerboseRecord]) { $__ntM + 'V' + 'VERBOSE: ' + $_.Message }
        elseif ($_ -is [System.Management.Automation.DebugRecord]) { $__ntM + 'V' + 'DEBUG: ' + $_.Message }
        elseif ($_ -is [System.Management.Automation.InformationRecord]) { $__ntM + 'I' + [string]$_.MessageData }
        else { $_ }
    } | Out-String -Stream -Width $__ntWidth
} catch {
    __ntErr $_
}
'@

function Get-NtTermColor {
    param([string]$Kind)
    switch ($Kind) {
        'E' { return (Get-NtColor 'Bad') }
        'W' { return (Get-NtColor 'Gw') }
        'V' { return (Get-NtColor 'Sub') }
        'P' { return (Get-NtColor 'Text') }
        'S' { return (Get-NtColor 'Sub') }
        default { return (Get-NtColor 'Text') }
    }
}

# ---------------------------------------------------------------- tab page
function New-NtTerminalTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State)
    $page = New-Object System.Windows.Forms.TabPage
    $page.Text = 'Terminal'
    $page.BackColor = Get-NtColor 'Back'
    $strip = New-Object System.Windows.Forms.FlowLayoutPanel
    $strip.Dock = [System.Windows.Forms.DockStyle]::Top
    $strip.Height = 30
    $strip.WrapContents = $false
    $strip.AutoScroll = $false
    $strip.BackColor = Get-NtColor 'Back'
    $strip.Padding = New-Object System.Windows.Forms.Padding(6, 4, 0, 0)
    $body = New-Object System.Windows.Forms.Panel
    $body.Dock = [System.Windows.Forms.DockStyle]::Fill
    $body.BackColor = Get-NtColor 'Back'
    $empty = New-Object System.Windows.Forms.Label
    $empty.Dock = [System.Windows.Forms.DockStyle]::Fill
    $empty.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $empty.Text = 'No terminal open.  Ctrl+N opens a new one.'
    $empty.BackColor = Get-NtColor 'Back'
    $empty.ForeColor = Get-NtColor 'Sub'
    $empty.Visible = $false
    $body.Controls.Add($empty)
    $page.Controls.Add($body)
    $page.Controls.Add($strip)
    $line = New-Object System.Windows.Forms.Panel
    $line.Dock = [System.Windows.Forms.DockStyle]::Top
    $line.Height = 1
    $line.BackColor = Get-NtColor 'Line'
    $page.Controls.Add($line)
    $line.BringToFront(); $strip.BringToFront()
    $script:Term.Page = $page
    $script:Term.Strip = $strip
    $script:Term.Body = $body
    $script:Term.Empty = $empty
    $t = New-Object System.Windows.Forms.Timer
    $t.Interval = 60
    $t.Add_Tick({ try { Update-NtTerminals } catch { } })
    $script:Term.Timer = $t
    $page
}

# Called when the tab is shown (Ctrl+Enter or a click): opens the first terminal if none is
# open yet, and puts the cursor in the active one.
function Show-NtTerminal {
    [CmdletBinding()]
    param()
    if ($null -ne $script:Term.Active) { try { $script:Term.Active.Box.Focus(); Set-NtTermCaret $script:Term.Active } catch { } }
}

function Test-NtTerminalOpen {
    [CmdletBinding()]
    param()
    ($script:Term.Sessions.Count -gt 0)
}

function Test-NtTerminalBusy {
    [CmdletBinding()]
    param()
    foreach ($s in $script:Term.Sessions) { if ($null -ne $s.Ps) { return $true } }
    $false
}

# ---------------------------------------------------------------- sessions
# One RichTextBox per terminal: everything before InStart is history (read-only), everything
# after it is the line you are typing.
function New-NtTerminalSession {
    [CmdletBinding()]
    param()
    $script:Term.ClosedAll = $false
    $n = $script:Term.Next; $script:Term.Next++
    $s = @{ No = $n; Rs = $null; Ps = $null; Async = $null; Out = $null; Hist = (New-Object System.Collections.ArrayList); HistAt = -1; Comp = $null; CompAt = -1; Path = ''; Title = ('{0}: PS' -f $n); Opening = $true; Width = 120; InStart = 0 }
    $s.Font = New-NtThemeFont 10
    $s.Bold = New-NtThemeFont 10 $true
    $panel = New-Object System.Windows.Forms.Panel
    $panel.Dock = [System.Windows.Forms.DockStyle]::Fill
    $panel.BackColor = Get-NtColor 'Back'
    $panel.Padding = New-Object System.Windows.Forms.Padding(10, 8, 4, 4)
    $box = New-Object System.Windows.Forms.RichTextBox
    $box.Dock = [System.Windows.Forms.DockStyle]::Fill
    $box.BorderStyle = [System.Windows.Forms.BorderStyle]::None
    $box.BackColor = Get-NtColor 'Back'
    $box.ForeColor = Get-NtColor 'Text'
    $box.Font = $s.Font
    $box.WordWrap = $true
    $box.DetectUrls = $false
    $box.HideSelection = $false
    $box.AcceptsTab = $true
    $box.ShortcutsEnabled = $false
    $box.ScrollBars = [System.Windows.Forms.RichTextBoxScrollBars]::Vertical
    $box.Tag = $s
    $panel.Controls.Add($box)
    $s.Panel = $panel; $s.Box = $box
    # dark scroll bar on dark themes (NtDarkScrollV1 comes from the main script)
    if ((Get-NtColor 'Back').GetBrightness() -lt 0.5 -and ('NtDarkScrollV1' -as [type])) { $box.Add_HandleCreated({ param($sender, $e) try { [NtDarkScrollV1]::Apply($sender.Handle, $true) } catch { } }) }
    $box.Add_PreviewKeyDown({
        param($sender, $e)
        $c = $e.KeyCode
        if (-not $e.Control -and ($c -eq [System.Windows.Forms.Keys]::Tab -or $c -eq [System.Windows.Forms.Keys]::Up -or $c -eq [System.Windows.Forms.Keys]::Down -or $c -eq [System.Windows.Forms.Keys]::Return -or $c -eq [System.Windows.Forms.Keys]::Escape)) { $e.IsInputKey = $true }
    })
    $box.Add_KeyDown({ param($sender, $e) try { Invoke-NtTermKey -S $sender.Tag -E $e } catch { } })
    $box.Add_KeyPress({ param($sender, $e) try { Invoke-NtTermChar -S $sender.Tag -E $e } catch { } })
    $box.Add_GotFocus({ param($sender, $e) try { Set-NtTermCaret $sender.Tag } catch { } })
    $box.Add_MouseUp({ param($sender, $e) try { Set-NtTermCaret $sender.Tag } catch { } })
    $box.Add_KeyUp({ param($sender, $e) try { Set-NtTermCaret $sender.Tag } catch { } })
    $box.Add_TextChanged({ param($sender, $e) try { Set-NtTermLineStyle $sender.Tag } catch { } })
    $box.Add_SelectionChanged({ param($sender, $e) try { Set-NtTermCaret $sender.Tag } catch { } })
    $box.Add_Resize({ param($sender, $e) try { $sender.ScrollToCaret() } catch { } })
    $script:Term.Body.Controls.Add($panel)
    [void]$script:Term.Sessions.Add($s)
    # the session itself opens in the background (takes a second or two)
    $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    $rs = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace($iss)
    $rs.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::ReuseThread
    $rs.OpenAsync()
    $s.Rs = $rs
    Add-NtTermText $s ('Windows PowerShell {0}  -  terminal {1} of the Network tool (same rights as the tool)' -f $PSVersionTable.PSVersion.ToString(2), $n) 'S'
    Add-NtTermText $s 'No interactive input (Read-Host, passwords).  Ctrl+C stops  -  cls clears  -  exit closes' 'S'
    Add-NtTermText $s '' 'S'
    $s.InStart = $box.TextLength
    Select-NtTerminalSession $s
    $script:Term.Timer.Start()
    $s
}

function Set-NtTermCaret {
    param($S)
    if ($null -eq $S -or -not $S.Box.Focused) { return }
    $h = [int][Math]::Ceiling($S.Font.GetHeight())
    $w = [int][Math]::Max(2, [Math]::Round($h / 8.0))
    [NtCaretV1]::Apply($S.Box.Handle, (Get-NtColor 'Text'), (Get-NtColor 'Back'), $w, $h)
}

function Select-NtTerminalSession {
    param($S)
    $script:Term.Active = $S
    foreach ($x in $script:Term.Sessions) { $x.Panel.Visible = ($x -eq $S) }
    $script:Term.Empty.Visible = ($null -eq $S)
    if ($null -ne $S) { $S.Panel.BringToFront(); try { $S.Box.Focus(); Set-NtTermCaret $S } catch { } }
    Update-NtTermStrip
}

function Update-NtTermStrip {
    $strip = $script:Term.Strip
    $strip.SuspendLayout()
    try {
        foreach ($c in @($strip.Controls)) { $strip.Controls.Remove($c); $c.Dispose() }
        $font = New-NtThemeFont 9 $true
        foreach ($s in $script:Term.Sessions) {
            $l = New-Object System.Windows.Forms.Label
            $l.AutoSize = $true
            $l.Font = $font
            $l.Padding = New-Object System.Windows.Forms.Padding(8, 3, 8, 3)
            $l.Margin = New-Object System.Windows.Forms.Padding(0, 0, 4, 0)
            $busy = $(if ($null -ne $s.Ps) { ' *' } else { '' })
            $l.Text = ('{0}{1}' -f $s.Title, $busy)
            $l.Cursor = [System.Windows.Forms.Cursors]::Hand
            if ($s -eq $script:Term.Active) { $l.BackColor = Get-NtColor 'Text'; $l.ForeColor = Get-NtColor 'Back' }
            else { $l.BackColor = Get-NtColor 'Node'; $l.ForeColor = Get-NtColor 'Sub' }
            $l.Tag = $s
            $l.Add_MouseUp({
                param($sender, $e)
                try {
                    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Middle) { Close-NtTerminalSession $sender.Tag } else { Select-NtTerminalSession $sender.Tag }
                } catch { }
            })
            $strip.Controls.Add($l)
        }
        $plus = New-Object System.Windows.Forms.Label
        $plus.AutoSize = $true
        $plus.Font = $font
        $plus.Padding = New-Object System.Windows.Forms.Padding(8, 3, 8, 3)
        $plus.Text = '+'
        $plus.ForeColor = Get-NtColor 'Text'
        $plus.BackColor = Get-NtColor 'Back'
        $plus.Cursor = [System.Windows.Forms.Cursors]::Hand
        $plus.Add_Click({ try { [void](New-NtTerminalSession) } catch { } })
        $strip.Controls.Add($plus)
        $hint = New-Object System.Windows.Forms.Label
        $hint.AutoSize = $true
        $hint.Font = New-NtThemeFont 9
        $hint.Padding = New-Object System.Windows.Forms.Padding(16, 3, 0, 3)
        $hint.Text = 'Ctrl+N new   Ctrl+W close   Ctrl+Tab next   Ctrl+Enter back'
        $hint.ForeColor = Get-NtColor 'Sub'
        $hint.BackColor = Get-NtColor 'Back'
        $strip.Controls.Add($hint)
    } finally { $strip.ResumeLayout() }
}

function Close-NtTerminalSession {
    [CmdletBinding()]
    param($S)
    if ($null -eq $S) { $S = $script:Term.Active }
    if ($null -eq $S) { return }
    $idx = $script:Term.Sessions.IndexOf($S)
    Stop-NtTermSession $S
    $script:Term.Sessions.Remove($S)
    try { $script:Term.Body.Controls.Remove($S.Panel); $S.Panel.Dispose() } catch { }
    $next = $null
    if ($script:Term.Sessions.Count -gt 0) { $next = $script:Term.Sessions[[Math]::Min([Math]::Max(0, $idx - 1), $script:Term.Sessions.Count - 1)] }
    else { $script:Term.ClosedAll = $true }
    Select-NtTerminalSession $next
}

function Stop-NtTermSession {
    param($S)
    try { if ($null -ne $S.Ps) { [void]$S.Ps.BeginStop($null, $null) } } catch { }
    $rs = $S.Rs; $S.Rs = $null; $S.Ps = $null
    # closing waits for a running command, so it happens off the window's thread
    if ($null -ne $rs) { try { $rs.CloseAsync() } catch { try { $rs.Dispose() } catch { } } }
}

function Stop-NtTerminals {
    [CmdletBinding()]
    param()
    try { $script:Term.Timer.Stop() } catch { }
    foreach ($s in @($script:Term.Sessions)) { Stop-NtTermSession $s }
}

function Switch-NtTerminalSession {
    [CmdletBinding()]
    param([int]$Step = 1)
    $n = $script:Term.Sessions.Count
    if ($n -eq 0) { return }
    $i = $script:Term.Sessions.IndexOf($script:Term.Active)
    if ($i -lt 0) { $i = 0 }
    Select-NtTerminalSession $script:Term.Sessions[(($i + $Step) % $n + $n) % $n]
}

# ---------------------------------------------------------------- screen
# Appends text at the end (before nothing: output only arrives while no line is being typed).
function Add-NtTermText {
    param($S, [string]$Text, [string]$Kind = 'O', [bool]$NoNewLine = $false)
    $was = [bool]$S.Styling
    $S.Styling = $true
    try { Add-NtTermTextCore $S $Text $Kind $NoNewLine } finally { $S.Styling = $was }
}
function Add-NtTermTextCore {
    param($S, [string]$Text, [string]$Kind, [bool]$NoNewLine)
    $box = $S.Box
    $Text = $Text -replace ([string][char]27 + '\[[0-9;?]*[A-Za-z]'), ''
    $from = $box.TextLength
    $box.SelectionStart = $from
    $box.SelectionLength = 0
    $box.SelectedText = $(if ($NoNewLine) { $Text } else { $Text + "`n" })
    # formatted after inserting: the prompt bold on the theme's input colour, the rest regular
    $box.Select($from, $box.TextLength - $from)
    $box.SelectionColor = Get-NtTermColor $Kind
    $box.SelectionFont = $(if ($Kind -eq 'P') { $S.Bold } else { $S.Font })
    $box.SelectionBackColor = $(if ($Kind -eq 'P') { Get-NtColor 'Input' } else { Get-NtColor 'Back' })
    # keep the screen to the last ~1.5 million characters (cut at a line start)
    if ($box.TextLength -gt 1500000) {
        $cut = $box.GetFirstCharIndexFromLine($box.GetLineFromCharIndex(400000) + 1)
        if ($cut -gt 0) { $box.Select(0, $cut); $box.SelectedText = '' }
    }
    $box.SelectionStart = $box.TextLength
    $box.ScrollToCaret()
}

function Get-NtTermPromptText {
    param($S)
    $p = [string]$S.Path
    if ($p -eq '') { $p = '?' }
    (' PS {0}> ' -f $p)
}

# Writes the prompt; what you type after it is bold, in the theme's text colour.
function Write-NtTermPrompt {
    param($S)
    try { $S.Path = [string]$S.Rs.SessionStateProxy.Path.CurrentLocation.Path } catch { }
    $leaf = ''
    try { $leaf = Split-Path -Leaf $S.Path } catch { }
    if ($leaf -eq '') { $leaf = $S.Path }
    $S.Title = ('{0}: {1}' -f $S.No, $leaf)
    Add-NtTermText $S (Get-NtTermPromptText $S).TrimEnd() 'P' $true
    Add-NtTermText $S ' ' 'O' $true
    $S.InStart = $S.Box.TextLength
    Set-NtTermTyping $S
    Set-NtTermCaret $S
}

function Set-NtTermTyping {
    param($S)
    $box = $S.Box
    $box.SelectionStart = $box.TextLength
    $box.SelectionLength = 0
    $box.SelectionColor = Get-NtColor 'Text'
    $box.SelectionFont = $S.Bold
    $box.SelectionBackColor = Get-NtColor 'Back'
}

# The line being typed: bold in the theme's text colour (also after paste, history, completion).
function Set-NtTermLineStyle {
    param($S)
    $box = $S.Box
    if ($S.Opening -or $null -ne $S.Ps -or $S.Styling) { return }
    $len = $box.TextLength - $S.InStart
    if ($len -le 0) { return }
    $S.Styling = $true
    try {
        $ss = $box.SelectionStart; $sl = $box.SelectionLength
        $box.Select($S.InStart, $len)
        if ($null -eq $box.SelectionFont -or -not $box.SelectionFont.Bold -or $box.SelectionColor.ToArgb() -ne (Get-NtColor 'Text').ToArgb()) {
            $box.SelectionFont = $S.Bold
            $box.SelectionColor = Get-NtColor 'Text'
            $box.SelectionBackColor = Get-NtColor 'Back'
        }
        $box.Select($ss, $sl)
    } finally { $S.Styling = $false }
}

function Get-NtTermLine {
    param($S)
    $t = $S.Box.Text
    if ($S.InStart -ge $t.Length) { return '' }
    $t.Substring($S.InStart)
}

function Set-NtTermLine {
    param($S, [string]$Text, [int]$Caret = -1)
    $box = $S.Box
    $box.Select($S.InStart, $box.TextLength - $S.InStart)
    $box.SelectedText = $Text
    Set-NtTermLineStyle $S
    if ($Caret -ge 0) { $box.SelectionStart = $S.InStart + $Caret } else { $box.SelectionStart = $box.TextLength }
    $box.SelectionLength = 0
    $box.ScrollToCaret()
}

# Timer: finishes opening sessions, moves output into the window, notices finished commands.
function Update-NtTerminals {
    [CmdletBinding()]
    param()
    $any = $false
    $strip = $false
    foreach ($s in @($script:Term.Sessions)) {
        if ($s.Opening) {
            $any = $true
            $st = [string]$s.Rs.RunspaceStateInfo.State
            if ($st -eq 'Opened') {
                $s.Opening = $false
                try { $s.Rs.SessionStateProxy.Path.SetLocation([Environment]::GetFolderPath('UserProfile')) | Out-Null } catch { }
                $typed = Get-NtTermLine $s
                Set-NtTermLine $s ''
                Write-NtTermPrompt $s
                if ($typed -ne '') { Set-NtTermLine $s $typed }
                $strip = $true
            } elseif ($st -eq 'Broken') {
                $s.Opening = $false
                Add-NtTermText $s ('Could not start PowerShell: {0}' -f [string]$s.Rs.RunspaceStateInfo.Reason) 'E'
            }
            continue
        }
        if ($null -eq $s.Ps) { continue }
        $any = $true
        try { Write-NtTermLines $s $s.Out.ReadAll() } catch { }
        if ($s.Async.IsCompleted) {
            try { Write-NtTermLines $s $s.Out.ReadAll() } catch { }
            try { [void]$s.Ps.EndInvoke($s.Async) } catch {
                $m = $_.Exception.Message
                if ($_.Exception.InnerException -is [System.Management.Automation.PipelineStoppedException] -or $m -match 'pipeline has been stopped') { Add-NtTermText $s '^C' 'V' }
                else { Add-NtTermText $s $m 'E' }
            }
            try { foreach ($er in $s.Ps.Streams.Error) { Add-NtTermText $s ([string]$er) 'E' } } catch { }
            try { $s.Ps.Dispose() } catch { }
            $s.Ps = $null; $s.Async = $null; $s.Out = $null
            Write-NtTermPrompt $s
            $strip = $true
        }
    }
    if ($strip) { Update-NtTermStrip }
    if (-not $any) { $script:Term.Timer.Stop() }
}

# Many lines at once: lines of the same kind are appended in one go (fast for big output).
function Write-NtTermLines {
    param($S, $Items)
    if ($null -eq $Items -or $Items.Count -eq 0) { return }
    $kind = ''
    $buf = New-Object System.Text.StringBuilder
    foreach ($o in $Items) {
        $line = [string]$o
        $k = 'O'
        if ($line.Length -ge 2 -and $line[0] -eq [char]1) { $k = [string]$line[1]; $line = $line.Substring(2) }
        if ($k -ne $kind -and $buf.Length -gt 0) { Add-NtTermText $S $buf.ToString().TrimEnd([char]10) $kind; [void]$buf.Clear() }
        $kind = $k
        [void]$buf.Append($line).Append([char]10)
    }
    if ($buf.Length -gt 0) { Add-NtTermText $S $buf.ToString().TrimEnd([char]10) $kind }
}

# ---------------------------------------------------------------- input
function Invoke-NtTermCommand {
    param($S)
    if ($S.Opening -or $null -ne $S.Ps) { return }
    $cmd = Get-NtTermLine $S
    $S.Box.SelectionStart = $S.Box.TextLength
    $S.Box.SelectedText = "`n"
    $S.InStart = $S.Box.TextLength
    $trim = $cmd.Trim()
    if ($trim -ne '' -and ($S.Hist.Count -eq 0 -or [string]$S.Hist[$S.Hist.Count - 1] -ne $cmd)) { [void]$S.Hist.Add($cmd) }
    $S.HistAt = $S.Hist.Count
    if ($trim -eq '') { Write-NtTermPrompt $S; return }
    if ($trim -match '^(?i)(cls|clear|clear-host)$') { $S.Box.Clear(); $S.InStart = 0; Write-NtTermPrompt $S; return }
    if ($trim -match '^(?i)exit$') { Close-NtTerminalSession $S; return }
    if ($null -eq $S.Rs -or [string]$S.Rs.RunspaceStateInfo.State -ne 'Opened') { Add-NtTermText $S 'This PowerShell session is not running any more - Ctrl+W, then Ctrl+N for a new one.' 'E'; return }
    $cw = [System.Windows.Forms.TextRenderer]::MeasureText(('M' * 20), $S.Font).Width / 20.0
    $S.Width = [int][Math]::Max(60, [Math]::Floor(($S.Box.ClientSize.Width - 24) / [Math]::Max(1, $cw)))
    $ps = [PowerShell]::Create()
    $ps.Runspace = $S.Rs
    [void]$ps.AddScript($script:TermWrapper).AddArgument($cmd).AddArgument($S.Width)
    $inCol = New-Object 'System.Management.Automation.PSDataCollection[psobject]'
    $inCol.Complete()
    $outCol = New-Object 'System.Management.Automation.PSDataCollection[psobject]'
    $S.Out = $outCol
    $S.Ps = $ps
    $S.Async = $ps.BeginInvoke($inCol, $outCol)
    Update-NtTermStrip
    $script:Term.Timer.Start()
}

function Invoke-NtTermComplete {
    param($S, [bool]$Back)
    if ($S.Opening -or $null -ne $S.Ps -or $null -eq $S.Rs) { return }
    $box = $S.Box
    if ($null -eq $S.Comp) {
        $line = Get-NtTermLine $S
        $caret = [Math]::Max(0, [Math]::Min($line.Length, $box.SelectionStart - $S.InStart))
        $p = [PowerShell]::Create()
        try {
            $p.Runspace = $S.Rs
            $cc = [System.Management.Automation.CommandCompletion]::CompleteInput($line, $caret, $null, $p)
        } finally { $p.Dispose() }
        if ($null -eq $cc -or $cc.CompletionMatches.Count -eq 0) { return }
        $S.Comp = @{ Cc = $cc; Text = $line; Len = $cc.ReplacementLength }
        $S.CompAt = $(if ($Back) { $cc.CompletionMatches.Count - 1 } else { 0 })
    } else {
        $n = $S.Comp.Cc.CompletionMatches.Count
        $S.CompAt = $(if ($Back) { ($S.CompAt - 1 + $n) % $n } else { ($S.CompAt + 1) % $n })
    }
    $c = $S.Comp
    $m = [string]$c.Cc.CompletionMatches[$S.CompAt].CompletionText
    $t = $c.Text.Substring(0, $c.Cc.ReplacementIndex) + $m + $c.Text.Substring($c.Cc.ReplacementIndex + $c.Len)
    Set-NtTermLine $S $t ($c.Cc.ReplacementIndex + $m.Length)
}

# Keeps the cursor and every change inside the line being typed.
function Test-NtTermInLine {
    param($S)
    $box = $S.Box
    if ($box.SelectionStart -lt $S.InStart) {
        if ($box.SelectionStart + $box.SelectionLength -gt $S.InStart) {
            $end = $box.SelectionStart + $box.SelectionLength
            $box.Select($S.InStart, $end - $S.InStart)
        } else { $box.SelectionStart = $box.TextLength; $box.SelectionLength = 0 }
    }
    Set-NtTermTyping2 $S
}
function Set-NtTermTyping2 {
    param($S)
    $box = $S.Box
    if ($box.SelectionLength -eq 0) { $box.SelectionColor = Get-NtColor 'Text'; $box.SelectionFont = $S.Bold; $box.SelectionBackColor = Get-NtColor 'Back' }
}

function Invoke-NtTermChar {
    param($S, $E)
    $ch = [int]$E.KeyChar
    if ($ch -lt 32 -or $ch -eq 127) { return }
    if ($S.Opening -or $null -ne $S.Ps) { if ($null -ne $S.Ps) { $E.Handled = $true }; return }
    Test-NtTermInLine $S
}

function Invoke-NtTermKey {
    param($S, $E)
    $k = $E.KeyCode
    $KS = [System.Windows.Forms.Keys]
    $box = $S.Box
    $busy = ($null -ne $S.Ps)
    if ($k -ne $KS::Tab -and $k -ne $KS::ShiftKey) { $S.Comp = $null }
    $stop = { $E.SuppressKeyPress = $true; $E.Handled = $true }
    if ($k -eq $KS::C -and $E.Control -and -not $E.Alt) {
        & $stop
        if ($box.SelectionLength -gt 0) { [System.Windows.Forms.Clipboard]::SetText($box.SelectedText.Replace("`n", "`r`n")); return }
        if ($busy) { try { [void]$S.Ps.BeginStop($null, $null) } catch { } }
        elseif (-not $S.Opening) { Add-NtTermText $S '^C' 'V' $true; $box.SelectionStart = $box.TextLength; $box.SelectedText = "`n"; $S.InStart = $box.TextLength; Write-NtTermPrompt $S }
        return
    }
    if ($k -eq $KS::V -and $E.Control -and -not $E.Alt) {
        & $stop
        if ($busy -or $S.Opening) { return }
        $t = [System.Windows.Forms.Clipboard]::GetText()
        if ([string]$t -eq '') { return }
        Test-NtTermInLine $S
        $box.SelectionColor = Get-NtColor 'Text'; $box.SelectionFont = $S.Bold
        $box.SelectedText = ($t -replace "`r`n", "`n").TrimEnd([char]10)
        $box.ScrollToCaret()
        return
    }
    if ($k -eq $KS::A -and $E.Control -and -not $E.Alt) { & $stop; $box.SelectAll(); return }
    if ($E.Control -and ($k -eq $KS::Z -or $k -eq $KS::Y -or $k -eq $KS::X)) { & $stop; return }
    if ($busy -or $S.Opening) {
        # while a command runs (or PowerShell starts) only scrolling and selecting work
        if ($k -eq $KS::Return -or $k -eq $KS::Back -or $k -eq $KS::Delete -or $k -eq $KS::Tab -or $k -eq $KS::Up -or $k -eq $KS::Down -or $k -eq $KS::Escape) { & $stop }
        return
    }
    if ($k -eq $KS::Return -and -not $E.Control -and -not $E.Alt) { & $stop; Invoke-NtTermCommand $S; return }
    if ($k -eq $KS::Tab -and -not $E.Control) { & $stop; Invoke-NtTermComplete $S $E.Shift; return }
    if ($k -eq $KS::Up -or $k -eq $KS::Down) {
        & $stop
        if ($S.Hist.Count -eq 0) { return }
        if ($k -eq $KS::Up) { $S.HistAt = [Math]::Max(0, $S.HistAt - 1) } else { $S.HistAt = [Math]::Min($S.Hist.Count, $S.HistAt + 1) }
        Set-NtTermLine $S $(if ($S.HistAt -lt $S.Hist.Count) { [string]$S.Hist[$S.HistAt] } else { '' })
        return
    }
    if ($k -eq $KS::Escape) { & $stop; Set-NtTermLine $S ''; return }
    if ($k -eq $KS::Home -and -not $E.Control) {
        & $stop
        if ($E.Shift) { $end = $box.SelectionStart + $box.SelectionLength; $box.Select($S.InStart, [Math]::Max(0, $end - $S.InStart)) } else { $box.SelectionStart = $S.InStart; $box.SelectionLength = 0 }
        return
    }
    if ($k -eq $KS::Back -and $E.Control) {
        & $stop
        if ($box.SelectionStart -lt $S.InStart) { $box.SelectionStart = $box.TextLength; return }
        $line = Get-NtTermLine $S
        $pos = $box.SelectionStart - $S.InStart
        $i = $pos
        while ($i -gt 0 -and $line[$i - 1] -eq ' ') { $i-- }
        while ($i -gt 0 -and $line[$i - 1] -ne ' ') { $i-- }
        if ($i -lt $pos) { $box.Select($S.InStart + $i, $pos - $i); $box.SelectedText = '' }
        return
    }
    if ($k -eq $KS::Back) {
        if ($box.SelectionLength -eq 0 -and $box.SelectionStart -le $S.InStart) { & $stop; if ($box.SelectionStart -lt $S.InStart) { $box.SelectionStart = $box.TextLength }; return }
        if ($box.SelectionLength -gt 0) { Test-NtTermInLine $S; if ($box.SelectionLength -eq 0) { & $stop } }
        return
    }
    if ($k -eq $KS::Delete) {
        if ($box.SelectionStart -lt $S.InStart) { & $stop; Test-NtTermInLine $S }
        return
    }
    if ($k -eq $KS::Left -and $box.SelectionStart -le $S.InStart -and $box.SelectionLength -eq 0 -and -not $E.Shift) { & $stop; $box.SelectionStart = $S.InStart; return }
}

# After a live theme switch: what the terminals already printed gets the new colours too. The
# colours live in each box's RTF colour table, so the table is rewritten (old colour -> new).
function Update-NtTerminalColors {
    [CmdletBinding()]
    param([hashtable]$Map)
    foreach ($s in @($script:Term.Sessions)) {
        $box = $s.Box
        if ($null -eq $box -or -not $box.IsHandleCreated) { continue }
        $was = [bool]$s.Styling
        $s.Styling = $true
        try {
            $rtf = $box.Rtf
            $m = [regex]::Match($rtf, '\{\\colortbl[^}]*\}')
            if (-not $m.Success) { continue }
            $tbl = [regex]::Replace($m.Value, '\\red(\d+)\\green(\d+)\\blue(\d+)', {
                    param($x)
                    $argb = [System.Drawing.Color]::FromArgb(255, [int]$x.Groups[1].Value, [int]$x.Groups[2].Value, [int]$x.Groups[3].Value).ToArgb()
                    if ($Map.ContainsKey($argb)) { $c = $Map[$argb]; return ('\red{0}\green{1}\blue{2}' -f $c.R, $c.G, $c.B) }
                    $x.Value
                })
            if ($tbl -eq $m.Value) { continue }
            $len = $box.TextLength
            $box.Rtf = $rtf.Substring(0, $m.Index) + $tbl + $rtf.Substring($m.Index + $m.Length)
            # same text, so the start of the line being typed stays where it was
            if ($box.TextLength -ne $len) { $s.InStart = [Math]::Min([int]$s.InStart, $box.TextLength) }
            $box.SelectionStart = $box.TextLength
            $box.ScrollToCaret()
        } catch { } finally { $s.Styling = $was }
    }
    try { Update-NtTermStrip } catch { }
    try { if ($null -ne $script:Term.Active) { Set-NtTermCaret $script:Term.Active } } catch { }
}

Export-ModuleMember -Function Update-NtTerminalColors, New-NtTerminalTab, Test-NtTerminalOpen, Show-NtTerminal, Test-NtTerminalBusy, New-NtTerminalSession, Close-NtTerminalSession, Switch-NtTerminalSession, Stop-NtTerminals, Update-NtTerminals
