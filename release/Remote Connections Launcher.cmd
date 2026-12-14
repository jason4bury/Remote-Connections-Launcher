@echo off
rem Remote Connections Launcher - double-click to start it.
rem Each time, this makes (or refreshes) the Remote Connections Launcher shortcut in this folder and in the Start menu,
rem then starts Remote Connections Launcher from it. After the first run you can use the shortcut, the Start menu or
rem a pinned taskbar button instead: they start Remote Connections Launcher without a console window.
rem The execution-policy bypass applies to Remote Connections Launcher's own run only; no Windows settings are changed.
rem If Remote Connections Launcher doesn't open, run   "Remote Connections Launcher.cmd" debug   to start it in this window and see any errors.
setlocal
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if /i "%~1"=="debug" (
    "%PS%" -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0Remote-Connections-Launcher.ps1"
    pause
    exit /b
)
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0New-RemoteConnectionsLauncherShortcut.ps1" -Launch
if errorlevel 1 pause
