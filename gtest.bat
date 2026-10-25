@echo off
setlocal
pwsh -NoProfile -NonInteractive -File "%~dp0gtest.ps1" %*
exit /b %ERRORLEVEL%