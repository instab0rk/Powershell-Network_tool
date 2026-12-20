# NetTool.Mqtt
# Minimal MQTT 3.1.1 publisher (QoS 0, retained) for Home Assistant / Node-RED / Grafana:
# connect, publish a batch, disconnect. Runs in its own runspace, so a slow or missing broker
# never blocks the window. Plain TCP only (port 1883); no TLS. ASCII only.

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking

function ConvertTo-NtMqttString {
    param([string]$Text)
    $b = [System.Text.Encoding]::UTF8.GetBytes($Text)
    , ([byte[]](@([byte][Math]::Floor($b.Length / 256), [byte]($b.Length % 256)) + $b))
}

function ConvertTo-NtMqttLength {
    param([int]$Length)
    $out = New-Object System.Collections.Generic.List[byte]
    do {
        $d = $Length % 128
        $Length = [int][Math]::Floor($Length / 128)
        if ($Length -gt 0) { $d = $d -bor 0x80 }
        $out.Add([byte]$d)
    } while ($Length -gt 0)
    , $out.ToArray()
}

function New-NtMqttPacket {
    param([byte]$Header, [byte[]]$Body)
    $len = ConvertTo-NtMqttLength $Body.Length
    $pkt = New-Object System.Collections.Generic.List[byte]
    $pkt.Add($Header)
    $pkt.AddRange($len)
    $pkt.AddRange($Body)
    , $pkt.ToArray()
}

# Worker entry. Messages: array of @{ Topic; Payload; Retain }. Returns '' or an error text.
function Invoke-NtMqttPublish {
    [CmdletBinding()]
    param([string]$Server, [int]$Port = 1883, [string]$User = '', [string]$Password = '', [string]$ClientId = 'nettool', [object[]]$Messages = @())
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $ar = $c.BeginConnect($Server, $Port, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne(4000)) { return ('could not reach {0}:{1}' -f $Server, $Port) }
        $c.EndConnect($ar)
        $c.ReceiveTimeout = 5000
        $c.SendTimeout = 5000
        $st = $c.GetStream()
        # CONNECT
        $flags = 0x02
        if ($User -ne '') { $flags = $flags -bor 0x80 }
        if ($Password -ne '') { $flags = $flags -bor 0x40 }
        $body = New-Object System.Collections.Generic.List[byte]
        $body.AddRange([byte[]](ConvertTo-NtMqttString 'MQTT'))
        $body.AddRange([byte[]](4, $flags, 0, 60))
        $body.AddRange([byte[]](ConvertTo-NtMqttString $ClientId))
        if ($User -ne '') { $body.AddRange([byte[]](ConvertTo-NtMqttString $User)) }
        if ($Password -ne '') { $body.AddRange([byte[]](ConvertTo-NtMqttString $Password)) }
        $p = New-NtMqttPacket 0x10 $body.ToArray()
        $st.Write($p, 0, $p.Length)
        $ack = New-Object byte[] 4
        $n = 0
        while ($n -lt 4) { $r = $st.Read($ack, $n, 4 - $n); if ($r -le 0) { break }; $n += $r }
        if ($n -lt 4 -or $ack[0] -ne 0x20) { return 'broker did not answer the MQTT handshake' }
        if ($ack[3] -ne 0) {
            $why = @{ 1 = 'protocol version refused'; 2 = 'client id refused'; 3 = 'server unavailable'; 4 = 'bad user name or password'; 5 = 'not authorised' }[[int]$ack[3]]
            return ('broker refused the connection: {0}' -f $why)
        }
        foreach ($m in $Messages) {
            if ($null -eq $m) { continue }
            $hdr = 0x30
            if ([bool]$m.Retain) { $hdr = 0x31 }
            $b = New-Object System.Collections.Generic.List[byte]
            $b.AddRange([byte[]](ConvertTo-NtMqttString ([string]$m.Topic)))
            $b.AddRange([System.Text.Encoding]::UTF8.GetBytes([string]$m.Payload))
            $p = New-NtMqttPacket ([byte]$hdr) $b.ToArray()
            $st.Write($p, 0, $p.Length)
        }
        $p = [byte[]](0xE0, 0x00)
        $st.Write($p, 0, 2)
        $st.Flush()
        ''
    } catch { $_.Exception.Message } finally { try { $c.Close() } catch { } }
}

Export-ModuleMember -Function ConvertTo-NtMqttString, ConvertTo-NtMqttLength, New-NtMqttPacket, Invoke-NtMqttPublish
