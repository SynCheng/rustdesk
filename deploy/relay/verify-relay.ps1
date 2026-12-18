<#
.SYNOPSIS
    Verify connectivity from Windows (dorm PC) to your self-hosted RustDesk hbbs/hbbr server.

.EXAMPLE
    .\verify-relay.ps1 -ServerHost rustdesk.example.com
    .\verify-relay.ps1 -ServerHost 203.0.113.10 -TimeoutMs 3000
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$ServerHost,

    [int]$TimeoutMs = 3000
)

$ErrorActionPreference = 'Stop'

Write-Host "=== RustDesk Self-Hosted Relay Connectivity Check ===" -ForegroundColor Cyan
Write-Host "Target Host : $ServerHost"
Write-Host "Timeout     : ${TimeoutMs} ms"
Write-Host ""

# 1. DNS Resolution
try {
    $addresses = [System.Net.Dns]::GetHostAddresses($ServerHost) |
        Where-Object { $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork }
    if (-not $addresses) {
        $addresses = [System.Net.Dns]::GetHostAddresses($ServerHost)
    }
    $resolvedIp = $addresses[0].IPAddressToString
    Write-Host "[PASS] DNS / IP resolved: $resolvedIp" -ForegroundColor Green
} catch {
    Write-Host "[FAIL] Cannot resolve '$ServerHost': $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

# 2. TCP Ports Check (21115, 21116, 21117)
$tcpPorts = @(
    @{ Port = 21115; Role = 'hbbs NAT type test' },
    @{ Port = 21116; Role = 'hbbs TCP hole punching / ID' },
    @{ Port = 21117; Role = 'hbbr Relay server' }
)

$allTcpOk = $true
foreach ($item in $tcpPorts) {
    $port = $item.Port
    $role = $item.Role
    $client = New-Object System.Net.Sockets.TcpClient
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $iar = $client.BeginConnect($resolvedIp, $port, $null, $null)
        $connected = $iar.AsyncWaitHandle.WaitOne($TimeoutMs, $false)
        $sw.Stop()
        if ($connected -and $client.Connected) {
            $client.EndConnect($iar)
            Write-Host ("[PASS] TCP {0,-5} ({1}) - RTT ~ {2} ms" -f $port, $role, $sw.ElapsedMilliseconds) -ForegroundColor Green
        } else {
            Write-Host ("[FAIL] TCP {0,-5} ({1}) - Timed out after {2} ms" -f $port, $role, $TimeoutMs) -ForegroundColor Red
            $allTcpOk = $false
        }
    } catch {
        $sw.Stop()
        Write-Host ("[FAIL] TCP {0,-5} ({1}) - {2}" -f $port, $role, $_.Exception.Message) -ForegroundColor Red
        $allTcpOk = $false
    } finally {
        $client.Close()
    }
}

# 3. UDP 21116 Basic Send Check
# Note: hbbs ignores malformed UDP packets silently, so no reply does not prove UDP is blocked,
# whereas an explicit ICMP Port Unreachable (SocketError ConnectionReset) proves UDP 21116 is closed.
Write-Host ""
Write-Host "[INFO] Probing UDP 21116 (hbbs registration / heartbeat)..." -ForegroundColor Yellow
$udp = New-Object System.Net.Sockets.UdpClient
$udp.Client.ReceiveTimeout = 1500
try {
    $udp.Connect($resolvedIp, 21116)
    $payload = [byte[]](0x00, 0x00)
    [void]$udp.Send($payload, $payload.Length)
    $remoteEp = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
    try {
        [void]$udp.Receive([ref]$remoteEp)
        Write-Host "[PASS] UDP 21116 responded." -ForegroundColor Green
    } catch [System.Net.Sockets.SocketException] {
        if ($_.Exception.SocketErrorCode -eq [System.Net.Sockets.SocketError]::TimedOut) {
            Write-Host "[WARN] UDP 21116 sent (no reply to dummy probe, which is normal for hbbs). Confirm registration in RustDesk client ('Ready') and 'docker logs rustdesk-hbbs'." -ForegroundColor Yellow
        } elseif ($_.Exception.SocketErrorCode -eq [System.Net.Sockets.SocketError]::ConnectionReset) {
            Write-Host "[FAIL] UDP 21116 returned ICMP Port Unreachable (hbbs not listening or UDP blocked)." -ForegroundColor Red
            $allTcpOk = $false
        } else {
            Write-Host "[WARN] UDP 21116 socket status: $($_.Exception.SocketErrorCode)" -ForegroundColor Yellow
        }
    }
} finally {
    $udp.Close()
}

Write-Host ""
if ($allTcpOk) {
    Write-Host "Summary: Core TCP relay/signaling ports are reachable." -ForegroundColor Green
    exit 0
} else {
    Write-Host "Summary: One or more required ports failed. Check VPS firewall, Cloud Security Group, and 'docker compose ps'." -ForegroundColor Red
    exit 2
}
