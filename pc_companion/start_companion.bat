@echo off
setlocal
cd /d "%~dp0"

if not exist ".venv\Scripts\python.exe" (
    echo [ERROR] Virtual environment belum dibuat. Jalankan:
    echo   python -m venv .venv
    echo   .venv\Scripts\pip install -r requirements.txt
    pause
    exit /b 1
)

echo ================================================================
echo   MENYIAPKAN JALUR USB + WIRELESS WI-FI BRIDGE (127.0.0.1)
echo ================================================================
".venv\Scripts\python.exe" adb_wifi_bridge.py

if /i "%~1"=="--usb-only" exit /b 0

echo.
".venv\Scripts\python.exe" main.py
pause
