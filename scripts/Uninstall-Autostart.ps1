<#
.SYNOPSIS
  Removes the PC Command Center auto-launch scheduled tasks.
  Leaves the dashboard files in %LOCALAPPDATA%\PCCommandCenter in place;
  delete that folder yourself if you want them gone too.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList @(
        "-NoProfile", "-NoExit", "-ExecutionPolicy", "Bypass", "-File", "`"$PSCommandPath`"")
    return
}

foreach ($name in @("PC Command Center", "PC Command Center - Libre Hardware Monitor", "PC Command Center - Pi-hole Helper")) {
    if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $name -Confirm:$false
        Write-Host "Removed scheduled task: $name"
    } else {
        Write-Host "No scheduled task named: $name"
    }
}
Write-Host "Auto-launch removed. Dashboard files remain in $env:LOCALAPPDATA\PCCommandCenter"
