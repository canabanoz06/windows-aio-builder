@echo off
rem Windows AIO Builder baslatici (yonetici yetkisi otomatik istenir)
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "%~dp0AIO-Builder.ps1" -HideConsole
