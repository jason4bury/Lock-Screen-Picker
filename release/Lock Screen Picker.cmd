@echo off
rem Lock Screen Picker - double-click to start it.
rem Each time, this makes (or refreshes) the Lock Screen Picker shortcut in this folder and in the Start menu,
rem then starts Lock Screen Picker from it. After the first run you can use the shortcut, the Start menu or
rem a pinned taskbar button instead: they start Lock Screen Picker without a console window.
rem The execution-policy bypass applies to Lock Screen Picker's own run only; no Windows settings are changed.
rem If Lock Screen Picker doesn't open, run   "Lock Screen Picker.cmd" debug   to start it in this window and see any errors.
setlocal
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if /i "%~1"=="debug" (
    "%PS%" -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0Lock-Screen-Picker.ps1"
    pause
    exit /b
)
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0New-LockScreenPickerShortcut.ps1" -Launch
if errorlevel 1 pause
