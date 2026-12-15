@echo off
setlocal
echo ================================================================
echo   PERBAIKAN IZIN WI-FI LAN WINDOWS UNTUK YT STREAM DECK
echo ================================================================
echo.

net session >nul 2>&1
if not %ERRORLEVEL%==0 (
    echo [PERLU ADMIN] Klik kanan file ini lalu pilih:
    echo   "Run as administrator"
    echo.
    pause
    exit /b 1
)

echo [1/4] Menyalakan layanan Base Filtering Engine ^(BFE^) ^& Windows Firewall...
sc config bfe start= auto >nul 2>&1
net start bfe
sc config mpssvc start= auto >nul 2>&1
net start mpssvc

sc query mpssvc | findstr /i "RUNNING" >nul 2>&1
if not %ERRORLEVEL%==0 (
    echo.
    echo [GAGAL] Layanan BFE / Windows Defender Firewall gagal menyala ^(Access is denied^).
    echo         Selama BFE mati sementara driver mpsdrv aktif, Windows memblokir Wi-Fi LAN.
    echo.
    echo         Cara resmi memperbaikinya di Windows:
    echo         1. Buka regedit ^(Run as Administrator^)
    echo         2. Buka: HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Services\BFE
    echo         3. Klik kanan BFE -^> Permissions -^> Add "Everyone" ^(Full Control^)
    echo         4. Restart laptop, lalu jalankan ulang file ini.
    echo.
    pause
    exit /b 1
)

echo [2/4] Mengubah profil jaringan Wi-Fi dari Public ke Private...
powershell -NoProfile -ExecutionPolicy Bypass -Command "Get-NetConnectionProfile | Where-Object { $_.InterfaceAlias -like '*Wi-Fi*' -or $_.InterfaceAlias -like '*Ethernet*' } | Set-NetConnectionProfile -NetworkCategory Private"

echo [3/4] Membuka port PC Companion ^(8765 TCP, 8766 UDP^) ^& OBS ^(4455 TCP^) di LAN Private...
powershell -NoProfile -ExecutionPolicy Bypass -Command "$rules=@(@{N='YT Stream Deck PC Companion 8765';P='TCP';Port=8765},@{N='YT Stream Deck Discovery 8766';P='UDP';Port=8766},@{N='YT Stream Deck OBS 4455';P='TCP';Port=4455}); foreach($r in $rules){ Get-NetFirewallRule -DisplayName $r.N -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue; New-NetFirewallRule -DisplayName $r.N -Direction Inbound -Protocol $r.P -LocalPort $r.Port -Action Allow -Profile Private,Domain | Out-Null }"

echo [4/4] Memverifikasi status Firewall ^& Profil Wi-Fi...
powershell -NoProfile -ExecutionPolicy Bypass -Command "Get-NetConnectionProfile | Format-Table Name,InterfaceAlias,NetworkCategory; Get-NetFirewallRule -DisplayName 'YT Stream Deck*' | Format-Table DisplayName,Enabled,Action"

echo.
echo [SELESAI] Wi-Fi LAN sudah diizinkan! Sekarang HP di Wi-Fi yang sama
echo           bisa langsung tersambung otomatis saat kabel USB dicabut.
pause
