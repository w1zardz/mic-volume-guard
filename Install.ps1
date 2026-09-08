<#
.SYNOPSIS
    Installs Mic Volume Guard as a hidden background task that starts with Windows.

.DESCRIPTION
    Registers a Scheduled Task that launches the microphone volume locker at logon,
    with no console window, no tray icon and no administrator rights required.

    The hidden launcher restarts failed workers, with Task Scheduler recovery
    enabled as a fallback.

.PARAMETER Target
    Volume to lock every microphone at, in percent. Default: 100.

.PARAMETER Unmute
    Also keep every microphone unmuted.

.PARAMETER TaskName
    Scheduled task name. Default: MicVolumeGuard.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Install.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Install.ps1 -Target 100 -Unmute

.LINK
    https://github.com/w1zardz/mic-volume-guard
#>
[CmdletBinding()]
param(
    [ValidateRange(0, 100)]
    [int]$Target = 100,

    [switch]$Unmute,

    [string]$TaskName = 'MicVolumeGuard'
)

$ErrorActionPreference = 'Stop'

$root      = Split-Path -Parent $MyInvocation.MyCommand.Path
$launcher  = Join-Path $root 'src\MicVolumeGuard.vbs'
$psScript  = Join-Path $root 'src\MicVolumeGuard.ps1'
$stopScript = Join-Path $root 'src\Stop-GuardProcess.ps1'

if (-not (Test-Path -LiteralPath $launcher)) { throw "Launcher not found: $launcher" }
if (-not (Test-Path -LiteralPath $psScript)) { throw "Script not found: $psScript" }
if (-not (Test-Path -LiteralPath $stopScript)) { throw "Script not found: $stopScript" }

$arguments = '"{0}" -Target {1}' -f $launcher, $Target
if ($Unmute) { $arguments += ' -Unmute' }

Write-Host "Installing scheduled task '$TaskName'..."

# Remove a previous installation, if any.
$existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
$oldScriptPaths = @($psScript)
if ($existing) {
    Write-Host 'Removing the previous installation...'
    foreach ($oldAction in $existing.Actions) {
        if ($oldAction.Arguments -match '^"([^"]+\\MicVolumeGuard\.vbs)"(?:\s|$)') {
            $oldScriptPaths += [IO.Path]::ChangeExtension($Matches[1], '.ps1')
        }
    }
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
}
& $stopScript -ScriptPaths $oldScriptPaths

$userId    = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$action    = New-ScheduledTaskAction -Execute (Join-Path $env:WINDIR 'System32\wscript.exe') -Argument $arguments -WorkingDirectory $root
$trigger   = New-ScheduledTaskTrigger -AtLogOn -User $userId
$principal = New-ScheduledTaskPrincipal -UserId $userId -LogonType Interactive -RunLevel Limited
$settings  = New-ScheduledTaskSettingsSet `
                -AllowStartIfOnBatteries `
                -DontStopIfGoingOnBatteries `
                -StartWhenAvailable `
                -RestartCount 999 `
                -RestartInterval (New-TimeSpan -Minutes 1) `
                -ExecutionTimeLimit ([TimeSpan]::Zero) `
                -MultipleInstances IgnoreNew

Register-ScheduledTask -TaskName $TaskName `
                       -Action $action `
                       -Trigger $trigger `
                       -Principal $principal `
                       -Settings $settings `
                       -Description 'Locks the volume of every microphone at a fixed level (Mic Volume Guard).' | Out-Null

Start-ScheduledTask -TaskName $TaskName

Write-Host ''
Write-Host "Installed and requested startup at $Target%. Check Status.bat and the log to verify your devices." -ForegroundColor Green
Write-Host "The locker starts automatically at every logon."
Write-Host "Log: $env:LOCALAPPDATA\MicVolumeGuard\MicVolumeGuard.log"
Write-Host "Remove with: powershell -ExecutionPolicy Bypass -File .\Uninstall.ps1"
