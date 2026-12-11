@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0windows\manage.ps1" -Action Install
if errorlevel 1 echo Installation failed. See the error above.
pause
