@echo off
setlocal
cd /d "%~dp0"
set "CSC=%SystemRoot%\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if not exist "%CSC%" (
  echo Could not find .NET Framework C# compiler at %CSC%
  exit /b 1
)
"%CSC%" /nologo /target:winexe /optimize+ /win32icon:QuotaMonitor.ico /r:System.Windows.Forms.dll ^
  /resource:QuotaMonitor.ps1,QuotaMonitor.ps1 ^
  /resource:index.html,index.html ^
  /resource:QuotaMonitor.ico,QuotaMonitor.ico ^
  /resource:README.txt,README.txt ^
  /out:QuotaMonitor.exe Launcher.cs
if errorlevel 1 exit /b %errorlevel%
echo Built QuotaMonitor.exe successfully.
