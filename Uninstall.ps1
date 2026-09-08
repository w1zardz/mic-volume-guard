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
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$scriptPaths = @(Join-Path $root 'src\MicVolumeGuard.ps1')

$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($task) {
    foreach ($action in $task.Actions) {
        if ($action.Arguments -match '^"([^"]+\\MicVolumeGuard\.vbs)"(?:\s|$)') {
            $scriptPaths += [IO.Path]::ChangeExtension($Matches[1], '.ps1')
        }
    }
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Host "Scheduled task '$TaskName' removed."
} else {
    Write-Host "Scheduled task '$TaskName' was not installed."
}

# Stop this installation's process, including legacy detached children.
& (Join-Path $root 'src\Stop-GuardProcess.ps1') -ScriptPaths $scriptPaths

if (-not $KeepLog) {
    $logDir = Join-Path $env:LOCALAPPDATA 'MicVolumeGuard'
    if (Test-Path -LiteralPath $logDir) {
        foreach ($name in @('MicVolumeGuard.log', 'MicVolumeGuard.log.1')) {
            Remove-Item -LiteralPath (Join-Path $logDir $name) -Force -ErrorAction SilentlyContinue
        }
        if (-not (Get-ChildItem -LiteralPath $logDir -Force)) {
            Remove-Item -LiteralPath $logDir -Force -ErrorAction SilentlyContinue
        }
        Write-Host 'Guard logs removed.'
    }
}

Write-Host 'Mic Volume Guard uninstalled.' -ForegroundColor Green
