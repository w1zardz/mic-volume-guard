<#
.SYNOPSIS
    Removes Mic Volume Guard: stops the locker and deletes the scheduled task.

.PARAMETER TaskName
    Scheduled task name. Default: MicVolumeGuard.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Uninstall.ps1
#>
[CmdletBinding()]
param(
    [string]$TaskName = 'MicVolumeGuard',
    [switch]$KeepLog
)

$ErrorActionPreference = 'Continue'

$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($task) {
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Host "Scheduled task '$TaskName' removed."
} else {
    Write-Host "Scheduled task '$TaskName' was not installed."
}

# Kill any running instance started outside the task.
Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" |
    Where-Object { $_.CommandLine -like '*MicVolumeGuard.ps1*' } |
    ForEach-Object {
        Write-Host "Stopping PID $($_.ProcessId)..."
        Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
    }

if (-not $KeepLog) {
    $logDir = Join-Path $env:LOCALAPPDATA 'MicVolumeGuard'
    if (Test-Path -LiteralPath $logDir) {
        Remove-Item -LiteralPath $logDir -Recurse -Force -ErrorAction SilentlyContinue
        Write-Host 'Log directory removed.'
    }
}

Write-Host 'Mic Volume Guard uninstalled.' -ForegroundColor Green
