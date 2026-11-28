@echo off
rem Installs Quota Monitor for the current user (no admin needed) and starts it.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0QuotaMonitor.ps1" -Install
