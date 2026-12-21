# TERMINAL tab, taken over from Network tool: PowerShell prompts inside the window, in the theme's
# colours. Every terminal is its own PowerShell session that runs in the background, so a long
# command never freezes the window. Output, errors, warnings and Write-Host appear in order.
# Interactive input (Read-Host, password prompts) is not supported. Commands run with the same
# rights as the tool. Commands.psm1 adds wifi, survey, aps and wmhelp.

$script:Term = @{ Page = $null; Strip = $null; Body = $null; Empty = $null; Sessions = (New-Object System.Collections.ArrayList); Active = $null; Next = 1; Timer = $null }

# Runs in the terminal's own session. Every stream is merged in order; the non-output streams
# get a marker (char 1 + letter) so the window can colour them.
$script:TermWrapper = @'
param($__wmCmd, $__wmWidth)
$__wmM = [string][char]1
function __wmErr($r) {
    $msg = [string]$r
    $cmd = ''
    try { $cmd = [string]$r.InvocationInfo.MyCommand.Name } catch { }
    if ($cmd -ne '' -and $cmd -ne 'Write-Error' -and $cmd -notlike '*__wm*') { $msg = $cmd + ' : ' + $msg }
    $lines = @($msg -split "`r?`n")
    try {
        $ii = $r.InvocationInfo
        if ($null -ne $ii -and [string]$ii.Line -ne '' -and [string]$ii.Line -notmatch '__wm') { $lines += ('At line:{0} char:{1}' -f $ii.ScriptLineNumber, $ii.OffsetInLine) }
    } catch { }
    foreach ($__wmL in $lines) { $__wmM + 'E' + $__wmL }
}
try {
    try { $__wmSb = [ScriptBlock]::Create($__wmCmd) }
    catch { $__wmP = $_.Exception; if ($null -ne $__wmP.InnerException) { $__wmP = $__wmP.InnerException }; foreach ($__wmL in ([string]$__wmP.Message -split "`r?`n")) { $__wmM + 'E' + $__wmL }; return }
    . $__wmSb 2>&1 3>&1 4>&1 6>&1 | ForEach-Object {
        if ($_ -is [System.Management.Automation.ErrorRecord]) { __wmErr $_ }
        elseif ($_ -is [System.Management.Automation.WarningRecord]) { $__wmM + 'W' + 'WARNING: ' + $_.Message }
        elseif ($_ -is [System.Management.Automation.VerboseRecord]) { $__wmM + 'V' + 'VERBOSE: ' + $_.Message }
        elseif ($_ -is [System.Management.Automation.DebugRecord]) { $__wmM + 'V' + 'DEBUG: ' + $_.Message }
        elseif ($_ -is [System.Management.Automation.InformationRecord]) { $__wmM + 'I' + [string]$_.MessageData }
        else { $_ }
    } | Out-String -Stream -Width $__wmWidth
} catch {
    __wmErr $_
}
'@

function Get-WmTermColor {
    param([string]$Kind)
    switch -CaseSensitive ($Kind) {
        'E' { return (Get-WmColor 'Bad') }
        'W' { return (Get-WmColor 'Gw') }
        'V' { return (Get-WmColor 'Sub') }
        'P' { return (Get-WmColor 'Hi') }
        'S' { return (Get-WmColor 'Sub') }
        default { return (Get-WmColor 'Text') }
    }
}

# ---------------------------------------------------------------- page
function New-WmTerminalTab {
    $page = New-Object System.Windows.Forms.Panel
    $page.Dock = [System.Windows.Forms.DockStyle]::Fill
    $strip = New-Object System.Windows.Forms.FlowLayoutPanel
    $strip.Dock = [System.Windows.Forms.DockStyle]::Top; $strip.Height = Get-WmPx 32; $strip.WrapContents = $false
    $strip.Padding = New-Object System.Windows.Forms.Padding((Get-WmPx 6), (Get-WmPx 4), 0, 0)
    $line = New-Object System.Windows.Forms.Panel
    $line.Name = 'line'; $line.Dock = [System.Windows.Forms.DockStyle]::Top; $line.Height = 1
    $body = New-Object System.Windows.Forms.Panel
    $body.Dock = [System.Windows.Forms.DockStyle]::Fill
    $empty = New-WmLabel 'No terminal open.  Ctrl+N opens a new one.' 'sub' 10
    $empty.AutoSize = $false; $empty.Dock = [System.Windows.Forms.DockStyle]::Fill; $empty.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter; $empty.Visible = $false
    $body.Controls.Add($empty)
    $page.Controls.AddRange(@($body, $line, $strip))
    $script:Term.Page = $page; $script:Term.Strip = $strip; $script:Term.Body = $body; $script:Term.Empty = $empty
    $t = New-Object System.Windows.Forms.Timer
    $t.Interval = 60
    $t.Add_Tick({ try { Update-WmTerminals } catch { Write-WmLog ('terminal: ' + $_.Exception.Message) } })
    $script:Term.Timer = $t
    $page
}

function Show-WmTerminal {
    if ($script:Term.Sessions.Count -eq 0) { [void](New-WmTerminalSession) }
    if ($null -ne $script:Term.Active) { [void]$script:Term.Active.Input.Focus() }
}

function Get-WmTerminalSessions { , $script:Term.Sessions }

# ---------------------------------------------------------------- sessions
function New-WmTerminalSession {
    $n = $script:Term.Next; $script:Term.Next++
    $font = Get-WmFont 10
    $s = @{ No = $n; Rs = $null; Ps = $null; Async = $null; Out = $null; Hist = (New-Object System.Collections.ArrayList); HistAt = -1; Comp = $null; CompAt = -1; Path = ''; Title = ('PS {0}' -f $n); Opening = $true; Width = 120 }
    $panel = New-Object System.Windows.Forms.Panel
    $panel.Dock = [System.Windows.Forms.DockStyle]::Fill
    $panel.Padding = New-Object System.Windows.Forms.Padding((Get-WmPx 8), (Get-WmPx 6), (Get-WmPx 4), (Get-WmPx 4))
    $out = New-Object System.Windows.Forms.RichTextBox
    $out.Name = 'term'; $out.Dock = [System.Windows.Forms.DockStyle]::Fill; $out.ReadOnly = $true
    $out.BorderStyle = [System.Windows.Forms.BorderStyle]::None; $out.Font = $font; $out.DetectUrls = $false; $out.HideSelection = $false
    $out.ScrollBars = [System.Windows.Forms.RichTextBoxScrollBars]::Vertical
    $bar = New-Object System.Windows.Forms.Panel
    $bar.Dock = [System.Windows.Forms.DockStyle]::Bottom; $bar.Height = [int]($font.GetHeight() + (Get-WmPx 12))
    $prompt = New-WmLabel 'starting PowerShell...' 'hi' 10
    $prompt.Dock = [System.Windows.Forms.DockStyle]::Left; $prompt.Padding = New-Object System.Windows.Forms.Padding(0, (Get-WmPx 4), 0, 0)
    $inp = New-Object System.Windows.Forms.RichTextBox
    $inp.Name = 'term'; $inp.Dock = [System.Windows.Forms.DockStyle]::Fill; $inp.Multiline = $false; $inp.AcceptsTab = $true
    $inp.BorderStyle = [System.Windows.Forms.BorderStyle]::None; $inp.Font = $font; $inp.DetectUrls = $false
    $pad = New-Object System.Windows.Forms.Panel
    $pad.Dock = [System.Windows.Forms.DockStyle]::Fill; $pad.Padding = New-Object System.Windows.Forms.Padding(0, (Get-WmPx 4), 0, 0)
    $pad.Controls.Add($inp); $bar.Controls.Add($pad); $bar.Controls.Add($prompt)
    $panel.Controls.Add($out); $panel.Controls.Add($bar)
    $s.Panel = $panel; $s.OutBox = $out; $s.Input = $inp; $s.Prompt = $prompt
    $inp.Tag = $s; $out.Tag = $s
    # Tab, arrows, Enter and Esc belong to the input line (not to the window's focus moves)
    $inp.Add_PreviewKeyDown({ param($x, $e) if (-not $e.Control -and @(9, 13, 27, 38, 40) -contains [int]$e.KeyCode) { $e.IsInputKey = $true } })
    $inp.Add_KeyDown({ param($x, $e) try { Invoke-WmTermKey $x.Tag $e } catch { Write-WmError 'Terminal' $_ } })
    # typing while the output has the focus goes to the input line
    $out.Add_KeyPress({
        param($x, $e)
        if ([int]$e.KeyChar -ge 32) { $i = $x.Tag.Input; [void]$i.Focus(); $i.SelectionStart = $i.TextLength; $i.SelectedText = [string]$e.KeyChar; $e.Handled = $true }
    })
    $out.Add_KeyDown({ param($x, $e) if ($e.Control -and [int]$e.KeyCode -eq 67) { try { Invoke-WmTermKey $x.Tag $e } catch { } } })
    $out.Add_MouseUp({ param($x, $e) if ($x.SelectionLength -eq 0) { [void]$x.Tag.Input.Focus() } })
    $script:Term.Body.Controls.Add($panel)
    [void]$script:Term.Sessions.Add($s)
    Set-WmControlTheme $panel; Set-WmTermBoxes $s
    # the session itself opens in the background (takes a second or two)
    $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    $rs = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace($iss)
    $rs.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::ReuseThread
    $rs.OpenAsync()
    $s.Rs = $rs
    Add-WmTermText $s ('PowerShell {0} - terminal {1}. Type wmhelp for the Wi-Fi commands. Runs with the same rights as the tool.' -f ('{0}.{1}' -f $PSVersionTable.PSVersion.Major, $PSVersionTable.PSVersion.Minor), $n) 'S'
    Add-WmTermText $s 'Ctrl+C stops a command, cls clears, exit closes. Programs that wait for typing do not work here.' 'S'
    Add-WmTermText $s '' 'S'
    Select-WmTerminalSession $s
    $script:Term.Timer.Start()
    $s
}

function Set-WmTermBoxes {
    param($S)
    $S.OutBox.BackColor = Get-WmColor 'Back'; $S.OutBox.ForeColor = Get-WmColor 'Text'
    $S.Input.BackColor = Get-WmColor 'Back'; $S.Input.ForeColor = Get-WmColor 'Text'
}

function Update-WmTerminalTheme {
    foreach ($s in $script:Term.Sessions) {
        Set-WmTermBoxes $s
        # older lines keep their meaning but take the new theme's plain text colour
        $b = $s.OutBox; $b.SelectAll(); $b.SelectionColor = Get-WmColor 'Text'; $b.SelectionStart = $b.TextLength; $b.SelectionLength = 0
    }
    if ($null -ne $script:Term.Strip) { Update-WmTermStrip }
}

function Select-WmTerminalSession {
    param($S)
    $script:Term.Active = $S
    foreach ($x in $script:Term.Sessions) { $x.Panel.Visible = [object]::ReferenceEquals($x, $S) }
    $script:Term.Empty.Visible = ($null -eq $S)
    if ($null -ne $S) { $S.Panel.BringToFront(); [void]$S.Input.Focus() }
    Update-WmTermStrip
}

function Update-WmTermStrip {
    $strip = $script:Term.Strip
    $strip.SuspendLayout()
    try {
        foreach ($c in @($strip.Controls)) { $strip.Controls.Remove($c); $c.Dispose() }
        foreach ($s in $script:Term.Sessions) {
            $l = New-WmLabel ('{0}{1}' -f $s.Title, $(if ($null -ne $s.Ps) { ' *' } else { '' })) $(if ([object]::ReferenceEquals($s, $script:Term.Active)) { 'tabon' } else { 'tab' })
            $l.Padding = New-Object System.Windows.Forms.Padding((Get-WmPx 8), (Get-WmPx 3), (Get-WmPx 8), (Get-WmPx 3)); $l.Margin = New-Object System.Windows.Forms.Padding(0, 0, (Get-WmPx 4), 0)
            $l.Cursor = [System.Windows.Forms.Cursors]::Hand; $l.Tag = $s
            $l.Add_MouseUp({ param($x, $e) $t = $x.Tag; if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Middle) { Close-WmTerminalSession $t } else { Select-WmTerminalSession $t } })
            $strip.Controls.Add($l)
        }
        $plus = New-WmLabel '+  (Ctrl+N)' 'sub'
        $plus.Padding = New-Object System.Windows.Forms.Padding((Get-WmPx 8), (Get-WmPx 3), (Get-WmPx 8), (Get-WmPx 3)); $plus.Margin = New-Object System.Windows.Forms.Padding(0)
        $plus.Cursor = [System.Windows.Forms.Cursors]::Hand
        $plus.Add_Click({ try { [void](New-WmTerminalSession) } catch { Write-WmError 'New terminal' $_ } })
        $strip.Controls.Add($plus)
        $hint = New-WmLabel 'Ctrl+Tab next   Ctrl+W close   Ctrl+Enter back' 'faint'
        $hint.Margin = New-Object System.Windows.Forms.Padding((Get-WmPx 16), (Get-WmPx 3), 0, 0)
        $strip.Controls.Add($hint)
        foreach ($c in $strip.Controls) { Set-WmControlTheme $c }
    } finally { $strip.ResumeLayout() }
}

function Close-WmTerminalSession {
    param($S)
    if ($null -eq $S) { $S = $script:Term.Active }
    if ($null -eq $S) { return }
    $idx = $script:Term.Sessions.IndexOf($S)
    Stop-WmTermSession $S
    $script:Term.Sessions.Remove($S)
    $script:Term.Body.Controls.Remove($S.Panel); $S.Panel.Dispose()
    $next = $null
    if ($script:Term.Sessions.Count -gt 0) { $next = $script:Term.Sessions[[Math]::Max(0, [Math]::Min($idx, $script:Term.Sessions.Count - 1))] }
    Select-WmTerminalSession $next
}

function Stop-WmTermSession {
    param($S)
    try { if ($null -ne $S.Ps) { [void]$S.Ps.BeginStop($null, $null) } } catch { }
    $rs = $S.Rs; $S.Rs = $null; $S.Ps = $null
    # closing waits for a running command, so it happens off the window's thread
    if ($null -ne $rs) { try { $rs.CloseAsync() } catch { try { $rs.Dispose() } catch { } } }
}

function Stop-WmTerminals {
    if ($null -ne $script:Term.Timer) { $script:Term.Timer.Stop() }
    foreach ($s in @($script:Term.Sessions)) { Stop-WmTermSession $s }
}

function Switch-WmTerminalSession {
    param([int]$Step = 1)
    $n = $script:Term.Sessions.Count
    if ($n -eq 0) { return }
    $i = [Math]::Max(0, $script:Term.Sessions.IndexOf($script:Term.Active))
    Select-WmTerminalSession $script:Term.Sessions[(($i + $Step) % $n + $n) % $n]
}

# ---------------------------------------------------------------- output
function Add-WmTermText {
    param($S, [string]$Text, [string]$Kind = 'O')
    $box = $S.OutBox
    $Text = $Text -replace ([string][char]27 + '\[[0-9;?]*[A-Za-z]'), ''
    $box.SelectionStart = $box.TextLength; $box.SelectionLength = 0
    $box.SelectionColor = Get-WmTermColor $Kind
    $box.AppendText($Text + "`n")
    # keep the last ~1.5 million characters (cut at a line start)
    if ($box.TextLength -gt 1500000) {
        $cut = $box.GetFirstCharIndexFromLine($box.GetLineFromCharIndex(400000) + 1)
        if ($cut -gt 0) { $box.ReadOnly = $false; $box.Select(0, $cut); $box.SelectedText = ''; $box.ReadOnly = $true; $box.BackColor = Get-WmColor 'Back' }
    }
    $box.SelectionStart = $box.TextLength
    $box.ScrollToCaret()
}

function Get-WmTermPromptText { param($S) $p = [string]$S.Path; if ($p -eq '') { $p = '?' }; 'PS {0}> ' -f $p }

function Update-WmTermPrompt {
    param($S)
    try { $S.Path = [string]$S.Rs.SessionStateProxy.Path.CurrentLocation.Path } catch { }
    $S.Prompt.Text = Get-WmTermPromptText $S
    $leaf = ''
    try { $leaf = Split-Path -Leaf $S.Path } catch { }
    if ($leaf -eq '') { $leaf = $S.Path }
    $S.Title = '{0}: {1}' -f $S.No, $leaf
}

# Timer: finishes opening sessions, moves output into the window, notices finished commands.
function Update-WmTerminals {
    $any = $false; $strip = $false
    foreach ($s in @($script:Term.Sessions)) {
        if ($s.Opening) {
            $any = $true
            $st = [string]$s.Rs.RunspaceStateInfo.State
            if ($st -eq 'Opened') {
                $s.Opening = $false
                try { [void]$s.Rs.SessionStateProxy.Path.SetLocation([Environment]::GetFolderPath('UserProfile')) } catch { }
                try { $s.Rs.SessionStateProxy.SetVariable('WmApp', $global:WmApp) } catch { }
                $p = [PowerShell]::Create(); $p.Runspace = $s.Rs
                try { [void]$p.AddScript('param($f) Import-Module $f -DisableNameChecking -Global').AddArgument((Join-Path $PSScriptRoot 'Commands.psm1')).Invoke(); foreach ($e in $p.Streams.Error) { Add-WmTermText $s ([string]$e) 'E' } } catch { Add-WmTermText $s $_.Exception.Message 'E' } finally { $p.Dispose() }
                Update-WmTermPrompt $s; $strip = $true
            } elseif ($st -eq 'Broken') {
                $s.Opening = $false
                Add-WmTermText $s ('Could not start PowerShell: {0}' -f [string]$s.Rs.RunspaceStateInfo.Reason) 'E'
            }
            continue
        }
        if ($null -eq $s.Ps) { continue }
        $any = $true
        $done = $s.Async.IsCompleted
        Write-WmTermLines $s $s.Out.ReadAll()
        if ($done) {
            try { [void]$s.Ps.EndInvoke($s.Async) } catch {
                $m = $_.Exception.Message
                if ($_.Exception.InnerException -is [System.Management.Automation.PipelineStoppedException] -or $m -match 'pipeline has been stopped') { Add-WmTermText $s '^C' 'V' }
                else { Add-WmTermText $s $m 'E' }
            }
            foreach ($er in $s.Ps.Streams.Error) { Add-WmTermText $s ([string]$er) 'E' }
            $s.Ps.Dispose()
            $s.Ps = $null; $s.Async = $null; $s.Out = $null
            Update-WmTermPrompt $s
            $s.Prompt.Visible = $true; $strip = $true
        }
    }
    if ($strip) { Update-WmTermStrip }
    if (-not $any) { $script:Term.Timer.Stop() }
}

# Lines of the same kind are appended in one go (fast for big output).
function Write-WmTermLines {
    param($S, $Items)
    if ($null -eq $Items -or $Items.Count -eq 0) { return }
    $kind = ''; $buf = New-Object System.Text.StringBuilder
    foreach ($o in $Items) {
        $line = [string]$o; $k = 'O'
        if ($line.Length -ge 2 -and $line[0] -eq [char]1) { $k = [string]$line[1]; $line = $line.Substring(2) }
        if ($k -ne $kind -and $buf.Length -gt 0) { Add-WmTermText $S $buf.ToString(0, $buf.Length - 1) $kind; [void]$buf.Clear() }
        $kind = $k
        [void]$buf.Append($line).Append([char]10)
    }
    if ($buf.Length -gt 0) { Add-WmTermText $S $buf.ToString(0, $buf.Length - 1) $kind }
}

# ---------------------------------------------------------------- input
function Invoke-WmTermCommand {
    param($S)
    $cmd = [string]$S.Input.Text
    if ($S.Opening -or $null -ne $S.Ps) { return }
    $S.Input.Text = ''
    Add-WmTermText $S ((Get-WmTermPromptText $S) + $cmd) 'P'
    $trim = $cmd.Trim()
    if ($trim -ne '' -and ($S.Hist.Count -eq 0 -or [string]$S.Hist[$S.Hist.Count - 1] -ne $cmd)) { [void]$S.Hist.Add($cmd) }
    $S.HistAt = $S.Hist.Count
    if ($trim -eq '') { return }
    if ($trim -match '^(?i)(cls|clear|clear-host)$') { $S.OutBox.Clear(); return }
    if ($trim -match '^(?i)exit$') { Close-WmTerminalSession $S; return }
    if ($null -eq $S.Rs -or [string]$S.Rs.RunspaceStateInfo.State -ne 'Opened') { Add-WmTermText $S 'This PowerShell session is not running any more - Ctrl+W, then Ctrl+N for a new one.' 'E'; return }
    $cw = [System.Windows.Forms.TextRenderer]::MeasureText(('M' * 20), $S.OutBox.Font).Width / 20.0
    $S.Width = [int][Math]::Max(60, [Math]::Floor(($S.OutBox.ClientSize.Width - 24) / [Math]::Max(1.0, $cw)))
    $ps = [PowerShell]::Create()
    $ps.Runspace = $S.Rs
    [void]$ps.AddScript($script:TermWrapper).AddArgument($cmd).AddArgument($S.Width)
    $inCol = New-Object 'System.Management.Automation.PSDataCollection[psobject]'
    $inCol.Complete()
    $S.Out = New-Object 'System.Management.Automation.PSDataCollection[psobject]'
    $S.Ps = $ps
    $S.Async = $ps.BeginInvoke($inCol, $S.Out)
    $S.Prompt.Visible = $false
    Update-WmTermStrip
    $script:Term.Timer.Start()
}

function Invoke-WmTermComplete {
    param($S, [bool]$Back)
    if ($S.Opening -or $null -ne $S.Ps -or $null -eq $S.Rs) { return }
    $inp = $S.Input
    if ($null -eq $S.Comp) {
        $p = [PowerShell]::Create()
        try {
            $p.Runspace = $S.Rs
            $cc = [System.Management.Automation.CommandCompletion]::CompleteInput([string]$inp.Text, [int]$inp.SelectionStart, $null, $p)
        } finally { $p.Dispose() }
        if ($null -eq $cc -or $cc.CompletionMatches.Count -eq 0) { return }
        $S.Comp = @{ Cc = $cc; Text = [string]$inp.Text; Len = $cc.ReplacementLength }
        $S.CompAt = $(if ($Back) { $cc.CompletionMatches.Count - 1 } else { 0 })
    } else {
        $n = $S.Comp.Cc.CompletionMatches.Count
        $S.CompAt = $(if ($Back) { ($S.CompAt - 1 + $n) % $n } else { ($S.CompAt + 1) % $n })
    }
    $c = $S.Comp
    $m = [string]$c.Cc.CompletionMatches[$S.CompAt].CompletionText
    $inp.Text = $c.Text.Substring(0, $c.Cc.ReplacementIndex) + $m + $c.Text.Substring($c.Cc.ReplacementIndex + $c.Len)
    $inp.SelectionStart = $c.Cc.ReplacementIndex + $m.Length
}

function Invoke-WmTermKey {
    param($S, $E)
    $n = [int]$E.KeyCode
    if ($n -ne 9 -and $n -ne 16) { $S.Comp = $null }
    $mine = $true
    if ($n -eq 13 -and -not $E.Control -and -not $E.Alt) { Invoke-WmTermCommand $S }
    elseif ($n -eq 9 -and -not $E.Control) { Invoke-WmTermComplete $S $E.Shift }
    elseif ($n -eq 38 -or $n -eq 40) {
        if ($S.Hist.Count -gt 0) {
            if ($n -eq 38) { $S.HistAt = [Math]::Max(0, $S.HistAt - 1) } else { $S.HistAt = [Math]::Min($S.Hist.Count, $S.HistAt + 1) }
            $S.Input.Text = $(if ($S.HistAt -lt $S.Hist.Count) { [string]$S.Hist[$S.HistAt] } else { '' })
            $S.Input.SelectionStart = $S.Input.TextLength
        }
    }
    elseif ($n -eq 27) { $S.Input.Text = '' }
    elseif ($n -eq 67 -and $E.Control -and -not $E.Alt -and -not $E.Shift) {
        if ($S.Input.SelectionLength -gt 0) { return }
        if ($S.OutBox.SelectionLength -gt 0) { [System.Windows.Forms.Clipboard]::SetText($S.OutBox.SelectedText.Replace("`n", "`r`n")) }
        elseif ($null -ne $S.Ps) { [void]$S.Ps.BeginStop($null, $null) }
        elseif ($S.Input.Text -ne '') { Add-WmTermText $S ((Get-WmTermPromptText $S) + $S.Input.Text + '^C') 'V'; $S.Input.Text = '' }
    }
    # RichTextBox shortcuts that would only change the look of the line
    elseif ($E.Control -and -not $E.Alt -and @(66, 69, 73, 74, 76, 82, 85) -contains $n) { }
    # paste as plain text, one line
    elseif ($n -eq 86 -and $E.Control -and -not $E.Alt) { if ([System.Windows.Forms.Clipboard]::ContainsText()) { $S.Input.SelectedText = ([System.Windows.Forms.Clipboard]::GetText().Trim() -replace '\s*\r?\n\s*', '; ') } }
    else { $mine = $false }
    if ($mine) { $E.SuppressKeyPress = $true; $E.Handled = $true }
}

Export-ModuleMember -Function *-Wm*
