@echo off
rem Removes Quota Monitor shortcuts and the installed copy.
powershell -NoProfile -ExecutionPolicy Bypass -File "%LOCALAPPDATA%\QuotaMonitor\QuotaMonitor.ps1" -Uninstall
