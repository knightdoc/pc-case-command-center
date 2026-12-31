<#
.SYNOPSIS
  Installs auto-launch for the PC Command Center dashboard at Windows sign-in.

.DESCRIPTION
  What this does:
    1. Copies the dashboard HTML and launcher to %LOCALAPPDATA%\PCCommandCenter
       (so it still works if you clean out your Downloads folder).
    2. Creates a scheduled task "PC Command Center" that runs the launcher
       ~10 seconds after you sign in. It opens Edge fullscreen on the
       smallest non-primary monitor (the in-case screen).
    3. If Libre Hardware Monitor is installed, creates a second task
       "PC Command Center - Libre Hardware Monitor" that starts it at
       sign-in with highest privileges, so CPU/GPU sensors work without
       a UAC prompt every boot. In Libre Hardware Monitor itself, enable
       Options > Remote Web Server > Run (port 8085), plus
       Options > Start Minimized and Minimize To Tray.

  It asks for administrator approval once, only because creating the
  highest-privileges sensor task requires it. Nothing is installed
  system-wide and no settings outside these two tasks are changed.

  To remove everything later, run Uninstall-Autostart.ps1.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\Install-Autostart.ps1 -StartNow
#>
[CmdletBinding()]
param(
    [string]$DashboardPath,
    [switch]$StartNow
)

$ErrorActionPreference = "Stop"

# --- Self-elevate once (needed for the highest-privileges sensor task) ---
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "Requesting administrator approval (one time, for the sensor task)..."
    # -NoExit keeps the elevated window open so the output (monitor list,
    # task confirmations, or any error) stays readable instead of flashing by.
    $argList = @("-NoProfile", "-NoExit", "-ExecutionPolicy", "Bypass", "-File", "`"$PSCommandPath`"")
    if ($DashboardPath) { $argList += @("-DashboardPath", "`"$DashboardPath`"") }
    if ($StartNow) { $argList += "-StartNow" }
    Start-Process powershell.exe -Verb RunAs -ArgumentList $argList
    return
}

$installDir = Join-Path $env:LOCALAPPDATA "PCCommandCenter"
New-Item -ItemType Directory -Force -Path $installDir | Out-Null

# --- Find the dashboard HTML ---
if (-not $DashboardPath) {
    $candidates = @(
        (Join-Path $PSScriptRoot "pc-case-command-center.html"),
        (Join-Path $PSScriptRoot "..\pc-case-command-center.html"),
        (Join-Path $env:USERPROFILE "Downloads\pc-case-command-center.html"),
        (Join-Path $env:USERPROFILE "Desktop\pc-case-command-center.html"),
        (Join-Path $env:USERPROFILE "Documents\pc-case-command-center.html")
    )
    $DashboardPath = $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
}
if (-not $DashboardPath -or -not (Test-Path $DashboardPath)) {
    throw "Could not find pc-case-command-center.html. Put it next to this script, or pass -DashboardPath <path>."
}

# --- Copy files into place (keep an existing edited dashboard: it may hold
#     your Pi-hole app password and settings) ---
$installedDashboard = Join-Path $installDir "pc-case-command-center.html"
if ((Resolve-Path $DashboardPath).Path -ne $installedDashboard) {
    if (Test-Path $installedDashboard) {
        $backup = Join-Path $installDir ("pc-case-command-center.backup-" + (Get-Date -Format "yyyyMMdd-HHmmss") + ".html")
        Copy-Item $installedDashboard $backup
        Write-Host "Existing dashboard backed up to $backup"
    }
    Copy-Item $DashboardPath $installedDashboard -Force
}
Copy-Item (Join-Path $PSScriptRoot "Start-CommandCenter.ps1") $installDir -Force
if (Test-Path (Join-Path $PSScriptRoot "Uninstall-Autostart.ps1")) {
    Copy-Item (Join-Path $PSScriptRoot "Uninstall-Autostart.ps1") $installDir -Force
}
Write-Host "Installed dashboard to $installedDashboard"

# --- Show the monitors so the target choice is visible ---
Add-Type -AssemblyName System.Windows.Forms
$screens = [System.Windows.Forms.Screen]::AllScreens
for ($i = 0; $i -lt $screens.Count; $i++) {
    $b = $screens[$i].Bounds
    Write-Host ("Monitor {0}: {1}x{2} at ({3},{4}){5}" -f $i, $b.Width, $b.Height, $b.X, $b.Y,
        $(if ($screens[$i].Primary) { " [primary]" } else { "" }))
}
Write-Host "The dashboard will open on the smallest non-primary monitor."

$user = "$env:USERDOMAIN\$env:USERNAME"
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 0)

# --- Task 1: dashboard launcher at sign-in ---
$launcher = Join-Path $installDir "Start-CommandCenter.ps1"
# conhost --headless: no console window at all. Plain powershell.exe with
# -WindowStyle Hidden can still leave a blank terminal window on Windows 11,
# and closing that window kills the script (exit 0xC000013A).
$action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" `
    -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$launcher`""
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
$trigger.Delay = "PT10S"
$taskPrincipal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
Register-ScheduledTask -TaskName "PC Command Center" -Action $action -Trigger $trigger `
    -Principal $taskPrincipal -Settings $settings `
    -Description "Opens the PC Command Center dashboard fullscreen on the in-case monitor at sign-in." `
    -Force | Out-Null
Write-Host "Scheduled task created: PC Command Center (at sign-in, 10s delay)"

# --- Task 2: Libre Hardware Monitor at sign-in, highest privileges ---
$lhm = $null
$cmd = Get-Command "LibreHardwareMonitor.exe" -ErrorAction SilentlyContinue
if ($cmd) { $lhm = $cmd.Source }
if (-not $lhm) {
    $lhm = @(
        (Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Packages\LibreHardwareMonitor.LibreHardwareMonitor*\LibreHardwareMonitor.exe"),
        (Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Packages\LibreHardwareMonitor.LibreHardwareMonitor*\**\LibreHardwareMonitor.exe"),
        "$env:ProgramFiles\LibreHardwareMonitor\LibreHardwareMonitor.exe",
        "${env:ProgramFiles(x86)}\LibreHardwareMonitor\LibreHardwareMonitor.exe",
        (Join-Path $env:LOCALAPPDATA "Programs\LibreHardwareMonitor\LibreHardwareMonitor.exe")
    ) | ForEach-Object { Get-Item $_ -ErrorAction SilentlyContinue } |
        Select-Object -First 1 -ExpandProperty FullName
}
if ($lhm) {
    $lhmAction = New-ScheduledTaskAction -Execute $lhm -WorkingDirectory (Split-Path $lhm)
    $lhmTrigger = New-ScheduledTaskTrigger -AtLogOn -User $user
    $lhmPrincipal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
    Register-ScheduledTask -TaskName "PC Command Center - Libre Hardware Monitor" `
        -Action $lhmAction -Trigger $lhmTrigger -Principal $lhmPrincipal -Settings $settings `
        -Description "Starts Libre Hardware Monitor at sign-in so the PC Command Center can read CPU/GPU sensors." `
        -Force | Out-Null
    Write-Host "Scheduled task created: PC Command Center - Libre Hardware Monitor"
    Write-Host "  Found at: $lhm"
    Write-Host "  In Libre Hardware Monitor, enable: Options > Remote Web Server > Run (port 8085),"
    Write-Host "  Options > Start Minimized, and Options > Minimize To Tray."
} else {
    Write-Host "Libre Hardware Monitor not found, so no sensor task was created."
    Write-Host "Install it with:  winget install LibreHardwareMonitor.LibreHardwareMonitor"
    Write-Host "Then re-run this installer. The dashboard still launches without it (demo CPU/GPU values)."
}

if ($StartNow) {
    if ($lhm) { Start-ScheduledTask -TaskName "PC Command Center - Libre Hardware Monitor" }
    Start-ScheduledTask -TaskName "PC Command Center"
    Write-Host "Started now. Give it a few seconds to land on the case screen."
}

Write-Host ""
Write-Host "Done. The dashboard will auto-launch every time you sign in."
Write-Host "To remove: powershell -ExecutionPolicy Bypass -File `"$installDir\Uninstall-Autostart.ps1`""
