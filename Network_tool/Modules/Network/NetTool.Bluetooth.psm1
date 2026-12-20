# NetTool.Bluetooth
# Bluetooth scan and threat checks (read-only: listens, never connects or pairs).
#   - BLE advertisements (Windows Runtime BluetoothLEAdvertisementWatcher): address, signal,
#     name, maker (company id), services, Apple "Continuity" message types
#   - classic Bluetooth inquiry (bthprops.cpl): discoverable phones, PCs, headsets, keyboards
#   - devices paired with this PC (Plug and Play list)
# Findings: "pop-up spam" floods (Flipper Zero / ESP32 BLE spam against iPhone, Android and Windows),
# names of known hacking gadgets, trackers (AirTag / Find My, Tile, SmartTag, Chipolo; "separated
# from owner"), and devices advertising the name of one of your paired devices from another
# address (possible impersonation). ASCII only.

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking

$script:BtModules = @(
    (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1'),
    (Join-Path $PSScriptRoot 'NetTool.Bluetooth.psm1')
)

# Bluetooth SIG company identifiers (the common ones)
$script:BtCompanies = @{
    0x004C = 'Apple'; 0x0006 = 'Microsoft'; 0x0075 = 'Samsung'; 0x00E0 = 'Google'; 0x0087 = 'Garmin'; 0x012D = 'Sony'
    0x009E = 'Bose'; 0x0059 = 'Nordic Semiconductor'; 0x02E5 = 'Espressif'; 0x0002 = 'Intel'; 0x000F = 'Broadcom'
    0x000A = 'Qualcomm'; 0x038F = 'Xiaomi'; 0x0171 = 'Amazon'; 0x027D = 'Huawei'; 0x0157 = 'Anhui Huami'; 0x0499 = 'Ruuvi'
    0x0131 = 'Cypress'; 0x0001 = 'Nokia'; 0x00D7 = 'Qualcomm'; 0x0310 = 'SGL Italia'; 0x01DA = 'Logitech'; 0x05A7 = 'Sonos'
    0x0822 = 'Adafruit'; 0x0969 = 'Govee'; 0x0D12 = 'Meta'
}
# 16-bit service UUIDs that identify a kind of device
$script:BtServices = @{
    'FEED' = 'Tile tracker'; 'FEEC' = 'Tile tracker'; 'FD5A' = 'Samsung SmartTag'; 'FD59' = 'Samsung SmartTag'; 'FE33' = 'Chipolo tracker'
    'FE2C' = 'Google Fast Pair'; 'FD6F' = 'Exposure notification'; 'FE9F' = 'Google'; 'FEAA' = 'Eddystone beacon'; 'FE03' = 'Amazon'
    '180D' = 'Heart rate sensor'; '1812' = 'Keyboard / mouse (HID)'; '180F' = 'Battery service'; 'FE07' = 'Sonos'; 'FDF7' = 'HP printer'
    'FE95' = 'Xiaomi'; 'FCF1' = 'Google'; 'FE78' = 'HP'; 'FD44' = 'Apple (Find My accessory)'
}
$script:AppleTypes = @{ 0x02 = 'iBeacon'; 0x05 = 'AirDrop'; 0x07 = 'AirPods pairing pop-up'; 0x09 = 'AirPlay target'; 0x0C = 'Handoff'; 0x0F = 'Nearby action pop-up'; 0x10 = 'Nearby (iPhone / Mac / Watch)'; 0x12 = 'Find My'; 0x16 = 'Nearby'; 0x0D = 'Hotspot' }
$script:HackNames = '(?i)flipper|marauder|m5stick|m5stack|bleshark|ble ?spam|wall ?of ?flippers|pwnagotchi|pineapple|bt.?hack|bruce|evil|deauth|esp32'

# ---------------------------------------------------------------------------- classic inquiry (Win32)

$script:BtClassicSrc = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class NtBtClassicV1 {
    [StructLayout(LayoutKind.Sequential)]
    struct SearchParams {
        public int dwSize;
        [MarshalAs(UnmanagedType.Bool)] public bool fReturnAuthenticated;
        [MarshalAs(UnmanagedType.Bool)] public bool fReturnRemembered;
        [MarshalAs(UnmanagedType.Bool)] public bool fReturnUnknown;
        [MarshalAs(UnmanagedType.Bool)] public bool fReturnConnected;
        [MarshalAs(UnmanagedType.Bool)] public bool fIssueInquiry;
        public byte cTimeoutMultiplier;
        public IntPtr hRadio;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct SystemTime { public ushort y, mo, dow, d, h, mi, s, ms; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DeviceInfo {
        public int dwSize;
        public ulong Address;
        public uint ulClassofDevice;
        [MarshalAs(UnmanagedType.Bool)] public bool fConnected;
        [MarshalAs(UnmanagedType.Bool)] public bool fRemembered;
        [MarshalAs(UnmanagedType.Bool)] public bool fAuthenticated;
        public SystemTime stLastSeen;
        public SystemTime stLastUsed;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 248)] public string szName;
    }
    [DllImport("bthprops.cpl", SetLastError = true)] static extern IntPtr BluetoothFindFirstDevice(ref SearchParams p, ref DeviceInfo i);
    [DllImport("bthprops.cpl", SetLastError = true)] static extern bool BluetoothFindNextDevice(IntPtr h, ref DeviceInfo i);
    [DllImport("bthprops.cpl", SetLastError = true)] static extern bool BluetoothFindDeviceClose(IntPtr h);

    // Each entry: address|class|connected|remembered|authenticated|name
    public static string[] Inquiry(byte multiplier) {
        List<string> list = new List<string>();
        SearchParams p = new SearchParams();
        p.dwSize = Marshal.SizeOf(typeof(SearchParams));
        p.fReturnAuthenticated = true; p.fReturnRemembered = true; p.fReturnUnknown = true; p.fReturnConnected = true;
        p.fIssueInquiry = true; p.cTimeoutMultiplier = multiplier; p.hRadio = IntPtr.Zero;
        DeviceInfo i = new DeviceInfo();
        i.dwSize = Marshal.SizeOf(typeof(DeviceInfo));
        IntPtr h = BluetoothFindFirstDevice(ref p, ref i);
        if (h == IntPtr.Zero) return list.ToArray();
        do {
            list.Add(i.Address.ToString("X12") + "|" + i.ulClassofDevice + "|" + i.fConnected + "|" + i.fRemembered + "|" + i.fAuthenticated + "|" + (i.szName ?? "").Replace("|", "/"));
            i = new DeviceInfo(); i.dwSize = Marshal.SizeOf(typeof(DeviceInfo));
        } while (BluetoothFindNextDevice(h, ref i));
        BluetoothFindDeviceClose(h);
        return list.ToArray();
    }
}
'@

function ConvertTo-NtBtMac {
    param([UInt64]$Address)
    $h = $Address.ToString('X12')
    ($h -replace '(..)(?!$)', '$1:')
}

function Get-NtBtMajorClass {
    param([uint32]$Cod)
    switch ((($Cod -shr 8) -band 0x1F)) {
        1 { 'Computer' } 2 { 'Phone' } 3 { 'Network access point' } 4 { 'Audio / video' } 5 { 'Keyboard / mouse / controller' }
        6 { 'Printer / camera' } 7 { 'Wearable' } 8 { 'Toy' } 9 { 'Health device' } default { 'Unknown' }
    }
}

# ---------------------------------------------------------------------------- scan (worker side)

function Invoke-NtBtScan {
    [CmdletBinding()]
    param($Sync = $null, [int]$Seconds = 15, [bool]$Classic = $true)
    $say = { param($t) if ($null -ne $Sync) { [void]$Sync.Lines.Add([string]$t) } }
    $res = @{ Adapter = ''; AdapterOk = $false; Paired = @(); Ble = @(); Classic = @(); Errors = @(); Seconds = $Seconds; Time = (Get-Date) }

    # adapter + paired devices
    try {
        $pnp = @(Get-PnpDevice -Class Bluetooth -ErrorAction Stop)
        $radio = @($pnp | Where-Object { [string]$_.InstanceId -match '^USB\\|^PCI\\|^BTH\\MS_|^ACPI' -or [string]$_.FriendlyName -match '(?i)adapter|radio|wireless bluetooth|bluetooth\(r\)' } | Select-Object -First 1)
        if ($radio.Count -gt 0) { $res.Adapter = [string]$radio[0].FriendlyName; $res.AdapterOk = ([string]$radio[0].Status -eq 'OK') }
        $paired = New-Object System.Collections.ArrayList
        foreach ($d in $pnp) {
            if ([string]$d.InstanceId -match '(?i)(BTHENUM|BTHLE)\\DEV_([0-9A-F]{12})') {
                $mac = $Matches[2]
                if (@($paired | Where-Object { $_.Mac -eq $mac }).Count -gt 0) { continue }
                [void]$paired.Add([pscustomobject]@{ Mac = $mac; Name = [string]$d.FriendlyName; Status = [string]$d.Status; Le = ([string]$d.InstanceId -match '^BTHLE') })
            }
        }
        $res.Paired = $paired.ToArray()
    } catch { $res.Errors += ('paired list: ' + $_.Exception.Message) }

    # BLE advertisements
    & $say ('Listening for Bluetooth LE advertisements for {0} s...' -f $Seconds)
    $ble = @{}
    $sid = 'NtBle' + [guid]::NewGuid().ToString('N')
    $watcher = $null
    try {
        Add-Type -AssemblyName System.Runtime.WindowsRuntime
        $null = [Windows.Devices.Bluetooth.Advertisement.BluetoothLEAdvertisementWatcher, Windows.Devices.Bluetooth, ContentType = WindowsRuntime]
        $watcher = New-Object Windows.Devices.Bluetooth.Advertisement.BluetoothLEAdvertisementWatcher
        $watcher.ScanningMode = 'Active'
        [void](Register-ObjectEvent -InputObject $watcher -EventName Received -SourceIdentifier $sid)
        $watcher.Start()
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while ($sw.Elapsed.TotalSeconds -lt $Seconds) {
            if ($null -ne $Sync -and $Sync.Cancel) { break }
            $ev = Wait-Event -SourceIdentifier $sid -Timeout 1
            while ($null -ne $ev) {
                try {
                    $a = $ev.SourceEventArgs
                    $addr = [UInt64]$a.BluetoothAddress
                    $k = $addr.ToString('X12')
                    if (-not $ble.ContainsKey($k)) {
                        $rnd = ''
                        try { $rnd = [string]$a.BluetoothAddressType } catch { }
                        $ble[$k] = @{ Mac = (ConvertTo-NtBtMac $addr); Name = ''; Rssi = -127; RssiSum = 0; N = 0; First = $sw.Elapsed.TotalSeconds; Last = 0.0
                                      Companies = @{}; Services = @{}; AppleTypes = @{}; AppleFindMyLen = 0; SwiftPair = $false; Connectable = $false; AddrType = $rnd; Raw = '' }
                    }
                    $e = $ble[$k]
                    $e.N++
                    $rs = [int]$a.RawSignalStrengthInDBm
                    $e.RssiSum += $rs
                    if ($rs -gt $e.Rssi) { $e.Rssi = $rs }
                    $e.Last = $sw.Elapsed.TotalSeconds
                    if ([string]$a.AdvertisementType -match 'Connectable') { $e.Connectable = $true }
                    $nm = [string]$a.Advertisement.LocalName
                    if ($nm -ne '') { $e.Name = $nm }
                    foreach ($u in @($a.Advertisement.ServiceUuids)) {
                        $us = ([string]$u).ToUpper()
                        if ($us -match '^0000([0-9A-F]{4})-0000-1000-8000-00805F9B34FB$') { $e.Services[$Matches[1]] = $true } else { $e.Services[$us] = $true }
                    }
                    foreach ($md in @($a.Advertisement.ManufacturerData)) {
                        $cid = [int]$md.CompanyId
                        $e.Companies[$cid] = $true
                        $bytes = $null
                        try { $bytes = [System.Runtime.InteropServices.WindowsRuntime.WindowsRuntimeBufferExtensions]::ToArray($md.Data) } catch { }
                        if ($null -eq $bytes) { continue }
                        if ($e.Raw -eq '') { $e.Raw = ('{0:X4}:' -f $cid) + (($bytes | Select-Object -First 12 | ForEach-Object { $_.ToString('X2') }) -join '') }
                        if ($cid -eq 0x004C) {
                            # Apple Continuity: type, length, data ...
                            $i = 0
                            while ($i + 1 -lt $bytes.Length) {
                                $t = [int]$bytes[$i]; $l = [int]$bytes[$i + 1]
                                $e.AppleTypes[$t] = $true
                                if ($t -eq 0x12) { $e.AppleFindMyLen = [Math]::Max($e.AppleFindMyLen, $l) }
                                $i += 2 + $l
                            }
                        }
                        if ($cid -eq 0x0006 -and $bytes.Length -ge 3 -and $bytes[0] -eq 0x03 -and $bytes[1] -eq 0x00 -and $bytes[2] -eq 0x80) { $e.SwiftPair = $true }
                    }
                } catch { }
                Remove-Event -EventIdentifier $ev.EventIdentifier -ErrorAction SilentlyContinue
                $ev = Get-Event -SourceIdentifier $sid -ErrorAction SilentlyContinue | Select-Object -First 1
            }
        }
    } catch {
        $res.Errors += ('Bluetooth LE: ' + $_.Exception.Message)
    } finally {
        try { if ($null -ne $watcher) { $watcher.Stop() } } catch { }
        try { Unregister-Event -SourceIdentifier $sid -ErrorAction SilentlyContinue } catch { }
        try { Get-Event -SourceIdentifier $sid -ErrorAction SilentlyContinue | Remove-Event } catch { }
    }
    $res.Ble = @($ble.Values | ForEach-Object { [pscustomobject]$_ })

    # classic inquiry
    if ($Classic -and -not ($null -ne $Sync -and $Sync.Cancel)) {
        & $say 'Looking for discoverable classic Bluetooth devices (about 8 s)...'
        try {
            if (-not ('NtBtClassicV1' -as [type])) { Add-NtType -Source $script:BtClassicSrc }
            $cl = New-Object System.Collections.ArrayList
            foreach ($line in [NtBtClassicV1]::Inquiry(6)) {
                $p = $line.Split('|')
                if ($p.Count -lt 6) { continue }
                [void]$cl.Add([pscustomobject]@{ Mac = ($p[0] -replace '(..)(?!$)', '$1:'); Cod = [uint32]$p[1]; Kind = (Get-NtBtMajorClass ([uint32]$p[1])); Connected = ($p[2] -eq 'True'); Remembered = ($p[3] -eq 'True'); Authenticated = ($p[4] -eq 'True'); Name = $p[5] })
            }
            $res.Classic = $cl.ToArray()
        } catch { $res.Errors += ('classic Bluetooth: ' + $_.Exception.Message) }
    }
    [pscustomobject]$res
}

# ---------------------------------------------------------------------------- analysis (GUI side or worker)

function Get-NtBtDescription {
    param($E)
    $parts = @()
    foreach ($t in @($E.AppleTypes.Keys | Sort-Object)) { if ($script:AppleTypes.ContainsKey([int]$t)) { $parts += $script:AppleTypes[[int]$t] } }
    if ([int]$E.AppleFindMyLen -ge 0x19) { $parts = @($parts | Where-Object { $_ -ne 'Find My' }) + 'Find My tracker SEPARATED from owner' }
    foreach ($s in @($E.Services.Keys)) { if ($script:BtServices.ContainsKey([string]$s)) { $parts += $script:BtServices[[string]$s] } }
    if ($E.SwiftPair) { $parts += 'Windows Swift Pair pop-up' }
    (@($parts | Select-Object -Unique) -join ', ')
}

function Get-NtBtMaker {
    param($E)
    $m = @()
    foreach ($c in @($E.Companies.Keys)) { if ($script:BtCompanies.ContainsKey([int]$c)) { $m += $script:BtCompanies[[int]$c] } else { $m += ('0x{0:X4}' -f [int]$c) } }
    (@($m | Select-Object -Unique) -join '/')
}

# Turns a scan into findings: @{ Level (info|warn|bad); Text }
function Get-NtBtFindings {
    [CmdletBinding()]
    param($Scan)
    $f = New-Object System.Collections.ArrayList
    $ble = @($Scan.Ble)
    $short = { param($e) ([double]$e.Last - [double]$e.First) -lt 3 -and [int]$e.N -le 3 }
    # pop-up spam floods: many different short-lived addresses sending pairing pop-ups
    $applePop = @($ble | Where-Object { $_.AppleTypes.ContainsKey(0x07) -or $_.AppleTypes.ContainsKey(0x0F) })
    $applePopShort = @($applePop | Where-Object { & $short $_ })
    if ($applePopShort.Count -ge 6) { [void]$f.Add(@{ Level = 'bad'; Text = ('Bluetooth pop-up SPAM nearby: {0} short-lived "Apple" addresses sending pairing pop-ups in {1} s - typical of a Flipper Zero / ESP32 "BLE spam" attack. iPhones get endless pop-ups; it cannot read data, but do not tap the pop-ups.' -f $applePopShort.Count, $Scan.Seconds) }) }
    $swift = @($ble | Where-Object { $_.SwiftPair })
    $swiftNames = @($swift | ForEach-Object { $_.Name } | Select-Object -Unique)
    if ($swift.Count -ge 5 -and $swiftNames.Count -ge 4) { [void]$f.Add(@{ Level = 'bad'; Text = ('Windows Swift Pair SPAM nearby: {0} devices with {1} different names asking Windows to pair. Ignore the "new device" notifications (Settings -> Bluetooth -> turn off "Show notifications to connect using Swift Pair").' -f $swift.Count, $swiftNames.Count) }) }
    $fast = @($ble | Where-Object { $_.Services.ContainsKey('FE2C') -and (& $short $_) })
    if ($fast.Count -ge 6) { [void]$f.Add(@{ Level = 'bad'; Text = ('Google Fast Pair SPAM nearby: {0} short-lived addresses - Android phones get endless pairing pop-ups.' -f $fast.Count) }) }
    $sam = @($ble | Where-Object { $_.Companies.ContainsKey(0x0075) -and (& $short $_) -and -not $_.Connectable })
    if ($sam.Count -ge 8) { [void]$f.Add(@{ Level = 'warn'; Text = ('Possible Samsung pop-up spam: {0} short-lived Samsung advertisements.' -f $sam.Count) }) }
    # known gadget names
    foreach ($e in @($ble) + @($Scan.Classic)) {
        if ([string]$e.Name -match $script:HackNames) {
            $lvl = 'warn'; if ([string]$e.Name -match '(?i)flipper|marauder|ble ?spam|wall ?of|pwnagotchi|bruce|deauth') { $lvl = 'bad' }
            [void]$f.Add(@{ Level = $lvl; Text = ('Device named "{0}" ({1}) nearby - a name used by hacking / pentest gadgets{2}.' -f $e.Name, $e.Mac, $(if ($lvl -eq 'warn') { ' (ESP32 / M5 boards are also used for harmless DIY projects)' } else { '' })) })
        }
    }
    # trackers
    $sep = @($ble | Where-Object { [int]$_.AppleFindMyLen -ge 0x19 })
    foreach ($e in $sep) { [void]$f.Add(@{ Level = 'warn'; Text = ('Find My tracker separated from its owner nearby ({0}, {1} dBm) - an AirTag or other Find My item away from its owner. If it keeps showing up wherever you are, check bags and car (iPhone: Find My -> Items; Android: "Tracker Detect" / Unknown tracker alerts).' -f $e.Mac, $e.Rssi) }) }
    foreach ($e in @($ble | Where-Object { $_.Services.ContainsKey('FEED') -or $_.Services.ContainsKey('FEEC') -or $_.Services.ContainsKey('FD5A') -or $_.Services.ContainsKey('FD59') -or $_.Services.ContainsKey('FE33') })) {
        [void]$f.Add(@{ Level = 'info'; Text = ('Tracker nearby: {0} ({1}, {2} dBm).' -f (Get-NtBtDescription $e), $e.Mac, $e.Rssi) })
    }
    # impersonation: one of your paired names from an address that is not paired
    $pairedNames = @{}
    foreach ($p in @($Scan.Paired)) { if ([string]$p.Name -ne '') { $pairedNames[[string]$p.Name.ToLower()] = ([string]$p.Mac).ToUpper() } }
    foreach ($e in @($ble) + @($Scan.Classic)) {
        $n = ([string]$e.Name).ToLower()
        if ($n -eq '' -or -not $pairedNames.ContainsKey($n)) { continue }
        $mac = (([string]$e.Mac) -replace ':', '').ToUpper()
        $isRandom = ($null -ne $e.PSObject.Properties['AddrType'] -and [string]$e.AddrType -match 'Random')
        if ($mac -ne $pairedNames[$n] -and -not $isRandom) { [void]$f.Add(@{ Level = 'warn'; Text = ('"{0}" is advertised by {1}, but your paired "{0}" has address {2} - a different device is using the same name (impersonation, or simply a second device with the same name).' -f $e.Name, $e.Mac, ($pairedNames[$n] -replace '(..)(?!$)', '$1:')) }) }
    }
    # classic: discoverable keyboards / phones close by are normal; open audio devices are a nuisance risk
    if (@($Scan.Errors).Count -gt 0) { foreach ($x in $Scan.Errors) { [void]$f.Add(@{ Level = 'info'; Text = ('(scan note) ' + $x) }) } }
    , $f.ToArray()
}

# ---------------------------------------------------------------------------- report text (Tools tab)

function Format-NtBtReport {
    [CmdletBinding()]
    param($Scan)
    $out = New-Object System.Collections.ArrayList
    [void]$out.Add(('BLUETOOTH SCAN  {0}   adapter: {1}' -f ([DateTime]$Scan.Time).ToString('yyyy-MM-dd HH:mm'), $(if ($Scan.Adapter) { '{0} ({1})' -f $Scan.Adapter, $(if ($Scan.AdapterOk) { 'on' } else { 'OFF or not working' }) } else { 'not found' })))
    [void]$out.Add('')
    $find = Get-NtBtFindings $Scan
    if (@($find).Count -eq 0) { [void]$out.Add('FINDINGS: nothing suspicious.') }
    else {
        [void]$out.Add('FINDINGS:')
        foreach ($x in @($find | Sort-Object @{ Expression = { @{ bad = 0; warn = 1; info = 2 }[$_.Level] } })) { [void]$out.Add(('  [{0}] {1}' -f ([string]$x.Level).ToUpper(), $x.Text)) }
    }
    [void]$out.Add('')
    $ble = @($Scan.Ble | Sort-Object Rssi -Descending)
    [void]$out.Add(('BLUETOOTH LE: {0} devices advertising' -f $ble.Count))
    [void]$out.Add(('  {0,-17} {1,5} {2,4}  {3,-24} {4,-20} {5}' -f 'ADDRESS', 'dBm', 'ADV', 'NAME', 'MAKER', 'WHAT'))
    foreach ($e in ($ble | Select-Object -First 80)) {
        $nm = [string]$e.Name; if ($nm.Length -gt 24) { $nm = $nm.Substring(0, 23) + '~' }
        $mk = Get-NtBtMaker $e; if ($mk.Length -gt 20) { $mk = $mk.Substring(0, 19) + '~' }
        $what = Get-NtBtDescription $e
        if ($what -eq '' -and $e.Connectable) { $what = 'connectable' }
        [void]$out.Add(('  {0,-17} {1,5} {2,4}  {3,-24} {4,-20} {5}' -f $e.Mac, $e.Rssi, $e.N, $nm, $mk, $what))
    }
    if ($ble.Count -gt 80) { [void]$out.Add(('  ... and {0} more' -f ($ble.Count - 80))) }
    [void]$out.Add('')
    $cl = @($Scan.Classic)
    [void]$out.Add(('CLASSIC BLUETOOTH: {0} devices (discoverable nearby, or remembered by this PC)' -f $cl.Count))
    foreach ($c in $cl) {
        $flags = @(); if ($c.Connected) { $flags += 'connected' }; if ($c.Remembered) { $flags += 'paired' }; if ($c.Authenticated) { $flags += 'authenticated' }
        [void]$out.Add(('  {0,-17} {1,-30} {2,-28} {3}' -f $c.Mac, $(if ([string]$c.Name -ne '') { $c.Name } else { '(no name)' }), $c.Kind, ($flags -join ', ')))
    }
    [void]$out.Add('')
    [void]$out.Add(('PAIRED WITH THIS PC: {0}' -f @($Scan.Paired).Count))
    foreach ($p in @($Scan.Paired)) { [void]$out.Add(('  {0,-17} {1,-30} {2}{3}' -f ($p.Mac -replace '(..)(?!$)', '$1:'), $p.Name, $(if ($p.Le) { 'LE' } else { 'classic' }), $(if ($p.Status -ne 'OK') { ', ' + $p.Status } else { '' }))) }
    [void]$out.Add('')
    [void]$out.Add('dBm: closer to 0 = nearer (-40 is in the room, -90 is far away). ADV = advertisements received. Phones and AirTags change their address every 10-15 minutes for privacy, so one device can appear several times.')
    [void]$out.Add('Read-only: the scan only listens. It never connects to, pairs with or sends anything to other devices.')
    , $out.ToArray()
}

# ---------------------------------------------------------------------------- Tools tab job

# Runs a scan and streams the report into $Sync.Lines (the Tools tab shows them as they arrive).
function Invoke-NtToolBluetooth {
    [CmdletBinding()]
    param($Sync, [int]$Seconds = 15, [bool]$Classic = $true)
    $scan = $null
    try { $scan = Invoke-NtBtScan -Sync $Sync -Seconds $Seconds -Classic $Classic }
    catch { [void]$Sync.Lines.Add('ERROR: ' + $_.Exception.Message); return }
    [void]$Sync.Lines.Add('')
    $rep = Format-NtBtReport $scan
    foreach ($l in $rep) { [void]$Sync.Lines.Add([string]$l) }
}

# ---------------------------------------------------------------------------- background watch (GUI side)

function Start-NtBtWatchJob {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Runspace, [int]$Seconds = 15)
    Start-NtWorker -Runspace $Runspace -Modules $script:BtModules -Command 'Invoke-NtBtScan' -Arguments @{ Seconds = $Seconds; Classic = $false }
}

# Raises alerts for new findings (each finding text once per 6 hours). $Alert: scriptblock(level, text).
function Merge-NtBtWatch {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, $Scan, [scriptblock]$Alert)
    if ($null -eq $Scan -or $null -eq $Scan.PSObject.Properties['Ble']) { return }
    if ($null -eq $State.BtWatch) { $State.BtWatch = @{ Told = @{}; Last = $null; SepSeen = 0 } }
    $bw = $State.BtWatch
    $bw.Last = $Scan
    $find = Get-NtBtFindings $Scan          # returns , array: assign directly
    $find = @($find)
    # a separated Find My tracker in 3 watches in a row is worth a stronger warning
    if (@($Scan.Ble | Where-Object { [int]$_.AppleFindMyLen -ge 0x19 }).Count -gt 0) { $bw.SepSeen = [int]$bw.SepSeen + 1 } else { $bw.SepSeen = 0 }
    if ([int]$bw.SepSeen -eq 3) { $find += @{ Level = 'bad'; Text = 'Bluetooth: a Find My tracker separated from its owner has been near this PC in 3 checks in a row. If this is not yours or a housemate''s, look for an AirTag.' } }
    foreach ($x in $find) {
        if ([string]$x.Level -eq 'info') { continue }
        $key = ([string]$x.Text) -replace '[0-9A-F]{2}(:[0-9A-F]{2}){5}', 'MAC' -replace '-?\d+ dBm', '' -replace '\d+ ', 'N '
        $now = Get-Date
        if ($bw.Told.ContainsKey($key) -and ($now - [DateTime]$bw.Told[$key]).TotalHours -lt 6) { continue }
        $bw.Told[$key] = $now
        $txt = [string]$x.Text
        if ($txt -notmatch '^Bluetooth') { $txt = 'Bluetooth: ' + $txt }
        & $Alert ([string]$x.Level) $txt
    }
}

Export-ModuleMember -Function Invoke-NtToolBluetooth, ConvertTo-NtBtMac, Get-NtBtMajorClass, Invoke-NtBtScan, Get-NtBtDescription, Get-NtBtMaker, Get-NtBtFindings, Format-NtBtReport, Start-NtBtWatchJob, Merge-NtBtWatch
