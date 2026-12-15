"""Thread-safe configuration store & strict allowlist validator for PC Companion."""

from __future__ import annotations

import json
import re
import secrets
import threading
from pathlib import Path
from typing import Any

SOUND_ID_PATTERN = re.compile(r"^[a-z0-9_-]{1,40}$")
SOUND_PREFIX_PATTERN = re.compile(r"^S(\d+)\s*-\s*(.+)$", re.IGNORECASE)
ALLOWED_AUDIO_EXTENSIONS = {".mp3", ".wav", ".ogg"}
MAX_SOUND_BYTES = 10 * 1024 * 1024  # 10 MB
MAX_PRESETS = 100


def sanitize_sound_id(raw: str) -> str:
    """Normalizes a user-supplied sound name/id into a safe allowlist identifier."""
    cleaned = re.sub(r"[^a-z0-9_-]+", "_", raw.strip().lower()).strip("_")
    cleaned = re.sub(r"_+", "_", cleaned)
    return cleaned[:40]


def is_valid_sound_id(sound_id: str) -> bool:
    return bool(SOUND_ID_PATTERN.match(sound_id))


class CompanionConfigStore:
    """Manages pc_companion/config.json safely with allowlist validation."""

    def __init__(self, base_dir: Path, config_path: Path | None = None) -> None:
        self.base_dir = base_dir.resolve()
        self.sounds_dir = (self.base_dir / "sounds").resolve()
        self.sounds_dir.mkdir(parents=True, exist_ok=True)
        self.config_path = (config_path or (self.base_dir / "config.json")).resolve()
        self.presets_path = (self.base_dir / "deck_presets.json").resolve()
        self._lock = threading.RLock()
        self._data: dict[str, Any] = {}
        self.load_or_create()

    def load_or_create(self) -> dict[str, Any]:
        with self._lock:
            if not self.config_path.exists():
                example_path = self.base_dir / "config.example.json"
                if example_path.exists():
                    data = json.loads(example_path.read_text(encoding="utf-8"))
                else:
                    data = {
                        "host": "0.0.0.0",
                        "port": 8765,
                        "audio_output_device": "CABLE Input (VB-Audio Virtual Cable)",
                        "debounce_ms": 120,
                        "hotkeys": {},
                        "sounds": {},
                    }
                data["pairing_token"] = secrets.token_urlsafe(24)
                self._data = data
                self._save_locked()
            else:
                self._data = json.loads(self.config_path.read_text(encoding="utf-8"))

            self._data.setdefault("host", "0.0.0.0")
            self._data.setdefault("port", 8765)
            self._data.setdefault("audio_output_device", "")
            self._data.setdefault("debounce_ms", 120)
            self._data.setdefault("hotkeys", {})
            self._data.setdefault("sounds", {})
            self._sync_sounds_directory_locked()
            return self._data

    def _save_locked(self) -> None:
        self.config_path.write_text(
            json.dumps(self._data, indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8",
        )

    def _next_sound_number_locked(self) -> int:
        sounds: dict[str, dict[str, Any]] = self._data.get("sounds", {})
        max_num = 0
        for entry in sounds.values():
            if not isinstance(entry, dict):
                continue
            label = str(entry.get("label", "")).strip()
            match = SOUND_PREFIX_PATTERN.match(label)
            if match:
                max_num = max(max_num, int(match.group(1)))
        return max_num + 1

    def _format_prefixed_label_locked(self, raw_label: str, existing_id: str | None = None) -> str:
        clean = raw_label.strip()
        match = SOUND_PREFIX_PATTERN.match(clean)
        if match:
            return f"S{int(match.group(1))}- {match.group(2).strip()}"

        # Jika sedang menimpa sound_id yang sudah ada, pertahankan nomor S-nya
        if existing_id:
            old_entry = self._data.get("sounds", {}).get(existing_id)
            if isinstance(old_entry, dict):
                old_match = SOUND_PREFIX_PATTERN.match(str(old_entry.get("label", "")).strip())
                if old_match:
                    return f"S{int(old_match.group(1))}- {clean}"

        next_num = self._next_sound_number_locked()
        return f"S{next_num}- {clean}"

    @staticmethod
    def _sound_sort_key(item: dict[str, Any]) -> tuple[int, int, str]:
        label = str(item.get("label", "")).strip()
        match = SOUND_PREFIX_PATTERN.match(label)
        if match:
            return (0, int(match.group(1)), label.lower())
        return (1, 999999, label.lower())

    def _sync_sounds_directory_locked(self) -> None:
        """Auto-registers audio files dropped manually into sounds/, ensures S1- prefixes, and prunes missing files."""
        sounds: dict[str, dict[str, Any]] = self._data.setdefault("sounds", {})
        changed = False

        # Prune entries whose files no longer exist inside sounds/
        for sid in list(sounds.keys()):
            entry = sounds[sid]
            rel_file = str(entry.get("file", ""))
            resolved = self.resolve_sound_file(rel_file)
            if resolved is None or not resolved.exists():
                del sounds[sid]
                changed = True

        # Ensure existing sound entries have S1-, S2-, ... prefix
        for sid, entry in sounds.items():
            if not isinstance(entry, dict):
                continue
            current_label = str(entry.get("label", "")).strip() or sid.replace("_", " ").title()
            if not SOUND_PREFIX_PATTERN.match(current_label):
                entry["label"] = self._format_prefixed_label_locked(current_label)
                changed = True

        # Register any audio file placed manually in sounds/
        registered_files = {
            str(entry.get("file", "")).lower() for entry in sounds.values()
        }
        for path in sorted(self.sounds_dir.iterdir()):
            if not path.is_file():
                continue
            ext = path.suffix.lower()
            if ext not in ALLOWED_AUDIO_EXTENSIONS:
                continue
            if path.name.lower() in registered_files:
                continue
            sid = sanitize_sound_id(path.stem)
            if not is_valid_sound_id(sid):
                continue
            if sid in sounds:
                continue
            base_label = path.stem.replace("_", " ").replace("-", " ").title()
            sounds[sid] = {
                "label": self._format_prefixed_label_locked(base_label),
                "file": path.name,
                "volume": 1.0,
            }
            registered_files.add(path.name.lower())
            changed = True

        if changed:
            self._save_locked()

    @property
    def host(self) -> str:
        return str(self._data.get("host", "0.0.0.0"))

    @property
    def port(self) -> int:
        return int(self._data.get("port", 8765))

    @property
    def pairing_token(self) -> str:
        return str(self._data.get("pairing_token", ""))

    @property
    def audio_output_device(self) -> str:
        return str(self._data.get("audio_output_device", ""))

    @property
    def debounce_ms(self) -> int:
        return max(0, int(self._data.get("debounce_ms", 120)))

    def get_hotkey(self, hotkey_id: str) -> dict[str, Any] | None:
        with self._lock:
            entry = self._data.get("hotkeys", {}).get(hotkey_id)
            return dict(entry) if isinstance(entry, dict) else None

    def get_sound(self, sound_id: str) -> tuple[dict[str, Any], Path] | None:
        with self._lock:
            entry = self._data.get("sounds", {}).get(sound_id)
            if not isinstance(entry, dict):
                return None
            resolved = self.resolve_sound_file(str(entry.get("file", "")))
            if resolved is None or not resolved.exists():
                return None
            return dict(entry), resolved

    def resolve_sound_file(self, filename: str) -> Path | None:
        """Resolves filename strictly inside sounds_dir (prevents path traversal)."""
        if not filename or "/" in filename or "\\" in filename or ".." in filename:
            return None
        candidate = (self.sounds_dir / filename).resolve()
        try:
            candidate.relative_to(self.sounds_dir)
        except ValueError:
            return None
        if candidate.suffix.lower() not in ALLOWED_AUDIO_EXTENSIONS:
            return None
        return candidate

    def save_uploaded_sound(
        self,
        sound_id: str,
        label: str,
        original_filename: str,
        content: bytes,
        volume: float = 1.0,
    ) -> dict[str, Any]:
        """Validates & stores an uploaded audio file inside sounds/ and updates allowlist."""
        if not is_valid_sound_id(sound_id):
            raise ValueError(
                "ID suara tidak valid (gunakan huruf kecil, angka, '-', atau '_', maks 40 karakter)."
            )

        ext = Path(original_filename).suffix.lower()
        if ext not in ALLOWED_AUDIO_EXTENSIONS:
            raise ValueError(
                f"Ekstensi file '{ext}' tidak didukung. Gunakan .mp3, .wav, atau .ogg."
            )

        if not content:
            raise ValueError("File audio kosong.")
        if len(content) > MAX_SOUND_BYTES:
            raise ValueError("Ukuran file audio melebihi batas maksimum 10 MB.")

        target_name = f"{sound_id}{ext}"
        target_path = self.resolve_sound_file(target_name)
        if target_path is None:
            raise ValueError("Nama file audio tidak aman.")

        raw_label = label.strip() or sound_id.replace("_", " ").title()
        clamped_volume = max(0.0, min(1.0, float(volume)))

        with self._lock:
            clean_label = self._format_prefixed_label_locked(raw_label, existing_id=sound_id)
            # Remove previous file if sound_id existed with a different extension
            old_entry = self._data.get("sounds", {}).get(sound_id)
            if isinstance(old_entry, dict):
                old_file = self.resolve_sound_file(str(old_entry.get("file", "")))
                if old_file is not None and old_file != target_path and old_file.exists():
                    old_file.unlink(missing_ok=True)

            target_path.write_bytes(content)
            entry = {
                "label": clean_label,
                "file": target_name,
                "volume": clamped_volume,
            }
            self._data.setdefault("sounds", {})[sound_id] = entry
            self._save_locked()
            return {"id": sound_id, **entry, "sizeBytes": len(content)}

    def delete_sound(self, sound_id: str) -> bool:
        if not is_valid_sound_id(sound_id):
            return False
        with self._lock:
            sounds = self._data.get("sounds", {})
            entry = sounds.pop(sound_id, None)
            if not isinstance(entry, dict):
                return False
            resolved = self.resolve_sound_file(str(entry.get("file", "")))
            if resolved is not None and resolved.exists():
                resolved.unlink(missing_ok=True)
            self._save_locked()
            return True

    def _load_presets_locked(self) -> list[dict[str, Any]]:
        if not self.presets_path.exists():
            return []
        try:
            raw = json.loads(self.presets_path.read_text(encoding="utf-8"))
            if isinstance(raw, list):
                return [item for item in raw if isinstance(item, dict)]
        except Exception:
            pass
        return []

    def _save_presets_locked(self, presets: list[dict[str, Any]]) -> None:
        self.presets_path.write_text(
            json.dumps(presets[:MAX_PRESETS], indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8",
        )

    def list_presets(self) -> list[dict[str, Any]]:
        with self._lock:
            return self._load_presets_locked()

    def save_preset(self, raw_preset: dict[str, Any]) -> dict[str, Any]:
        preset_id = str(raw_preset.get("id", "")).strip()
        label = str(raw_preset.get("label", "")).strip()
        if not label:
            raise ValueError("Label preset tombol wajib diisi.")
        if not preset_id:
            preset_id = f"preset_{sanitize_sound_id(label) or secrets.token_hex(4)}"

        payload = raw_preset.get("payload")
        clean_payload = dict(payload) if isinstance(payload, dict) else {}

        sanitized = {
            "id": preset_id[:64],
            "label": label[:80],
            "fallbackIcon": str(raw_preset.get("fallbackIcon", "touch_app")).strip()[:40] or "touch_app",
            "colorHex": str(raw_preset.get("colorHex", "#0047AB")).strip()[:16] or "#0047AB",
            "target": str(raw_preset.get("target", "obs")).strip()[:32] or "obs",
            "actionType": str(raw_preset.get("actionType", "save_replay_buffer")).strip()[:64] or "save_replay_buffer",
            "requireConfirm": bool(raw_preset.get("requireConfirm", False)),
            "payload": clean_payload,
        }

        with self._lock:
            presets = self._load_presets_locked()
            updated = [sanitized] + [p for p in presets if str(p.get("id", "")) != sanitized["id"]]
            self._save_presets_locked(updated)
            return sanitized

    def delete_preset(self, preset_id: str) -> bool:
        clean_id = preset_id.strip()
        if not clean_id:
            return False
        with self._lock:
            presets = self._load_presets_locked()
            remaining = [p for p in presets if str(p.get("id", "")) != clean_id]
            if len(remaining) == len(presets):
                return False
            self._save_presets_locked(remaining)
            return True

    def list_capabilities(self) -> dict[str, Any]:
        with self._lock:
            self._sync_sounds_directory_locked()
            hotkeys = [
                {
                    "id": hid,
                    "label": str(val.get("label", hid)),
                    "keys": list(val.get("keys", [])),
                }
                for hid, val in self._data.get("hotkeys", {}).items()
                if isinstance(val, dict)
            ]
            sounds = sorted(
                [
                    {
                        "id": sid,
                        "label": str(val.get("label", sid)),
                        "file": str(val.get("file", "")),
                        "volume": float(val.get("volume", 1.0)),
                    }
                    for sid, val in self._data.get("sounds", {}).items()
                    if isinstance(val, dict)
                ],
                key=self._sound_sort_key,
            )
            return {
                "hotkeys": hotkeys,
                "sounds": sounds,
                "presets": self._load_presets_locked(),
                "audioDevice": self.audio_output_device,
            }
