"""Safe allowlist-only keyboard shortcut executor using pynput (NO shell/subprocess)."""

from __future__ import annotations

from typing import Sequence

try:
    from pynput.keyboard import Controller, Key
except Exception:  # pragma: no cover - headless environments
    Controller = None  # type: ignore[assignment]
    Key = None  # type: ignore[assignment]


class HotkeyRunner:
    """Simulates allowlisted keyboard shortcuts safely via pynput."""

    def __init__(self) -> None:
        self._controller = Controller() if Controller is not None else None

    @staticmethod
    def _resolve_key(token: str):
        if Key is None:
            return token
        lower = token.strip().lower()
        special_map = {
            "ctrl": Key.ctrl_l,
            "control": Key.ctrl_l,
            "shift": Key.shift_l,
            "alt": Key.alt_l,
            "cmd": Key.cmd,
            "win": Key.cmd,
            "super": Key.cmd,
            "tab": Key.tab,
            "enter": Key.enter,
            "return": Key.enter,
            "esc": Key.esc,
            "escape": Key.esc,
            "space": Key.space,
            "backspace": Key.backspace,
            "delete": Key.delete,
            "up": Key.up,
            "down": Key.down,
            "left": Key.left,
            "right": Key.right,
            "home": Key.home,
            "end": Key.end,
            "page_up": Key.page_up,
            "page_down": Key.page_down,
        }
        if lower in special_map:
            return special_map[lower]

        # Function keys F1..F20
        if lower.startswith("f") and lower[1:].isdigit():
            fn_attr = getattr(Key, lower, None)
            if fn_attr is not None:
                return fn_attr

        if len(lower) == 1:
            return lower

        raise ValueError(f"Tombol keyboard '{token}' tidak dikenali.")

    def trigger(self, keys: Sequence[str]) -> None:
        if not keys:
            raise ValueError("Daftar tombol shortcut kosong.")
        if self._controller is None:
            raise RuntimeError("pynput keyboard controller tidak tersedia di lingkungan ini.")

        resolved = [self._resolve_key(k) for k in keys]
        pressed = []
        try:
            for k in resolved:
                self._controller.press(k)
                pressed.append(k)
        finally:
            for k in reversed(pressed):
                try:
                    self._controller.release(k)
                except Exception:
                    pass
