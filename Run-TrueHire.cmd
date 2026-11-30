@echo off
rem ---------------------------------------------------------------
rem  TrueHire - portable launcher
rem
rem  Prepends the bundled .\Modules folder to PSModulePath so the
rem  Analytics "Export Report" button (ImportExcel) works on a box
rem  that has never installed the module from PSGallery, then runs
rem  TrueHire.ps1 with ExecutionPolicy Bypass for the current
rem  process only (no system change).
rem
rem  The app is started hidden (no console window), the same way the
rem  .exe launchers start it, and this window closes at once.
rem  Start-Process passes the environment (PSModulePath) on.
rem ---------------------------------------------------------------
setlocal
set "ROOT=%~dp0"
set "PSModulePath=%ROOT%Modules;%PSModulePath%"
rem Already hidden: tells TrueHire.ps1 not to restart itself hidden.
set "TRUEHIRE_HIDDEN_HOST=1"
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Start-Process powershell.exe -WindowStyle Hidden -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-STA','-WindowStyle','Hidden','-File',('\"' + $env:ROOT + 'TrueHire.ps1\"')"
endlocal
