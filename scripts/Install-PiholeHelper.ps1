<#
.SYNOPSIS
  Installs the Pi-hole helper relay and updates the dashboard to use it.

.DESCRIPTION
  - Reads your Pi-hole address + app password from the dashboard file you
    already edited (%LOCALAPPDATA%\PCCommandCenter\pc-case-command-center.html),
    so you do not have to type the password again. If it cannot find them,
    it asks (password input is hidden).
  - Writes them to pihole-helper-config.json in the install folder.
    That file contains your app password: never share or commit it.
  - Copies the updated dashboard (backing up your edited copy first) and
    the helper script into the install folder.
  - Creates scheduled task "PC Command Center - Pi-hole Helper" running
    at sign-in, starts it now, tests it, and restarts the dashboard.

  No administrator approval needed: the helper only listens on 127.0.0.1.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\Install-PiholeHelper.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
$installDir = Join-Path $env:LOCALAPPDATA "PCCommandCenter"
New-Item -ItemType Directory -Force -Path $installDir | Out-Null
$installedDashboard = Join-Path $installDir "pc-case-command-center.html"

# --- Recover Pi-hole address + app password from the edited dashboard ---
$baseUrl = $null
$appPassword = $null
if (Test-Path $installedDashboard) {
    $html = Get-Content $installedDashboard -Raw
    if ($html -match 'piholeBaseUrl:\s*"([^"]+)"') { $baseUrl = $Matches[1] }
    if ($html -match 'piholeAppPassword:\s*"([^"]+)"') { $appPassword = $Matches[1] }
}
if (-not $baseUrl -or $baseUrl -eq "http://pi.hole") {
    $entered = Read-Host "Pi-hole address [http://pi.hole]"
    $baseUrl = if ($entered) { $entered } else { "http://pi.hole" }
}
if (-not $appPassword) {
    $secure = Read-Host "Pi-hole app password (input hidden)" -AsSecureString
    $appPassword = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
        [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure))
}
if (-not $appPassword) { throw "No app password provided." }
Write-Host "Pi-hole address: $baseUrl"

# --- Test the credentials against Pi-hole directly, before installing ---
Write-Host "Testing Pi-hole login..."
try {
    $auth = Invoke-RestMethod -Method Post -Uri "$($baseUrl.TrimEnd('/'))/api/auth" `
        -ContentType "application/json" `
        -Body (@{ password = $appPassword } | ConvertTo-Json) -TimeoutSec 5
    $sid = $auth.session.sid
    $summary = Invoke-RestMethod -Uri "$($baseUrl.TrimEnd('/'))/api/stats/summary" `
        -Headers @{ "sid" = $sid; "X-FTL-SID" = $sid } -TimeoutSec 5
    Write-Host ("Pi-hole login works: {0} queries, {1}% blocked." -f `
        $summary.queries.total, [math]::Round($summary.queries.percent_blocked, 1))
    try {
        Invoke-RestMethod -Method Delete -Uri "$($baseUrl.TrimEnd('/'))/api/auth" `
            -Headers @{ "sid" = $sid; "X-FTL-SID" = $sid } -TimeoutSec 5 | Out-Null
    } catch { }
} catch {
    Write-Host "Pi-hole login FAILED: $($_.Exception.Message)"
    Write-Host "Check the address and app password, then run this again. Nothing was installed."
    return
}

# --- Write helper config + copy files ---
$config = [ordered]@{ baseUrl = $baseUrl.TrimEnd("/"); appPassword = $appPassword }
$config | ConvertTo-Json | Set-Content (Join-Path $installDir "pihole-helper-config.json") -Encoding UTF8

Copy-Item (Join-Path $PSScriptRoot "Start-PiholeHelper.ps1") $installDir -Force

$newDashboard = Join-Path $PSScriptRoot "pc-case-command-center.html"
if ((Test-Path $newDashboard) -and (Test-Path $installedDashboard)) {
    $backup = Join-Path $installDir ("pc-case-command-center.backup-" + (Get-Date -Format "yyyyMMdd-HHmmss") + ".html")
    Copy-Item $installedDashboard $backup
    Write-Host "Previous dashboard backed up to $backup"
    Copy-Item $newDashboard $installedDashboard -Force
    Write-Host "Dashboard updated (helper support added)."
}

# --- Scheduled task at sign-in ---
$user = "$env:USERDOMAIN\$env:USERNAME"
$helper = Join-Path $installDir "Start-PiholeHelper.ps1"
# conhost --headless: no console window at all. Plain powershell.exe with
# -WindowStyle Hidden can still leave a blank terminal window on Windows 11,
# and closing that window kills the script (exit 0xC000013A).
$action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" `
    -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$helper`""
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 0) `
    -RestartCount 10 -RestartInterval (New-TimeSpan -Minutes 1)
Register-ScheduledTask -TaskName "PC Command Center - Pi-hole Helper" -Action $action `
    -Trigger $trigger -Principal $principal -Settings $settings `
    -Description "Relays Pi-hole stats to the PC Command Center dashboard on 127.0.0.1:8086." `
    -Force | Out-Null
Write-Host "Scheduled task created: PC Command Center - Pi-hole Helper"

# Stop any old helper instance, start fresh, and test it
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like "*Start-PiholeHelper*" } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep -Seconds 1
Start-ScheduledTask -TaskName "PC Command Center - Pi-hole Helper"
Start-Sleep -Seconds 3
try {
    $test = Invoke-RestMethod -Uri "http://127.0.0.1:8086/pihole.json" -TimeoutSec 5
    Write-Host ("Helper works: {0} queries, {1}% blocked, {2} clients." -f `
        $test.queries, [math]::Round($test.percent, 1), $test.clients)
} catch {
    Write-Host "Helper test failed: $($_.Exception.Message)"
    Write-Host "Check the log: $installDir\pihole-helper.log"
    return
}

# --- Restart the dashboard so it picks up the helper ---
Get-CimInstance Win32_Process -Filter "Name='msedge.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like "*PCCommandCenter*" } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep -Seconds 1
Start-ScheduledTask -TaskName "PC Command Center"
Write-Host "Dashboard restarted. The Pi-hole tile should flip to LIVE within ~30 seconds."
