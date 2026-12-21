@echo off
REM BlindSpot auto-install / update from the local copy of install.ps1.
REM Usage: install.cmd            (install or update)
REM        install.cmd -Uninstall (remove)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" %*
