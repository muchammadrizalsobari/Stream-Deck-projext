"""Manajer Alert Notifikasi Follow & Subscribe TikTok untuk OBS Browser Source.

Fitur utama:
- Menyimpan gambar/GIF custom (.gif/.png/.jpg/.webp) & suara custom (.mp3/.wav/.ogg)
  di folder `pc_companion/alerts/` dengan validasi ekstensi & anti path-traversal.
- Membuat suara chime default (.wav) secara otomatis bila user belum mengunggah suara.
- Mengirim event alert real-time ke semua OBS Browser Source (`/ws/alerts`) dengan durasi
  default 3 detik (3000 ms) dan animasi memudar halus (fade-out) di akhir.
"""

from __future__ import annotations

import asyncio
import json
import math
import struct
import threading
import time
import wave
from pathlib import Path
from typing import Any

ALLOWED_IMAGE_EXTS = {".gif", ".png", ".jpg", ".jpeg", ".webp"}
ALLOWED_SOUND_EXTS = {".mp3", ".wav", ".ogg"}
MAX_IMAGE_BYTES = 15 * 1024 * 1024  # 15 MB (mendukung GIF animasi)
MAX_SOUND_BYTES = 10 * 1024 * 1024  # 10 MB


def _generate_default_chime_wav(target: Path) -> None:
    """Membuat suara notifikasi chime 3 nada ringan (.wav) agar alert langsung bunyi."""
    if target.exists():
        return
    sample_rate = 22050
    notes = [(587.33, 0.14), (783.99, 0.14), (1174.66, 0.32)]  # D5 -> G5 -> D6
    frames = bytearray()
    for freq, dur in notes:
        total = int(sample_rate * dur)
        for i in range(total):
            t = i / sample_rate
            env = math.sin(math.pi * min(1.0, i / max(1, total)))
            val = int(14000 * env * math.sin(2.0 * math.pi * freq * t))
            frames.extend(struct.pack("<h", max(-32767, min(32767, val))))
    with wave.open(str(target), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(sample_rate)
        wf.writeframes(bytes(frames))


class AlertManager:
    def __init__(self, base_dir: Path) -> None:
        self.base_dir = base_dir.resolve()
        self.alerts_dir = (self.base_dir / "alerts").resolve()
        self.obs_assets_dir = (self.base_dir / "obs_assets").resolve()
        self.alerts_dir.mkdir(parents=True, exist_ok=True)
        self.obs_assets_dir.mkdir(parents=True, exist_ok=True)
        self.config_path = (self.base_dir / "alert_config.json").resolve()
        self._lock = threading.RLock()
        self._subscribers: set[asyncio.Queue[dict[str, Any]]] = set()
        self._data: dict[str, Any] = {}
        self._load_or_create()

    def _load_or_create(self) -> None:
        default_wav = self.alerts_dir / "default_alert_chime.wav"
        try:
            _generate_default_chime_wav(default_wav)
        except Exception:
            pass

        with self._lock:
            if self.config_path.exists():
                try:
                    self._data = json.loads(self.config_path.read_text(encoding="utf-8"))
                except Exception:
                    self._data = {}
            self._data.setdefault("enabled", True)
            self._data.setdefault("durationMs", 3000)
            self._data.setdefault("fadeOutMs", 700)
            self._data.setdefault("volume", 0.9)
            self._data.setdefault("followMessage", "{user} baru saja Follow!")
            self._data.setdefault("subscribeMessage", "{user} baru saja Subscribe!")
            self._data.setdefault("imageFile", "")
            self._data.setdefault("soundFile", default_wav.name if default_wav.exists() else "")
            self._save_locked()

    def _save_locked(self) -> None:
        self.config_path.write_text(
            json.dumps(self._data, indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8",
        )

    def resolve_media_file(self, filename: str) -> Path | None:
        if not filename or "/" in filename or "\\" in filename or ".." in filename:
            return None
        candidate = (self.alerts_dir / filename).resolve()
        try:
            candidate.relative_to(self.alerts_dir)
        except ValueError:
            return None
        if candidate.suffix.lower() not in (ALLOWED_IMAGE_EXTS | ALLOWED_SOUND_EXTS):
            return None
        return candidate if candidate.exists() else None

    def get_config(self, port: int = 8765) -> dict[str, Any]:
        with self._lock:
            img_file = str(self._data.get("imageFile", "")).strip()
            snd_file = str(self._data.get("soundFile", "")).strip()
            if img_file and self.resolve_media_file(img_file) is None:
                img_file = ""
            if snd_file and self.resolve_media_file(snd_file) is None:
                snd_file = ""
            return {
                "enabled": bool(self._data.get("enabled", True)),
                "durationMs": int(self._data.get("durationMs", 3000)),
                "fadeOutMs": int(self._data.get("fadeOutMs", 700)),
                "volume": float(self._data.get("volume", 0.9)),
                "followMessage": str(self._data.get("followMessage", "{user} baru saja Follow!")),
                "subscribeMessage": str(
                    self._data.get("subscribeMessage", "{user} baru saja Subscribe!")
                ),
                "imageFile": img_file,
                "soundFile": snd_file,
                "imageUrl": f"/overlay/media/{img_file}" if img_file else "",
                "soundUrl": f"/overlay/media/{snd_file}" if snd_file else "",
                "overlayUrl": f"http://127.0.0.1:{port}/overlay/alerts",
                "obsAssets": {
                    "dir": str(self.obs_assets_dir),
                    "tiktokBannerTop": str(self.obs_assets_dir / "tiktok_banner_top.png"),
                    "tiktokBannerBottom": str(self.obs_assets_dir / "tiktok_banner_bottom.png"),
                    "scene2MainstreamBg": str(self.obs_assets_dir / "scene2_mainstream_bg.png"),
                },
            }

    def update_config(self, updates: dict[str, Any], port: int = 8765) -> dict[str, Any]:
        with self._lock:
            if "enabled" in updates:
                self._data["enabled"] = bool(updates["enabled"])
            if "durationMs" in updates:
                self._data["durationMs"] = max(1000, min(15000, int(updates["durationMs"])))
            if "fadeOutMs" in updates:
                self._data["fadeOutMs"] = max(100, min(3000, int(updates["fadeOutMs"])))
            if "volume" in updates:
                self._data["volume"] = max(0.0, min(1.0, float(updates["volume"])))
            if "followMessage" in updates:
                msg = str(updates["followMessage"]).strip()
                if msg:
                    self._data["followMessage"] = msg[:120]
            if "subscribeMessage" in updates:
                msg = str(updates["subscribeMessage"]).strip()
                if msg:
                    self._data["subscribeMessage"] = msg[:120]
            self._save_locked()
        return self.get_config(port=port)

    def save_alert_image(self, original_filename: str, content: bytes, port: int = 8765) -> dict[str, Any]:
        ext = Path(original_filename or "alert.gif").suffix.lower()
        if ext not in ALLOWED_IMAGE_EXTS:
            raise ValueError(
                f"Format gambar '{ext}' tidak didukung. Gunakan .gif, .png, .jpg, atau .webp."
            )
        if not content:
            raise ValueError("File gambar/GIF kosong.")
        if len(content) > MAX_IMAGE_BYTES:
            raise ValueError("Ukuran gambar/GIF melebihi batas maksimum 15 MB.")

        target_name = f"custom_alert_image{ext}"
        target_path = (self.alerts_dir / target_name).resolve()
        with self._lock:
            for old in self.alerts_dir.glob("custom_alert_image.*"):
                if old.resolve() != target_path:
                    old.unlink(missing_ok=True)
            target_path.write_bytes(content)
            self._data["imageFile"] = target_name
            self._save_locked()
        return self.get_config(port=port)

    def save_alert_sound(self, original_filename: str, content: bytes, port: int = 8765) -> dict[str, Any]:
        ext = Path(original_filename or "alert.mp3").suffix.lower()
        if ext not in ALLOWED_SOUND_EXTS:
            raise ValueError(
                f"Format suara '{ext}' tidak didukung. Gunakan .mp3, .wav, atau .ogg."
            )
        if not content:
            raise ValueError("File audio kosong.")
        if len(content) > MAX_SOUND_BYTES:
            raise ValueError("Ukuran audio melebihi batas maksimum 10 MB.")

        target_name = f"custom_alert_sound{ext}"
        target_path = (self.alerts_dir / target_name).resolve()
        with self._lock:
            for old in self.alerts_dir.glob("custom_alert_sound.*"):
                if old.resolve() != target_path:
                    old.unlink(missing_ok=True)
            target_path.write_bytes(content)
            self._data["soundFile"] = target_name
            self._save_locked()
        return self.get_config(port=port)

    def register_listener(self) -> asyncio.Queue[dict[str, Any]]:
        queue: asyncio.Queue[dict[str, Any]] = asyncio.Queue(maxsize=50)
        with self._lock:
            self._subscribers.add(queue)
        return queue

    def unregister_listener(self, queue: asyncio.Queue[dict[str, Any]]) -> None:
        with self._lock:
            self._subscribers.discard(queue)

    def dispatch_alert(
        self,
        *,
        kind: str = "follow",
        username: str = "Penonton",
        custom_message: str | None = None,
        port: int = 8765,
    ) -> dict[str, Any]:
        cfg = self.get_config(port=port)
        if not cfg["enabled"] and kind != "test":
            return {"dispatched": False, "reason": "disabled"}

        clean_user = username.strip() or "Penonton"
        template = (
            cfg["subscribeMessage"]
            if kind == "subscribe"
            else cfg["followMessage"]
        )
        rendered_text = custom_message or template.replace("{user}", clean_user)
        now_ms = int(time.time() * 1000)

        event_payload = {
            "event": "alert",
            "id": f"al_{now_ms}",
            "kind": kind,
            "username": clean_user,
            "message": rendered_text,
            "durationMs": cfg["durationMs"],
            "fadeOutMs": cfg["fadeOutMs"],
            "volume": cfg["volume"],
            "imageUrl": f"{cfg['imageUrl']}?t={now_ms}" if cfg["imageUrl"] else "",
            "soundUrl": f"{cfg['soundUrl']}?t={now_ms}" if cfg["soundUrl"] else "",
        }

        with self._lock:
            listeners = list(self._subscribers)
        for q in listeners:
            try:
                q.put_nowait(event_payload)
            except asyncio.QueueFull:
                pass

        return {"dispatched": True, "listeners": len(listeners), "alert": event_payload}
