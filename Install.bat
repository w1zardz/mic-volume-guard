@echo off
REM Mic Volume Guard - one-click install (locks every microphone at 100%).
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install.ps1" %*
echo.
pause
