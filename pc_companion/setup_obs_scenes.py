"""Setup otomatis Scene (Scene 1 - TikTok Live) & Scene 2 (Mainstream) di OBS Studio.

Menambahkan langsung ke dalam scene milik user di OBS via WebSocket v5:
- Di `Scene` (Scene 1 - khusus Live TikTok):
  1. `TikTok Banner Atas` (1080x450, bisa ON/OFF lewat ikon mata)
  2. `TikTok Banner Bawah` (1080x450, bisa ON/OFF lewat ikon mata)
  3. `Alert Follow TikTok` (Browser Source http://127.0.0.1:8765/overlay/alerts,
     animasi GIF 3 detik + fade-out, default ON & bisa ON/OFF lewat ikon mata)
- Di `Scene 2` (Mainstream - tanpa live TikTok):
  1. `Background Mainstream` (paling bawah, tidak menutupi source lain)
  2. `Alert Follow TikTok` (default OFF / ikon mata tertutup — tinggal klik ikon mata
     kapan saja kalau ingin menyalakan notifikasi follow di Scene 2 juga!)
"""

from __future__ import annotations

import asyncio
import base64
import hashlib
import json
import os
from pathlib import Path

import websockets

BASE_DIR = Path(__file__).resolve().parent
ASSETS_DIR = (BASE_DIR / "obs_assets").resolve()
OVERLAY_URL = "http://127.0.0.1:8765/overlay/alerts"


def _read_obs_ws_config() -> tuple[int, str, bool]:
    cfg_path = (
        Path(os.environ.get("APPDATA", ""))
        / "obs-studio"
        / "plugin_config"
        / "obs-websocket"
        / "config.json"
    )
    if not cfg_path.exists():
        return 4455, "", False
    data = json.loads(cfg_path.read_text(encoding="utf-8"))
    return (
        int(data.get("server_port", 4455)),
        str(data.get("server_password", "")),
        bool(data.get("auth_required", True)),
    )


async def configure_obs_scenes() -> None:
    port, password, auth_req = _read_obs_ws_config()
    try:
        ws_ctx = websockets.connect(f"ws://127.0.0.1:{port}", open_timeout=5)
        ws = await ws_ctx.__aenter__()
    except Exception as exc:
        print(f"[GAGAL] Tidak bisa terhubung ke OBS WebSocket (127.0.0.1:{port}).")
        print("        Pastikan OBS Studio sedang TERBUKA, lalu jalankan ulang script ini.")
        print(f"        Detail: {exc}")
        return

    try:
        hello = json.loads(await ws.recv())
        auth_info = hello.get("d", {}).get("authentication")
        ident: dict[str, object] = {"rpcVersion": 1}
        if auth_info and auth_req and password:
            secret = base64.b64encode(
                hashlib.sha256((password + auth_info["salt"]).encode("utf-8")).digest()
            ).decode("ascii")
            ident["authentication"] = base64.b64encode(
                hashlib.sha256((secret + auth_info["challenge"]).encode("utf-8")).digest()
            ).decode("ascii")
        await ws.send(json.dumps({"op": 1, "d": ident}))
        identified = json.loads(await ws.recv())
        if identified.get("op") != 2:
            print("[GAGAL] Autentikasi OBS WebSocket gagal.")
            return

        req_i = 0

        async def call(rtype: str, rdata: dict | None = None) -> dict:
            nonlocal req_i
            req_i += 1
            rid = f"obs_{req_i}"
            body: dict[str, object] = {"requestType": rtype, "requestId": rid}
            if rdata is not None:
                body["requestData"] = rdata
            await ws.send(json.dumps({"op": 6, "d": body}))
            while True:
                msg = json.loads(await ws.recv())
                if msg.get("op") == 7 and msg.get("d", {}).get("requestId") == rid:
                    return msg["d"]

        vid = await call("GetVideoSettings")
        vd = vid.get("responseData", {})
        base_w = float(vd.get("baseWidth", 1920))
        base_h = float(vd.get("baseHeight", 1080))
        print(f"[OK] Terhubung ke OBS Studio (Kanvas: {int(base_w)}x{int(base_h)})")

        scenes_res = await call("GetSceneList")
        existing_scenes = [
            s["sceneName"] for s in scenes_res.get("responseData", {}).get("scenes", [])
        ]

        scene1 = "Scene" if "Scene" in existing_scenes else "Scene 1"
        scene2 = "Scene 2"
        for s in (scene1, scene2):
            if s not in existing_scenes:
                await call("CreateScene", {"sceneName": s})

        async def ensure_input(
            scene_name: str,
            input_name: str,
            input_kind: str,
            settings: dict,
            enabled: bool,
        ) -> int | None:
            res = await call(
                "CreateInput",
                {
                    "sceneName": scene_name,
                    "inputName": input_name,
                    "inputKind": input_kind,
                    "inputSettings": settings,
                    "sceneItemEnabled": enabled,
                },
            )
            if res.get("requestStatus", {}).get("code") == 100:
                return res.get("responseData", {}).get("sceneItemId")

            await call(
                "SetInputSettings",
                {"inputName": input_name, "inputSettings": settings, "overlay": True},
            )
            existing = await call(
                "GetSceneItemId",
                {"sceneName": scene_name, "sourceName": input_name},
            )
            if existing.get("requestStatus", {}).get("code") == 100:
                item_id = existing.get("responseData", {}).get("sceneItemId")
                await call(
                    "SetSceneItemEnabled",
                    {
                        "sceneName": scene_name,
                        "sceneItemId": item_id,
                        "sceneItemEnabled": enabled,
                    },
                )
                return item_id

            added = await call(
                "CreateSceneItem",
                {
                    "sceneName": scene_name,
                    "sourceName": input_name,
                    "sceneItemEnabled": enabled,
                },
            )
            return added.get("responseData", {}).get("sceneItemId")

        async def place(
            scene_name: str,
            item_id: int | None,
            x: float,
            y: float,
            w: float,
            h: float,
            bounds_type: str = "OBS_BOUNDS_SCALE_OUTER",
        ) -> None:
            if item_id is None:
                return
            await call(
                "SetSceneItemTransform",
                {
                    "sceneName": scene_name,
                    "sceneItemId": item_id,
                    "sceneItemTransform": {
                        "positionX": x,
                        "positionY": y,
                        "boundsType": bounds_type,
                        "boundsWidth": w,
                        "boundsHeight": h,
                        "boundsAlignment": 0,
                    },
                },
            )

        is_vertical = base_h >= base_w
        banner_h = base_h * 0.235 if is_vertical else base_h * 0.16
        alert_w = base_w * 0.85 if is_vertical else 640.0
        alert_h = 440.0 if is_vertical else 420.0

        banner_top = str(ASSETS_DIR / "tiktok_banner_top.png")
        banner_bottom = str(ASSETS_DIR / "tiktok_banner_bottom.png")
        bg_mainstream = str(ASSETS_DIR / "scene2_mainstream_bg.png")

        # --- Scene 1 (Khusus Live TikTok: Banner Atas + Banner Bawah + Alert Follow ON) ---
        top_id = await ensure_input(
            scene1, "TikTok Banner Atas", "image_source", {"file": banner_top}, enabled=True
        )
        await place(scene1, top_id, 0, 0, base_w, banner_h)

        bot_id = await ensure_input(
            scene1, "TikTok Banner Bawah", "image_source", {"file": banner_bottom}, enabled=True
        )
        await place(scene1, bot_id, 0, base_h - banner_h, base_w, banner_h)

        alert1_id = await ensure_input(
            scene1,
            "Alert Follow TikTok",
            "browser_source",
            {
                "url": OVERLAY_URL,
                "width": 640,
                "height": 420,
                "reroute_audio": True,
                "shutdown": False,
            },
            enabled=True,
        )
        await place(
            scene1,
            alert1_id,
            (base_w - alert_w) / 2,
            (base_h - alert_h) / 2,
            alert_w,
            alert_h,
            "OBS_BOUNDS_SCALE_INNER",
        )

        # --- Scene 2 (Mainstream: bersih, Alert Follow TikTok default OFF tapi bisa di-toggle!) ---
        bg2_id = await ensure_input(
            scene2,
            "Background Mainstream",
            "image_source",
            {"file": bg_mainstream},
            enabled=True,
        )
        await place(scene2, bg2_id, 0, 0, base_w, base_h)
        if bg2_id is not None:
            await call(
                "SetSceneItemIndex",
                {"sceneName": scene2, "sceneItemId": bg2_id, "sceneItemIndex": 0},
            )

        alert2_id = await ensure_input(
            scene2,
            "Alert Follow TikTok",
            "browser_source",
            {
                "url": OVERLAY_URL,
                "width": 640,
                "height": 420,
                "reroute_audio": True,
                "shutdown": False,
            },
            enabled=False,
        )
        await place(
            scene2,
            alert2_id,
            (base_w - alert_w) / 2,
            (base_h - alert_h) / 2,
            alert_w,
            alert_h,
            "OBS_BOUNDS_SCALE_INNER",
        )

        for sn in (scene1, scene2):
            items = await call("GetSceneItemList", {"sceneName": sn})
            summary = [
                f"{i['sourceName']} ({'ON' if i['sceneItemEnabled'] else 'OFF'})"
                for i in items.get("responseData", {}).get("sceneItems", [])
            ]
            print(f"[OK] Sources di '{sn}': {', '.join(summary)}")
    finally:
        await ws.close()


if __name__ == "__main__":
    asyncio.run(configure_obs_scenes())
