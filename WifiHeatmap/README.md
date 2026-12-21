# WiFi Heatmap

Measures Wi-Fi coverage while you walk, and finds good places for access points in a building that has no network yet. Written in PowerShell for Windows 10 and 11. Themes and terminal come from Network tool.

## Start

| How | What |
|---|---|
| `Start.cmd` | Double-click. Works without changing the script policy. |
| `WifiHeatmap.ps1` | The script itself. `-Demo` starts with simulated signals. |
| `WifiHeatmap.exe` | Build it once with `Build-Exe.ps1` (below). |

All three are the same tool and share the `Data` folder.

If Windows warns about downloaded files, run this once in the folder:
`Get-ChildItem -Recurse | Unblock-File`

**Location permission:** Windows 11 only lets programs read Wi-Fi signals when location access is on: Settings > Privacy & security > Location, "Location services" and "Let desktop apps access your location". The tool tells you when it is blocked. Click the red text at the top right.

## Measure existing Wi-Fi (Survey tab)

1. **Load picture** or **Paste** a floor plan, or start with a **Blank** sheet. PDF does not work: take a screenshot (Win+Shift+S) and paste it.
2. **Set scale:** click two points and type the distance between them.
3. **Walk:** click where you start, walk straight at an even, slow pace, and click where you are at every turn or stop. Press Esc when done. Your readings are spread along the line by time.
   Or **Stand:** click where you are and hold still for a few seconds. More accurate.
4. When you finish, the tool asks for your internet speed (first time only) and for one click on the first access point, the one that cannot be moved. Then it marks where new access points should go.
5. Choose what to show: one network, one access point or this PC's connection, which access point is strongest where, or how many you can hear.

A PC cannot know where it is indoors, so the clicks are needed. A full scan takes a few seconds; walk slowly, about one step a second.

## The speed goal and the colours

The goal is "at least 80% of the internet line everywhere". Change it with the **Goal** button. The map follows it:

| Colour | Means |
|---|---|
| Green | at the goal or better |
| Yellow | just below the goal |
| Orange | well below, about half |
| Red | far below |

**Colours: signal (dBm)** switches back to plain signal strength (green from -60, yellow -67, orange -75, red -80 dBm).

The speed is calculated from signal, band, channel width and Wi-Fi generation, not measured. It is what one device with two antennas should get when nobody else is using that access point. If the goal is more than the Wi-Fi can give, the tool says so instead of suggesting places.

## Automatic suggestions

They come after every walk, in both tabs, and again when you change the goal. **Suggest places** does it by hand; Settings can turn it off.

- **Fixed AP** is the first access point. It cannot be dragged, and suggestions keep it. Where you walked, its measured signal is used.
- Other access points you already have count as movable. Mark one that has to stay with **Add AP** in the Planner tab.
- If the survey already meets the goal, nothing is suggested.
- **Of the floor** (98%) is how much must reach the goal. The last corners behind a wall can cost an extra access point.
- Every access point is assumed to have a network cable. A wireless mesh link often halves the speed or worse.

## Plan access points (Planner tab)

**Quick, from the drawing:** set the scale, draw the walls with their material, press **Suggest places**. It finds the fewest access points that reach the speed goal, and suggests channels. Drag an access point to move it; moved ones stay when you search again.

**Better, by walking:** this needs no network, only a phone.

1. Turn on the hotspot on a phone, or power a spare router. Put it where an access point could go, at the same height.
2. **New position:** click that spot on the map, and choose the hotspot's name in the list below.
3. **Walk** the floor with the laptop, as in the Survey tab.
4. Move the phone to another possible spot and repeat.
5. **Compare** shows how much each spot covers, and the smallest combination that reaches the goal.
6. **Calibrate** teaches the prediction how much this building really dampens. Then press **Suggest places** again.

Set the hotspot to 5 GHz if you plan for 5 GHz. A phone sends weaker than a real access point, often by 5-10 dB. You can allow for that in Settings > Real AP stronger by.

The prediction uses typical wall values and knows nothing about furniture, pipes or other floors. Treat it as a starting point and check with a test walk before drilling holes. One project is one floor.

## Terminal

Ctrl+Enter goes to a PowerShell terminal and back. Besides normal commands it has `wifi`, `survey`, `aps`, `project` and `wmhelp`. Programs that wait for typing do not work there.

## Build the exe

In Windows PowerShell (not PowerShell 7):

```
.\Build-Exe.ps1
.\Build-Exe.ps1 -StartMenu
.\Build-Exe.ps1 -OutDir D:\Tools\WifiHeatmap
```

It uses the C# compiler that is part of Windows; nothing is downloaded.

- Next to `WifiHeatmap.ps1` the exe starts that script, so changes to the code count at once.
- Copied somewhere on its own it runs the copy packed inside.
- `WifiHeatmap.exe -Packed` or `-Script` forces one or the other.

## Folders

```
WifiHeatmap.ps1      starts everything
Start.cmd            double-click start
Build-Exe.ps1        builds WifiHeatmap.exe
Launcher\            source of the exe
src\Core\            settings, projects, log
src\Wifi\            live scanning, demo signals, channels
src\Heatmap\         recording while walking, turning readings into a map
src\Planner\         walls, speed goal, prediction, placement, test walks, calibration
src\Terminal\        the terminal and its extra commands
src\UI\              themes, controls, map, panels, tabs, window
src\Native\          small C# parts: Windows Wi-Fi API, map calculations, window helpers
Tests\               Run-Tests.ps1 checks the calculations
Data\                made at first start: settings, log, Projects\<name>\
```

Each project folder has `project.json`, `plan.png` and `samples.csv` (opens in Excel). Errors are in `Data\log.txt`.
