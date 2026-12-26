@echo off
title QBitWithWindscribe
if not exist "%~dp0src\Setup.ps1" (
    echo Extract the whole archive first, then run this file from the extracted folder.
    pause
    exit /b 1
)
set "PSModulePath="
start "" "%SystemRoot%\System32\conhost.exe" --headless "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0src\Setup.ps1" -Uninstall
