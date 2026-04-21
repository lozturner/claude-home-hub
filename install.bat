@echo off
echo.
echo  ======================================================
echo   Claude Home Hub — Installer
echo   100%% Local - No API Keys - No Cloud - No Internet
echo   Uses Windows Built-in Speech Recognition
echo  ======================================================
echo.

where node >nul 2>&1
if errorlevel 1 (
    echo  ERROR: Node.js not found!
    echo  Install from: https://nodejs.org/
    echo.
    pause
    exit /b 1
)

echo  Installing Electron...
cd /d "%~dp0"
call npm install
if errorlevel 1 (
    echo.
    echo  ERROR: npm install failed.
    pause
    exit /b 1
)

echo.
echo  ======================================================
echo   Installation complete!
echo.
echo   To start: double-click start.bat
echo   Or run:   npm start
echo.
echo   No API keys needed. No accounts. No setup.
echo   Just run it and say "Claude" or "Maurice".
echo  ======================================================
echo.
pause
