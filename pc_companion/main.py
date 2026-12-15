"""YT Stream Deck — PC Companion Agent (FastAPI WebSocket + Safe Soundboard Upload).

Security guarantees:
- Constant-time Pairing Token validation (`hmac.compare_digest`) on WebSocket & HTTP endpoints.
- Strict Command Allowlist (`config.json` hotkeys & sounds only; NEVER executes shell/subprocess).
- Strict audio upload validation (.mp3/.wav/.ogg only, max 10 MB, sanitized IDs, anti path-traversal).
- Per-command rate limiting / debounce to prevent accidental double-tap storms.
"""

from __future__ import annotations

import argparse
import asyncio
import hmac
import json
import socket
import threading
import time
from pathlib import Path
from typing import Any

import uvicorn
from fastapi import (
    FastAPI,
    File,
    Form,
    Header,
    HTTPException,
    Request,
    UploadFile,
    WebSocket,
    WebSocketDisconnect,
)
from fastapi.responses import FileResponse, HTMLResponse

from alert_manager import AlertManager
from config_store import (
    CompanionConfigStore,
    is_valid_sound_id,
    sanitize_sound_id,
)
from hotkey_runner import HotkeyRunner
from sound_player import SoundPlayer
from tiktok_chat_bridge import TikTokChatBridge


def _verify_token(provided: str | None, expected: str) -> bool:
    if not provided or not expected:
        return False
    return hmac.compare_digest(provided.encode("utf-8"), expected.encode("utf-8"))


def create_app(
    store: CompanionConfigStore | None = None,
    hotkey_runner: HotkeyRunner | None = None,
    sound_player: SoundPlayer | None = None,
    tiktok_bridge: TikTokChatBridge | None = None,
    alert_manager: AlertManager | None = None,
) -> FastAPI:
    base_dir = Path(__file__).resolve().parent
    cfg_store = store or CompanionConfigStore(base_dir)
    hotkeys = hotkey_runner or HotkeyRunner()
    audio = sound_player or SoundPlayer(cfg_store.audio_output_device)
    alerts = alert_manager or AlertManager(base_dir)
    tiktok = tiktok_bridge or TikTokChatBridge(
        on_follow_or_sub=lambda kind, user: alerts.dispatch_alert(
            kind=kind,
            username=user,
            port=cfg_store.port,
        ),
    )

    app = FastAPI(title="YT Stream Deck PC Companion", version="1.0.0")
    last_trigger_ms: dict[str, float] = {}

    def _is_rate_limited(action_key: str) -> bool:
        window = cfg_store.debounce_ms
        if window <= 0:
            return False
        now_ms = time.monotonic() * 1000.0
        prev = last_trigger_ms.get(action_key)
        if prev is not None and (now_ms - prev) < window:
            return True
        last_trigger_ms[action_key] = now_ms
        return False

    def _require_http_token(x_pairing_token: str | None) -> None:
        if not _verify_token(x_pairing_token, cfg_store.pairing_token):
            raise HTTPException(status_code=401, detail="UNAUTHORIZED: Pairing token tidak valid.")

    @app.get("/health")
    async def health() -> dict[str, str]:
        return {"status": "ok", "service": "yt-stream-deck-pc-companion"}

    @app.get("/api/usb-pair")
    async def usb_auto_pair(request: Request) -> dict[str, Any]:
        """Auto-pairing khusus jalur Kabel USB (adb reverse -> loopback 127.0.0.1).

        Menolak keras permintaan dari IP LAN/Wi-Fi (HTTP 403) agar Pairing Token
        tidak pernah bocor ke perangkat lain di jaringan Wi-Fi.
        """
        client_host = request.client.host if request.client else ""
        if client_host not in ("127.0.0.1", "::1", "localhost"):
            raise HTTPException(
                status_code=403,
                detail="USB_ONLY: Auto-pairing hanya diizinkan melalui Kabel USB (127.0.0.1).",
            )
        net = _build_network_info(cfg_store)
        return {
            "status": "ok",
            "message": "Auto-pairing USB berhasil. Pairing Token & IP Wi-Fi PC siap dipakai.",
            "data": {
                "pairingToken": cfg_store.pairing_token,
                "port": cfg_store.port,
                "lanIp": net["lanIp"],
                "lanIps": net["lanIps"],
                "obsPort": net["obsPort"],
                "discoveryPort": net["discoveryPort"],
            },
        }

    @app.get("/api/capabilities")
    async def get_capabilities(
        x_pairing_token: str | None = Header(default=None, alias="X-Pairing-Token"),
    ) -> dict[str, Any]:
        _require_http_token(x_pairing_token)
        caps = cfg_store.list_capabilities()
        caps["audioDevice"] = audio.active_device
        caps["activeSoundIds"] = audio.get_active_sound_ids()
        caps["network"] = _build_network_info(cfg_store)
        return {"status": "ok", "data": caps}

    @app.get("/api/presets")
    async def list_presets(
        x_pairing_token: str | None = Header(default=None, alias="X-Pairing-Token"),
    ) -> dict[str, Any]:
        _require_http_token(x_pairing_token)
        return {"status": "ok", "data": cfg_store.list_presets()}

    @app.post("/api/presets")
    async def save_preset(
        request: Request,
        x_pairing_token: str | None = Header(default=None, alias="X-Pairing-Token"),
    ) -> dict[str, Any]:
        _require_http_token(x_pairing_token)
        try:
            body = await request.json()
            if not isinstance(body, dict):
                raise ValueError("Payload preset harus berupa JSON objek.")
            saved = cfg_store.save_preset(body)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        return {
            "status": "ok",
            "message": f"Preset '{saved['label']}' disimpan di PC.",
            "data": saved,
        }

    @app.delete("/api/presets/{preset_id}")
    async def delete_preset(
        preset_id: str,
        x_pairing_token: str | None = Header(default=None, alias="X-Pairing-Token"),
    ) -> dict[str, Any]:
        _require_http_token(x_pairing_token)
        removed = cfg_store.delete_preset(preset_id)
        if not removed:
            raise HTTPException(status_code=404, detail=f"Preset '{preset_id}' tidak ditemukan.")
        return {"status": "ok", "message": f"Preset '{preset_id}' dihapus dari PC."}

    @app.post("/api/tiktok/connect")
    async def tiktok_connect(
        request: Request,
        x_pairing_token: str | None = Header(default=None, alias="X-Pairing-Token"),
    ) -> dict[str, Any]:
        _require_http_token(x_pairing_token)
        try:
            body = await request.json()
            username = str(body.get("username", "")) if isinstance(body, dict) else ""
            snap = await tiktok.connect(username)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        except RuntimeError as exc:
            raise HTTPException(status_code=503, detail=str(exc)) from exc
        return {
            "status": "ok",
            "message": f"Menghubungkan ke TikTok Live @{snap['username']}...",
            "data": snap,
        }

    @app.post("/api/tiktok/disconnect")
    async def tiktok_disconnect(
        x_pairing_token: str | None = Header(default=None, alias="X-Pairing-Token"),
    ) -> dict[str, Any]:
        _require_http_token(x_pairing_token)
        snap = await tiktok.disconnect()
        return {"status": "ok", "message": "Koneksi TikTok Live diputus.", "data": snap}

    @app.get("/api/tiktok/status")
    async def tiktok_status(
        since_seq: int = 0,
        x_pairing_token: str | None = Header(default=None, alias="X-Pairing-Token"),
    ) -> dict[str, Any]:
        _require_http_token(x_pairing_token)
        return {"status": "ok", "data": tiktok.snapshot(since_seq=max(0, since_seq))}

    # ---------------- OBS Alert Overlay (Follow & Subscribe TikTok) ----------------

    @app.get("/overlay/alerts", response_class=HTMLResponse)
    async def overlay_alerts_page() -> HTMLResponse:
        html_path = base_dir / "overlay_alerts.html"
        if not html_path.exists():
            raise HTTPException(status_code=404, detail="overlay_alerts.html tidak ditemukan.")
        return HTMLResponse(content=html_path.read_text(encoding="utf-8"))

    @app.get("/overlay/media/{filename}")
    async def overlay_alert_media(filename: str) -> FileResponse:
        media_path = alerts.resolve_media_file(filename)
        if media_path is None:
            raise HTTPException(status_code=404, detail="File media alert tidak ditemukan.")
        return FileResponse(media_path)

    @app.websocket("/ws/alerts")
    async def websocket_alerts_overlay(websocket: WebSocket) -> None:
        await websocket.accept()
        queue = alerts.register_listener()
        try:
            while True:
                try:
                    event = await asyncio.wait_for(queue.get(), timeout=25.0)
                    await websocket.send_json(event)
                except asyncio.TimeoutError:
                    await websocket.send_json({"event": "keepalive"})
        except WebSocketDisconnect:
            return
        except Exception:
            return
        finally:
            alerts.unregister_listener(queue)

    @app.get("/api/alerts/config")
    async def get_alert_config(
        x_pairing_token: str | None = Header(default=None, alias="X-Pairing-Token"),
    ) -> dict[str, Any]:
        _require_http_token(x_pairing_token)
        return {"status": "ok", "data": alerts.get_config(port=cfg_store.port)}

    @app.post("/api/alerts/config")
    async def update_alert_config(
        request: Request,
        x_pairing_token: str | None = Header(default=None, alias="X-Pairing-Token"),
    ) -> dict[str, Any]:
        _require_http_token(x_pairing_token)
        try:
            body = await request.json()
            if not isinstance(body, dict):
                raise ValueError("Body harus berupa JSON objek.")
            updated = alerts.update_config(body, port=cfg_store.port)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        return {"status": "ok", "message": "Pengaturan alert OBS tersimpan.", "data": updated}

    @app.post("/api/alerts/upload-image")
    async def upload_alert_image(
        file: UploadFile = File(...),
        x_pairing_token: str | None = Header(default=None, alias="X-Pairing-Token"),
    ) -> dict[str, Any]:
        _require_http_token(x_pairing_token)
        content = await file.read()
        try:
            updated = alerts.save_alert_image(
                file.filename or "alert.gif",
                content,
                port=cfg_store.port,
            )
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        return {
            "status": "ok",
            "message": f"Gambar/GIF alert '{updated['imageFile']}' berhasil disimpan!",
            "data": updated,
        }

    @app.post("/api/alerts/upload-sound")
    async def upload_alert_sound(
        file: UploadFile = File(...),
        x_pairing_token: str | None = Header(default=None, alias="X-Pairing-Token"),
    ) -> dict[str, Any]:
        _require_http_token(x_pairing_token)
        content = await file.read()
        try:
            updated = alerts.save_alert_sound(
                file.filename or "alert.mp3",
                content,
                port=cfg_store.port,
            )
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        return {
            "status": "ok",
            "message": f"Suara alert '{updated['soundFile']}' berhasil disimpan!",
            "data": updated,
        }

    @app.post("/api/alerts/test")
    async def trigger_test_alert(
        request: Request,
        x_pairing_token: str | None = Header(default=None, alias="X-Pairing-Token"),
    ) -> dict[str, Any]:
        _require_http_token(x_pairing_token)
        kind = "follow"
        username = "@RizalFans"
        try:
            body = await request.json()
            if isinstance(body, dict):
                kind = str(body.get("kind", "follow")).strip().lower()
                if kind not in ("follow", "subscribe"):
                    kind = "follow"
                raw_u = str(body.get("username", "")).strip()
                if raw_u:
                    username = raw_u
        except Exception:
            pass
        result = alerts.dispatch_alert(
            kind=kind,
            username=username,
            port=cfg_store.port,
        )
        return {
            "status": "ok",
            "message": f"Tes alert {kind.upper()} dikirim ke OBS Overlay ({result['listeners']} layar aktif).",
            "data": result,
        }

    @app.post("/api/sounds/upload")
    async def upload_sound(
        file: UploadFile = File(...),
        sound_id: str = Form(default=""),
        label: str = Form(default=""),
        volume: float = Form(default=1.0),
        x_pairing_token: str | None = Header(default=None, alias="X-Pairing-Token"),
    ) -> dict[str, Any]:
        _require_http_token(x_pairing_token)

        orig_name = file.filename or "sound.mp3"
        resolved_id = (
            sound_id.strip().lower()
            if sound_id.strip()
            else sanitize_sound_id(Path(orig_name).stem)
        )
        if not is_valid_sound_id(resolved_id):
            raise HTTPException(
                status_code=400,
                detail="INVALID_SOUND_ID: Gunakan huruf kecil, angka, '-', atau '_' (maks 40 karakter).",
            )

        content = await file.read()
        try:
            saved = cfg_store.save_uploaded_sound(
                sound_id=resolved_id,
                label=label,
                original_filename=orig_name,
                content=content,
                volume=volume,
            )
            audio.invalidate_cache()
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc

        return {
            "status": "ok",
            "message": f"Suara '{saved['label']}' ({saved['id']}) berhasil disimpan di PC.",
            "data": saved,
        }

    @app.delete("/api/sounds/{sound_id}")
    async def delete_sound(
        sound_id: str,
        x_pairing_token: str | None = Header(default=None, alias="X-Pairing-Token"),
    ) -> dict[str, Any]:
        _require_http_token(x_pairing_token)
        deleted = cfg_store.delete_sound(sound_id)
        if not deleted:
            raise HTTPException(status_code=404, detail=f"Suara '{sound_id}' tidak ditemukan.")
        audio.invalidate_cache()
        return {
            "status": "ok",
            "message": f"Suara '{sound_id}' berhasil dihapus.",
            "data": {"id": sound_id},
        }

    @app.websocket("/ws")
    async def websocket_endpoint(websocket: WebSocket) -> None:
        header_token = websocket.headers.get("x-pairing-token")
        if header_token is not None and not _verify_token(
            header_token, cfg_store.pairing_token
        ):
            await websocket.close(code=4001, reason="Unauthorized")
            return

        await websocket.accept()
        try:
            while True:
                payload = await websocket.receive_json()
                if not isinstance(payload, dict):
                    await websocket.send_json(
                        {
                            "requestId": "",
                            "status": "error",
                            "type": "unknown",
                            "code": "INVALID_PAYLOAD",
                            "message": "Format pesan JSON tidak valid.",
                            "data": {},
                        }
                    )
                    continue

                req_id = str(payload.get("requestId", ""))
                msg_type = str(payload.get("type", "")).strip()
                token = payload.get("token")
                effective_token = str(token) if token is not None else header_token

                if not _verify_token(effective_token, cfg_store.pairing_token):
                    await websocket.send_json(
                        {
                            "requestId": req_id,
                            "status": "error",
                            "type": msg_type,
                            "code": "UNAUTHORIZED",
                            "message": "Pairing token tidak valid.",
                            "data": {},
                        }
                    )
                    await websocket.close(code=4001, reason="Unauthorized")
                    return

                response = _handle_command(
                    req_id=req_id,
                    msg_type=msg_type,
                    payload=payload,
                    cfg_store=cfg_store,
                    hotkeys=hotkeys,
                    audio=audio,
                    is_rate_limited=_is_rate_limited,
                )
                await websocket.send_json(response)
        except WebSocketDisconnect:
            return

    return app


def _handle_command(
    *,
    req_id: str,
    msg_type: str,
    payload: dict[str, Any],
    cfg_store: CompanionConfigStore,
    hotkeys: HotkeyRunner,
    audio: SoundPlayer,
    is_rate_limited,
) -> dict[str, Any]:
    if msg_type == "ping":
        return {
            "requestId": req_id,
            "status": "ok",
            "type": "ping",
            "message": "pong",
            "data": {
                "audioDevice": audio.active_device,
                "activeSoundIds": audio.get_active_sound_ids(),
            },
        }

    if msg_type == "list_capabilities":
        caps = cfg_store.list_capabilities()
        caps["audioDevice"] = audio.active_device
        caps["activeSoundIds"] = audio.get_active_sound_ids()
        caps["network"] = _build_network_info(cfg_store)
        return {
            "requestId": req_id,
            "status": "ok",
            "type": "list_capabilities",
            "message": "Daftar allowlist hotkeys, sounds & presets berhasil dimuat.",
            "data": caps,
        }

    if msg_type == "stop_all_sounds":
        raw_fade = payload.get("fadeOutMs", 200)
        try:
            fade_ms = max(0, min(5000, int(raw_fade)))
        except (TypeError, ValueError):
            fade_ms = 200
        audio.stop_all(fade_out_ms=fade_ms)
        return {
            "requestId": req_id,
            "status": "ok",
            "type": "stop_all_sounds",
            "message": "Semua suara soundboard dihentikan.",
            "data": {"activeSoundIds": []},
        }

    if msg_type == "hotkey":
        hotkey_id = str(payload.get("id", "")).strip()
        entry = cfg_store.get_hotkey(hotkey_id)
        if entry is None:
            return {
                "requestId": req_id,
                "status": "error",
                "type": "hotkey",
                "code": "NOT_ALLOWED",
                "message": f"Hotkey '{hotkey_id}' tidak terdaftar di allowlist config.json.",
                "data": {},
            }
        if is_rate_limited(f"hotkey:{hotkey_id}"):
            return {
                "requestId": req_id,
                "status": "error",
                "type": "hotkey",
                "code": "RATE_LIMITED",
                "message": "Terlalu cepat — tunggu sejenak sebelum menekan lagi.",
                "data": {},
            }
        try:
            hotkeys.trigger(entry.get("keys", []))
            return {
                "requestId": req_id,
                "status": "ok",
                "type": "hotkey",
                "message": f"Hotkey '{entry.get('label', hotkey_id)}' dieksekusi.",
                "data": {"id": hotkey_id},
            }
        except Exception as exc:
            return {
                "requestId": req_id,
                "status": "error",
                "type": "hotkey",
                "code": "EXECUTION_ERROR",
                "message": f"Gagal mengeksekusi hotkey: {exc}",
                "data": {},
            }

    if msg_type == "play_sound":
        sound_id = str(payload.get("id", "")).strip()
        sound_entry = cfg_store.get_sound(sound_id)
        if sound_entry is None:
            return {
                "requestId": req_id,
                "status": "error",
                "type": "play_sound",
                "code": "NOT_ALLOWED",
                "message": f"Sound '{sound_id}' tidak terdaftar di allowlist atau file belum ada.",
                "data": {},
            }
        if is_rate_limited(f"sound:{sound_id}"):
            return {
                "requestId": req_id,
                "status": "error",
                "type": "play_sound",
                "code": "RATE_LIMITED",
                "message": "Terlalu cepat — tunggu sejenak sebelum memutar ulang.",
                "data": {},
            }

        meta, file_path = sound_entry
        raw_vol = payload.get("volume", meta.get("volume", 1.0))
        try:
            vol = max(0.0, min(1.0, float(raw_vol)))
        except (TypeError, ValueError):
            vol = 1.0

        mode = str(payload.get("mode", "restart")).strip().lower()
        if mode not in ("restart", "play_stop", "loop_stop", "overlap"):
            mode = "restart"

        raw_fade = payload.get("fadeOutMs", 200)
        try:
            fade_ms = max(0, min(5000, int(raw_fade)))
        except (TypeError, ValueError):
            fade_ms = 200

        try:
            is_playing = audio.play(
                file_path,
                volume=vol,
                sound_id=sound_id,
                mode=mode,
                fade_out_ms=fade_ms,
            )
            label_text = meta.get("label", sound_id)
            msg = (
                f"Memutar '{label_text}' ({mode}) ke {audio.active_device}."
                if is_playing
                else f"Menghentikan '{label_text}'."
            )
            return {
                "requestId": req_id,
                "status": "ok",
                "type": "play_sound",
                "message": msg,
                "data": {
                    "id": sound_id,
                    "volume": vol,
                    "mode": mode,
                    "playing": is_playing,
                    "activeSoundIds": audio.get_active_sound_ids(),
                    "audioDevice": audio.active_device,
                },
            }
        except Exception as exc:
            return {
                "requestId": req_id,
                "status": "error",
                "type": "play_sound",
                "code": "AUDIO_DEVICE_ERROR",
                "message": f"Gagal memutar audio: {exc}",
                "data": {},
            }

    return {
        "requestId": req_id,
        "status": "error",
        "type": msg_type,
        "code": "NOT_ALLOWED",
        "message": f"Perintah '{msg_type}' tidak diizinkan oleh PC Companion.",
        "data": {},
    }


DISCOVERY_PORT = 8766
DISCOVERY_MAGIC = b"YT_STREAM_DECK_DISCOVER"


def _get_local_ipv4() -> str:
    try:
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.connect(("8.8.8.8", 80))
        ip = sock.getsockname()[0]
        sock.close()
        return ip
    except Exception:
        return "127.0.0.1"


def _get_all_local_ipv4s(primary: str | None = None) -> list[str]:
    ips: list[str] = []
    if primary and not primary.startswith("127.") and not primary.startswith("169.254."):
        ips.append(primary)
    try:
        hostname = socket.gethostname()
        for info in socket.getaddrinfo(hostname, None, socket.AF_INET):
            ip = str(info[4][0])
            if ip.startswith("127.") or ip.startswith("169.254."):
                continue
            if ip not in ips:
                ips.append(ip)
    except Exception:
        pass
    return ips


def _build_network_info(cfg_store: CompanionConfigStore) -> dict[str, Any]:
    primary = _get_local_ipv4()
    all_ips = _get_all_local_ipv4s(primary)
    return {
        "lanIp": primary if not primary.startswith("127.") else (all_ips[0] if all_ips else ""),
        "lanIps": all_ips,
        "port": cfg_store.port,
        "obsPort": 4455,
        "discoveryPort": DISCOVERY_PORT,
    }


def _start_udp_discovery_server(cfg_store: CompanionConfigStore) -> threading.Thread:
    """Responder UDP LAN ringan (port 8766) agar HP dapat menemukan IP Wi-Fi baru PC
    bila router DHCP mengubah IP laptop. TIDAK PERNAH mengirim Pairing Token."""

    def _serve() -> None:
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            sock.bind(("0.0.0.0", DISCOVERY_PORT))
            while True:
                data, addr = sock.recvfrom(512)
                if DISCOVERY_MAGIC in data.strip():
                    net = _build_network_info(cfg_store)
                    payload = json.dumps(
                        {
                            "service": "yt-stream-deck-pc-companion",
                            "lanIp": net["lanIp"],
                            "lanIps": net["lanIps"],
                            "port": net["port"],
                            "obsPort": net["obsPort"],
                        }
                    ).encode("utf-8")
                    sock.sendto(payload, addr)
        except Exception:
            return
        finally:
            try:
                sock.close()
            except Exception:
                pass

    thread = threading.Thread(target=_serve, name="lan-discovery", daemon=True)
    thread.start()
    return thread


def main() -> None:
    parser = argparse.ArgumentParser(description="YT Stream Deck PC Companion Agent")
    parser.add_argument(
        "--list-devices",
        action="store_true",
        help="Tampilkan daftar perangkat output audio (untuk menemukan VB-CABLE).",
    )
    args = parser.parse_args()

    if args.list_devices:
        devices = SoundPlayer.list_output_devices()
        print("=== Daftar Perangkat Output Audio (SDL2 / pygame) ===")
        if not devices:
            print("  (Tidak ada perangkat terdeteksi atau pygame belum terpasang)")
        for idx, name in enumerate(devices):
            marker = "  <-- VB-CABLE!" if "cable" in name.lower() else ""
            print(f"  [{idx}] {name}{marker}")
        return

    base_dir = Path(__file__).resolve().parent
    store = CompanionConfigStore(base_dir)
    app = create_app(store=store)
    local_ip = _get_local_ipv4()

    print("=" * 64)
    print("  YT STREAM DECK — PC COMPANION AGENT AKTIF")
    print("=" * 64)
    print(f"  IP Kabel USB (HP)     : 127.0.0.1  (auto-pair token & Wi-Fi via USB)")
    print(f"  IP LAN PC (Wi-Fi HP)  : {local_ip}  (auto-failover saat USB dicabut)")
    print(f"  IP Emulator Laptop    : 10.0.2.2")
    print(f"  Port                  : {store.port}  (UDP Discovery: {DISCOVERY_PORT})")
    print(f"  Pairing Token         : {store.pairing_token}")
    print(f"  Target Audio Device   : {store.audio_output_device or '(Default)'}")
    print(f"  Folder Soundboard     : {store.sounds_dir}")
    print("=" * 64)
    print("  Tip: Cek nama device VB-CABLE dengan: python main.py --list-devices")
    print("  Tip: Jika Wi-Fi diblokir Windows, klik kanan fix_wifi_firewall.bat -> Run as Admin")
    print("  Tekan CTRL+C untuk menghentikan server.")

    _start_udp_discovery_server(store)
    try:
        import adb_wifi_bridge

        adb_wifi_bridge.start_watchdog_thread(interval_seconds=3.0)
    except Exception:
        pass
    uvicorn.run(app, host=store.host, port=store.port, log_level="info")


if __name__ == "__main__":
    main()
