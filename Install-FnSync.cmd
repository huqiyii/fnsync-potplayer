@echo off
setlocal
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install-FnSync.ps1" %*
set "FNSYNC_EXIT=%ERRORLEVEL%"
echo.
pause
exit /b %FNSYNC_EXIT%
