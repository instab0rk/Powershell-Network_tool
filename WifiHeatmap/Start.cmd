@echo off
rem Starts WiFi Heatmap. Works without changing the PowerShell script policy of the PC.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0WifiHeatmap.ps1" %*
