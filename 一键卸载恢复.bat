@echo off
setlocal
set "PS_SCRIPT=%~dp0installer\run_installer.ps1"
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -Mode uninstall
endlocal
