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

' Keep the scheduled action alive and propagate failures for RestartOnFailure.
' 0 = hidden window, True = wait for the child process.
WScript.Quit shell.Run(cmd, 0, True)
