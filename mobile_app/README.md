# Stream Deck Mobile (`mobile_app`)

Aplikasi Flutter pendamping Stream Deck untuk mengontrol **OBS Studio** (WebSocket v5), **PC Companion Agent** (hotkey & soundboard), serta **Custom Stream Deck Grid** berbasis SQLite.

## Struktur Pembagian Modul

- **Bagian A (`core/theme`, `core/network`, `core/storage`, `core/widgets`, `features/settings`):**
  Fondasi proyek, tema Cobalt Blue, helper jaringan & storage terenkripsi, app shell (`Deck` & `Status`), status pill, dan layar pengaturan.
- **Bagian B (`core/storage/app_database*`, `features/deck`):**
  Custom Stream Deck Grid, editor tombol & Multi-Action, Drift SQLite, dan backup/restore JSON.
- **Bagian C (`features/obs`, `features/pc_agent`, `../pc_companion`):**
  Integrasi OBS Studio WebSocket v5, klien PC Agent & upload soundboard, serta server pendamping Python.

## Menjalankan Proyek

```bash
cd mobile_app
flutter pub get
flutter analyze
flutter test
flutter run
```
