<#
.SYNOPSIS
    Dependency-free regression checks for Windows PowerShell 5.1.
.PARAMETER Hardware
    Also exercises real capture endpoints. Briefly changes their volumes and
    leaves them at 100%, preserving their mute state. Run without another guard.
#>
[CmdletBinding()]
param([switch]$Hardware)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repo = Split-Path -Parent $PSScriptRoot
$guard = Join-Path $repo 'src\MicVolumeGuard.ps1'
$testRoot = Join-Path $repo ('.test-work\guard regression ' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $testRoot -Force | Out-Null

Get-ChildItem -LiteralPath $repo -Recurse -Filter *.ps1 | Where-Object {
    $_.FullName -notlike '*\.test-work\*'
} | ForEach-Object {
    $parseErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$null, [ref]$parseErrors) | Out-Null
    if ($parseErrors) { throw ($parseErrors | Out-String) }
}
Write-Host 'PASS: PowerShell syntax'

# The real launcher must stay alive and restart failed children with backoff.
Copy-Item -LiteralPath (Join-Path $repo 'src\MicVolumeGuard.vbs') -Destination $testRoot
Set-Content -LiteralPath (Join-Path $testRoot 'MicVolumeGuard.ps1') -Encoding UTF8 -Value @'
$counterPath = Join-Path $PSScriptRoot 'launcher-attempts.txt'
$attempt = 1
if (Test-Path -LiteralPath $counterPath) { $attempt = [int](Get-Content -LiteralPath $counterPath) + 1 }
Set-Content -LiteralPath $counterPath -Value $attempt
if ($attempt -lt 3) { exit 23 }
exit 0
'@
$launcherClock = [Diagnostics.Stopwatch]::StartNew()
$launcher = Start-Process -FilePath (Join-Path $env:WINDIR 'System32\cscript.exe') -WindowStyle Hidden -PassThru -ArgumentList (
    '//nologo "{0}"' -f (Join-Path $testRoot 'MicVolumeGuard.vbs'))
try {
    if ($launcher.WaitForExit(300)) { throw 'Launcher detached from its child.' }
    if (-not $launcher.WaitForExit(10000)) { throw 'Launcher did not exit.' }
    if ($launcher.ExitCode -ne 0) { throw ('Launcher did not stop after clean exit: ' + $launcher.ExitCode) }
    if ([int](Get-Content -LiteralPath (Join-Path $testRoot 'launcher-attempts.txt')) -ne 3) { throw 'Failed children were not restarted.' }
    if ($launcherClock.ElapsedMilliseconds -lt 3000) { throw 'Repeated failures did not back off.' }
} finally {
    if (-not $launcher.HasExited) { Stop-Process -Id $launcher.Id -Force }
}
Write-Host 'PASS: hidden launcher restarts failures with backoff, then honors a clean exit'

# Upgrade/uninstall must stop only the specified installation, even when an
# unrelated process uses the same script filename in a different directory.
$targetScript = Join-Path $testRoot 'MicVolumeGuard.ps1'
$otherDir = Join-Path $testRoot 'unrelated'
New-Item -ItemType Directory -Path $otherDir | Out-Null
$otherScript = Join-Path $otherDir 'MicVolumeGuard.ps1'
Set-Content -LiteralPath $targetScript -Value 'Start-Sleep -Seconds 30' -Encoding UTF8
Copy-Item -LiteralPath $targetScript -Destination $otherScript
$testProcesses = @()
try {
    foreach ($path in @($targetScript, $otherScript)) {
        $testProcesses += Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -PassThru -ArgumentList (
            '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}"' -f $path)
    }
    & (Join-Path $repo 'src\Stop-GuardProcess.ps1') -ScriptPaths @($targetScript)
    if (-not $testProcesses[0].WaitForExit(5000)) { throw 'Targeted process survived cleanup.' }
    if ($testProcesses[1].HasExited) { throw 'Cleanup stopped an unrelated installation.' }
} finally {
    foreach ($process in $testProcesses) {
        if (-not $process.HasExited) { Stop-Process -Id $process.Id -Force }
    }
}
Write-Host 'PASS: process cleanup is scoped to the installation path'

# Fault injection only in a temporary copy: the real PowerShell host must exit
# when the C# worker fails, rather than remain alive and silently do no work.
$faultScript = Join-Path $testRoot 'FaultGuard.ps1'
$source = Get-Content -LiteralPath $guard -Raw
$needle = '(private static void WorkerLoop\(\)\s*\{\s*try\s*\{)'
if (-not [regex]::IsMatch($source, $needle)) { throw 'Worker injection point was not found.' }
$faultSource = [regex]::Replace($source, $needle, '$1' + "`r`n" + '                if (DateTime.UtcNow.Year > 2000) throw new Exception("injected worker failure");', 1)
$faultSource = $faultSource.Replace("'Local\MicVolumeGuard_'", "'Local\MicVolumeGuard_Test_$([guid]::NewGuid().ToString('N'))_'" )
Set-Content -LiteralPath $faultScript -Value $faultSource -Encoding UTF8
$faultLog = Join-Path $testRoot 'fault.log'
$fault = Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -PassThru -ArgumentList (
    '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" -Quiet -LogPath "{1}"' -f $faultScript, $faultLog
) -RedirectStandardError (Join-Path $testRoot 'fault.stderr.txt')
try {
    if (-not $fault.WaitForExit(10000)) { throw 'Worker failure did not terminate the host.' }
    if ($fault.ExitCode -eq 0) { throw 'Worker failure produced a success exit code.' }
    if ((Get-Content -LiteralPath $faultLog -Raw) -notmatch 'worker error: injected worker failure') {
        throw 'Injected worker failure was not logged.'
    }
} finally {
    if (-not $fault.HasExited) { Stop-Process -Id $fault.Id -Force }
}
Write-Host 'PASS: worker failure is logged and terminates the host with an error'

# Compile the actual COM interop and verify device enumeration.
. $guard -Status
$before = @([MicVolumeGuard.MicLock]::ListDevices())
Write-Host ('PASS: interop compiled; {0} active capture endpoints' -f $before.Count)
if (-not $Hardware) { Write-Host 'SKIP: live volume changes (use -Hardware)'; return }
if ($before.Count -eq 0) { throw 'Hardware tests need at least one active capture endpoint.' }

function Wait-AllAt100([int]$TimeoutMs) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    do {
        $rows = @([MicVolumeGuard.MicLock]::ListDevices())
        $wrong = @($rows | Where-Object { ($_ -split '\|')[1] -ne '100' })
        if ($rows.Count -eq $before.Count -and $wrong.Count -eq 0) { return $timer.Elapsed.TotalMilliseconds }
        Start-Sleep -Milliseconds 5
    } while ($timer.ElapsedMilliseconds -lt $TimeoutMs)
    throw ('Microphone levels did not return to 100%: ' + ($rows -join '; '))
}

$live = $null
try {
    [MicVolumeGuard.MicLock]::ApplyOnce(73, $false) | Out-Null
    $liveLog = Join-Path $testRoot 'live.log'
    $live = Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -PassThru -ArgumentList (
        '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" -Quiet -RescanSeconds 0 -LogPath "{1}"' -f $guard, $liveLog
    ) -RedirectStandardError (Join-Path $testRoot 'live.stderr.txt')
    $startupMs = Wait-AllAt100 5000
    Write-Host ('PASS: initial enforcement without safety rescan ({0:0.0} ms including process startup)' -f $startupMs)

    foreach ($level in @(61, 37, 84)) {
        [MicVolumeGuard.MicLock]::ApplyOnce($level, $false) | Out-Null
        $elapsedMs = Wait-AllAt100 2000
        Write-Host ('PASS: external {0}% change reverted on all devices ({1:0.0} ms observation)' -f $level, $elapsedMs)
    }
    $after = @([MicVolumeGuard.MicLock]::ListDevices())
    foreach ($row in $before) {
        $parts = $row -split '\|'
        $match = @($after | Where-Object { ($_ -split '\|')[3] -eq $parts[3] })
        if ($match.Count -ne 1 -or ($match[0] -split '\|')[2] -ne $parts[2]) { throw 'Mute state changed.' }
    }
    Write-Host 'PASS: mute state preserved on all devices'

    $duplicate = Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -PassThru -ArgumentList (
        '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" -Quiet' -f $guard)
    try {
        if (-not $duplicate.WaitForExit(5000)) { throw 'Duplicate guard remained running.' }
        if ($duplicate.ExitCode -ne 0 -or $live.HasExited) { throw 'Single-instance guard failed.' }
    } finally { if (-not $duplicate.HasExited) { Stop-Process -Id $duplicate.Id -Force } }
    Write-Host 'PASS: duplicate process exits while the original remains running'

    $live.Refresh()
    $cpuBefore = $live.TotalProcessorTime.TotalMilliseconds
    Start-Sleep -Seconds 10
    $live.Refresh()
    if ($live.HasExited) { throw 'Guard exited unexpectedly.' }
    $cpuMs = $live.TotalProcessorTime.TotalMilliseconds - $cpuBefore
    Write-Host ('MEASURED: {0:0.00} ms CPU during 10 seconds idle; {1:0.0} MB working set' -f $cpuMs, ($live.WorkingSet64 / 1MB))
    if ((Get-Content -LiteralPath $liveLog -Raw) -match '(worker|attach|enforce) error') { throw 'Live guard logged an error.' }
} finally {
    if ($null -ne $live -and -not $live.HasExited) { Stop-Process -Id $live.Id -Force }
    [MicVolumeGuard.MicLock]::ApplyOnce(100, $false) | Out-Null
}
Write-Host ('PASS: live tests completed; diagnostics in ' + $testRoot)
