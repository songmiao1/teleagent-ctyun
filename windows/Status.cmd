@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0windows\manage.ps1" -Action Status
pause
