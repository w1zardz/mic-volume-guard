' Mic Volume Guard - hidden launcher.
' Starts MicVolumeGuard.ps1 with no console window at all (not even a flash).
' Used by the scheduled task created by Install.ps1.

Option Explicit

Dim shell, fso, scriptDir, psScript, cmd

Set shell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")

scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)
psScript = fso.BuildPath(scriptDir, "MicVolumeGuard.ps1")

If Not fso.FileExists(psScript) Then
    WScript.Quit 1
End If

cmd = "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & psScript & """ -Quiet"

' Pass through any arguments given to the launcher (e.g. -Target 85 -Unmute)
Dim i
For i = 0 To WScript.Arguments.Count - 1
    cmd = cmd & " " & WScript.Arguments(i)
Next

' Keep the scheduled action alive and recover even if Task Scheduler does not
' retry a failed run. Supervise the worker here as well.
' Sleep only after a failure; a healthy worker costs no polling or extra wakeups.
Dim exitCode, retryDelay, startedAt
retryDelay = 1000
Do
    startedAt = Now
    exitCode = shell.Run(cmd, 0, True)
    If exitCode = 0 Then WScript.Quit 0
    If DateDiff("s", startedAt, Now) >= 60 Then retryDelay = 1000
    WScript.Sleep retryDelay
    retryDelay = retryDelay * 2
    If retryDelay > 60000 Then retryDelay = 60000
Loop
