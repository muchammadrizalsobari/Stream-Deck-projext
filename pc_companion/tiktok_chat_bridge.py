"""Jembatan real-time TikTok Live Chat (Read-Only) berbasis library komunitas `TikTokLive`.

Mengelola koneksi ke 1 room TikTok Live (`@username`), menyimpan buffer 200 pesan terakhir
(komentar & gift) beserta jumlah penonton & like, lalu menyajikan snapshot delta (`since_seq`)
secara aman untuk aplikasi Flutter YT Stream Deck.
"""

from __future__ import annotations

import asyncio
import json
import re
import threading
import time
from collections import deque
from typing import Any

try:
    from TikTokLive import TikTokLiveClient
    from TikTokLive.events import (
        CommentEvent,
        ConnectEvent,
        DisconnectEvent,
        FollowEvent,
        GiftEvent,
        LikeEvent,
        RoomUserSeqEvent,
        SubNotifyEvent,
        SuperFanEvent,
    )
except Exception:  # pragma: no cover - optional if TikTokLive not installed
    TikTokLiveClient = None  # type: ignore[assignment]
    CommentEvent = None  # type: ignore[assignment]
    ConnectEvent = None  # type: ignore[assignment]
    DisconnectEvent = None  # type: ignore[assignment]
    FollowEvent = None  # type: ignore[assignment]
    GiftEvent = None  # type: ignore[assignment]
    LikeEvent = None  # type: ignore[assignment]
    RoomUserSeqEvent = None  # type: ignore[assignment]
    SubNotifyEvent = None  # type: ignore[assignment]
    SuperFanEvent = None  # type: ignore[assignment]

USERNAME_PATTERN = re.compile(r"^[a-zA-Z0-9._]{2,40}$")


def sanitize_tiktok_username(raw: str) -> str:
    clean = raw.strip().lstrip("@").strip()
    return clean


def is_valid_tiktok_username(username: str) -> bool:
    return bool(USERNAME_PATTERN.match(username))


def _extract_user_name(user: Any) -> str:
    if user is None:
        return "Penonton TikTok"
    for attr in ("nick_name", "nickname", "username", "unique_id"):
        val = getattr(user, attr, None)
        if isinstance(val, str) and val.strip():
            return val.strip()
    return "Penonton TikTok"


def _extract_user_handle(user: Any) -> str:
    if user is None:
        return ""
    for attr in ("username", "unique_id"):
        val = getattr(user, attr, None)
        if isinstance(val, str) and val.strip():
            return val.strip().lstrip("@")
    return ""


def extract_stream_url(room_info: dict[str, Any] | None) -> str | None:
    """Ambil URL stream video live (utamakan HLS .m3u8 ringan untuk preview HP)."""
    if not isinstance(room_info, dict):
        return None
    stream_url = room_info.get("stream_url")
    if not isinstance(stream_url, dict):
        return None

    # 1. Coba hls_pull_url_map (utamakan SD/HD agar preview HP hemat kuota & baterai)
    hls_map = stream_url.get("hls_pull_url_map")
    if isinstance(hls_map, dict):
        for key in ("SD1", "SD2", "HD1", "FULL_HD1", "ORIGIN"):
            val = hls_map.get(key)
            if isinstance(val, str) and val.startswith("http"):
                return val
        for val in hls_map.values():
            if isinstance(val, str) and val.startswith("http"):
                return val

    # 2. Coba hls_pull_url langsung
    direct_hls = stream_url.get("hls_pull_url")
    if isinstance(direct_hls, str) and direct_hls.startswith("http"):
        return direct_hls

    # 3. Coba live_core_sdk_data -> pull_data -> stream_data (JSON string)
    try:
        pull_data = stream_url.get("live_core_sdk_data", {}).get("pull_data", {})
        raw_stream_data = pull_data.get("stream_data")
        if isinstance(raw_stream_data, str) and raw_stream_data.strip():
            parsed = json.loads(raw_stream_data)
            data_map = parsed.get("data", {})
            if isinstance(data_map, dict):
                for q in ("sd1", "sd2", "hd1", "ld", "origin"):
                    hls = data_map.get(q, {}).get("main", {}).get("hls")
                    if isinstance(hls, str) and hls.startswith("http"):
                        return hls
                for entry in data_map.values():
                    if isinstance(entry, dict):
                        hls = entry.get("main", {}).get("hls")
                        if isinstance(hls, str) and hls.startswith("http"):
                            return hls
    except Exception:
        pass

    # 4. Fallback terakhir ke flv_pull_url jika tersedia
    flv_map = stream_url.get("flv_pull_url")
    if isinstance(flv_map, dict):
        for key in ("SD1", "SD2", "HD1", "FULL_HD1"):
            val = flv_map.get(key)
            if isinstance(val, str) and val.startswith("http"):
                return val
        for val in flv_map.values():
            if isinstance(val, str) and val.startswith("http"):
                return val

    return None


class TikTokChatBridge:
    """Thread-safe async manager untuk membaca komentar, gift, follow & subscribe TikTok Live."""

    def __init__(
        self,
        max_messages: int = 200,
        on_follow_or_sub=None,
    ) -> None:
        self._lock = threading.RLock()
        self._on_follow_or_sub = on_follow_or_sub
        self._messages: deque[dict[str, Any]] = deque(maxlen=max_messages)
        self._seq = 0
        self._status = "idle"  # idle | connecting | connected | offline | error
        self._username = ""
        self._stream_title: str | None = None
        self._stream_url: str | None = None
        self._viewer_count: int | None = None
        self._like_count: int | None = None
        self._error: str | None = None
        self._client: Any = None
        self._task: asyncio.Task[Any] | None = None

    async def connect(self, raw_username: str) -> dict[str, Any]:
        username = sanitize_tiktok_username(raw_username)
        if not is_valid_tiktok_username(username):
            raise ValueError(
                "Username TikTok tidak valid. Gunakan huruf, angka, titik (.), atau garis bawah (_) tanpa spasi."
            )

        if TikTokLiveClient is None:
            raise RuntimeError(
                "Library TikTokLive belum terpasang. Jalankan: .venv\\Scripts\\pip install TikTokLive"
            )

        await self.disconnect()

        with self._lock:
            self._username = username
            self._stream_title = None
            self._stream_url = None
            self._status = "connecting"
            self._error = None
            self._viewer_count = None
            self._like_count = None
            self._messages.clear()

        client = TikTokLiveClient(unique_id=f"@{username}")

        @client.on(ConnectEvent)
        async def _on_connect(_event: Any) -> None:
            with self._lock:
                self._status = "connected"
                self._error = None
            # Ambil room_info secara non-blocking agar URL preview video HLS tersedia
            # tanpa mengganggu koneksi live chat bila stream 18+ / gagal fetch room_info.
            try:
                info = getattr(client, "room_info", None)
                if not isinstance(info, dict) or not info:
                    info = await client.web.fetch_room_info()
                if isinstance(info, dict):
                    url = extract_stream_url(info)
                    title = info.get("title")
                    with self._lock:
                        if url:
                            self._stream_url = url
                        if isinstance(title, str) and title.strip():
                            self._stream_title = title.strip()
            except Exception:
                pass

        @client.on(DisconnectEvent)
        async def _on_disconnect(_event: Any) -> None:
            with self._lock:
                if self._status == "connected":
                    self._status = "offline"
                    self._error = "Siaran TikTok Live berakhir atau koneksi terputus."

        @client.on(CommentEvent)
        async def _on_comment(event: Any) -> None:
            text = str(getattr(event, "comment", "") or "").strip()
            if not text:
                return
            user = getattr(event, "user", None)
            self._append_message(
                author_name=_extract_user_name(user),
                author_handle=_extract_user_handle(user),
                text=text,
                msg_type="comment",
            )

        @client.on(GiftEvent)
        async def _on_gift(event: Any) -> None:
            # Tunggu hingga streak gift selesai agar feed chat tidak banjir duplikat.
            if getattr(event, "streaking", False):
                return
            user = getattr(event, "user", None)
            gift = getattr(event, "gift", None)
            gift_name = (
                getattr(gift, "gift_name", None)
                or getattr(gift, "name", None)
                or "Gift"
            )
            count = (
                getattr(event, "repeat_count", None)
                or getattr(event, "combo_count", None)
                or 1
            )
            try:
                count_int = max(1, int(count))
            except (TypeError, ValueError):
                count_int = 1
            self._append_message(
                author_name=_extract_user_name(user),
                author_handle=_extract_user_handle(user),
                text=f"Mengirim {count_int}x {gift_name}",
                msg_type="gift",
                gift_name=str(gift_name),
                gift_count=count_int,
            )

        @client.on(RoomUserSeqEvent)
        async def _on_viewers(event: Any) -> None:
            for attr in ("m_total", "total", "viewer_count"):
                val = getattr(event, attr, None)
                if isinstance(val, int) and val >= 0:
                    with self._lock:
                        self._viewer_count = val
                    break

        @client.on(LikeEvent)
        async def _on_like(event: Any) -> None:
            for attr in ("total", "total_like_count"):
                val = getattr(event, attr, None)
                if isinstance(val, int) and val >= 0:
                    with self._lock:
                        self._like_count = val
                    break

        if FollowEvent is not None:
            @client.on(FollowEvent)
            async def _on_follow(event: Any) -> None:
                user = getattr(event, "user", None)
                name = _extract_user_name(user)
                self._append_message(
                    author_name=name,
                    author_handle=_extract_user_handle(user),
                    text="Baru saja Follow! 💙",
                    msg_type="follow",
                )
                if self._on_follow_or_sub is not None:
                    try:
                        self._on_follow_or_sub("follow", name)
                    except Exception:
                        pass

        for sub_ev_cls in (SubNotifyEvent, SuperFanEvent):
            if sub_ev_cls is not None:
                @client.on(sub_ev_cls)
                async def _on_subscribe(event: Any) -> None:
                    user = getattr(event, "user", None)
                    name = _extract_user_name(user)
                    self._append_message(
                        author_name=name,
                        author_handle=_extract_user_handle(user),
                        text="Baru saja Subscribe! ⭐",
                        msg_type="subscribe",
                    )
                    if self._on_follow_or_sub is not None:
                        try:
                            self._on_follow_or_sub("subscribe", name)
                        except Exception:
                            pass

        async def _runner() -> None:
            try:
                await client.connect()
            except asyncio.CancelledError:
                return
            except Exception as exc:
                msg = str(exc).strip() or exc.__class__.__name__
                lower = msg.lower()
                with self._lock:
                    if "offline" in lower or "not live" in lower or "useroffline" in lower:
                        self._status = "offline"
                        self._error = f"Akun @{username} sedang tidak Live di TikTok."
                    elif "not found" in lower or "usernotfound" in lower:
                        self._status = "error"
                        self._error = f"Akun TikTok @{username} tidak ditemukan."
                    else:
                        self._status = "error"
                        self._error = f"Gagal terhubung ke TikTok Live: {msg}"

        with self._lock:
            self._client = client
            self._task = asyncio.create_task(_runner(), name=f"tiktok-live-{username}")

        return self.snapshot(since_seq=0)

    async def disconnect(self) -> dict[str, Any]:
        with self._lock:
            client = self._client
            task = self._task
            self._client = None
            self._task = None
            self._status = "idle"
            self._stream_url = None
            self._stream_title = None
            self._error = None

        if client is not None:
            try:
                await client.disconnect()
            except Exception:
                pass
        if task is not None and not task.done():
            task.cancel()
            try:
                await task
            except (asyncio.CancelledError, Exception):
                pass
        return self.snapshot(since_seq=0)

    def _append_message(
        self,
        *,
        author_name: str,
        author_handle: str,
        text: str,
        msg_type: str,
        gift_name: str | None = None,
        gift_count: int = 0,
    ) -> None:
        with self._lock:
            self._seq += 1
            self._messages.append(
                {
                    "seq": self._seq,
                    "id": f"tt_{self._seq}",
                    "authorName": author_name,
                    "authorHandle": author_handle,
                    "messageText": text,
                    "type": msg_type,
                    "giftName": gift_name,
                    "giftCount": gift_count,
                    "timestampMs": int(time.time() * 1000),
                }
            )

    def snapshot(self, since_seq: int = 0) -> dict[str, Any]:
        with self._lock:
            msgs = [m for m in self._messages if int(m.get("seq", 0)) > since_seq]
            return {
                "status": self._status,
                "username": self._username,
                "streamTitle": self._stream_title,
                "streamUrl": self._stream_url,
                "viewerCount": self._viewer_count,
                "likeCount": self._like_count,
                "error": self._error,
                "lastSeq": self._seq,
                "messages": msgs,
            }
