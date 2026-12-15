"""Jembatan otomatis USB -> Wi-Fi Tanpa Kabel via Wireless ADB Reverse.

Keunggulan utama:
- Laptop yang membuka koneksi KELUAR (outbound) ke HP di port 5555 (Wi-Fi yang sama),
  sehingga TIDAK terblokir oleh Windows Firewall / BFE / mpssvc yang bermasalah.
- Setelah HP sekali dicolok USB saat menjalankan `start_companion.bat`, script ini:
  1. Mengaktifkan `adb reverse` untuk OBS (4455) & PC Companion (8765) di jalur USB.
  2. Mendeteksi IP Wi-Fi HP (misal 192.168.1.5), menyalakan `adb tcpip 5555`,
     menyambungkan `adb connect 192.168.1.5:5555`, dan memasang `adb reverse` di jalur Wi-Fi.
  3. Menyimpan IP Wi-Fi terakhir HP agar sesi berikutnya bisa langsung nyambung tanpa kabel
     (selama HP belum di-restart).
- Saat kabel USB dicabut, HP tetap memakai 127.0.0.1:8765 & 127.0.0.1:4455 dan langsung
  terhubung otomatis lewat Wi-Fi tanpa perlu ubah IP atau mematikan Firewall Windows!
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
import time
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent
LAST_IP_FILE = BASE_DIR / ".last_phone_wifi_ip"
PORTS = (4455, 8765)


def find_adb() -> str | None:
    on_path = shutil.which("adb")
    if on_path:
        return on_path
    local_app = os.environ.get("LOCALAPPDATA", "")
    if local_app:
        candidate = Path(local_app) / "Android" / "Sdk" / "platform-tools" / "adb.exe"
        if candidate.exists():
            return str(candidate)
    return None


def _run(args: list[str], timeout: float = 8.0) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        args,
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )


def _list_devices(adb: str) -> list[tuple[str, str]]:
    res = _run([adb, "devices"])
    devices: list[tuple[str, str]] = []
    for line in res.stdout.splitlines()[1:]:
        parts = line.strip().split()
        if len(parts) >= 2:
            devices.append((parts[0], parts[1]))
    return devices


def _apply_reverse(adb: str, serial: str) -> bool:
    ok = True
    for port in PORTS:
        res = _run([adb, "-s", serial, "reverse", f"tcp:{port}", f"tcp:{port}"])
        if res.returncode != 0:
            ok = False
    return ok


def _detect_phone_wifi_ip(adb: str, serial: str) -> str | None:
    res = _run([adb, "-s", serial, "shell", "ip", "-f", "inet", "addr", "show", "wlan0"])
    if res.returncode != 0:
        return None
    match = re.search(r"inet\s+(\d+\.\d+\.\d+\.\d+)/", res.stdout)
    return match.group(1) if match else None


def _save_last_ip(ip: str) -> None:
    try:
        LAST_IP_FILE.write_text(ip.strip(), encoding="utf-8")
    except OSError:
        pass


def _load_last_ip() -> str | None:
    try:
        if LAST_IP_FILE.exists():
            ip = LAST_IP_FILE.read_text(encoding="utf-8").strip()
            if re.fullmatch(r"\d+\.\d+\.\d+\.\d+", ip):
                return ip
    except OSError:
        pass
    return None


def _has_all_reverses(adb: str, serial: str) -> bool:
    res = _run([adb, "-s", serial, "reverse", "--list"], timeout=5.0)
    if res.returncode != 0:
        return False
    out = res.stdout
    return all(f"tcp:{port}" in out for port in PORTS)


def setup_bridge(*, quiet: bool = False) -> None:
    adb = find_adb()
    if not adb:
        if not quiet:
            print("[INFO] adb.exe tidak ditemukan; mode Wi-Fi LAN langsung tetap aktif.")
        return

    devices = _list_devices(adb)
    usb_serials = [s for s, st in devices if st == "device" and ":" not in s]
    wifi_serials = [s for s, st in devices if st == "device" and ":" in s]
    unauthorized = [s for s, st in devices if st == "unauthorized"]

    if not quiet:
        for s in unauthorized:
            print(f"[PERINGATAN] HP ({s}) menunggu izin USB Debugging di layar HP. Ketuk Izinkan.")

    active_wifi_targets: list[str] = []

    # 1. Jika ada HP tercolok via kabel USB: siapkan Wireless Bridge Wi-Fi!
    # PENTING: Jangan timpa reverse ke serial USB setelah binding ke Wi-Fi,
    # karena di Android `adbd` aturan port reverse berbagi port yang sama;
    # jika terikat ke USB, maka saat USB dicabut aturan reverse ikut terhapus!
    for serial in usb_serials:
        wifi_ip = _detect_phone_wifi_ip(adb, serial)

        if wifi_ip:
            _save_last_ip(wifi_ip)
            target = f"{wifi_ip}:5555"
            if target not in wifi_serials:
                _run([adb, "-s", serial, "tcpip", "5555"], timeout=8.0)
                time.sleep(1.5)
                conn = _run([adb, "connect", target], timeout=8.0)
                connected = "connected" in (conn.stdout + conn.stderr).lower()
            else:
                connected = True

            if connected:
                # Ikat reverse HANYA ke transport Wi-Fi agar 100% aman saat kabel USB dicabut!
                if not _has_all_reverses(adb, target):
                    _apply_reverse(adb, target)
                active_wifi_targets.append(target)
                if not quiet:
                    print(f"[OK] Wireless Wi-Fi Bridge AKTIF ke HP ({target})!")
                    print("     -> KABEL USB SEKARANG AMAN DICABUT! OBS & PC Companion tetap jalan via Wi-Fi.")
                continue

        # Fallback USB murni jika Wi-Fi di HP sedang mati.
        if not _has_all_reverses(adb, serial):
            _apply_reverse(adb, serial)
        if not quiet:
            print(f"[OK] HP Android ({serial}) tersambung via Kabel USB (Wi-Fi HP belum aktif).")

    # 2. Jika sudah ada sesi Wireless ADB yang aktif, pastikan port 4455 & 8765 selalu terpasang!
    for target in wifi_serials:
        if target not in active_wifi_targets:
            need_apply = not _has_all_reverses(adb, target)
            ok = _apply_reverse(adb, target) if need_apply else True
            if ok:
                active_wifi_targets.append(target)
                if not quiet:
                    print(f"[OK] Wireless Wi-Fi Bridge ({target}) tersambung tanpa kabel USB!")

    # 3. Jika belum ada HP tercolok USB maupun Wi-Fi aktif, coba sambung ulang ke IP Wi-Fi terakhir!
    if not usb_serials and not active_wifi_targets:
        last_ip = _load_last_ip()
        if last_ip:
            target = f"{last_ip}:5555"
            if not quiet:
                print(f"[INFO] Mencoba sambung otomatis via Wi-Fi ke HP terakhir ({target})...")
            conn = _run([adb, "connect", target], timeout=5.0)
            if "connected" in (conn.stdout + conn.stderr).lower() and _apply_reverse(adb, target):
                active_wifi_targets.append(target)
                if not quiet:
                    print(f"[OK] Tersambung otomatis ke HP ({target}) TANPA KABEL USB!")

    if not quiet:
        if usb_serials or active_wifi_targets:
            print("     - OBS Studio    : 127.0.0.1:4455 (USB / Wi-Fi Bridge)")
            print("     - PC Companion  : 127.0.0.1:8765 (USB / Wi-Fi Bridge)")
        else:
            print("[INFO] HP belum terdeteksi. Colok kabel USB sekali saja lalu jalankan ulang file ini")
            print("       untuk mengaktifkan Wireless Wi-Fi Bridge otomatis.")


def start_watchdog_thread(interval_seconds: float = 3.0) -> None:
    """Penjaga otomatis di latar belakang: memastikan port reverse 4455 & 8765
    selalu aktif di Wireless Bridge meski kabel USB dicabut-colok berkali-kali."""
    import threading

    def _loop() -> None:
        while True:
            time.sleep(interval_seconds)
            try:
                setup_bridge(quiet=True)
            except Exception:
                pass

    thread = threading.Thread(target=_loop, name="adb-wifi-watchdog", daemon=True)
    thread.start()


if __name__ == "__main__":
    setup_bridge()
