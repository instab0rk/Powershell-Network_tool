# Network tool

A Windows tool, written in PowerShell with a WinForms interface, that gives you an overview of the network your PC is connected to: which devices are on it, how healthy the connection is, and where the weak spots are.

> [!WARNING]
> **Running `NetworkTool.exe` bypasses PowerShell's execution policy for that process.** The exe hosts the PowerShell engine itself and runs the script code directly, so execution policy settings (for example `AllSigned` or `RemoteSigned`) are not applied to it. Only run the exe if you have read and trust the code it is built from.

## Please read first

- **This is a hobby project.** Do not use it in a production environment or on networks you are responsible for at work.
- **A lot of the code was written with AI assistance.** It has been reviewed and tested only by me, on my own networks, and not by anyone else.
- **There may still be security weaknesses in the code.** A security review was done and the findings were fixed, but that does not make it safe. Be careful if you decide to use it.
- **The repository is public mainly so I can test the built-in update feature** (version checks against GitHub releases), not because the tool is finished.
- **Some features have never been tested:** Discord webhooks, the LAN phone dashboard, Prometheus/MQTT export and ntfy notifications. They may not work.
- **Only scan networks you own or have permission to scan.** The tool is meant to be defensive and read-only: it does not guess passwords, log in to devices, or pair with or connect to other devices.

## Why

The idea is to make you aware of weaknesses in your own network so you can take corrective action: devices you did not know about, open services, weak Wi-Fi spots, signs of ARP poisoning, and similar.

## What it does

Mostly built on standard Windows and PowerShell commands:

- **Network overview:** discovers devices on the LAN, reads MAC vendors, and shows a topology view. You can label devices with a name, room, group and notes.
- **Monitoring:** ongoing health checks, ping and latency graphs, and alerts when something changes.
- **Speed tests:** download and upload, jitter and response time.
- **Wi-Fi:** signal and link details, a walk test with a heat map over a floor plan, and a roaming test.
- **Security checks:** open ports and weaknesses on hosts, ARP poisoning and IP conflict detection, an evil-twin check, VPN watch and a public Wi-Fi mode.
- **Packet sniffing** and a list of the connections the tool itself has open.
- **Notifications:** push notifications, plus untested Discord, ntfy, MQTT and Prometheus support (see above).
- **Assistant** in the top right corner. Mostly it doesn't do anything.

<img width="2049" height="1079" alt="Network tool main window" src="https://github.com/user-attachments/assets/2ae6ad55-8872-4b34-8a20-a024ba03dda0" />
<img width="2024" height="1064" alt="Network tool screenshot" src="https://github.com/user-attachments/assets/76cb95e4-a1ac-42cb-94eb-640706502214" />
<img width="2025" height="1066" alt="Network tool screenshot" src="https://github.com/user-attachments/assets/622216a7-9765-423e-96d8-e129caeee788" />

### Navigation

- **Ctrl+L** opens a Spotlight-style search for tabs, tools, settings and actions.
- Browser-like back and forward navigation between views.
- **Ctrl+Enter** opens the Terminal tab, and pressing it again goes back to where you were. See "Terminal" below.
- **Alt+Enter** switches between full screen and a window. By default the tool starts in full screen; turn that off in Settings → WINDOW, and it opens the way it was closed instead (size, position, maximized or full screen).
- **Ctrl+Plus** / **Ctrl+Minus** make the whole interface bigger or smaller. This is saved, and also available in Settings → WINDOW → UI size.
- **F1** shows all keyboard shortcuts.

<img width="2027" height="1070" alt="Spotlight search (Ctrl+L)" src="https://github.com/user-attachments/assets/78ccc6b3-8a9d-4301-a0df-8a37c4129ac0" />

### Terminal

The Terminal tab is a PowerShell prompt inside the tool, in the same colour theme. Each terminal tab is its own Windows PowerShell 5.1 session, with its own variables and current folder.

- **Ctrl+Enter:** go to the terminal, and back again.
- **Ctrl+N:** new terminal tab. **Ctrl+W:** close the tab. **Ctrl+Tab** / **Ctrl+Shift+Tab:** next or previous tab. A middle click on a tab also closes it.
- **Tab** / **Shift+Tab:** complete commands, parameters and paths. **Up/Down:** command history. **Esc:** clear the line.
- **Ctrl+C:** stop the running command, or copy selected text. `cls` clears the screen and `exit` closes the tab.
- It looks like a normal console: output starts at the top and the prompt follows the last output. The prompt and your commands are bold, in the theme's text colour, and so is the cursor.
- Output, errors (red), warnings and `Write-Host` appear in the order they happen.

Limitations:

- Commands run inside the tool's own process, with the same rights. If the tool runs as administrator, so does the terminal.
- Interactive input does not work. That includes `Read-Host`, password prompts and programs that wait for you to type.
- Your PowerShell profile is not loaded.
- Network traffic from terminal commands shows up in the tool's own usage stats and App connections tab. While a command is running, the pause button does not close the tool's connections.

### Browser

The Browser tab is an ordinary web browser inside the tool, with tabs like the terminal. It uses the Microsoft Edge engine (WebView2). The new-tab page has quick links to speedtest.net, packetlosstest.com and fast.com.

The first time, the tool asks before downloading the WebView2 components: a few small DLLs from Microsoft's official NuGet package, saved in `Libs\WebView2`. They are loaded only if they carry Microsoft's digital signature.

- **Ctrl+N:** new tab. **Ctrl+W:** close the tab. **Ctrl+Tab** / **Ctrl+Shift+Tab:** next or previous tab. A middle click on a tab also closes it.
- **Alt+D** or **F6:** go to the address bar. A web address opens directly; local addresses like `192.168.1.1` open with `http://`. Anything else is searched on DuckDuckGo.
- **F5:** reload. Back, forward and "Open in my browser" are in the toolbar.
- Links that would open a new window open in a new tab instead.
- Only `http://` and `https://` addresses can be typed in.
- The browser has its own profile (cookies, history, saved logins) in `%LOCALAPPDATA%\NetworkTool\Browser`, separate from your normal Edge.
- Like the terminal, it is something you use yourself, so pausing the monitoring does not close it.

### Screen sizes

The layout adapts to the screen and the Windows scaling. It is designed for about 1700 × 950 logical pixels; on bigger screens everything grows, and very wide screens get a centred 16:9 area.

On smaller screens, under about 1700 × 1000 logical pixels, the layout turns compact: smaller assistant and usage boxes, a one-line banner and shorter tab buttons. For example, 1920 × 1200 at 125 % scaling is 1536 × 960 logical pixels. Text is never made much smaller than your Windows scaling. Settings → WINDOW → Layout can force Comfortable or Compact.

## Requirements

- Windows 10 or 11 with Windows PowerShell 5.1 (built into Windows). PowerShell 7 and macOS/Linux are not supported.
- **Location permission** for full Wi-Fi details on Windows 11 (Settings → Privacy & security → Location, including "Let desktop apps access your location"). Without it, Windows hides access point details from apps.
- Microsoft Edge WebView2 Runtime for the Browser tab (normally already installed).
- Some features work better when run as administrator.

## Running it

You can run it either as a script or as an exe. Both use the same code and the same `Data` folder.

**As a script:**

```powershell
# downloaded files are marked as coming from the internet; unblock them once
Get-ChildItem -Recurse | Unblock-File
.\Network_tool.ps1
```

Depending on your execution policy, you may need to allow the script to run.

**As an exe:**

```powershell
.\Build-Exe.ps1
```

This builds `NetworkTool.exe`, which you can pin to the taskbar. See the warning at the top about execution policy. The exe unpacks the code to `%LOCALAPPDATA%\NetworkTool\app` and checks those files every time it starts.

The exe is built on your own PC; no prebuilt exe is published.

### Code signing (your own certificate)

`Build-Exe.ps1` signs `NetworkTool.exe` with a self-signed code-signing certificate that it creates for your Windows user on that PC.

- **First build:** the certificate "Network tool local build (user@PC)" is created, valid for 5 years, with a private key that cannot be exported. Windows asks once whether to install (trust) it, for your user only. Answer **Yes**.
- **Later builds,** including the automatic rebuild after an update, reuse the same certificate. The automatic rebuild never creates a certificate or asks anything; on a PC without one, the exe is built unsigned and still works.
- **Check it:** right-click `NetworkTool.exe` → Properties → Digital Signatures, or run `Get-AuthenticodeSignature .\NetworkTool.exe`.
- **Build without signing:** `.\Build-Exe.ps1 -NoSign`

What signing does and does not mean:

- It shows that the exe was built on that PC and has not been changed since.
- It is **not** a publisher certificate from a certificate authority. It is trusted only by your user on that PC, and every PC that builds the exe gets its own certificate.
- It does not change the execution-policy warning at the top.
- Because your user trusts the certificate, any program running as your user could also use it to sign files that your PC would then trust. That program would already be running as you, so the extra risk is small, but you should know about it.
- To remove it, open `certmgr.msc` and delete "Network tool local build" from Personal, Trusted Root Certification Authorities and Trusted Publishers.

## Your data

- Everything the tool stores (settings, device labels, history, backups) is kept in the `Data` folder next to the script. That folder is never committed to Git.
- Secrets in the settings (webhook URLs, tokens, passwords) are encrypted with Windows DPAPI, so only your Windows user on that PC can read them.
- The tool connects to the internet for: speed tests, public IP and location lookup, update checks against this repository on GitHub, and any notification services you set up yourself.

## Updates

About 20 seconds after it starts, and then once a day while it runs, the tool checks this repository's latest GitHub release. If there is a newer version, it asks before doing anything.

- **Yes:** downloads the release, keeps a backup of the old files in `Data\backups`, and restarts. The exe is rebuilt (and signed, if the PC has the certificate) before it starts again.
- **No:** asks again next time.
- **Cancel:** skips that version.

If your copy is a `git clone`, it updates with `git pull` instead. You can turn update checks off in Settings.

## Status

Work in progress, maintained in my spare time and with no guarantees. Issues and suggestions are welcome, but I may not get to them.
