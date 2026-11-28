QUOTA MONITOR for Windows
Shows how much of your Claude Code and Antigravity quotas is left.

INSTALL
1. Extract this zip (right-click > Extract All). If Windows marked the zip as
   downloaded, first right-click it > Properties > tick "Unblock" > OK.
2. Double-click Install.bat.
   If SmartScreen says "Windows protected your PC": More info > Run anyway.
3. The Quota Monitor window opens, a yellow gauge icon appears in the tray
   (bottom-right, maybe under the ^ arrow), and you get Start menu + Desktop
   shortcuts. No admin rights needed. Installed to %LOCALAPPDATA%\QuotaMonitor.

NEEDS
- Windows 10 or 11 (uses built-in PowerShell, curl and Microsoft Edge).
- Claude Code signed in with your Claude account (run "claude" once).
- Antigravity open and signed in (Antigravity Cockpit is optional for multi-account tracking).

USE
- Everything shows "% left". Bars turn orange at 25% and red at 10%.
- Closing the window keeps it running in the tray. Click the tray icon to
  reopen; right-click for Refresh now, Start with Windows, Quit.
- Settings (bottom of the window): refresh interval, alert levels,
  notifications, local log counting, Start with Windows.

UNINSTALL
- Double-click Uninstall.bat. Settings/history stay in %APPDATA%\QuotaMonitor.

PRIVACY
- Your Claude Code login is read from %USERPROFILE%\.claude and sent only to
  api.anthropic.com. Antigravity is queried only on your own PC. The window is
  served on http://localhost:47321 and accepts no connections from other PCs.
