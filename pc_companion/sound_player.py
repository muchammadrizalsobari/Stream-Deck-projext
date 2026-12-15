"""Low-latency local soundboard player routed to VB-CABLE via pygame.mixer (SDL2)."""

from __future__ import annotations

import os
import threading
from pathlib import Path

os.environ.setdefault("PYGAME_HIDE_SUPPORT_PROMPT", "1")

try:
    import pygame
    from pygame._sdl2 import audio as sdl2_audio
except Exception:  # pragma: no cover - optional in minimal test environments
    pygame = None  # type: ignore[assignment]
    sdl2_audio = None  # type: ignore[assignment]


VALID_PLAY_MODES = {"restart", "play_stop", "loop_stop", "overlap"}


class SoundPlayer:
    """Plays local .mp3 / .wav / .ogg soundboard files to a chosen output device (VB-CABLE).

    Supports 4 Elgato-style play modes:
    - 'restart'   : Restart cleanly from 0:00 if already playing (default, no overlap/mirroring).
    - 'play_stop' : Toggle play/stop with optional smooth fade-out.
    - 'loop_stop' : Toggle endless loop/stop (ideal for BGM / intro music).
    - 'overlap'   : Allow overlapping rapid-fire instances.
    """

    def __init__(self, preferred_device: str = "") -> None:
        self._preferred_device = preferred_device.strip()
        self._active_device: str = ""
        self._initialized = False
        self._lock = threading.RLock()
        self._cache: dict[str, tuple[float, object]] = {}
        self._active_channels: dict[str, list[object]] = {}

    @property
    def active_device(self) -> str:
        return self._active_device or self._preferred_device or "(System Default)"

    @staticmethod
    def list_output_devices() -> list[str]:
        if pygame is None or sdl2_audio is None:
            return []
        was_init = pygame.get_init()
        if not was_init:
            pygame.init()
        try:
            return list(sdl2_audio.get_audio_device_names(False))
        except Exception:
            return []

    def _find_matching_device(self) -> str | None:
        if not self._preferred_device:
            return None
        devices = self.list_output_devices()
        target_lower = self._preferred_device.lower()
        for dev in devices:
            if dev.lower() == target_lower:
                return dev
        for dev in devices:
            if target_lower in dev.lower():
                return dev
        return None

    def ensure_initialized(self) -> None:
        with self._lock:
            if self._initialized:
                return
            if pygame is None:
                raise RuntimeError("Package pygame belum terpasang.")

            matched = self._find_matching_device()
            try:
                if matched:
                    pygame.mixer.init(devicename=matched)
                    self._active_device = matched
                else:
                    pygame.mixer.init()
                    self._active_device = "(System Default)"
                pygame.mixer.set_num_channels(16)
                self._initialized = True
            except Exception as exc:
                # Fallback to system default device if VB-CABLE is not installed yet
                if matched:
                    pygame.mixer.init()
                    pygame.mixer.set_num_channels(16)
                    self._active_device = "(System Default - VB-CABLE tidak ditemukan)"
                    self._initialized = True
                else:
                    raise RuntimeError(f"Gagal inisialisasi audio output: {exc}") from exc

    def _prune_channels_locked(self, track_key: str) -> list[object]:
        channels = self._active_channels.get(track_key, [])
        busy: list[object] = []
        for ch in channels:
            try:
                if ch is not None and ch.get_busy():  # type: ignore[attr-defined]
                    busy.append(ch)
            except Exception:
                pass
        if busy:
            self._active_channels[track_key] = busy
        else:
            self._active_channels.pop(track_key, None)
        return busy

    def _stop_channels_locked(self, track_key: str, fade_out_ms: int = 0) -> None:
        channels = self._active_channels.pop(track_key, [])
        clamped_fade = max(0, min(5000, int(fade_out_ms)))
        for ch in channels:
            try:
                if ch is not None and ch.get_busy():  # type: ignore[attr-defined]
                    if clamped_fade > 0:
                        ch.fadeout(clamped_fade)  # type: ignore[attr-defined]
                    else:
                        ch.stop()  # type: ignore[attr-defined]
            except Exception:
                pass

    def get_active_sound_ids(self) -> list[str]:
        with self._lock:
            if not self._initialized or pygame is None:
                return []
            active: list[str] = []
            for track_key in list(self._active_channels.keys()):
                if self._prune_channels_locked(track_key):
                    active.append(track_key)
            return sorted(active)

    def play(
        self,
        file_path: Path,
        volume: float = 1.0,
        *,
        sound_id: str = "",
        mode: str = "restart",
        fade_out_ms: int = 200,
    ) -> bool:
        """Executes soundboard playback according to `mode`.

        Returns True if the sound is now playing, or False if it was toggled off.
        """
        with self._lock:
            self.ensure_initialized()
            assert pygame is not None

            resolved_mode = mode if mode in VALID_PLAY_MODES else "restart"
            track_key = sound_id.strip() or file_path.stem

            key = str(file_path.resolve())
            mtime = file_path.stat().st_mtime
            cached = self._cache.get(key)
            if cached is not None and cached[0] == mtime:
                sound = cached[1]
            else:
                sound = pygame.mixer.Sound(key)
                self._cache[key] = (mtime, sound)

            clamped = max(0.0, min(1.0, float(volume)))
            sound.set_volume(clamped)  # type: ignore[attr-defined]

            busy = self._prune_channels_locked(track_key)

            if resolved_mode in ("play_stop", "loop_stop") and busy:
                self._stop_channels_locked(track_key, fade_out_ms=fade_out_ms)
                return False

            if resolved_mode == "restart" and busy:
                # Hentikan instansi sebelumnya secara instan lalu mulai bersih dari 0:00
                self._stop_channels_locked(track_key, fade_out_ms=0)

            loops = -1 if resolved_mode == "loop_stop" else 0
            channel = sound.play(loops=loops)  # type: ignore[attr-defined]
            if channel is not None:
                if resolved_mode == "overlap":
                    self._active_channels.setdefault(track_key, []).append(channel)
                else:
                    self._active_channels[track_key] = [channel]
            return True

    def stop_all(self, fade_out_ms: int = 200) -> None:
        with self._lock:
            self._active_channels.clear()
            if not self._initialized or pygame is None:
                return
            clamped_fade = max(0, min(5000, int(fade_out_ms)))
            if clamped_fade > 0:
                pygame.mixer.fadeout(clamped_fade)
            else:
                pygame.mixer.stop()

    def invalidate_cache(self, file_path: Path | None = None) -> None:
        with self._lock:
            if file_path is None:
                self._cache.clear()
            else:
                self._cache.pop(str(file_path.resolve()), None)
