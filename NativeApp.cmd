@echo off
rem NativeApp launcher: starts the server in a hidden Windows PowerShell 5.1 with a process-scope RemoteSigned
rem policy (never Bypass); the server opens the app window. Extra arguments go to app\Start-NativeApp.ps1.
setlocal
set "APPDIR=%~dp0"
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"

rem First run from a downloaded zip: clear mark-of-the-web on the app's own files so RemoteSigned lets them run.
rem (`if exist` cannot see an alternate data stream; reading it with `more <` can.)
(more < "%APPDIR%app\Start-NativeApp.ps1:Zone.Identifier") >nul 2>&1 && (
  "%PS%" -NoProfile -NonInteractive -Command "Get-ChildItem -LiteralPath '%APPDIR%app' -Recurse -File | Unblock-File; Unblock-File -LiteralPath '%APPDIR%NativeApp.cmd' -ErrorAction SilentlyContinue"
)

rem conhost --headless gives the server no window (Windows 10 1903+); otherwise fall back to a minimized hidden start.
if exist "%SystemRoot%\System32\conhost.exe" (
  start "" "%SystemRoot%\System32\conhost.exe" --headless "%PS%" -NoProfile -ExecutionPolicy RemoteSigned -File "%APPDIR%app\Start-NativeApp.ps1" %*
) else (
  start "" /min "%PS%" -NoProfile -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "%APPDIR%app\Start-NativeApp.ps1" %*
)
endlocal
