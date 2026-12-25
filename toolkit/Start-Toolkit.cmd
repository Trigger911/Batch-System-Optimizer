@echo off
setlocal
powershell.exe -NoLogo -NoProfile -File "%~dp0Toolkit.ps1" %*
set "RESULT=%ERRORLEVEL%"
if "%~1"=="" pause
exit /b %RESULT%
