Network tool
============

Run:      .\Network_tool.ps1
Options:  -Interval 15            seconds between discovery scans (default 30)
          -ProbeHost 8.8.8.8      host for the "Internet" latency graph (default 1.1.1.1)
          -WebView2Dir <folder>   use WebView2 DLLs you already have
          -NoSweep / -NoPublicIP  start with ping sweep / public IP lookup off

First run, if the files came from a download or zip:
          Get-ChildItem -Recurse . | Unblock-File

Tabs:     Topology     LAN map, live latency per device, throughput graph
          Speed + loss Native test: idle latency, download, upload, latency under load,
                       then packet loss + jitter to the internet and to your gateway
          Speedtest    https://www.speedtest.net/   (Edge / WebView2)
          Packet loss  https://packetlosstest.com/  (Edge / WebView2)
          Log          everything the tool and its background workers report

Edge tabs need two things:
  1. The Edge WebView2 Runtime (already on Windows 11 and most Windows 10 PCs).
  2. A few wrapper DLLs, downloaded once from the official Microsoft.Web.WebView2
     NuGet package into .\Libs\WebView2 when you press "Download components"
     in the tab. Until then each tab offers "Open in Edge instead".

While a web test tab is open, scans and live pings pause (toolbar option), so the
tool's own traffic does not disturb speed and packet-loss results.

Layout
------
Network_tool.ps1            window, timer, event wiring
Modules\NetTool.Core        logging, background workers, null-safe helpers, IP math
Modules\NetTool.Models      data factories (every property has a non-null default), shared state
Modules\NetTool.Discovery   adapters, ping sweep, ARP (with arp -a fallback), public IP, merge
Modules\NetTool.Resolver    device names: router DNS, system DNS, mDNS, NetBIOS
Modules\NetTool.Live        per-device ping stats, throughput, online/offline state
Modules\NetTool.Layout      nodes, lines, captions, detail text (no drawing)
Modules\NetTool.Render      GDI+ drawing of the map and the live panel
Modules\NetTool.Web         Edge (WebView2) tabs, component download, fallbacks
Modules\NetTool.Speed       test engine (parallel HTTPS streams + ICMP statistics)
Modules\NetTool.SpeedTab    the Speed + loss tab: cards, graphs, start/stop

Speed test servers
------------------
speed-servers.json lists the download/upload servers. Before each phase every server is
probed in parallel and the fastest ones that answer are used, falling back to the next one
when a transfer fails (HTTP 403, timeouts). Add or remove entries freely; "up" is optional.
The Log tab shows which servers answered and which were blocked.


LAN details (added)
-------------------
Tab "LAN details": adapter facts (link speed, MTU, gateway, DHCP server, DNS, Wi-Fi SSID/channel/signal),
plus a table of every device: name, vendor, "looks like" guess, MAC, open ports, UPnP model, ping, loss,
OS hint. Buttons: Rescan ports + UPnP, Copy table, Export CSV.

Where it comes from:
 - Ports: TCP connect probe of ~25 common ports per device (run after scans, at most every 150 s).
 - UPnP: SSDP discovery, then the device description XML (friendly name, maker, model).
 - Vendor: small built-in MAC prefix table. For full coverage put the IEEE list next to
   Network_tool.ps1 as oui.txt (the "AA-BB-CC   (hex)   Vendor" format from standards-oui.ieee.org).
 - "Looks like" is a guess from vendor, ports and UPnP; treat it as a hint.
Topology cards now show the guess (or vendor) instead of the MAC, and unnamed devices take their UPnP
name or vendor. The Intel probe also pauses while a speed test runs.
Only scan networks you are allowed to scan.


Retro terminal theme (added)
----------------------------
Green-phosphor look: black background, monospace font (Consolas, else Lucida Console / Courier New),
square boxes, inverse-video "[ Tab ]" buttons, CRT scanlines on the topology and stats panels, and a
blinking cursor on the status line. All colours live in Modules\NetTool.Theme.psm1 (Palette table), so an
amber or white-on-blue variant is a few hex values. The Edge/WebView2 tabs show the real websites and are
not themed.


AIKO.EXE assistant and tab strip (added)
----------------------------------------
Top right corner: a fixed-size box (380x158) with a moe "OS-tan" style mascot (original character): cat-ear
hoodie, twin tails with ribbons, an ahoge, hair clips, huge sparkly eyes, cat mouth with a little fang,
headphones with blinking lights, choker and a glowing badge, behind a HUD ring with falling code.
Green phosphor only. Drawn with anti-aliased vector shapes, then run through a CRT filter written in C#
(glow, ordered dithering, scanlines, flicker, rolling jitter band). She blinks, talks with a typewriter
speech bubble, changes expression (cat smile / ^^ grin / sparkle eyes / @@ dizzy swirls) and reacts to tab
changes, scans, devices joining/leaving and speed tests. Pure decoration.
Quips: Modules\NetTool.Assistant.psm1 ($script:Quips). Character shapes: Modules\aiko.json (grouped vector shapes with grey levels and gradients; loaded by the Assistant module).
Troubleshooting: the Log tab shows "Assistant ready" and "Assistant: first paint ok". If drawing fails the
box itself shows the error text in red.
Tabs are a strip of "[ Name ]" buttons that size to their text and follow renamed/added tabs
(change a TabPage .Text and the button updates within a quarter second).


Monitoring features (added)
---------------------------
New tabs: Health, Path and Wi-Fi. Everything below is saved in the Data folder next to Network_tool.ps1
(created on first run): devices.json, services.json, speed-history.csv, outages.csv, alerts.log.

Health tab
 - Status boxes for router / internet / DNS plus a plain-language verdict ("is it me, my router or my ISP?").
 - Outage timeline for the last 24 h (one column per minute: green ok, amber some loss, red no answer)
   and a list of outages with start time and duration (also appended to Data\outages.csv).
 - DNS health every 60 s: timed lookups against your DNS servers, the router, Cloudflare, Google and Quad9,
   plus the Windows resolver.
 - Service checks every 60 s from Data\services.json (ping, tcp or http). "Edit services" opens the file
   in Notepad; changes are picked up on the next check. Example entries:
     { "Name": "NAS", "Type": "ping", "Target": "192.168.1.20" }
     { "Name": "Game server", "Type": "tcp", "Target": "example.com", "Port": 25565 }
     { "Name": "Intranet", "Type": "http", "Url": "https://intranet.local/" }
   "{GATEWAY}" as Target means your router.
 - Alerts list (new device joined, device left / back, MAC address changed - flagged as possible ARP
   spoofing when it is the router -, outages, services down/up, link speed changes, adapter errors,
   weak Wi-Fi). Warnings also pop up as Windows notifications (tray icon); untick "Desktop notifications"
   to stop them.
 - Speed + loss history chart and table.

Path tab
 - MTR-style trace: finds every hop with TTL-limited pings, then pings each hop once a second and shows
   loss, last/avg/best/worst, jitter and a 60-second graph per hop, with a verdict about where loss starts.

Wi-Fi tab
 - Current connection (SSID, BSSID, signal, channel, band, link rates) with one hour of history,
   nearby networks (scanned every 60 s while the tab is open, or with "Scan networks"),
   2.4 GHz channel crowding with a suggested channel, and per-adapter error/discard counters and link
   changes since the tool started.

LAN details additions
 - Double-click a device to give it your own name; the label is used on the topology map too and is
   kept in Data\devices.json together with when the device was first seen.
 - Risk column flags Telnet, FTP, RDP, VNC, SMB, MQTT, RTSP and router admin over plain HTTP.
 - Router UPnP port forwards are listed in the top block (read from the router over UPnP).

Scheduled speed + loss test
 - Runs automatically once every 24 hours, the first time 24 hours after the tool was launched.
   Change the interval with -SpeedTestHours (e.g. -SpeedTestHours 12). "Start test" on the
   Speed + loss test tab still runs it manually at any time. Every finished test (manual or scheduled)
   is added to Data\speed-history.csv.

Export
 - "Export PNG" also works on the Health, Path and Wi-Fi tabs.


Tray mode, 30-day history and ISP report (added)
-------------------------------------------------
Tray mode
 - Minimizing the window hides it to the system tray; monitoring, the outage timeline and the daily
   speed test keep running. Double-click the tray icon to bring the window back.
 - Right-click the tray icon: Open, Run speed + loss test now, ISP report, Start with Windows (minimized),
   Minimize to tray (untick to minimize to the taskbar as usual), Exit.
 - "Start with Windows" puts a shortcut in your Startup folder that runs the tool hidden with
   -StartMinimized. Untick it to remove the shortcut.
 - Closing the window with X also hides it to the tray (untick "Close button keeps it running in the
   tray" in the tray menu to make X exit). To quit, right-click the tray icon and choose Exit.

30-day history
 - Every minute is written to Data\history\yyyy-MM-dd.csv (pings answered/lost and total latency for
   router and internet, DNS results). Files older than 30 days are deleted at startup.
 - At startup the saved files are loaded in the background; the 24 h outage timeline is refilled, so a
   restart does not wipe it.
 - Health tab: "Last 30 days" table (availability, down minutes, loss, latency, router loss, DNS failures)
   and an "Hour of day" grid for the last 7 days that shows patterns such as evening slowdowns.

ISP report
 - Health tab -> "ISP report" (or the tray menu). Choose 1-30 days; the first time it asks for your
   subscribed speed (e.g. 500/500), saved in Data\settings.json (edit or delete that file to change it).
 - Saves a PNG and a TXT with the same name: availability, outages (count, total, longest), packet loss
   and latency to router vs internet, speed tests against the subscription, a verdict on whether the
   problem is local or on the ISP side, daily table, hour-of-day grid, outage list, speed tests and the
   current Path verdict if a trace is running.


Network checks (added)
----------------------
Health tab -> "Network checks" section; runs about a minute after start and then every 5 minutes
("Run checks" runs it now). Problems also raise alerts.
 - DHCP servers: sends one DHCP "discover" (no address is taken) and lists every server that answers.
   More than one = rogue DHCP (e.g. a second router plugged in the wrong way). Also alerts when the
   adapter's DHCP server changes. If Windows Firewall blocks the replies, the check just shows the
   adapter's DHCP server instead.
 - Duplicate IP: Windows "IP address conflict" events from the last 24 h, plus addresses that flip
   between two MAC addresses during scans (two devices claiming one IP).
 - DNS answers genuine: one.one.one.one and dns.google must resolve to their real addresses through
   your DNS servers (else possible DNS hijacking), and a random non-existent name must return
   "not found" (else your DNS redirects typos to a search/ad page).
 - Captive portal / interception: Microsoft's and Google's connectivity test URLs must return their
   expected answers (else a login page or web filter is in the way).
 - Proxy and VPN: reports a system/WinHTTP proxy or an active VPN adapter, since both change what the
   tests measure.
 - Clock: offset against time.cloudflare.com (fallback time.windows.com / pool.ntp.org). Over 2 s is a
   warning, over 30 s an error (HTTPS, VPN and sign-ins can fail).
 - Path MTU: largest packet that reaches the probe host unfragmented (every 6 h and on "Run checks").
   1500 is normal, 1492 typical for PPPoE, lower usually means a VPN/tunnel.
 - Router WAN (UPnP): connection status, WAN uptime, line rate, WAN IP. Uptime going backwards raises a
   "router WAN connection restarted" alert; a private WAN IP means your ISP uses CGNAT.
