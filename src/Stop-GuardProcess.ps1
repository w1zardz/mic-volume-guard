# Stop only background guards launched from the supplied installation paths.
# This also handles the old fire-and-forget VBS launcher during an upgrade.
[CmdletBinding()]
param([Parameter(Mandatory)][string[]]$ScriptPaths)

$patterns = @($ScriptPaths | ForEach-Object {
    '(?i)(?:^|\s)-File\s+"?' + [regex]::Escape([IO.Path]::GetFullPath($_)) + '"?(?:\s|$)'
})
Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" | ForEach-Object {
    $process = $_
    if ($process.ProcessId -ne $PID -and $process.CommandLine -and
        $process.CommandLine -notmatch '(?i)(?:^|\s)-(Status|Once)(?:\s|$)') {
        foreach ($pattern in $patterns) {
            if ($process.CommandLine -match $pattern) {
                $running = Get-Process -Id $process.ProcessId -ErrorAction SilentlyContinue
                if ($running) {
                    Stop-Process -Id $running.Id -Force -ErrorAction SilentlyContinue
                    if (-not $running.WaitForExit(5000)) { throw 'Previous guard did not stop.' }
                }
                break
            }
        }
    }
}
