@echo off
rem Looma installer for Windows (amd64 + arm64). Double-click this file.
rem It asks for administrator rights once (UAC) and then installs everything
rem unattended - see looma-installer.ps1 next to it. Extra options are passed
rem through, e.g.:  install-looma.cmd -Search
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0looma-installer.ps1" -Command install %*
