import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/app_constants.dart';
import '../../../core/network/reconnect_helper.dart';
import '../../../core/storage/secure_storage_service.dart';
import '../models/obs_config.dart';
import '../models/obs_connection_status.dart';
import '../models/obs_state.dart';
import '../services/obs_service.dart';

final obsServiceProvider = Provider<ObsGateway>((ref) {
  final service = ObsWebSocketService();
  ref.onDispose(service.dispose);
  return service;
});

class ObsNotifier extends Notifier<ObsState> {
  final ReconnectBackoff _backoff = const ReconnectBackoff(
    initialDelay: Duration(seconds: 2),
    maxDelay: Duration(seconds: 30),
  );

  StreamSubscription<ObsRealtimeEvent>? _eventSub;
  Timer? _reconnectTimer;
  int _replaySequence = 0;
  bool _loadedFromStorage = false;

  @override
  ObsState build() {
    ref.onDispose(() {
      _reconnectTimer?.cancel();
      _eventSub?.cancel();
    });
    return const ObsState();
  }

  ObsGateway get _service => ref.read(obsServiceProvider);
  SecureStorageRepository get _storage => ref.read(secureStorageProvider);

  /// Muat IP/Port/Password OBS tersimpan dari `flutter_secure_storage`.
  Future<void> loadSavedConfig({bool autoConnect = false}) async {
    if (_loadedFromStorage) return;
    _loadedFromStorage = true;

    final host = (await _storage.read(SecureStorageKeys.obsHost)) ?? '';
    final portRaw = await _storage.read(SecureStorageKeys.obsPort);
    final password = (await _storage.read(SecureStorageKeys.obsPassword)) ?? '';
    final port = int.tryParse(portRaw ?? '') ?? AppConstants.defaultObsPort;

    final config = ObsConfig(
      host: host.trim(),
      port: port,
      password: password,
    );

    state = state.copyWith(
      config: config,
      status: config.isConfigured
          ? ServiceConnectionStatus.disconnected
          : ServiceConnectionStatus.notConfigured,
    );

    if (autoConnect && config.isConfigured) {
      await connect();
    }
  }

  /// Simpan konfigurasi OBS ke `flutter_secure_storage` (tidak di SharedPreferences).
  Future<String?> saveConfig(ObsConfig config) async {
    final error = config.validate();
    if (error != null) {
      state = state.copyWith(errorMessage: error);
      return error;
    }

    final cleanHost = config.host.trim();
    await _storage.write(SecureStorageKeys.obsHost, cleanHost);
    await _storage.write(SecureStorageKeys.obsPort, '${config.port}');
    await _storage.write(SecureStorageKeys.obsPassword, config.password);
    if (cleanHost.isNotEmpty &&
        cleanHost != '127.0.0.1' &&
        cleanHost != 'localhost') {
      await _storage.write(SecureStorageKeys.obsWifiHost, cleanHost);
    }

    state = state.copyWith(
      config: config,
      status: state.isConnected
          ? state.status
          : ServiceConnectionStatus.disconnected,
      clearErrorMessage: true,
    );
    return null;
  }

  /// Tes koneksi OBS tanpa mengganggu konfigurasi lama dan kembalikan latensi (ms).
  Future<({bool ok, int? latencyMs, String message})> testConnection(
    ObsConfig config,
  ) async {
    final validation = config.validate();
    if (validation != null) {
      return (ok: false, latencyMs: null, message: validation);
    }

    try {
      final latency = await _service.testConnection(config);
      return (
        ok: true,
        latencyMs: latency,
        message: 'Terhubung ke OBS WebSocket v5 ($latency ms).',
      );
    } catch (e) {
      return (
        ok: false,
        latencyMs: null,
        message: e.toString().replaceFirst('Exception: ', ''),
      );
    }
  }

  /// Simpan konfigurasi lalu langsung hubungkan ke OBS Studio.
  Future<bool> saveAndConnect(ObsConfig config) async {
    final err = await saveConfig(config);
    if (err != null) return false;
    return connect(overrideConfig: config);
  }

  /// Hubungkan ke OBS WebSocket v5 dan mulai mendengarkan event real-time.
  Future<bool> connect({
    ObsConfig? overrideConfig,
    bool isReconnect = false,
  }) async {
    final config = overrideConfig ?? state.config;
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

    _ensureEventSubscription();

    // Failover otomatis USB (127.0.0.1) <-> Wi-Fi LAN (IP yang dipelajari saat USB).
    final primaryHost = config.host.trim();
    final savedWifi = ((await _storage.read(SecureStorageKeys.obsWifiHost)) ??
            (await _storage.read(SecureStorageKeys.pcAgentWifiHost)) ??
            '')
        .trim();
    final candidates = <String>[primaryHost];
    if (primaryHost == '127.0.0.1') {
      if (savedWifi.isNotEmpty &&
          savedWifi != '127.0.0.1' &&
          !candidates.contains(savedWifi)) {
        candidates.add(savedWifi);
      }
    } else {
      if (savedWifi.isNotEmpty &&
          savedWifi != '127.0.0.1' &&
          !candidates.contains(savedWifi)) {
        candidates.add(savedWifi);
      }
      if (!candidates.contains('127.0.0.1')) {
        candidates.add('127.0.0.1');
      }
    }

    Object? lastError;
    for (final candidateHost in candidates) {
      final candidateConfig = config.copyWith(host: candidateHost);
      try {
        final snapshot = await _service.connect(candidateConfig);
        state = state.copyWith(
          config: candidateConfig,
          status: ServiceConnectionStatus.connected,
          scenes: snapshot.scenes,
          currentProgramScene: snapshot.currentProgramScene,
          audioInputs: snapshot.audioInputs,
          isReplayBufferActive: snapshot.isReplayBufferActive,
          replayBufferAvailable: snapshot.replayBufferAvailable,
          latencyMs: snapshot.latencyMs,
          reconnectAttempt: 0,
          clearErrorMessage: true,
        );
        return true;
      } catch (e) {
        lastError = e;
      }
    }

    final message = (lastError ?? 'Gagal terhubung ke OBS Studio.')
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
      clearLatencyMs: true,
      reconnectAttempt: 0,
      clearErrorMessage: true,
    );
  }

  Future<void> refreshSnapshot() async {
    if (!state.isConnected) return;
    try {
      final snapshot = await _service.fetchSnapshot();
      state = state.copyWith(
        scenes: snapshot.scenes,
        currentProgramScene: snapshot.currentProgramScene,
        audioInputs: snapshot.audioInputs,
        isReplayBufferActive: snapshot.isReplayBufferActive,
        replayBufferAvailable: snapshot.replayBufferAvailable,
        latencyMs: snapshot.latencyMs,
        clearErrorMessage: true,
      );
    } catch (e) {
      state = state.copyWith(
        errorMessage: e.toString().replaceFirst('Exception: ', ''),
      );
    }
  }

  Future<bool> switchScene(String sceneName) async {
    if (!state.isConnected) return false;
    state = state.copyWith(isBusyAction: true, clearErrorMessage: true);
    try {
      await _service.setCurrentProgramScene(sceneName);
      state = state.copyWith(
        currentProgramScene: sceneName,
        isBusyAction: false,
      );
      return true;
    } catch (e) {
      state = state.copyWith(
        isBusyAction: false,
        errorMessage: e.toString().replaceFirst('Exception: ', ''),
      );
      return false;
    }
  }

  Future<bool> toggleMute(String inputName) async {
    if (!state.isConnected) return false;
    state = state.copyWith(isBusyAction: true, clearErrorMessage: true);
    try {
      final newMuted = await _service.toggleInputMute(inputName);
      final updated = state.audioInputs
          .map(
            (input) => input.name == inputName
                ? input.copyWith(isMuted: newMuted)
                : input,
          )
          .toList();
      state = state.copyWith(
        audioInputs: updated,
        isBusyAction: false,
      );
      return true;
    } catch (e) {
      state = state.copyWith(
        isBusyAction: false,
        errorMessage: e.toString().replaceFirst('Exception: ', ''),
      );
      return false;
    }
  }

  Future<bool> toggleReplayBuffer() async {
    if (!state.isConnected) return false;
    state = state.copyWith(isBusyAction: true, clearErrorMessage: true);
    try {
      final active = await _service.toggleReplayBuffer();
      state = state.copyWith(
        isReplayBufferActive: active,
        replayBufferAvailable: true,
        isBusyAction: false,
      );
      return true;
    } catch (e) {
      state = state.copyWith(
        isBusyAction: false,
        errorMessage: e.toString().replaceFirst('Exception: ', ''),
      );
      return false;
    }
  }

  /// Memicu OBS `SaveReplayBuffer` untuk menyimpan klip 30 detik terakhir.
  /// Hasil simpan file akan diterima melalui event `ReplayBufferSaved`.
  Future<bool> saveReplayBuffer30s() async {
    if (!state.isConnected) {
      state = state.copyWith(
        errorMessage: 'Hubungkan OBS Studio terlebih dahulu sebelum menyimpan klip.',
      );
      return false;
    }
    if (!state.isReplayBufferActive) {
      state = state.copyWith(
        errorMessage:
            'Replay Buffer OBS sedang NONAKTIF. Tekan "Nyalakan Replay Buffer" terlebih dahulu.',
      );
      return false;
    }

    state = state.copyWith(isBusyAction: true, clearErrorMessage: true);
    try {
      await _service.saveReplayBuffer();
      state = state.copyWith(isBusyAction: false);
      return true;
    } catch (e) {
      state = state.copyWith(
        isBusyAction: false,
        errorMessage: e.toString().replaceFirst('Exception: ', ''),
      );
      return false;
    }
  }

  /// Menyimpan klip dengan durasi custom (detik/menit) melalui plugin OBS `Replay Buffer Pro`.
  Future<({bool ok, String message})> saveCustomClip(
    int durationSeconds,
  ) async {
    if (!state.isConnected) {
      return (ok: false, message: 'OBS Studio belum terhubung.');
    }
    if (!state.isReplayBufferActive) {
      const msg =
          'Replay Buffer OBS belum aktif. Nyalakan Replay Buffer terlebih dahulu di OBS atau tab OBS Cepat.';
      state = state.copyWith(errorMessage: msg);
      return (ok: false, message: msg);
    }

    state = state.copyWith(isBusyAction: true, clearErrorMessage: true);
    try {
      final msg = await _service.saveCustomClip(durationSeconds);
      state = state.copyWith(isBusyAction: false);
      return (ok: true, message: msg);
    } catch (e) {
      final err = e.toString().replaceFirst('Exception: ', '');
      state = state.copyWith(isBusyAction: false, errorMessage: err);
      return (ok: false, message: err);
    }
  }

  /// Membuat `Scene 1 - TikTok Live` (Banner Atas/Bawah + Alert Overlay) &
  /// `Scene 2 - Mainstream` langsung di OBS Studio lewat OBS WebSocket v5.
  Future<({bool ok, String message})> setupTikTokAndMainstreamScenes({
    required String overlayUrl,
    required String bannerTopPath,
    required String bannerBottomPath,
    required String scene2BgPath,
  }) async {
    if (!state.isConnected) {
      return (
        ok: false,
        message: 'OBS Studio belum terhubung. Hubungkan OBS terlebih dahulu.',
      );
    }
    state = state.copyWith(isBusyAction: true, clearErrorMessage: true);
    try {
      final msg = await _service.setupTikTokAndMainstreamScenes(
        overlayUrl: overlayUrl,
        bannerTopPath: bannerTopPath,
        bannerBottomPath: bannerBottomPath,
        scene2BgPath: scene2BgPath,
      );
      await refreshSnapshot();
      state = state.copyWith(isBusyAction: false);
      return (ok: true, message: msg);
    } catch (e) {
      final err = e.toString().replaceFirst('Exception: ', '');
      state = state.copyWith(isBusyAction: false, errorMessage: err);
      return (ok: false, message: err);
    }
  }

  void _ensureEventSubscription() {
    if (_eventSub != null) return;
    _eventSub = _service.events.listen(_handleRealtimeEvent);
  }

  void _handleRealtimeEvent(ObsRealtimeEvent event) {
    switch (event) {
      case ObsSceneChangedEvent(:final sceneName):
        state = state.copyWith(currentProgramScene: sceneName);
      case ObsSceneListUpdatedEvent():
        unawaited(refreshSnapshot());
      case ObsInputMuteChangedEvent(:final inputName, :final isMuted):
        final updated = state.audioInputs
            .map(
              (input) => input.name == inputName
                  ? input.copyWith(isMuted: isMuted)
                  : input,
            )
            .toList();
        state = state.copyWith(audioInputs: updated);
      case ObsReplayBufferStateEvent(:final isActive):
        state = state.copyWith(
          isReplayBufferActive: isActive,
          replayBufferAvailable: true,
        );
      case ObsReplayBufferSavedEvent(:final savedReplayPath):
        _replaySequence++;
        state = state.copyWith(
          lastReplaySaved: ObsReplaySavedNotice(
            savedReplayPath: savedReplayPath,
            savedAt: DateTime.now(),
            sequence: _replaySequence,
          ),
          clearErrorMessage: true,
        );
      case ObsDisconnectedEvent(:final reason):
        state = state.copyWith(
          status: ServiceConnectionStatus.disconnected,
          clearLatencyMs: true,
          errorMessage: reason ?? 'Koneksi ke OBS Studio terputus.',
        );
        if (state.autoReconnectEnabled && state.config.isConfigured) {
          _scheduleReconnect();
        }
    }
  }

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    final attempt = state.reconnectAttempt;
    final delay = attempt == 0
        ? const Duration(milliseconds: 800)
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

final obsProvider = NotifierProvider<ObsNotifier, ObsState>(
  ObsNotifier.new,
);
