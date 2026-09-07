@echo off
REM Mic Volume Guard - show the current volume of every recording device.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0src\MicVolumeGuard.ps1" -Status
echo.
pause
