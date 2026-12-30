<#
.SYNOPSIS
  Launches the PC Command Center dashboard fullscreen on the small in-case monitor.

.DESCRIPTION
  - Picks the smallest non-primary monitor (the in-case screen). If there is
    only one monitor, uses that one. Override with -MonitorIndex if needed.
  - Launches Microsoft Edge in kiosk fullscreen mode with its own dedicated
    profile, so it never hijacks your normal Edge windows.
  - Edge kiosk mode always opens on the primary display and ignores
    --window-position, so this script moves the window onto the target
    monitor with SetWindowPos after launch.
  - Waits briefly for Libre Hardware Monitor's local web server so the
    CPU/GPU tiles come up live instead of in demo mode. Launches anyway
    if it never answers; the dashboard labels demo data clearly.
  - Safe to run twice: if the dashboard is already open, it exits.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\Start-CommandCenter.ps1
#>
[CmdletBinding()]
param(
    [string]$DashboardPath,
    [int]$MonitorIndex = -1,
    [int]$DelaySeconds = 0
)

$ErrorActionPreference = "Stop"
# NOTE: $PSScriptRoot is empty inside param() defaults on Windows
# PowerShell 5.1, so resolve the default path here in the script body.
if (-not $DashboardPath) {
    $DashboardPath = Join-Path $PSScriptRoot "pc-case-command-center.html"
}
$installDir = Join-Path $env:LOCALAPPDATA "PCCommandCenter"
$profileDir = Join-Path $installDir "EdgeProfile"
$logFile = Join-Path $installDir "launcher.log"
New-Item -ItemType Directory -Force -Path $installDir | Out-Null

function Write-Log([string]$Message) {
    $line = "{0}  {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message
    Add-Content -Path $logFile -Value $line -Encoding UTF8
    Write-Host $line
}

if ($DelaySeconds -gt 0) { Start-Sleep -Seconds $DelaySeconds }

if (-not (Test-Path $DashboardPath)) {
    Write-Log "ERROR: dashboard not found at $DashboardPath"
    throw "Dashboard not found: $DashboardPath"
}
$DashboardPath = (Resolve-Path $DashboardPath).Path

# --- Already running? (dedicated Edge profile is the fingerprint) ---
$running = Get-CimInstance Win32_Process -Filter "Name='msedge.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like "*PCCommandCenter*EdgeProfile*" }
if ($running) {
    Write-Log "Dashboard already running (PID $($running[0].ProcessId)); nothing to do."
    return
}

# --- Find Edge ---
$edge = @(
    "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
    "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
    "$env:LOCALAPPDATA\Microsoft\Edge\Application\msedge.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $edge) { throw "Microsoft Edge not found." }

# --- Pick the target monitor (real pixels, DPI-aware) ---
Add-Type -AssemblyName System.Windows.Forms
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class Win32 {
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool SetWindowPos(
        IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
}
"@
[void][Win32]::SetProcessDPIAware()

$screens = [System.Windows.Forms.Screen]::AllScreens
for ($i = 0; $i -lt $screens.Count; $i++) {
    $b = $screens[$i].Bounds
    Write-Log ("Monitor {0}: {1}x{2} at ({3},{4}){5}" -f $i, $b.Width, $b.Height, $b.X, $b.Y,
        $(if ($screens[$i].Primary) { " [primary]" } else { "" }))
}
if ($MonitorIndex -ge 0 -and $MonitorIndex -lt $screens.Count) {
    $target = $screens[$MonitorIndex]
} else {
    $nonPrimary = @($screens | Where-Object { -not $_.Primary })
    if ($nonPrimary.Count -gt 0) {
        # The in-case screen is almost always the smallest display attached.
        $target = $nonPrimary | Sort-Object { $_.Bounds.Width * $_.Bounds.Height } | Select-Object -First 1
    } else {
        $target = $screens[0]
    }
}
$bounds = $target.Bounds
Write-Log "Target monitor: $($bounds.Width)x$($bounds.Height) at ($($bounds.X),$($bounds.Y))"

# --- Give Libre Hardware Monitor a head start (dashboard works without it) ---
$deadline = (Get-Date).AddSeconds(20)
while ((Get-Date) -lt $deadline) {
    try {
        $null = Invoke-WebRequest -Uri "http://127.0.0.1:8085/data.json" -TimeoutSec 2 -UseBasicParsing
        Write-Log "Libre Hardware Monitor is answering on port 8085."
        break
    } catch {
        Start-Sleep -Seconds 2
    }
}

# --- Launch Edge kiosk fullscreen with a dedicated profile ---
$fileUri = ([System.Uri]$DashboardPath).AbsoluteUri
$edgeArgs = @(
    "--kiosk", $fileUri,
    "--edge-kiosk-type=fullscreen",
    "--user-data-dir=`"$profileDir`"",
    "--window-position=$($bounds.X),$($bounds.Y)",
    "--window-size=$($bounds.Width),$($bounds.Height)",
    "--no-first-run",
    "--disable-session-crashed-bubble",
    "--overscroll-history-navigation=0"
)
Write-Log "Launching Edge kiosk: $fileUri"
Start-Process -FilePath $edge -ArgumentList $edgeArgs

# --- Move the kiosk window onto the target monitor ---
# Kiosk mode opens on the primary display; SetWindowPos fixes placement.
# Repeat a few times because Edge may re-snap to fullscreen on the primary
# display during its first seconds.
$SWP_SHOWWINDOW = 0x0040
$HWND_TOP = [IntPtr]::Zero
for ($attempt = 0; $attempt -lt 5; $attempt++) {
    Start-Sleep -Milliseconds 700
    $proc = Get-CimInstance Win32_Process -Filter "Name='msedge.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like "*PCCommandCenter*EdgeProfile*" } |
        ForEach-Object { Get-Process -Id $_.ProcessId -ErrorAction SilentlyContinue } |
        Where-Object { $_.MainWindowHandle -ne [IntPtr]::Zero } |
        Select-Object -First 1
    if ($proc) {
        [void][Win32]::ShowWindow($proc.MainWindowHandle, 9)  # SW_RESTORE
        [void][Win32]::SetWindowPos($proc.MainWindowHandle, $HWND_TOP,
            $bounds.X, $bounds.Y, $bounds.Width, $bounds.Height, $SWP_SHOWWINDOW)
        Write-Log "Placed dashboard window on target monitor (attempt $($attempt + 1))."
    }
}
Write-Log "Done. To close the dashboard: Alt+F4 while it is focused, or end the Edge task using the PCCommandCenter profile."
