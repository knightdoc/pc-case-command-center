<#
.SYNOPSIS
  Tiny local relay so the dashboard can read Pi-hole stats.

.DESCRIPTION
  Pi-hole's API does not send CORS headers, so a browser page opened from
  a local file cannot read it directly. This helper runs on the same PC,
  polls Pi-hole server-side (no CORS involved), and serves the numbers at
  http://127.0.0.1:8086/pihole.json with CORS allowed.

  It binds to 127.0.0.1 only: nothing on your network can reach it.
  Config (Pi-hole address + app password) lives in
  pihole-helper-config.json next to this script. Never share that file.
#>
[CmdletBinding()]
param([int]$Port = 8086)

$ErrorActionPreference = "Continue"
$configPath = Join-Path $PSScriptRoot "pihole-helper-config.json"
$logFile = Join-Path $PSScriptRoot "pihole-helper.log"

function Write-Log([string]$Message) {
    $line = "{0}  {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message
    Add-Content -Path $logFile -Value $line -Encoding UTF8
}

if (-not (Test-Path $configPath)) {
    Write-Log "ERROR: config not found at $configPath"
    throw "Config not found: $configPath"
}
$config = Get-Content $configPath -Raw | ConvertFrom-Json
$baseUrl = ([string]$config.baseUrl).TrimEnd("/")
$password = [string]$config.appPassword

$script:cache = $null
$script:cacheAt = [DateTime]::MinValue

function Get-PiholeStats {
    if ($script:cache -and ((Get-Date) - $script:cacheAt).TotalSeconds -lt 20) {
        return $script:cache
    }
    $auth = Invoke-RestMethod -Method Post -Uri "$baseUrl/api/auth" `
        -ContentType "application/json" `
        -Body (@{ password = $password } | ConvertTo-Json) -TimeoutSec 5
    $sid = $auth.session.sid
    if (-not $sid) { throw "Pi-hole auth returned no session id" }
    try {
        $headers = @{ "sid" = $sid; "X-FTL-SID" = $sid }
        $summary = Invoke-RestMethod -Uri "$baseUrl/api/stats/summary" -Headers $headers -TimeoutSec 5
        $blocking = Invoke-RestMethod -Uri "$baseUrl/api/dns/blocking" -Headers $headers -TimeoutSec 5
    } finally {
        try {
            Invoke-RestMethod -Method Delete -Uri "$baseUrl/api/auth" `
                -Headers @{ "sid" = $sid; "X-FTL-SID" = $sid } -TimeoutSec 5 | Out-Null
        } catch { }
    }
    $isBlocking = $null
    if ($blocking.blocking -eq "enabled" -or $blocking.blocking -eq $true) { $isBlocking = $true }
    elseif ($blocking.blocking -eq "disabled" -or $blocking.blocking -eq $false) { $isBlocking = $false }
    $stats = [ordered]@{
        percent  = $summary.queries.percent_blocked
        queries  = $summary.queries.total
        blocked  = $summary.queries.blocked
        clients  = $summary.clients.active
        blocking = $isBlocking
    }
    $script:cache = $stats
    $script:cacheAt = Get-Date
    return $stats
}

# Bind with retries: after a reboot or an update, the previous helper
# instance can hold the port for a few seconds. If the port never frees
# up, exit non-zero so Task Scheduler's restart-on-failure kicks in
# instead of the task quietly sitting in "Ready" with the tile on DEMO.
$listener = $null
$started = $false
for ($attempt = 1; $attempt -le 24; $attempt++) {
    try {
        $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $Port)
        $listener.Start()
        $started = $true
        break
    } catch {
        Write-Log "WARN: port $Port not free yet (attempt $attempt/24): $($_.Exception.Message)"
        Start-Sleep -Seconds 5
    }
}
if (-not $started) {
    Write-Log "ERROR: could not bind 127.0.0.1:$Port after 2 minutes; exiting so Task Scheduler can restart the helper."
    exit 1
}
Write-Log "Pi-hole helper listening on http://127.0.0.1:$Port/pihole.json (Pi-hole at $baseUrl)"

$consecutiveErrors = 0
while ($true) {
    $client = $null
    try {
        $client = $listener.AcceptTcpClient()
        $stream = $client.GetStream()
        $stream.ReadTimeout = 3000
        $reader = New-Object System.IO.StreamReader($stream)
        $requestLine = $reader.ReadLine()
        # Drain headers
        while ($true) {
            $line = $reader.ReadLine()
            if ([string]::IsNullOrEmpty($line)) { break }
        }
        $status = "200 OK"
        try {
            if ($requestLine -match "^GET\s+/pihole\.json") {
                $body = Get-PiholeStats | ConvertTo-Json -Compress
            } else {
                $status = "404 Not Found"
                $body = '{"error":"not found"}'
            }
        } catch {
            $status = "502 Bad Gateway"
            $body = (@{ error = $_.Exception.Message } | ConvertTo-Json -Compress)
            Write-Log "ERROR fetching Pi-hole stats: $($_.Exception.Message)"
        }
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
        $header = "HTTP/1.1 $status`r`nContent-Type: application/json`r`n" +
                  "Access-Control-Allow-Origin: *`r`nCache-Control: no-store`r`n" +
                  "Content-Length: $($bytes.Length)`r`nConnection: close`r`n`r`n"
        $headerBytes = [System.Text.Encoding]::ASCII.GetBytes($header)
        $stream.Write($headerBytes, 0, $headerBytes.Length)
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush()
        $consecutiveErrors = 0
    } catch {
        $consecutiveErrors++
        Write-Log "ERROR handling request ($consecutiveErrors in a row): $($_.Exception.Message)"
        if ($consecutiveErrors -ge 10) {
            Write-Log "ERROR: too many consecutive failures; exiting so Task Scheduler can restart the helper."
            exit 1
        }
        Start-Sleep -Seconds 2
    } finally {
        if ($client) { $client.Close() }
    }
}
