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
