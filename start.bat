@echo off
cd /d "%~dp0"
if not exist node_modules (
    echo First run — installing Electron...
    call npm install
    if errorlevel 1 (
        echo ERROR: npm install failed. Make sure Node.js is installed.
        pause
        exit /b 1
    )
)
echo Starting Claude Home Hub (System.Speech — 100%% local, no API keys)...
npx electron .
