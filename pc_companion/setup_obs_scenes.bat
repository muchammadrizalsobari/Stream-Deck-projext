@echo off
cd /d "%~dp0"
echo ================================================================
echo   PASANG OTOMATIS BANNER ^& ALERT TIKTOK KE SCENE ^& SCENE 2 OBS
echo ================================================================
".venv\Scripts\python.exe" setup_obs_scenes.py
pause
