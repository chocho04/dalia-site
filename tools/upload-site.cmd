@echo off
rem Double-click to upload the reservation form pages to rtdalia.com over FTPS (runs upload-site.ps1).
chcp 65001 >nul
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0upload-site.ps1" %*
echo.
pause
