@echo off
setlocal
set "SCRIPT=%~dp0RUN-GRAPHICS-CANDIDATE-AUDIT.ps1"
where pwsh.exe >nul 2>&1
if errorlevel 1 (
    echo PowerShell 7 ^(pwsh.exe^) was not found on PATH.
    echo Install PowerShell 7 or run the PS1 from an existing pwsh terminal.
    pause
    exit /b 1
)
pwsh.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%"
set "RC=%ERRORLEVEL%"
echo.
if not "%RC%"=="0" echo Audit ended with exit code %RC%.
pause
exit /b %RC%