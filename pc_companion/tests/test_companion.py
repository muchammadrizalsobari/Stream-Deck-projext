"""Security & protocol tests for YT Stream Deck PC Companion (pytest)."""

from __future__ import annotations

import json
import sys
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from alert_manager import AlertManager
from config_store import CompanionConfigStore
from main import create_app


class FakeHotkeyRunner:
    def __init__(self) -> None:
        self.triggered: list[list[str]] = []

    def trigger(self, keys) -> None:
        self.triggered.append(list(keys))


class FakeSoundPlayer:
    def __init__(self) -> None:
        self.played: list[tuple[str, float]] = []
        self.calls: list[dict] = []
        self.active_ids: set[str] = set()
        self.stopped_count = 0

    @property
    def active_device(self) -> str:
        return "CABLE Input (VB-Audio Virtual Cable)"

    def get_active_sound_ids(self) -> list[str]:
        return sorted(self.active_ids)

    def play(
        self,
        file_path: Path,
        volume: float = 1.0,
        *,
        sound_id: str = "",
        mode: str = "restart",
        fade_out_ms: int = 200,
    ) -> bool:
        self.played.append((file_path.name, volume))
        self.calls.append(
            {
                "file": file_path.name,
                "volume": volume,
                "sound_id": sound_id,
                "mode": mode,
                "fade_out_ms": fade_out_ms,
            }
        )
        key = sound_id or file_path.stem
        if mode in ("play_stop", "loop_stop") and key in self.active_ids:
            self.active_ids.discard(key)
            return False
        self.active_ids.add(key)
        return True

    def stop_all(self, fade_out_ms: int = 200) -> None:
        self.active_ids.clear()
        self.stopped_count += 1

    def invalidate_cache(self, file_path: Path | None = None) -> None:
        pass


@pytest.fixture()
def companion_env(tmp_path: Path):
    cfg_path = tmp_path / "config.json"
    cfg_path.write_text(
        json.dumps(
            {
                "host": "127.0.0.1",
                "port": 8765,
                "pairing_token": "SUPER_SECRET_TEST_TOKEN_123",
                "audio_output_device": "CABLE Input (VB-Audio Virtual Cable)",
                "debounce_ms": 0,
                "hotkeys": {
                    "mute_discord": {
                        "label": "Mute Discord",
                        "keys": ["ctrl", "shift", "m"],
                    }
                },
                "sounds": {},
            }
        ),
        encoding="utf-8",
    )
    store = CompanionConfigStore(tmp_path, config_path=cfg_path)
    hotkeys = FakeHotkeyRunner()
    audio = FakeSoundPlayer()
    app = create_app(
        store=store,
        hotkey_runner=hotkeys,
        sound_player=audio,
        alert_manager=AlertManager(tmp_path),
    )
    client = TestClient(app)
    return client, store, hotkeys, audio


def test_websocket_rejects_invalid_token(companion_env):
    client, _, hotkeys, _ = companion_env
    with client.websocket_connect("/ws") as ws:
        ws.send_json(
            {
                "requestId": "req_bad",
                "token": "WRONG_TOKEN",
                "type": "hotkey",
                "id": "mute_discord",
            }
        )
        resp = ws.receive_json()
        assert resp["status"] == "error"
        assert resp["code"] == "UNAUTHORIZED"
    assert hotkeys.triggered == []


def test_websocket_blocks_unlisted_hotkey_and_unknown_commands(companion_env):
    client, store, hotkeys, _ = companion_env
    token = store.pairing_token
    with client.websocket_connect("/ws") as ws:
        # 1. Hotkey di luar allowlist -> ditolak NOT_ALLOWED
        ws.send_json(
            {
                "requestId": "req_1",
                "token": token,
                "type": "hotkey",
                "id": "arbitrary_shell_attack",
            }
        )
        r1 = ws.receive_json()
        assert r1["status"] == "error"
        assert r1["code"] == "NOT_ALLOWED"

        # 2. Perintah tidak diizinkan (misal shell) -> ditolak NOT_ALLOWED
        ws.send_json(
            {
                "requestId": "req_2",
                "token": token,
                "type": "run_shell",
                "cmd": "calc.exe",
            }
        )
        r2 = ws.receive_json()
        assert r2["status"] == "error"
        assert r2["code"] == "NOT_ALLOWED"

        # 3. Hotkey valid di allowlist -> dieksekusi
        ws.send_json(
            {
                "requestId": "req_3",
                "token": token,
                "type": "hotkey",
                "id": "mute_discord",
            }
        )
        r3 = ws.receive_json()
        assert r3["status"] == "ok"
        assert hotkeys.triggered == [["ctrl", "shift", "m"]]


def test_sound_upload_security_and_playback_lifecycle(companion_env):
    client, store, _, audio = companion_env
    headers = {"X-Pairing-Token": store.pairing_token}

    # 1. Upload tanpa token -> 401
    r_unauth = client.post(
        "/api/sounds/upload",
        files={"file": ("airhorn.wav", b"RIFFfakewav", "audio/wav")},
        data={"sound_id": "airhorn", "label": "Airhorn"},
    )
    assert r_unauth.status_code == 401

    # 2. Upload ekstensi terlarang (.exe) -> 400
    r_exe = client.post(
        "/api/sounds/upload",
        headers=headers,
        files={"file": ("virus.exe", b"MZ1234", "application/octet-stream")},
        data={"sound_id": "virus", "label": "Virus"},
    )
    assert r_exe.status_code == 400

    # 3. Upload dengan path traversal ID -> 400
    r_trav = client.post(
        "/api/sounds/upload",
        headers=headers,
        files={"file": ("ok.mp3", b"ID3fake", "audio/mpeg")},
        data={"sound_id": "../escape", "label": "Escape"},
    )
    assert r_trav.status_code == 400

    # 4. Upload suara valid (.mp3) -> 200 & terdaftar di allowlist
    r_ok = client.post(
        "/api/sounds/upload",
        headers=headers,
        files={"file": ("airhorn.mp3", b"ID3validmp3bytes", "audio/mpeg")},
        data={"sound_id": "airhorn", "label": "Airhorn MLG", "volume": "0.85"},
    )
    assert r_ok.status_code == 200
    assert (store.sounds_dir / "airhorn.mp3").exists()

    # 5. Mainkan & hentikan suara via WebSocket + cek list_capabilities
    with client.websocket_connect("/ws") as ws:
        ws.send_json(
            {"requestId": "c1", "token": store.pairing_token, "type": "list_capabilities"}
        )
        caps = ws.receive_json()
        assert caps["status"] == "ok"
        assert any(s["id"] == "airhorn" for s in caps["data"]["sounds"])

        ws.send_json(
            {
                "requestId": "p1",
                "token": store.pairing_token,
                "type": "play_sound",
                "id": "airhorn",
                "volume": 0.75,
            }
        )
        played = ws.receive_json()
        assert played["status"] == "ok"
        assert audio.played == [("airhorn.mp3", 0.75)]

        ws.send_json(
            {"requestId": "s1", "token": store.pairing_token, "type": "stop_all_sounds"}
        )
        stopped = ws.receive_json()
        assert stopped["status"] == "ok"
        assert audio.stopped_count == 1

    # 6. Hapus suara via HTTP DELETE -> file & allowlist terhapus
    r_del = client.delete("/api/sounds/airhorn", headers=headers)
    assert r_del.status_code == 200
    assert not (store.sounds_dir / "airhorn.mp3").exists()


def test_usb_auto_pair_loopback_only_and_rejects_lan(companion_env):
    client, store, _, _ = companion_env

    # Default TestClient client.host adalah "testclient" (bukan 127.0.0.1) -> HARUS ditolak 403!
    r_remote = client.get("/api/usb-pair")
    assert r_remote.status_code == 403

    # Permintaan dari loopback 127.0.0.1 (jalur Kabel USB adb reverse) -> 200 + token & info jaringan
    loopback_client = TestClient(client.app, client=("127.0.0.1", 50000))
    r_usb = loopback_client.get("/api/usb-pair")
    assert r_usb.status_code == 200
    payload = r_usb.json()
    assert payload["status"] == "ok"
    assert payload["data"]["pairingToken"] == store.pairing_token
    assert payload["data"]["port"] == store.port
    assert "lanIp" in payload["data"]
    assert "lanIps" in payload["data"]
    assert payload["data"]["obsPort"] == 4455

    # Endpoint capabilities juga menyertakan metadata jaringan agar HP selalu update IP Wi-Fi PC
    r_caps = client.get("/api/capabilities", headers={"X-Pairing-Token": store.pairing_token})
    assert r_caps.status_code == 200
    assert "network" in r_caps.json()["data"]


def test_sound_auto_prefix_play_modes_and_presets(companion_env):
    client, store, _, audio = companion_env
    headers = {"X-Pairing-Token": store.pairing_token}

    # 1. Upload dua suara -> otomatis diberi awalan S1- dan S2-
    r1 = client.post(
        "/api/sounds/upload",
        headers=headers,
        files={"file": ("ketawa.mp3", b"ID3aaa", "audio/mpeg")},
        data={"sound_id": "ketawa", "label": "Ketawa", "volume": "0.9"},
    )
    assert r1.status_code == 200
    assert r1.json()["data"]["label"] == "S1- Ketawa"

    r2 = client.post(
        "/api/sounds/upload",
        headers=headers,
        files={"file": ("bgm.mp3", b"ID3bbb", "audio/mpeg")},
        data={"sound_id": "bgm", "label": "BGM Intro", "volume": "0.5"},
    )
    assert r2.status_code == 200
    assert r2.json()["data"]["label"] == "S2- BGM Intro"

    # 2. Tes mode play_stop & loop_stop + activeSoundIds via WebSocket
    with client.websocket_connect("/ws") as ws:
        ws.send_json(
            {
                "requestId": "m1",
                "token": store.pairing_token,
                "type": "play_sound",
                "id": "bgm",
                "volume": 0.5,
                "mode": "loop_stop",
                "fadeOutMs": 300,
            }
        )
        res_start = ws.receive_json()
        assert res_start["status"] == "ok"
        assert res_start["data"]["playing"] is True
        assert "bgm" in res_start["data"]["activeSoundIds"]

        # Tekan kedua kali di mode loop_stop -> berhenti
        ws.send_json(
            {
                "requestId": "m2",
                "token": store.pairing_token,
                "type": "play_sound",
                "id": "bgm",
                "volume": 0.5,
                "mode": "loop_stop",
                "fadeOutMs": 300,
            }
        )
        res_stop = ws.receive_json()
        assert res_stop["status"] == "ok"
        assert res_stop["data"]["playing"] is False
        assert "bgm" not in res_stop["data"]["activeSoundIds"]

    # 3. Simpan & ambil preset tombol Deck di PC (untuk menu "From PC")
    r_pre = client.post(
        "/api/presets",
        headers=headers,
        json={
            "id": "btn_intro_multi",
            "label": "Intro Live",
            "target": "multi_action",
            "actionType": "multi_action",
            "colorHex": "#0047AB",
            "payload": {"steps": [{"target": "pc_agent", "actionType": "play_sound", "payload": {"id": "bgm"}}]},
        },
    )
    assert r_pre.status_code == 200
    r_list = client.get("/api/presets", headers=headers)
    assert r_list.status_code == 200
    assert any(p["id"] == "btn_intro_multi" for p in r_list.json()["data"])

    r_del = client.delete("/api/presets/btn_intro_multi", headers=headers)
    assert r_del.status_code == 200


def test_tiktok_bridge_endpoints_auth_and_delta_messages(tmp_path: Path):
    class FakeTikTokBridge:
        def __init__(self) -> None:
            self.status = "idle"
            self.username = ""
            self.messages = []

        async def connect(self, raw_username: str):
            clean = raw_username.strip().lstrip("@")
            if not clean or " " in clean:
                raise ValueError("Username TikTok tidak valid.")
            self.username = clean
            self.status = "connected"
            self.messages = [
                {
                    "seq": 1,
                    "id": "tt_1",
                    "authorName": "Budi",
                    "authorHandle": "budi_live",
                    "messageText": "Halo bang!",
                    "type": "comment",
                    "giftName": None,
                    "giftCount": 0,
                    "timestampMs": 1700000000000,
                },
                {
                    "seq": 2,
                    "id": "tt_2",
                    "authorName": "Siti",
                    "authorHandle": "siti_tt",
                    "messageText": "Mengirim 5x Rose",
                    "type": "gift",
                    "giftName": "Rose",
                    "giftCount": 5,
                    "timestampMs": 1700000001000,
                },
            ]
            return self.snapshot(0)

        async def disconnect(self):
            self.status = "idle"
            return self.snapshot(0)

        def snapshot(self, since_seq: int = 0):
            return {
                "status": self.status,
                "username": self.username,
                "viewerCount": 42 if self.status == "connected" else None,
                "likeCount": 1200 if self.status == "connected" else None,
                "error": None,
                "lastSeq": 2 if self.messages else 0,
                "messages": [m for m in self.messages if m["seq"] > since_seq],
            }

    cfg_path = tmp_path / "config.json"
    cfg_path.write_text(
        json.dumps({"pairing_token": "TT_TEST_TOKEN", "hotkeys": {}, "sounds": {}}),
        encoding="utf-8",
    )
    store = CompanionConfigStore(tmp_path, config_path=cfg_path)
    app = create_app(
        store=store,
        hotkey_runner=FakeHotkeyRunner(),
        sound_player=FakeSoundPlayer(),
        tiktok_bridge=FakeTikTokBridge(),  # type: ignore[arg-type]
        alert_manager=AlertManager(tmp_path),
    )
    client = TestClient(app)
    headers = {"X-Pairing-Token": "TT_TEST_TOKEN"}

    # Tanpa token -> 401
    assert client.get("/api/tiktok/status").status_code == 401

    # Username tidak valid -> 400
    assert client.post("/api/tiktok/connect", headers=headers, json={"username": "bad name"}).status_code == 400

    # Connect sukses + cek delta since_seq=1
    r_conn = client.post("/api/tiktok/connect", headers=headers, json={"username": "@rizal_stream"})
    assert r_conn.status_code == 200
    assert r_conn.json()["data"]["status"] == "connected"
    assert r_conn.json()["data"]["viewerCount"] == 42

    r_delta = client.get("/api/tiktok/status?since_seq=1", headers=headers)
    assert r_delta.status_code == 200
    msgs = r_delta.json()["data"]["messages"]
    assert len(msgs) == 1
    assert msgs[0]["type"] == "gift"
    assert msgs[0]["giftName"] == "Rose"

    r_disc = client.post("/api/tiktok/disconnect", headers=headers)
    assert r_disc.status_code == 200
    assert r_disc.json()["data"]["status"] == "idle"

    # Uji ekstraksi URL HLS preview dari room_info TikTok
    from tiktok_chat_bridge import extract_stream_url

    hls = extract_stream_url(
        {
            "stream_url": {
                "hls_pull_url_map": {
                    "SD1": "https://pull.tiktokcdn.com/live/sd1.m3u8",
                    "HD1": "https://pull.tiktokcdn.com/live/hd1.m3u8",
                }
            }
        }
    )
    assert hls == "https://pull.tiktokcdn.com/live/sd1.m3u8"


def test_obs_alert_overlay_upload_and_test_dispatch(tmp_path: Path):
    cfg_path = tmp_path / "config.json"
    cfg_path.write_text(
        json.dumps({"pairing_token": "ALERT_TOK", "hotkeys": {}, "sounds": {}}),
        encoding="utf-8",
    )
    store = CompanionConfigStore(tmp_path, config_path=cfg_path)
    alerts = AlertManager(tmp_path)
    app = create_app(
        store=store,
        hotkey_runner=FakeHotkeyRunner(),
        sound_player=FakeSoundPlayer(),
        alert_manager=alerts,
    )
    client = TestClient(app)
    headers = {"X-Pairing-Token": "ALERT_TOK"}

    # 1. Halaman overlay HTML tersedia untuk OBS Browser Source
    r_html = client.get("/overlay/alerts")
    assert r_html.status_code == 200
    assert "alert-card" in r_html.text

    # 2. Config default 3 detik (3000ms) + fadeOutMs 700ms
    r_cfg = client.get("/api/alerts/config", headers=headers)
    assert r_cfg.status_code == 200
    assert r_cfg.json()["data"]["durationMs"] == 3000
    assert r_cfg.json()["data"]["fadeOutMs"] == 700

    # 3. Upload GIF valid & tolak file terlarang
    r_bad_img = client.post(
        "/api/alerts/upload-image",
        headers=headers,
        files={"file": ("hack.exe", b"MZ", "application/octet-stream")},
    )
    assert r_bad_img.status_code == 400

    r_gif = client.post(
        "/api/alerts/upload-image",
        headers=headers,
        files={"file": ("ryo.gif", b"GIF89a_fake", "image/gif")},
    )
    assert r_gif.status_code == 200
    assert r_gif.json()["data"]["imageFile"] == "custom_alert_image.gif"

    r_snd = client.post(
        "/api/alerts/upload-sound",
        headers=headers,
        files={"file": ("chime.mp3", b"ID3_fake", "audio/mpeg")},
    )
    assert r_snd.status_code == 200
    assert r_snd.json()["data"]["soundFile"] == "custom_alert_sound.mp3"

    # 4. Media endpoint melayani file yang baru diunggah & menolak path traversal
    assert client.get("/overlay/media/custom_alert_image.gif").status_code == 200
    assert client.get("/overlay/media/..%2Fconfig.json").status_code in (400, 404)

    # 5. Tes dispatch alert diterima oleh OBS WebSocket overlay
    with client.websocket_connect("/ws/alerts") as ws:
        r_test = client.post(
            "/api/alerts/test",
            headers=headers,
            json={"kind": "subscribe", "username": "@RyoFan"},
        )
        assert r_test.status_code == 200
        ev = ws.receive_json()
        assert ev["event"] == "alert"
        assert ev["kind"] == "subscribe"
        assert ev["durationMs"] == 3000
        assert ev["username"] == "@RyoFan"
