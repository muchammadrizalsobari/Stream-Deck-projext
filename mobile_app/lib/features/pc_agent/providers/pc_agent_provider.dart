import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/app_constants.dart';
import '../../../core/network/reconnect_helper.dart';
import '../../../core/storage/secure_storage_service.dart';
import '../../deck/models/deck_button.dart';
import '../../obs/models/obs_connection_status.dart';
import '../models/pc_agent_config.dart';
import '../models/pc_agent_state.dart';
import '../services/pc_agent_service.dart';

final pcAgentServiceProvider = Provider<PcAgentGateway>((ref) {
  final service = WebSocketPcAgentService();
  ref.onDispose(service.dispose);
  return service;
});

class PcAgentNotifier extends Notifier<PcAgentState> {
  final ReconnectBackoff _backoff = const ReconnectBackoff(
    initialDelay: Duration(seconds: 2),
    maxDelay: Duration(seconds: 30),
  );

  StreamSubscription<String>? _disconnectSub;
  StreamSubscription<Set<String>>? _activeSoundsSub;
  Timer? _reconnectTimer;
  bool _loadedFromStorage = false;

  @override
  PcAgentState build() {
    ref.onDispose(() {
      _reconnectTimer?.cancel();
      _disconnectSub?.cancel();
      _activeSoundsSub?.cancel();
    });
    return const PcAgentState();
  }

  PcAgentGateway get _service => ref.read(pcAgentServiceProvider);
  SecureStorageRepository get _storage => ref.read(secureStorageProvider);

  Future<void> loadSavedConfig({bool autoConnect = false}) async {
    if (_loadedFromStorage) return;
    _loadedFromStorage = true;

    final host = (await _storage.read(SecureStorageKeys.pcAgentHost)) ?? '';
    final portRaw = await _storage.read(SecureStorageKeys.pcAgentPort);
    final token =
        (await _storage.read(SecureStorageKeys.pcAgentPairingToken)) ?? '';
    final wifiHost =
        (await _storage.read(SecureStorageKeys.pcAgentWifiHost)) ?? '';
    final port =
        int.tryParse(portRaw ?? '') ?? AppConstants.defaultPcCompanionPort;

    final config = PcAgentConfig(
      host: host.trim(),
      port: port,
      pairingToken: token.trim(),
    );
    final cleanWifi = wifiHost.trim();

    state = state.copyWith(
      config: config,
      savedWifiHost: cleanWifi.isNotEmpty ? cleanWifi : null,
      activeHost: config.host.isNotEmpty ? config.host : null,
      status: config.isConfigured
          ? ServiceConnectionStatus.disconnected
          : ServiceConnectionStatus.notConfigured,
    );

    if (autoConnect) {
      if (config.isConfigured) {
        await connect();
      } else {
        // Jika baru dipasang & kabel USB sudah tercolok, ambil token + IP Wi-Fi otomatis!
        await pairViaUsbAndConnect(silentIfUnavailable: true);
      }
    }
  }

  /// Pairing otomatis khusus lewat Kabel USB (127.0.0.1):
  /// Mengambil Pairing Token + IP Wi-Fi LAN PC tanpa mengetik manual,
  /// menyimpan keduanya secara terenkripsi, lalu langsung terhubung.
  Future<({bool ok, String message, PcUsbPairingInfo? info})>
      pairViaUsbAndConnect({
    int port = AppConstants.defaultPcCompanionPort,
    bool silentIfUnavailable = false,
  }) async {
    if (!silentIfUnavailable) {
      state = state.copyWith(
        isBusy: true,
        clearErrorMessage: true,
      );
    }

    try {
      final info = await _service.pairViaUsb(port: port);
      final pairedConfig = PcAgentConfig(
        host: '127.0.0.1',
        port: info.port,
        pairingToken: info.pairingToken,
      );
      await saveConfig(pairedConfig);
      if (_isUsableWifiHost(info.lanIp)) {
        await _persistWifiHost(info.lanIp);
      }

      final connected = await connect(overrideConfig: pairedConfig);
      state = state.copyWith(isBusy: false);
      if (connected) {
        final wifiNote = _isUsableWifiHost(info.lanIp)
            ? ' • Backup Wi-Fi siap: ${info.lanIp}'
            : '';
        return (
          ok: true,
          message:
              'Auto-Pair USB berhasil! Token & koneksi aktif$wifiNote.',
          info: info,
        );
      }
      return (
        ok: false,
        message: state.errorMessage ?? 'Token didapat, tetapi gagal konek WebSocket.',
        info: info,
      );
    } catch (e) {
      final msg = e.toString().replaceFirst('Exception: ', '');
      if (!silentIfUnavailable) {
        state = state.copyWith(isBusy: false, errorMessage: msg);
      }
      return (ok: false, message: msg, info: null);
    }
  }

  Future<String?> saveConfig(PcAgentConfig config) async {
    final err = config.validate();
    if (err != null) {
      state = state.copyWith(errorMessage: err);
      return err;
    }

    final cleanHost = config.host.trim();
    await _storage.write(SecureStorageKeys.pcAgentHost, cleanHost);
    await _storage.write(SecureStorageKeys.pcAgentPort, '${config.port}');
    await _storage.write(
      SecureStorageKeys.pcAgentPairingToken,
      config.pairingToken.trim(),
    );
    if (_isUsableWifiHost(cleanHost)) {
      await _persistWifiHost(cleanHost);
    }

    state = state.copyWith(
      config: config,
      savedWifiHost: _isUsableWifiHost(cleanHost)
          ? cleanHost
          : state.savedWifiHost,
      activeHost: cleanHost,
      status: state.isConnected
          ? state.status
          : ServiceConnectionStatus.disconnected,
      clearErrorMessage: true,
    );
    return null;
  }

  Future<({bool ok, String message})> testConnection(
    PcAgentConfig config,
  ) async {
    final validation = config.validate();
    if (validation != null) {
      return (ok: false, message: validation);
    }

    try {
      final caps = await _service.testConnection(config);
      if (_isUsableWifiHost(caps.lanIp)) {
        await _persistWifiHost(caps.lanIp);
      }
      return (
        ok: true,
        message:
            'Terhubung ke PC Companion (${caps.latencyMs} ms) • ${caps.hotkeys.length} hotkey, ${caps.sounds.length} suara • Audio: ${caps.audioDevice}',
      );
    } catch (e) {
      return (
        ok: false,
        message: e.toString().replaceFirst('Exception: ', ''),
      );
    }
  }

  Future<bool> saveAndConnect(PcAgentConfig config) async {
    final err = await saveConfig(config);
    if (err != null) return false;
    return connect(overrideConfig: config);
  }

  Future<bool> connect({
    PcAgentConfig? overrideConfig,
    bool isReconnect = false,
  }) async {
    var config = overrideConfig ?? state.config;
    final validation = config.validate();
    if (validation != null) {
      state = state.copyWith(
        status: ServiceConnectionStatus.notConfigured,
        errorMessage: validation,
      );
      return false;
    }

    _reconnectTimer?.cancel();
    state = state.copyWith(
      config: config,
      status: ServiceConnectionStatus.connecting,
      clearErrorMessage: !isReconnect,
    );

    _ensureDisconnectListener();

    // Siapkan daftar kandidat host untuk failover otomatis USB <-> Wi-Fi:
    final storedWifi = state.savedWifiHost ??
        ((await _storage.read(SecureStorageKeys.pcAgentWifiHost)) ?? '').trim();
    final primaryHost = config.host.trim();
    final candidates = <String>[primaryHost];
    if (primaryHost == '127.0.0.1') {
      if (_isUsableWifiHost(storedWifi) && !candidates.contains(storedWifi)) {
        candidates.add(storedWifi);
      }
    } else {
      if (_isUsableWifiHost(storedWifi) && !candidates.contains(storedWifi)) {
        candidates.add(storedWifi);
      }
      if (!candidates.contains('127.0.0.1')) {
        candidates.add('127.0.0.1');
      }
    }

    Object? lastError;

    for (final candidateHost in candidates) {
      var candidateConfig = config.copyWith(host: candidateHost);
      try {
        final caps = await _service.connect(candidateConfig);
        await _onConnectedSuccess(candidateConfig, caps);
        return true;
      } catch (e) {
        lastError = e;
        // Jika konek via USB (127.0.0.1) gagal karena token berubah di PC,
        // ambil token terbaru secara otomatis lewat jalur USB.
        if (candidateHost == '127.0.0.1' &&
            e is PcAgentException &&
            e.code == 'UNAUTHORIZED') {
          try {
            final info = await _service.pairViaUsb(port: config.port);
            candidateConfig = config.copyWith(
              host: '127.0.0.1',
              port: info.port,
              pairingToken: info.pairingToken,
            );
            await saveConfig(candidateConfig);
            if (_isUsableWifiHost(info.lanIp)) {
              await _persistWifiHost(info.lanIp);
            }
            final caps = await _service.connect(candidateConfig);
            await _onConnectedSuccess(candidateConfig, caps);
            return true;
          } catch (usbErr) {
            lastError = usbErr;
          }
        }
      }
    }

    // Jika semua kandidat gagal (misal router DHCP mengubah IP laptop di Wi-Fi),
    // lakukan pencarian UDP LAN otomatis di Wi-Fi yang sama!
    try {
      final discovered = await _service.discoverOnLan();
      if (discovered != null &&
          _isUsableWifiHost(discovered.lanIp) &&
          !candidates.contains(discovered.lanIp)) {
        final discoveredConfig = config.copyWith(
          host: discovered.lanIp,
          port: discovered.port,
        );
        final caps = await _service.connect(discoveredConfig);
        await _onConnectedSuccess(discoveredConfig, caps);
        return true;
      }
    } catch (e) {
      lastError = e;
    }

    final message = (lastError ?? 'Gagal terhubung ke PC Companion.')
        .toString()
        .replaceFirst('Exception: ', '');
    state = state.copyWith(
      status: ServiceConnectionStatus.disconnected,
      clearLatencyMs: true,
      errorMessage: message,
    );
    if (state.autoReconnectEnabled && isReconnect) {
      _scheduleReconnect();
    }
    return false;
  }

  Future<void> _onConnectedSuccess(
    PcAgentConfig activeConfig,
    PcAgentCapabilities caps,
  ) async {
    final activeHost = activeConfig.host.trim();
    String? learnedWifi = state.savedWifiHost;
    if (_isUsableWifiHost(caps.lanIp)) {
      learnedWifi = caps.lanIp.trim();
      await _persistWifiHost(learnedWifi);
    } else if (_isUsableWifiHost(activeHost)) {
      learnedWifi = activeHost;
      await _persistWifiHost(learnedWifi);
    }

    state = state.copyWith(
      config: activeConfig,
      activeHost: activeHost,
      savedWifiHost: learnedWifi,
      status: ServiceConnectionStatus.connected,
      hotkeys: caps.hotkeys,
      sounds: caps.sounds,
      presets: caps.presets,
      playingSoundIds: caps.activeSoundIds,
      audioDevice: caps.audioDevice,
      latencyMs: caps.latencyMs,
      reconnectAttempt: 0,
      clearErrorMessage: true,
    );
  }

  Future<void> _persistWifiHost(String wifiIp) async {
    final clean = wifiIp.trim();
    if (!_isUsableWifiHost(clean)) return;
    await _storage.write(SecureStorageKeys.pcAgentWifiHost, clean);
    // Simpan juga sebagai cadangan Wi-Fi untuk OBS Studio agar ikut berpindah otomatis.
    await _storage.write(SecureStorageKeys.obsWifiHost, clean);
    state = state.copyWith(savedWifiHost: clean);
  }

  static bool _isUsableWifiHost(String host) {
    final h = host.trim();
    return h.isNotEmpty && h != '127.0.0.1' && h != 'localhost';
  }

  void setAutoReconnect(bool enabled) {
    state = state.copyWith(autoReconnectEnabled: enabled);
    if (!enabled) {
      _reconnectTimer?.cancel();
      state = state.copyWith(reconnectAttempt: 0);
    }
  }

  Future<void> disconnect() async {
    _reconnectTimer?.cancel();
    await _service.disconnect();
    state = state.copyWith(
      status: state.config.isConfigured
          ? ServiceConnectionStatus.disconnected
          : ServiceConnectionStatus.notConfigured,
      playingSoundIds: const <String>{},
      clearLatencyMs: true,
      reconnectAttempt: 0,
      clearErrorMessage: true,
    );
  }

  Future<void> refreshCapabilities() async {
    if (!state.isConnected) return;
    try {
      final caps = await _service.listCapabilities();
      state = state.copyWith(
        hotkeys: caps.hotkeys,
        sounds: caps.sounds,
        presets: caps.presets,
        playingSoundIds: caps.activeSoundIds,
        audioDevice: caps.audioDevice,
        latencyMs: caps.latencyMs,
        clearErrorMessage: true,
      );
    } catch (e) {
      state = state.copyWith(
        errorMessage: e.toString().replaceFirst('Exception: ', ''),
      );
    }
  }

  Future<({bool ok, String message})> triggerHotkey(String id) async {
    if (!state.isConnected) {
      return (
        ok: false,
        message: 'PC Companion belum terhubung. Hubungkan dulu di Pengaturan.',
      );
    }
    try {
      final ack = await _service.triggerHotkey(id);
      return (ok: ack.ok, message: ack.message);
    } catch (e) {
      return (ok: false, message: e.toString());
    }
  }

  Future<({bool ok, String message})> playSound(
    String id, {
    double volume = 1.0,
    String mode = 'restart',
    int fadeOutMs = 200,
  }) async {
    if (!state.isConnected) {
      return (
        ok: false,
        message: 'PC Companion belum terhubung. Hubungkan dulu di Pengaturan.',
      );
    }
    try {
      final ack = await _service.playSound(
        id,
        volume: volume,
        mode: mode,
        fadeOutMs: fadeOutMs,
      );
      _syncActiveSoundsFromAck(ack, fallbackId: id);
      return (ok: ack.ok, message: ack.message);
    } catch (e) {
      return (ok: false, message: e.toString());
    }
  }

  Future<({bool ok, String message})> stopAllSounds({
    int fadeOutMs = 200,
  }) async {
    if (!state.isConnected) {
      return (ok: false, message: 'PC Companion belum terhubung.');
    }
    try {
      final ack = await _service.stopAllSounds(fadeOutMs: fadeOutMs);
      state = state.copyWith(playingSoundIds: const <String>{});
      return (ok: ack.ok, message: ack.message);
    } catch (e) {
      return (ok: false, message: e.toString());
    }
  }

  void _syncActiveSoundsFromAck(
    PcAgentCommandAck ack, {
    String? fallbackId,
  }) {
    final raw = ack.data['activeSoundIds'];
    if (raw is List) {
      final ids = raw
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toSet();
      state = state.copyWith(playingSoundIds: ids);
      return;
    }
    if (fallbackId != null && fallbackId.isNotEmpty) {
      final playing = ack.data['playing'];
      final updated = Set<String>.from(state.playingSoundIds);
      if (playing == false) {
        updated.remove(fallbackId);
      } else {
        updated.add(fallbackId);
      }
      state = state.copyWith(playingSoundIds: updated);
    }
  }

  /// Sinkronkan tombol Custom Deck sebagai preset tersimpan di PC (untuk menu "From PC").
  Future<void> syncPresetToPc(DeckButtonModel button) async {
    if (!state.isConnected || !state.config.isConfigured) return;
    try {
      final saved = await _service.savePreset(
        config: state.config,
        preset: button,
      );
      final updated = <DeckButtonModel>[
        saved,
        ...state.presets.where((p) => p.id != saved.id),
      ];
      state = state.copyWith(presets: updated);
    } catch (_) {
      // Aman diabaikan agar penyimpanan tombol lokal di HP tidak pernah terganggu.
    }
  }

  /// Mengunggah file audio (.mp3/.wav/.ogg) langsung dari HP ke `pc_companion/sounds/` di PC.
  Future<({bool ok, PcSoundCapability? sound, String message})> uploadSound({
    required String soundId,
    required String label,
    required String fileName,
    required Uint8List bytes,
    double volume = 1.0,
  }) async {
    if (!state.config.isConfigured) {
      return (
        ok: false,
        sound: null,
        message: 'Atur koneksi PC Companion terlebih dahulu sebelum mengunggah suara.',
      );
    }

    state = state.copyWith(isBusy: true, clearErrorMessage: true);
    try {
      final saved = await _service.uploadSound(
        config: state.config,
        soundId: soundId,
        label: label,
        fileName: fileName,
        bytes: bytes,
        volume: volume,
      );

      final updatedList = <PcSoundCapability>[
        ...state.sounds.where((s) => s.id != saved.id),
        saved,
      ];
      state = state.copyWith(
        sounds: updatedList,
        isBusy: false,
        clearErrorMessage: true,
      );

      return (
        ok: true,
        sound: saved,
        message: 'Suara "${saved.label}" berhasil diunggah ke PC!',
      );
    } catch (e) {
      final msg = e.toString().replaceFirst('Exception: ', '');
      state = state.copyWith(isBusy: false, errorMessage: msg);
      return (ok: false, sound: null, message: msg);
    }
  }

  Future<({bool ok, String message})> deleteSound(String soundId) async {
    if (!state.config.isConfigured) {
      return (ok: false, message: 'PC Companion belum dikonfigurasi.');
    }
    state = state.copyWith(isBusy: true, clearErrorMessage: true);
    try {
      await _service.deleteSound(config: state.config, soundId: soundId);
      state = state.copyWith(
        sounds: state.sounds.where((s) => s.id != soundId).toList(),
        isBusy: false,
      );
      return (ok: true, message: 'Suara "$soundId" berhasil dihapus dari PC.');
    } catch (e) {
      final msg = e.toString().replaceFirst('Exception: ', '');
      state = state.copyWith(isBusy: false, errorMessage: msg);
      return (ok: false, message: msg);
    }
  }

  void _ensureDisconnectListener() {
    _activeSoundsSub ??= _service.activeSoundsUpdates.listen((ids) {
      if (state.isConnected) {
        state = state.copyWith(playingSoundIds: ids);
      }
    });
    if (_disconnectSub != null) return;
    _disconnectSub = _service.disconnects.listen((reason) {
      state = state.copyWith(
        status: ServiceConnectionStatus.disconnected,
        playingSoundIds: const <String>{},
        clearLatencyMs: true,
        errorMessage: reason,
      );
      if (state.autoReconnectEnabled && state.config.isConfigured) {
        _scheduleReconnect();
      }
    });
  }

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    final attempt = state.reconnectAttempt;
    // Percobaan pertama sangat cepat (700ms) agar transisi USB -> Wi-Fi terasa mulus.
    final delay = attempt == 0
        ? const Duration(milliseconds: 700)
        : _backoff.delayForAttempt(attempt - 1);
    state = state.copyWith(
      status: ServiceConnectionStatus.connecting,
      reconnectAttempt: attempt + 1,
    );
    _reconnectTimer = Timer(delay, () {
      if (!state.autoReconnectEnabled) return;
      unawaited(connect(isReconnect: true));
    });
  }
}

final pcAgentProvider = NotifierProvider<PcAgentNotifier, PcAgentState>(
  PcAgentNotifier.new,
);
