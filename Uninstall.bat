@echo off
REM Mic Volume Guard - one-click uninstall.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Uninstall.ps1" %*
echo.
pause
