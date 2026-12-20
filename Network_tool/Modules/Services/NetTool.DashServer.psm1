# NetTool.DashServer
# The HTTP side of the phone dashboard, kept tiny because it runs in its own runspace: accepts
# LAN clients only, serves $Sync.Html at /<key> and $Sync.Json at /<key>/json. ASCII only.

Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\NetTool.Core.psm1') -DisableNameChecking

function Test-NtLanClient {
    param([string]$IP)
    $IP -match '^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|127\.|169\.254\.|::1$|fe80:|::ffff:(10|192\.168|172\.(1[6-9]|2\d|3[01]))\.)'
}

function Invoke-NtDashboardServer {
    [CmdletBinding()]
    param($Sync)
    $listener = $null
    try {
        $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Any, [int]$Sync.Port)
        $listener.Start()
        $Sync.Running = $true
        $Sync.Error = ''
    } catch {
        $Sync.Error = $_.Exception.Message
        $Sync.Running = $false
        return
    }
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    try {
        while (-not $Sync.Stop) {
            if (-not $listener.Pending()) { Start-Sleep -Milliseconds 120; continue }
            $c = $listener.AcceptTcpClient()
            try {
                $c.ReceiveTimeout = 2000
                $c.SendTimeout = 3000
                $remote = ([System.Net.IPEndPoint]$c.Client.RemoteEndPoint).Address.ToString()
                $st = $c.GetStream()
                $buf = New-Object byte[] 4096
                $req = ''
                $sw = [System.Diagnostics.Stopwatch]::StartNew()
                while ($req.IndexOf("`r`n`r`n") -lt 0 -and $sw.ElapsedMilliseconds -lt 2000 -and $req.Length -lt 16384) {
                    $n = $st.Read($buf, 0, $buf.Length)
                    if ($n -le 0) { break }
                    $req += [System.Text.Encoding]::ASCII.GetString($buf, 0, $n)
                }
                $path = ''
                if ($req -match '^GET\s+(\S+)\s+HTTP') { $path = $Matches[1] }
                $code = '404 Not Found'; $type = 'text/plain; charset=utf-8'; $body = 'Not found'
                if (-not (Test-NtLanClient $remote)) { $code = '403 Forbidden'; $body = 'Only devices on the local network may connect.' }
                elseif ($path -eq ('/' + $Sync.Key) -or $path -eq ('/' + $Sync.Key + '/')) { $code = '200 OK'; $type = 'text/html; charset=utf-8'; $body = [string]$Sync.Html }
                elseif ($path -eq ('/' + $Sync.Key + '/json')) { $code = '200 OK'; $type = 'application/json; charset=utf-8'; $body = [string]$Sync.Json }
                elseif ($path -eq ('/' + $Sync.Key + '/metrics')) { $code = '200 OK'; $type = 'text/plain; version=0.0.4; charset=utf-8'; $body = [string]$Sync.Metrics }
                $bytes = $utf8.GetBytes($body)
                $head = ("HTTP/1.1 {0}`r`nContent-Type: {1}`r`nContent-Length: {2}`r`nCache-Control: no-store`r`nX-Content-Type-Options: nosniff`r`nConnection: close`r`n`r`n" -f $code, $type, $bytes.Length)
                $hb = [System.Text.Encoding]::ASCII.GetBytes($head)
                $st.Write($hb, 0, $hb.Length)
                $st.Write($bytes, 0, $bytes.Length)
                $st.Flush()
                $Sync.Hits = [int]$Sync.Hits + 1
                $Sync.LastClient = $remote
            } catch { } finally { try { $c.Close() } catch { } }
        }
    } finally {
        try { $listener.Stop() } catch { }
        $Sync.Running = $false
    }
}

Export-ModuleMember -Function Test-NtLanClient, Invoke-NtDashboardServer
