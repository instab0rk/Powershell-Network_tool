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


ARP poisoning and Wi-Fi security (added)
----------------------------------------
ARP poisoning (Health tab -> Network checks, after every scan)
 - Flags a MAC address that answers for several IP addresses. If one of them is the router, that is
   reported as FAIL "router impersonated": a device is very likely intercepting traffic (ARP spoofing).
   Otherwise it is a warning, since Wi-Fi extenders in bridge mode and VM hosts can do this legitimately.

Wi-Fi security (Wi-Fi tab -> Wi-Fi security, also listed under Health -> Network checks)
 - Wi-Fi encryption: rates your network (open / WEP = fail, WPA or TKIP = warning, WPA2-AES = ok,
   WPA3 / Enterprise = strong).
 - Evil twin: the first time it sees your network it remembers its access points (Data\wifi-aps.json).
   Later, an unknown access point with your network name is a warning; one with weaker security than
   yours is a FAIL (typical fake hotspot). After adding a mesh node or extender, press
   "Trust current access points" on the Wi-Fi tab.
 - Open / WEP networks nearby are listed so you can avoid them.
 - Nearby networks are now scanned every 5 minutes in the background (every 60 s while the Wi-Fi tab
   is open), so evil twins are noticed even when you are on another tab.


Tools tab (added)
-----------------
Pick a tool on the left; output appears on the right (Copy / Save / Clear below it, or the toolbar's
"Export TXT"). Right-click a device on the LAN details tab for shortcuts: Rename, Wake-on-LAN, Port scan,
Trace path, LAN speed test, Capture traffic, Copy IP.
 - Wake-on-LAN: pick a device (offline ones from earlier scans are listed too) or type a MAC, press
   Wake up. The device must have Wake-on-LAN enabled in BIOS/UEFI and the network adapter.
 - Port scan: top 100 common ports, 1-1024, all, or your own list (e.g. 22,80,443,8000-8100). Shows the
   service banner, HTTP server header or TLS certificate (issuer, expiry) for each open port.
   Only scan devices you own or are allowed to test.
 - DNS lookup: A, AAAA, CNAME, MX, TXT, NS, SOA, SRV, PTR through the Windows resolver, your DNS servers,
   the router, Cloudflare, Google or Quad9 - or compare them all. An IP address gives a reverse lookup.
 - IP / domain info: reverse name, network/ASN (Team Cymru), registry owner and abuse contact (RDAP) for
   IPs; registrar, dates, status and name servers for domains.
 - Subnet calculator: network, broadcast, host range, size and type for 192.168.1.10/24 or
   192.168.1.10 255.255.255.0.
 - LAN speed test: run the tool on two PCs. On one press "Start server" (allow PowerShell through Windows
   Firewall when asked), on the other enter the first PC's IP and press "Run test". Measures both
   directions over TCP port 5201.
 - Wi-Fi walk test: name the spot, press "Measure here" (~10 s), move, repeat. Table of signal, link rate,
   channel, router/internet latency and loss per spot; saved to Data\walktest.csv.
 - Packet capture: uses Windows' built-in pktmon (needs administrator - "Restart as administrator"
   reopens the tool elevated). Optional filter by IP and/or port, 10 s - 5 min, saved as .pcapng in
   Data\captures for Wireshark. Captures can contain private data.


Settings, phone alerts, change log, ping graph, more checks, daily summary (added)
-----------------------------------------------------------------------------------
Settings tab
 - Every option in one place, saved in Data\settings.json: probe host, scan interval, speed-test
   interval, subscribed speed, ping graph targets, tray behaviour, start with Windows, desktop
   notifications (minimum level, quiet hours), which alert types notify you, phone alerts and the
   daily summary. "Save and apply" takes effect immediately. Launch parameters (-Interval, -ProbeHost,
   -SpeedTestHours) still work and override the saved value for that run.

Phone alerts (Discord and ntfy)
 - Discord: Server settings > Integrations > Webhooks > New webhook > Copy URL, paste in Settings.
 - ntfy: install the ntfy app, subscribe to a long, hard-to-guess topic, paste https://ntfy.sh/<topic>
   (optionally an access token for a protected topic / your own server).
 - Use "Test Discord" / "Test ntfy". Alerts are batched (at most one message per 15 s); critical
   alerts get high priority on ntfy. Quiet hours hold back everything except critical alerts.

Change log
 - Tracks public IP, gateway, DNS servers, DHCP server, Wi-Fi network and access point, also across
   restarts (Data\last-state.json). Changes appear on the Health tab, in Data\changes.log, and as alerts.

Ping graph tab
 - Pings several targets once per second side by side ("router" = your router). 5 min / 30 min / 1 h
   from per-second data, 24 h from per-minute data. Red bars = lost pings. "Add first ISP hop" adds the
   first public hop from the Path tab. Loss on the router row at the same time as on the internet rows
   means a local problem; loss only on internet rows means the ISP or beyond.

New network checks (Health tab)
 - IPv6: whether you have IPv6, whether it actually works, public IPv6 address, IPv6 vs IPv4 latency.
 - PC security: Windows Firewall per profile, network profile (Private/Public), SMBv1, Remote Desktop,
   file sharing / discovery allowed on Public networks, Microsoft Defender status and signature age.
 - HTTPS interception: follows the certificate chains of google.com, microsoft.com, cloudflare.com and
   github.com to their roots; a root that is not from the public root programme means something
   (antivirus, company proxy or malware) is decrypting HTTPS.

Daily summary
 - Every day at the chosen time (default 08:00): yesterday's availability, outages, speed tests, new
   devices, alerts, changes and open issues - as a Windows notification, to Discord/ntfy, and in
   Data\daily-summaries.log. "Send daily summary now" in Settings sends it immediately.

HOSTNAMES (why a device can show another device's name)
  Names come from four sources: mDNS and NetBIOS (the device answers itself) and
  router DNS / system DNS (the router's DHCP lease table). The tool now prefers
  the device's own answer. Router DNS can still hold an old lease name for an IP
  (e.g. a phone that had the IP before your Xbox). When a DNS name contradicts the
  device's own UPnP name or MAC vendor (an "iphone" name on a Microsoft MAC), the
  UPnP name is shown instead, marked "(DNS name stale)", and the DNS name is listed
  under "Note" in the topology details. Double-click a row to set your own label.
  Game consoles (Xbox, PlayStation, Nintendo) are now recognised as such.

UPTIME (topology details)
  Click a device to see an "Uptime" block:
    device:   real uptime, when the device reports it
              - this PC: Windows boot time
              - router: SNMP if it answers, plus WAN link uptime over UPnP
              - other devices: SNMP sysUpTime (one read-only query with the
                standard "public" community, sent only for the device you click).
                Printers, NAS boxes, managed switches and many routers answer;
                phones, consoles and TVs normally do not ("not reported").
    online:   how long the device has answered pings without a drop-out
              (3 lost pings in a row = down), measured by the tool itself
    watched:  how long the tool has watched it, availability % and drop-outs
  Devices that ignore ping (sleeping phones, some consoles) will show as down.

NETWORK CHANGES
  Every 2 s the tool compares the active adapters (IP, subnet, gateway). When they
  change (other Wi-Fi network, cable plugged in, VPN up/down) and stay changed for
  3 s, it:
    - logs/alerts "Network changed: old -> new"
    - drops the old network's live stats, ports/UPnP info, public IP and checks
    - rescans at once, then re-runs Intel, Wi-Fi and network checks (~30 s)
    - learns the new network quietly (no "new device" flood, no false
      "router MAC changed" or "DHCP server changed" alerts)
  Inventory, labels and 30-day history are kept.
  Switching Wi-Fi between networks with the SAME addresses (router <-> extender)
  only triggers a rescan and refresh, since the LAN itself is the same.

LINK STATUS (topology)
  Top right of the topology shows every physical adapter, e.g.
    LINK [Ethernet: cable not connected] [Wi-Fi: connected 866.7 Mbps]
  Green = connected, amber = not connected / cable unplugged / Wi-Fi turned off /
  adapter disabled. With nothing connected a red "NO NETWORK CONNECTION" box
  explains why. Pulling or plugging a cable, and turning Wi-Fi off or on, also
  raise alerts. Checked every 5 s (Get-NetAdapter + netsh wlan radio state).

SPEED TAB: QUALITY, BUFFERBLOAT, PLAN
  "Good enough for..." turns the test into verdicts (video calls, gaming, 4K/HD
  streaming, browsing, uploads) with the numbers behind each.
  Bufferbloat: idle vs loaded latency for download and upload separately, each
  graded A+..F (A = calls/games stay smooth while the line is busy; C or worse:
  turn on SQM / Smart Queue / QoS in the router).
  Your plan: set "Subscribed download / upload speed" in Settings; every test is
  shown as % of plan, plus how many tests in 30 days reached 80 % of it.

TOOLS: CONNECTIONS, OPEN PORTS, FIX-IT
  Connections (this PC): every program's connections with server name, network
    owner (ASN, via Team Cymru) and country. Per-program data rates are not shown
    (Windows only exposes those with admin-level tracing).
  Open ports (this PC): listening TCP/UDP ports per program, whether other devices
    can reach them, and whether the firewall allows them in. Sensitive services
    (RDP, SMB, VNC, WinRM, databases ...) open to the LAN are flagged.
  Fix-it: quick diagnosis, flush DNS, renew IP, release + renew, restart adapter,
    reset Winsock/TCP-IP. Disruptive actions ask first; some need admin.

DEVICE TIMELINE (tab)
  One bar per device: when it was on the network, per minute, last 24 h or 7 days.
  Blank = the tool was not running. Saved in Data\presence (31 days).

WI-FI TAB: CHANNEL PLANNER + ACCESS POINT COMPARISON
  Channel planner: crowding per channel on 2.4 GHz (1/6/11) and 5 GHz (80 MHz
  blocks), your router/extender marked, and which channels to move to.
  Access point comparison: signal, link rate, router/internet ping and loss and
  speed tests per access point (router vs extender), measured during normal use
  and saved in Data\ap-stats.json, with a verdict. "Reset AP comparison" clears it.

COLOUR THEMES
  Settings -> WINDOW -> Colour theme, or tray menu -> Colour theme:
  green, amber, blue, white phosphor. AIKO is recoloured too. The tool restarts
  to apply it.

GAMING: NAT TYPE + GAME SERVER PING (Tools tab)
  NAT type (gaming): asks public STUN servers how your router maps UDP (cone vs
  symmetric), checks UPnP on the router, double NAT (private address on the WAN
  side or right after the router) and CGNAT, and translates it into the likely
  Xbox NAT type (Open / Moderate / Strict) with fixes.
  Game server ping: TCP handshake time and jitter to Xbox network, PSN, Steam,
  Epic, Battle.net, Riot, EA and AWS regions (Stockholm, Frankfurt, Ireland ...).
  Add your own servers as host:port.

SERVICE DISCOVERY (mDNS / Bonjour)
  Every 5 minutes the tool asks the LAN which services exist (AirPlay, Chromecast,
  printers, Spotify Connect, HomeKit, Matter, Sonos, Hue ...). Names a device
  announces itself ("Living Room TV") beat router DNS names; types and models
  are shown in LAN details ("Services (mDNS)") and the topology details.

FULL VENDOR DATABASE
  About 30 s after start the official IEEE manufacturer list is downloaded to
  Data\oui.tsv (Wireshark's list as fallback) and refreshed every 60 days.

IOT CHECK (Health tab)
  Smart-home gadgets on the same network as your PCs are listed with what makes
  each risky (Telnet, open camera streams, unencrypted MQTT, ports opened to the
  internet via UPnP). Advice: put them on a guest / IoT network.

PHONE DASHBOARD
  Settings -> PHONE DASHBOARD -> enable (or tray menu -> Phone dashboard ->
  Enabled). Then tray -> Phone dashboard -> Copy link, and open it on a phone on
  the same Wi-Fi: http://<PC IP>:8787/<secret key>. Read-only: status, router and
  internet ping, link/Wi-Fi, latest alerts, last speed test, devices. Only
  local-network addresses get an answer. The first time, Windows asks whether
  PowerShell may accept connections: allow it for PRIVATE networks.
  /<key>/json gives the same data as JSON.

PER-DEVICE ALERTS
  LAN details -> right-click a device -> "Alert me when it comes online" /
  "... goes offline" (offline after 2 minutes away). Alerts go to the desktop and
  to Discord / ntfy like other warnings.

KEYBOARD SHORTCUTS (F1 shows them)
  F5 scan, Ctrl+E export, Ctrl+T speed test, Ctrl+1..9/0 tabs, Ctrl+L log,
  Ctrl+H health, Ctrl+D LAN details, Ctrl+M tray, Ctrl+R rename device.

BACKUP / RESTORE
  Settings -> "Back up..." saves settings, labels, inventory, history, timeline and
  Wi-Fi data as one zip. "Restore..." loads one (the current data is saved to
  Data\backups first) and restarts the tool. Use it to move to a new PC.

VPN LEAK TEST (Tools tab)
  Connect your VPN, then Tools -> VPN leak test -> Run test. Compares the IPv4 and
  IPv6 addresses the internet sees, and the DNS resolvers that answer for you,
  with your own ISP (read from the router over UPnP). Flags IPv4 bypass, IPv6
  leaks and DNS leaks. Browser WebRTC leaks are not covered.

WEBSITE / CERTIFICATE WATCH (Health tab)
  "Watch a website..." adds two checks to services.json: the HTTPS certificate
  (days left, trusted or not) and the domain registration expiry (RDAP; some
  registries such as .no do not publish it). Checked every 6 hours; warns
  Settings -> "Warn this many days before ..." (default 21) days ahead.
  Manual entries: {"Name":"Cert example.com","Type":"cert","Target":"example.com","Port":443}
                  {"Name":"Domain example.com","Type":"domain","Target":"example.com"}

FLOOR-PLAN HEAT MAP (Tools -> Wi-Fi walk test)
  "Load floor plan..." (photo or drawing of your home). Click where you stand, then
  "Measure here"; repeat in each room. Signal is shown as a colour map (red weak,
  green strong) estimated between spots. "Save heat map PNG" exports it. Saved in
  Data\floorplan.* and Data\walkmap.json.

INVENTORY EXPORT (LAN details)
  "Export inventory..." saves every known device (online and offline, with labels,
  vendor, type, ports, risks, services, first/last seen) as an HTML network map
  (topology tree, network facts, sortable table) or as CSV.

AIKO REACTS
  AIKO now comments on events as they happen: new or watched devices, outages and
  recoveries, cable/Wi-Fi changes, security alerts, failing services, and the
  results of each speed test.

WINDOW SIZE AND SCALING
  The window opens as large as the screen it starts on (windowed, taskbar visible).
  Everything scales with the window and the Windows display scaling: text, buttons,
  lists and all drawn pages (topology, health, speed, graphs, AIKO). The tool is
  DPI aware, so text stays sharp at 125 / 150 / 200 %. Scale is re-applied when you
  finish resizing, maximize or restore. On ultrawide screens the content stays
  about 16:9-wide and centred; the sides show plain background. The toolbar and
  the tab buttons wrap onto extra rows when space runs out.

SEARCH (LAN details)
  Type in "Search" (or press Ctrl+F): every word must appear somewhere in the row -
  name, IP, MAC, vendor, type, ports, services. Esc clears.

SLEEP AWARENESS
  A gap of more than 45 s between the tool's timer ticks is recorded as "PC asleep"
  (Data\sleep.csv). Outages open at that moment are closed quietly, and for 90 s
  after waking (while the network reconnects) outage, device and adapter alerts are
  only logged. Health -> outage timeline shows a "PC asleep" lane.

ROUTE WATCH (Path tab)
  Every 15 minutes a quick traceroute to the internet probe host and to 8.8.8.8.
  An alert is raised when the route changes to one not seen in the last 12 checks
  (load-balanced ISPs alternate between routes), and when packet loss starts at a
  hop and continues to the destination. History: Data\routes.log.

EVENTS TAB
  One zoomable timeline of the last 7 days: internet / router / DNS outages, PC
  asleep, network and cable changes, Wi-Fi, devices, speed tests, security and
  service alerts (from alerts.log, outages.csv, sleep.csv and the speed history).
  Buttons pick 1 h - 7 days and pan; the mouse wheel zooms around the pointer;
  hover a mark for details. Export PNG works here too.

IP PLANNER (Tools)
  An ASCII map of your /24: router, this PC, devices online / known offline, free
  addresses inside and outside the DHCP pool. Enter your router's real DHCP range
  under Settings -> IP PLANNER (otherwise it is estimated). Lists the devices that
  should keep the same address (consoles, printers, NAS, cameras, servers, devices
  you named) with the DHCP reservation to make in the router.

ROUTER INFO (Tools)
  From UPnP: name, maker, model, firmware (when published), internet IP, connection
  status and uptime, NAT, WAN link type and speed, WAN traffic counters, port
  forwards; plus where the admin page answers. "Open admin page" opens it.

HOME ASSISTANT / MQTT / PROMETHEUS
  Settings -> HOME ASSISTANT / MQTT: broker address, optional user/password, then
  "Test MQTT". With auto-discovery on, a device "Network tool <PC name>" appears in
  Home Assistant with sensors for router / internet ping and loss, devices online,
  Wi-Fi signal, last speed test, public IP, status and an "Internet" connectivity
  sensor. State JSON: <base topic>/<pc name>/state (retained). Plain MQTT (1883)
  only; no TLS.
  Prometheus / Grafana: with the phone dashboard on, scrape
  http://<PC IP>:8787/<key>/metrics (nettool_ping_ms, nettool_loss_percent,
  nettool_internet_up, nettool_devices_online, nettool_link_up, ...).

BLUETOOTH SCAN (Tools) AND BLUETOOTH WATCH (Settings)
  Listens for Bluetooth LE advertisements (15/30/60 s) and, optionally, runs a
  classic Bluetooth inquiry (about 8-10 s). Shows each device with signal (dBm),
  name, maker and what it is, plus the devices paired with this PC. Flags:
  - pop-up spam attacks (Apple "AirPods nearby", Windows Swift Pair, Google Fast
    Pair, Samsung) as sent by Flipper Zero and similar gadgets;
  - names of known hacking gadgets (Flipper, ESP32 Marauder, Ubertooth, ...);
  - trackers: AirTag / Find My separated from its owner, Tile, SmartTag, Chipolo;
  - a device using the name of one of your paired devices with another address.
  Settings -> BLUETOOTH WATCH runs a 15 s listen every N minutes and raises alerts
  (category "Security and network checks"); a separated Find My tracker seen in
  3 checks in a row gets a stronger warning.
  Limits: needs a Bluetooth adapter that is turned on. Windows can only listen -
  it cannot see Wi-Fi-style "Bluetooth networks", and nothing is ever connected
  to or paired. Phones and AirTags change their address every 10-15 minutes, so
  one device can appear several times. Only a hint, not proof: a tracker found
  once on a bus is normal; one that follows you for hours is not.

DATA PER NETWORK (Data\Networks)
  Everything the tool remembers about a network lives in its own folder:
    Data\Networks\Wi-Fi - <network name>\
    Data\Networks\Ethernet - router <router IP> (<router MAC>)\
  Wi-Fi is told apart by its name (SSID), a cable connection by the router's MAC
  address. When both are connected, the cable wins (Windows uses it too). VPN and
  virtual adapters are ignored.
  Per network: devices.json (known devices, labels, watches), outages.csv,
  alerts.log, changes.log, speed-history.csv, history\, presence\ (device
  timeline), trusted access points, AP comparison, route log, walk test, floor
  plan and heat map.
  Shared by all networks (stay in Data): settings.json, services.json (site
  watch), sleep.csv, oui.tsv, daily-summaries.log, backups\, captures\.
  Each folder has a network.json saying which network it is, so you can rename
  the folders as you like. Switching networks switches the folder within a few
  seconds; the window title shows which network's data is in use. "Open data
  folder" (Health tab) opens the current network's folder.
  Upgrading: the first time, the existing files in Data are moved into the
  folder of the network the PC is on at that moment.

QUICK COMMANDS (Tools)
  Everyday Windows network / IT commands with their output in the tool. Pick one,
  fill in Target (host, IP, web address or name) when asked, press Run or Enter.
  Stop ends long ones (ping -t, pathping, tracert). The line under the boxes shows
  what the command needs and the exact command that runs.
  IP:     ipconfig /all, /flushdns, /displaydns, /release + /renew (asks first),
          /registerdns, Get-NetIPConfiguration, Get-NetAdapter, netsh ipv4 config,
          getmac, arp -a, route print
  DNS:    nslookup (optional server), Resolve-DnsName (A/AAAA/MX/TXT/SRV/...),
          DNS servers per adapter
  Test:   ping, ping -t, tracert, pathping, Test-NetConnection (TCP port), curl -I
          (HTTP headers), nbtstat -A, w32tm time offset
  Conn:   netstat -ano, netstat -e -s, WinHTTP proxy
  Wi-Fi:  current Wi-Fi, saved profiles, saved password of a profile (admin),
          driver capabilities, wlanreport (admin, opens the HTML report)
  PC:     whoami /all, systeminfo, query user, tasklist /svc, net use, net share,
          time sync status
  Domain: gpresult /r, dsregcmd /status, klist, nltest /dsgetdc, net user /domain
  Custom: any cmd.exe or PowerShell command line.
  "Open" row: Network connections, Network settings, Device Manager, Services,
  Event Viewer, Firewall, Internet options, Computer management, Resource
  Monitor, Remote desktop.
  Commands marked "needs administrator" only work when the tool runs as admin.

GO TO ANYTHING (Ctrl+L)
  Type a few letters to jump to a tab, a tool, a quick command, a device (by
  name, IP, MAC or vendor) or an action (scan, speed test, export, restart as
  admin ...). Up/Down choose, Enter goes, Esc closes. The Log tab moved to Ctrl+G.
  Ctrl+L works anywhere in the window: in text boxes, output boxes and the web tabs.
  Settings are searchable too, also by words that are not in the label
  ("notifications", "alerts", "autostart", "dark", "plan", "vlan", "home
  assistant" ...): Enter opens the Settings tab, scrolls to the option, puts the
  cursor in it and flashes the row for about 3 seconds. The Settings buttons
  (Test Discord, Back up, Restore, Send weekly report now ...) are listed as actions.

CONNECT TO (right-click a device in LAN details)
  Web page (http / https), Remote Desktop, SSH (Windows Terminal if installed),
  shared folders in Explorer, and with the IP filled in: ping until stopped,
  traceroute, TCP port test, NetBIOS name, reverse DNS, HTTP headers, SNMP read.

DIAGNOSTICS BUNDLE (Tools)
  One zip for IT support or the ISP: summary (connection, current problems,
  outages, speed tests, alerts), ipconfig /all, routes, ARP, DNS lookups, pings to
  router / internet, traceroute, Wi-Fi details and driver, proxy, adapters, plus
  outages.csv, speed-history.csv, alerts.log, changes.log, routes.log. Contains IP
  and MAC addresses of your network.

ISP REPORT (Tools)
  Printable HTML (Ctrl+P -> PDF) for 7 / 14 / 30 / 60 days: availability per day,
  internet outages while the router answered (home-network problems and sleep are
  left out), all speed tests compared with the plan from Settings. Saved in
  Data\Networks\<network>\reports\.

PROGRAMS USING THE NETWORK (Tools)
  Live, every 2 s: programs with TCP connections, number of hosts, countries of
  the other ends; as administrator also download / upload per second and in total
  per program (TCP over IPv4 only - UDP such as video calls and QUIC is not seen).

NETWORKS SEEN (Tools)
  All folders in Data\Networks side by side: last seen, devices, speed of the last
  10 tests, internet outages in 30 days, days of history.

WHAT THE INTERNET SEES (Tools)
  Your public IP in Shodan InternetDB (free, no key): open ports, software and
  known vulnerabilities seen by internet-wide scans (can be days old), next to the
  router's UPnP port forwards. Needs internetdb.shodan.io reachable.

SHARED FOLDERS (Tools)
  Devices with SMB (port 445), their shares (net view) and whether this PC can open
  them (read only, with your Windows login or as guest).

DNS FILTERING TEST (Tools)
  Ads, trackers and phishing / malware test domains through your DNS, compared
  with Cloudflare 1.1.1.1: shows whether the router / Pi-hole / AdGuard / Quad9
  filters them, and warns when normal sites are blocked.

SNMP (Tools)
  SNMP v2c, read-only: system, uptime, interfaces (state, speed, traffic,
  errors), storage use, printer toner / ink and state. "Find SNMP devices" asks
  every device with the community name you typed (default public).

WI-FI QR CODE (Tools)
  Saved networks from Windows; "Get saved password" reads it (usually needs admin)
  or type it. Makes a QR code phones join by scanning; Save PNG for printing.

OTHER SUBNETS / VLANS (Settings)
  Extra ranges (e.g. 192.168.20.0/24) are ping-swept through the router on every
  scan and shown as their own group in the topology ("VLAN ..."). No MAC
  addresses across a router, so no vendor from MAC there.

WEEKLY REPORT (Settings)
  Last 7 days to Discord / ntfy on the chosen day and time: availability, ISP
  outages, router / Wi-Fi dropouts, speed, new devices, devices not seen this week,
  open issues. Also kept in Data\Networks\<network>\weekly-reports.log. "Send
  weekly report now" in Settings sends one straight away.

COLOUR THEMES
  Amber is the default now (settings that still said the old default "green" are
  switched to amber once; pick green again if you want it). Themes:
  amber, green, blue, cyan, red (night-friendly), white - CRT phosphor with
  scanlines; synthwave (neon, light scanlines); solarized, nord, dracula - flat
  dark themes; paper - light theme for bright rooms. Settings -> WINDOW or the tray
  menu "Colour theme"; the tool restarts to apply it.

DEVICE GROUPS, ROOMS AND NOTES
  Double-click a device in LAN details (or right-click -> Edit details) to set its
  label, group (Family, Kids, Guests, IoT, Work ... or your own), room and a note.
  New columns Group / Room / Note; the search box filters on them ("kids",
  "kitchen"); shown in the topology details and in the inventory export.
  Settings -> DEVICE GROUPS: groups listed there get no join / leave alerts.

PINNED FAVOURITES
  Right-click a device (LAN details) or a tool (Tools list) -> Pin to the tray
  menu. Tray menu -> Pinned: devices with Show / Wake / Ping until stopped / Web
  page / Remote Desktop, and tools. Pinned items come first in Ctrl+L.

SCHEDULED TASKS (Tools)
  Run DNS filter test, internet exposure, shared folders, IPv6, hotspot check,
  device review, Wi-Fi log, Bluetooth scan, SNMP or a quick command on chosen
  days / times while the tool runs. Results: the tool's output, scheduled.log of
  the network ("Open results log") and an entry in the Events tab.

IPV6 OVERVIEW (Tools)
  This PC's IPv6 addresses (global / privacy / ULA / link-local), ISP prefix,
  default route, IPv6 DNS, privacy settings, connectivity tests, devices on the
  LAN using IPv6, and a verdict with common problems.

ROUTER LOGS (Settings -> ROUTER LOGS, Tools -> Router logs)
  Receives syslog (UDP 514 by default) from the router / access points: set the
  router's "remote log server" to this PC. Saved in Data\Networks\<network>\
  syslog.log, live view with filter in Tools, errors and worse as alerts (level in
  Settings), warnings and worse in the Events tab ("Router log" lane). Only
  messages from private (LAN) addresses are accepted.

WI-FI DROPS AND ROAMING (Tools)
  From Windows' WLAN event log: connects, disconnects and failures per day and per
  hour, the reasons Windows gives, and which access points (BSSIDs) were used.

LATENCY SPIKE HUNTER (Tools, always running)
  A spike = internet ping at least 3x normal and +60 ms. Each is saved
  (spikes.csv) with the likely cause: Wi-Fi / LAN (router ping spiked too), this PC
  busy (download / upload), speed test, roaming, weak signal, new device - or the
  internet side. Summary by cause and hour; "Lag spikes" lane in Events; an alert
  for 5+ spikes in 10 minutes (can be turned off).

HOTSPOT / CAPTIVE PORTAL CHECK (Tools)
  Detects a login page and opens it; tests DNS (network DNS, own DNS, DNS over
  HTTPS), outgoing TCP ports (via portquiz.net), UDP, says which VPN types will
  work, and whether other guests can see this PC.

CAPTURE SUMMARY (part of Tools -> Packet capture)
  Shown automatically after a capture ("Show a summary after capture"), or via
  "Summary of last capture" / "Summarize a file...". Reads .pcap / .pcapng (up to
  512 MB): protocols, top
  conversations / addresses / ports, DNS names, HTTPS server names (SNI) and
  unencrypted HTTP hosts.

ROUTER ADMIN BOOKMARK
  Per network (router.json): the admin page found by Router info (or set with
  "Edit bookmark..."), plus the router model from UPnP. Tray menu "Router admin
  page", Ctrl+L "router", Router info "Open admin page".

DEVICE SECURITY REVIEW (Tools)
  For every device: web page title / Server header, UPnP and SNMP description.
  Flags makers known for factory logins (when an admin interface is open - the
  "Risk" column in LAN details shows "factory login?" too), old software / firmware
  (Linux kernel series, MiniUPnPd, RomPager, Boa, old lighttpd / nginx / Apache,
  OpenSSL), copyright years, Telnet and HTTP-only admin pages. Never logs in.

AIKO
  Reacts to router log errors, lag spikes and scheduled tasks; idle lines follow
  the network's health (happy / worried / outage); a morning greeting after 06:00
  with how the night went (outages, new devices, lag spikes); Settings -> AIKO:
  "Quiet AIKO" only speaks up about warnings, problems and speed tests.

TOOLS LIST
  Grouped by where the tool's traffic goes, alphabetical inside each group:
    WI-FI TESTS     Wi-Fi walk test + heat map, Wi-Fi roaming test, Wi-Fi drops and roaming
    THIS PC         nothing leaves the PC: connections / open ports / programs of this PC,
                    Fix-it, IPv6 overview, subnet calculator, IP planner, packet capture,
                    diagnostics, ISP report, spike hunter, uptime, scheduled tasks ...
    LOCAL NETWORK   talks to your own devices: Wake-on-LAN, port scan, LAN speed test, router
                    info, shared folders, SNMP / switch / PoE, VLAN check, Bluetooth, device
                    security review, router logs
    INTERNET        talks to servers outside: DNS lookup, IP / domain info, NAT type, game
                    server ping, VPN leak test, what the internet sees, DNS filtering, DNS
                    benchmark, service board, MTU finder, hotspot check
  Drag the bar next to the list to make it wider or narrower.

QUICK COMMANDS TAB
  Quick commands has its own tab next to Tools (also via Ctrl+L or the Tools list,
  which jumps to the tab). Ctrl+E exports its output as text.

ADDRESS BAR
  Under the header, like a browser: < and > go back / forward through the tabs and
  tools you visited (also Alt+Left / Alt+Right and the mouse side buttons). The bar
  shows where you are: network > tab > the tool, setting, device or page inside it.
  Click it or press Ctrl+L to search (tabs, tools, settings, quick commands,
  devices, actions); results drop down under the bar. Enter opens, Esc goes back
  to the path.

ICON
  The window, taskbar button, tray icon and startup shortcut use the tool's own icon
  (a small network on a dark tile) drawn in the colours of the current theme. It is
  written to Data\icon-<theme>.ico. The tool has its own taskbar identity, so it is
  not grouped under PowerShell.

DEVICE ICONS
  Every device gets a small icon in the topology (top right of its box) and in LAN
  details (first column): PC, laptop, phone, tablet, watch, TV, speaker, game
  console, printer, camera, NAS, server, router, access point, switch, light,
  smart plug, thermostat / sensor, IoT gadget, other. Chosen automatically from
  what the tool knows (router, this PC, UPnP / mDNS model, vendor, name); pick your
  own in Edit details (double-click a device) -> Icon, or back to "Automatic".

MTU / FRAGMENTATION FINDER (Tools)
  "Don't fragment" pings of different sizes to the router, Cloudflare, Google and
  an optional host find the largest packet that gets through in one piece. Shows
  the interface MTUs, explains the result (1500 normal, 1492 PPPoE, lower =
  VPN / tunnel), detects "black hole" routers that drop big packets silently, and
  gives the router / netsh setting to fix it. Can be scheduled.

DEVICE UPTIME LEADERBOARD (Tools)
  From the device timeline (kept 31 days): per device the online share of the
  time the tool was running, time online, drops (online -> offline), the longest
  absence and when it was last seen, for 1 / 7 / 30 days, sorted by least online,
  most drops or most online. Always-on devices with many drops are marked "flaky".

SAVED NETWORKS (address bar)
  The drop-down in the address bar (after < > and the connected-network button) lists every network in
  Data\Networks, the connected one first ("* ... (connected)"). Pick another one
  to look at it while you are not connected - read-only, nothing is pinged:
    Topology        the map from the last visit (router, known devices, icons)
    LAN details     its known devices with labels, groups, rooms, notes
    Device timeline its saved timeline
    Health          its saved history (loads in the background) and outages
    Events          its alerts, outages, lag spikes and router log
  Ping graph, Path, Wi-Fi, speed tests, Tools and Settings stay on the connected
  network. The address bar says "(saved, not connected)" on the pages that show
  the saved network. Labels, groups, rooms, notes, icons and watches you edit
  there are saved in that network's folder. The "connected network" button (the
  active-network icon left of the drop-down) or picking the connected one returns
  to live data;
  connecting to the network you are viewing does that by itself.
WI-FI ROAMING TEST (Tools -> Wi-Fi roaming test)
  Press Start and walk through the house with the laptop. It pings the router 4 times a second
  and shows which access point (BSSID), band, channel and signal you are on. Every switch of
  access point (handover) is listed with how long the connection stalled: under 250 ms is
  smooth, over 1 s drops calls and games. Type where you are ("kitchen") and press Mark spot
  (or Enter) as you go. Everything is saved to Data\Networks\<network>\roaming-<time>.csv,
  which goes well with the floor-plan heat map.

VLAN / SEGMENTATION CHECK (Tools -> VLAN / segmentation check)
  Is the guest / IoT network really separated from the main one? Connect this PC to the guest
  network, pick the main network from the saved networks (its router and known devices are
  tested) and / or type IP addresses, and press Test. It only pings and tries a plain TCP
  connect to common ports - reachability, nothing more. Verdict: isolated, or how many devices
  can be reached. Can also be scheduled (Scheduled tasks; target = saved network name) and
  warns if the networks are not isolated.

WAKE SCHEDULE (Tools -> Wake-on-LAN and Scheduled tasks)
  "Wake + check it came up" sends the magic packet and waits up to 3 minutes for the device to
  answer ping (sends again after 30 s). In Scheduled tasks choose "Wake device" with the MAC or
  the device name as target, e.g. the NAS at 07:00 on weekdays. You get a warning alert if it
  did not wake up. Wake-on-LAN must be enabled on the device, and it usually has to be wired.

SWITCH PORT MAP (Tools -> Switch port map)
  For managed switches with SNMP v2c turned on (read-only community). Lists every port with
  state, speed, description and error counters, and which devices are plugged into it (the
  switch's MAC table matched with your known devices). Ports with many MACs are uplinks /
  other switches / access points; LLDP neighbours are named. Rising errors = bad cable;
  100 Mbps on a gigabit device often means a damaged cable.

POE WATCH (Tools -> PoE power, Settings -> POE WATCH)
  For PoE switches with SNMP (POWER-ETHERNET-MIB). Shows power budget and use and, per port,
  whether it powers a device, its class and (on Cisco) the watts. "Watch this switch" (or the
  settings) checks it every few minutes and alerts when a port stops delivering power (a camera
  or access point went dark), reports a fault, or the switch is near its power budget.
  Only scan and read switches you own.

TOPOLOGY: HOVER AND RIGHT-CLICK
  Hovering a device on the map shows its name, IP / MAC, vendor and type, and your own label,
  group, room and note. Right-click a device for the same menu as in LAN details (rename, edit
  details, pin, Wake-on-LAN, port scan, trace path, LAN speed test, capture, copy IP, Connect to,
  online / offline alerts). The panel on the right starts with a MY DETAILS block (label, group,
  room, note) for the clicked device.

APP USAGE BOX (top right, left of AIKO)
  Live view of what this tool itself uses, updated every second: download and upload now, each
  with a graph of the last minute, total traffic this session, CPU, memory and open TCP
  connections (and the speed-test web views when they are busy). Total traffic is measured from
  the process's socket I/O. Run as administrator for an exact download / upload split (TCP
  measured per connection); without it the split follows the PC's current traffic and is
  marked with ~.
  The button in the top right corner of the box pauses / resumes ALL monitoring: no pings
  (live map, Ping graph), path traces, scans, name lookups, port probes, health / Wi-Fi checks,
  watches (PoE, Bluetooth, route), MQTT publishing, router log receiver, scheduled speed tests
  or scheduled tasks, and the web test tabs are closed (they come back on resume, or when you
  open one). Pausing also closes the tool's open connections: running background jobs, tools you
  started, a path trace or speed test are stopped, kept-alive web connections are closed and the
  phone dashboard is switched off (it comes back on resume). The alert says how many connections
  were closed; App connections shows what is left. Still sent while paused: alerts to Discord /
  ntfy (including the pause / resume alerts).
  Windows also counts the tool's local adapter / connection-table queries as "other I/O"; those
  are fenced off, so the box shows real traffic only. Tools and tests you start yourself still work. The
  paused time is treated like sleep: not counted as an outage or as devices being offline.
  Also in the tray menu and the Ctrl+L search ("pause").

NETWORKTOOL.EXE (build it yourself) AND PINNING
  Build-Exe.ps1 packs Network_tool.ps1, the Modules folder and speed-servers.json into one
  program, NetworkTool.exe, with the tool's icon. Run it in Windows PowerShell 5.1:
      .\Build-Exe.ps1                     (exe next to the script, adds "Network tool" to the Start menu)
      .\Build-Exe.ps1 -NoStartMenu
      .\Build-Exe.ps1 -OutDir D:\Tools\NetworkTool
  The Data folder is NOT packed: the exe reads Data (settings, history, per-network folders) and
  Libs from the folder it is in. With the exe next to Network_tool.ps1 the exe and the script use
  the same Data folder - start whichever you like, it is the same tool and the same data.
  The exe runs the tool inside its own process (no powershell.exe, no console window). The packed
  code is unpacked once per build to %LOCALAPPDATA%\NetworkTool\app\<version>; older versions
  are removed automatically. Build again after changing the code, or the colour theme (icon).
  Arguments are passed on:  NetworkTool.exe -StartMinimized
  The exe's source is Launcher\NetworkTool.cs. Consider adding NetworkTool.exe to .gitignore.
  Errors that stop the exe are shown and written to Data\exe-errors.log.
  Pinning: start the tool, right-click its taskbar button -> Pin to taskbar (or right-click
  "Network tool" in the Start menu -> Pin). The pin starts NetworkTool.exe, and the running window
  - also when started from the script - shares the pinned button.
  Only one copy runs at a time: starting it again (pin, exe, script) brings the running window to
  the front, also out of the tray. "Start with Windows", "Restart as administrator" and theme
  restarts use the exe when the tool runs as the exe (or when the exe is next to the script).

DNS BENCHMARK (Tools -> DNS benchmark)
  Compares your own DNS (router / ISP) with Cloudflare, Google, Quad9, OpenDNS and AdGuard from
  your connection: median time for popular names (cached) and for random names the resolver has
  to look up from scratch (uncached), plus failures. Tells you the fastest and how much you would
  save by switching. Plain DNS queries only; takes about half a minute.

SERVICE BOARD (Tools -> Service board)
  "Is it me or them?" Checks name lookup, connection and an HTTPS answer for popular services
  (Google, YouTube, Microsoft 365, Teams, Netflix, Spotify, Steam, PlayStation, Xbox, Discord,
  iCloud, WhatsApp, BankID, Vipps, NRK, Altinn, Finn ...). Add your own as name=host, comma
  separated. Verdict: everything fine / it is you (DNS or internet down) / it is them. Can be
  scheduled (Scheduled tasks): you get an alert when something does not answer.

SECURITY WATCH (Settings -> SECURITY WATCH)
  New open ports: the tool learns which ports each known device offers; when a device later opens
  a new one (e.g. a camera suddenly offers Telnet) you get an alert (risky ones as "bad").
  Kept per network in ports-known.json.
  Rogue DHCP / IP conflicts: the network checks' DHCP probe and Windows' duplicate-IP events now
  raise alerts. The tool also watches which MAC answers for each address: an IP that flips
  between two devices is an IP conflict, and the router's address answered by another LAN
  device's MAC is flagged as possible ARP spoofing. Listening only.

VPN STATUS
  With a VPN up, the status bar shows "VPN on" and where the internet sees you (country, city,
  provider; looked up every 15 minutes and on changes). You get an alert when the VPN connects
  and a warning when it drops. Switch off in Settings -> SECURITY WATCH. The full check is still
  Tools -> VPN leak test.

PUBLIC WI-FI MODE
  On open Wi-Fi (no password) or behind a login page (captive portal) - hotel, cafe, airport -
  the tool switches to public Wi-Fi mode: it keeps watching its own connection (pings, graphs,
  speed tests on request) but stops scanning, port probing and name lookups of other people's
  devices. Shown in the status bar. Ctrl+L -> "public" switches it off for the current network
  (remembered) or on by hand. Optionally also when Windows calls the network "Public"
  (Settings -> PUBLIC WI-FI MODE).

REBUILD REMINDER
  When Network_tool.ps1 or the modules next to NetworkTool.exe are newer than the exe, AIKO and
  an alert remind you to run Build-Exe.ps1 (once per session; Settings -> NETWORKTOOL.EXE).

APP CONNECTIONS TAB
  Everything the tool itself has open on the network right now, refreshed every 2 seconds while
  the tab is shown:
    TCP   connections and listeners (e.g. the phone dashboard), with state
    UDP   bound endpoints (DNS lookups, mDNS, SSDP, the syslog receiver ...)
    ICMP  the tool's own pings: live map / stats, Ping graph and a running Path trace (ICMP has
          no sockets, so these come from the tool's ping lists)
  For each: local and remote address, who that is (router, DNS server, a known device, or the
  reverse DNS name), what it is for, and which process (the tool or a speed-test web view).
  Run as administrator to also see bytes in / out per TCP connection. "Include web views" and
  "Show closing" filter the list; "Copy list" copies it as tab separated text.
  The Description column (also shown when you hover a row) explains each entry in plain words:
  which of the tool's own services it is (captive-portal check, public IP / location lookup,
  health checks, speed test servers, service board, alerts to Discord / ntfy, MQTT, vendor list
  download ...), a device on your network (and why the tool talks to it), the phone dashboard,
  the router log receiver, mDNS / UPnP discovery, or the speed-test web pages. The tool's own
  internet services are recognised by looking up their names in the background while the tab is
  open; other internet servers are named from their reverse DNS (Google, Akamai, Microsoft ...).
  Addresses in your own IPv6 range show as "this PC (IPv6)" or "device on your network (IPv6)".
  The list is split in three groups, with a Scope column and a "Show" filter:
    This PC        local sockets: listeners (phone dashboard), UDP sockets for lookups and
                   discovery, connections inside this computer
    Local network  your router and the devices at home - nothing leaves the house
    Internet       external servers: the tool's own services (checks, lookups, speed test ...),
                   pings to internet addresses, and anything a tool you ran talks to
  The summary line counts each group; exports keep the grouping.
  Export: "Export..." in the tab (or Ctrl+E / Export CSV in the toolbar) saves the list as CSV for
  Excel (uses your PC's list separator, so it opens in columns in Norwegian Excel too), an HTML
  report with the descriptions, or aligned text - picked by the file type in the save dialog.

NEW NETWORKS START PAUSED
  On a network the tool has not monitored before (a new Wi-Fi, a friend's house, a hotel), it
  starts paused: nothing is scanned, pinged or looked up there. AIKO and an alert tell you; press
  the start button in APP USAGE (top right) to monitor that network. From then on it is
  remembered between sessions (Data\settings.json, MonitoredNetworks) and monitoring starts by
  itself whenever you are on it again.
  Pause and start are remembered per network (also between sessions): pause on network A, move
  to network B where monitoring was started -> it runs there; come back to A -> it is paused
  again, until you press start on A. (Data\settings.json: MonitoredNetworks, PausedNetworks)
  KNOWN NETWORKS window: the "Networks" button in the address bar (also Ctrl+L -> "known
  networks" and the tray menu) lists every network the tool knows - from the data folders and the
  lists above - with Monitored / PAUSED / Not started (new), which one you are connected to now,
  the number of known devices and when it was last seen. Select one or more and press Start
  monitoring, Pause monitoring or Forget (count as new); double-click toggles. The network you are
  on changes at once, the others the next time you connect. "Open data folder" opens its folder.
  Networks that already had data from earlier versions count as known. Ctrl+L -> "forget this
  network" makes it count as new again (starts paused, nothing remembered). Switch the whole thing off in Settings ->
  NEW NETWORKS.
  This is checked the moment the network changes, before anything is scanned: switching from a
  monitored network to a new one pauses at once (running scans are stopped) and nothing is
  scanned there until you press start. If the Wi-Fi name is not known yet (at start or just
  after a change), the tool waits paused for a few seconds until it can tell which network it
  is on. "Scan now" / F5 still scan once if you ask for it.

PAUSE CLOSES CONNECTIONS
  Pause stops every job and closes the tool's connections. While paused the tool keeps cleaning
  up every 10 seconds: kept-alive web connections are closed (and new ones close after 1 second
  idle), sockets of stopped jobs are released, the speed-test web view processes are ended, and -
  when the tool runs as administrator - any TCP connection it still has is reset. The App
  connections tab shows "PAUSED" and no pings while paused.

WI-FI WITHOUT LOCATION PERMISSION (Windows 11 24H2 and newer)
  Windows now only gives Wi-Fi details (network name, access point, signal) to apps - including
  netsh, which the tool uses - when Location is allowed. Without it the tool still works:
    - the Wi-Fi name comes from the Windows network profile (normally the same as the Wi-Fi name),
      so the network is identified and its data folder / monitoring choice is found
    - signal and channel come from the WLAN API (not blocked), so the Wi-Fi tab, the walk test
      and the heat map keep working
  Not available without Location: the access point (BSSID) and roaming, nearby networks, the
  evil-twin check and some band details. The tool tells you once per session. To allow it:
  Settings -> Privacy & security -> Location: turn on Location services and "Let desktop apps
  access your location" (Ctrl+L -> "location settings" opens the page).

HEAT MAP COLOURS
  The colours show how good the Wi-Fi really is (Windows' signal % = 2 x (dBm + 100)):
    green   80 % and up   (about -60 dBm or better)  good: full speed, calls and gaming fine
    yellow  ~66 %         (about -67 dBm)            OK: fine for streaming and video calls
    orange  ~50 %         (about -75 dBm)            slow, the odd drop-out
    red     40 % or less  (-80 dBm and worse)        weak, barely usable
  Between the spots the colours are estimated. Tick "Compare my spots" to stretch the colours
  between your own weakest (red) and strongest (green) spot instead - useful to see which room
  is best, but red then only means "weakest of these", not "bad".

SPLASH SCREEN
  Starting the tool (script or NetworkTool.exe) shows a small "starting..." window with what is
  loading; it closes when the main window appears. Not shown with -StartMinimized (Start with
  Windows).

WI-FI NAMES WITH AE / OE / AA
  netsh output is now always read the same way (the code page Windows' command-line tools use),
  whether the tool runs as the script or as NetworkTool.exe, so a Wi-Fi name with special letters
  is the same network for both - the same data folder and the same monitored / paused choice.
  If you pressed start or pause before the network was identified, that choice is now kept and
  applied as soon as the tool knows which network it is.

SECURITY NOTES
  Hardened (security review):
  - Web addresses learned from devices (a router's UPnP "admin page", the router bookmark, a
    captive portal) are only opened when they are plain http(s) pages - never files, programs or
    \\server shares - and device-supplied admin pages must be on the local network. The router's
    UPnP description is only read from the router's own address, without DTDs.
  - Phone dashboard: the secret link uses a cryptographic random key (16 characters; older keys
    are replaced once - you get an alert with the new link). Switched off on public Wi-Fi.
  - Router logs: only accepted from the router (and addresses you add in Settings -> ROUTER LOGS);
    off on public Wi-Fi. Ignored senders are counted in Tools -> Router logs.
  - Secrets in settings.json (Discord webhook, ntfy URL / token, MQTT password, dashboard key,
    SNMP community) are encrypted for your Windows user (DPAPI). Another user or PC cannot read
    them; plain-text values from older versions are encrypted at the next save.
  - Router check: self-signed router certificates are accepted for that one request only, no
    longer for the whole program while the check runs.
  - CSV exports neutralise cells that start with = + - @ so Excel never runs a device name as a
    formula.
  - NetworkTool.exe checks its unpacked files against the packed copy at every start; run as
    administrator it unpacks to a fresh folder only administrators can change.
  - The WebView2 DLLs must have a valid Microsoft signature, at download and at every load.
  By design / keep in mind:
  - Running the SCRIPT as administrator runs code from your own (user-writable) folder; for
    elevated use prefer NetworkTool.exe.
  - The phone dashboard is plain HTTP on your LAN (read-only); anyone on the same Wi-Fi who sees
    the link can read it.
  - Data\ holds history, device lists, packet captures and the (encrypted) settings: keep it out
    of git (already in .gitignore) and treat backups / captures as private.

UPDATES FROM GITHUB
  About 30 seconds after start (then once a day, not while paused or on public Wi-Fi) the tool
  checks for a newer version and asks you. Yes = update and restart, No = ask again next time,
  Cancel = skip that version. Ctrl+L -> "check for updates" checks right away.
  How it checks, picked automatically:
    git copy   If the tool's folder is a git working copy (it has a .git folder) and git is
               installed: "git fetch" - you see the new commits; Yes runs "git pull --ff-only"
               with your own git login. With uncommitted changes it only tells you (commit or
               stash first). Data\ is in .gitignore, so it is never touched.
    releases   Otherwise: the latest release of Settings -> UPDATES -> repository (owner/name)
               is compared with this version ($script:AppVersion in Network_tool.ps1, tags like
               v1.0.1). Yes downloads it (the release's .zip, or GitHub's source zip) and
               replaces the program files only - Network_tool.ps1, Modules, Launcher,
               Build-Exe.ps1, README, speed-servers.json. Data and Libs are never touched; the old
               files are kept in Data\backups\code-<version>_<date>. For a private repository
               set a GitHub token (stored encrypted).
  After the update the tool restarts on the new code. Run as NetworkTool.exe, it first rebuilds
  the exe with Build-Exe.ps1 (in the background, log in %TEMP%\nettool-update-build.log) and
  then starts it.
  To publish a release: raise $script:AppVersion, commit, push, and create a GitHub release with
  the tag v<that version>.
