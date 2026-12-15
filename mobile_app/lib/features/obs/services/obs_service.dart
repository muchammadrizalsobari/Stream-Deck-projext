import 'dart:async';

import 'package:obs_websocket/event.dart';
import 'package:obs_websocket/obs_websocket.dart';

import '../models/obs_config.dart';
import '../models/obs_state.dart';

/// Exception terstruktur untuk aksi OBS agar UI menampilkan pesan ramah.
class ObsActionException implements Exception {
  final String message;
  final int? obsCode;

  const ObsActionException(this.message, {this.obsCode});

  @override
  String toString() => message;
}

/// Snapshot kondisi OBS terkini (daftar scene, audio mixer, status Replay Buffer).
class ObsSnapshot {
  final List<ObsSceneInfo> scenes;
  final String? currentProgramScene;
  final List<ObsAudioInputInfo> audioInputs;
  final bool isReplayBufferActive;
  final bool replayBufferAvailable;
  final int latencyMs;

  const ObsSnapshot({
    required this.scenes,
    required this.currentProgramScene,
    required this.audioInputs,
    required this.isReplayBufferActive,
    required this.replayBufferAvailable,
    required this.latencyMs,
  });
}

/// Event real-time yang dipancarkan oleh OBS WebSocket v5.
sealed class ObsRealtimeEvent {
  const ObsRealtimeEvent();
}

class ObsSceneChangedEvent extends ObsRealtimeEvent {
  final String sceneName;
  const ObsSceneChangedEvent(this.sceneName);
}

class ObsSceneListUpdatedEvent extends ObsRealtimeEvent {
  const ObsSceneListUpdatedEvent();
}

class ObsInputMuteChangedEvent extends ObsRealtimeEvent {
  final String inputName;
  final bool isMuted;
  const ObsInputMuteChangedEvent(this.inputName, this.isMuted);
}

class ObsReplayBufferStateEvent extends ObsRealtimeEvent {
  final bool isActive;
  const ObsReplayBufferStateEvent(this.isActive);
}

class ObsReplayBufferSavedEvent extends ObsRealtimeEvent {
  final String savedReplayPath;
  const ObsReplayBufferSavedEvent(this.savedReplayPath);
}

class ObsDisconnectedEvent extends ObsRealtimeEvent {
  final String? reason;
  const ObsDisconnectedEvent([this.reason]);
}

/// Kontrak layanan OBS agar mudah di-mock saat unit & widget testing.
abstract class ObsGateway {
  Stream<ObsRealtimeEvent> get events;

  Future<ObsSnapshot> connect(ObsConfig config);
  Future<int> testConnection(ObsConfig config);
  Future<ObsSnapshot> fetchSnapshot();
  Future<void> setCurrentProgramScene(String sceneName);
  Future<bool> toggleInputMute(String inputName);
  Future<bool> toggleReplayBuffer();
  Future<void> saveReplayBuffer();
  Future<String> saveCustomClip(int durationSeconds);
  Future<String> setupTikTokAndMainstreamScenes({
    required String overlayUrl,
    required String bannerTopPath,
    required String bannerBottomPath,
    required String scene2BgPath,
  });
  Future<void> disconnect();
  void dispose();
}

/// Implementasi nyata OBS WebSocket v5 menggunakan package `obs_websocket`.
class ObsWebSocketService implements ObsGateway {
  final StreamController<ObsRealtimeEvent> _eventsController =
      StreamController<ObsRealtimeEvent>.broadcast();

  ObsWebSocket? _client;
  bool _manualDisconnect = false;

  @override
  Stream<ObsRealtimeEvent> get events => _eventsController.stream;

  @override
  Future<ObsSnapshot> connect(ObsConfig config) async {
    final validationError = config.validate();
    if (validationError != null) {
      throw ObsActionException(validationError);
    }

    await disconnect();
    _manualDisconnect = false;

    final stopwatch = Stopwatch()..start();
    try {
      final obs = await ObsWebSocket.connect(
        config.wsUrl,
        password: config.password.isEmpty ? null : config.password,
        timeout: const Duration(seconds: 8),
        onDone: _handleSocketDone,
      );

      _client = obs;
      await obs.subscribe(EventSubscription.all);
      _registerHandlers(obs);

      final snapshot = await _readSnapshot(obs, latencyMs: stopwatch.elapsedMilliseconds);
      stopwatch.stop();
      return snapshot;
    } catch (e) {
      stopwatch.stop();
      _client = null;
      throw ObsActionException(_friendlyObsError(e));
    }
  }

  @override
  Future<int> testConnection(ObsConfig config) async {
    final validationError = config.validate();
    if (validationError != null) {
      throw ObsActionException(validationError);
    }

    final stopwatch = Stopwatch()..start();
    ObsWebSocket? temp;
    try {
      temp = await ObsWebSocket.connect(
        config.wsUrl,
        password: config.password.isEmpty ? null : config.password,
        timeout: const Duration(seconds: 6),
      );
      await temp.scenes.getSceneList();
      stopwatch.stop();
      return stopwatch.elapsedMilliseconds;
    } catch (e) {
      stopwatch.stop();
      throw ObsActionException(_friendlyObsError(e));
    } finally {
      try {
        await temp?.close();
      } catch (_) {}
    }
  }

  @override
  Future<ObsSnapshot> fetchSnapshot() async {
    final obs = _requireClient();
    final stopwatch = Stopwatch()..start();
    final snapshot = await _readSnapshot(obs, latencyMs: 0);
    stopwatch.stop();
    return ObsSnapshot(
      scenes: snapshot.scenes,
      currentProgramScene: snapshot.currentProgramScene,
      audioInputs: snapshot.audioInputs,
      isReplayBufferActive: snapshot.isReplayBufferActive,
      replayBufferAvailable: snapshot.replayBufferAvailable,
      latencyMs: stopwatch.elapsedMilliseconds,
    );
  }

  Future<ObsSnapshot> _readSnapshot(
    ObsWebSocket obs, {
    required int latencyMs,
  }) async {
    final sceneResponse = await obs.scenes.getSceneList();
    // OBS mengembalikan urutan scene terbalik dari tampilan panel Scenes;
    // balikkan agar urutan di HP persis sama dengan di OBS Studio.
    final scenes = sceneResponse.scenes.reversed
        .map(
          (s) => ObsSceneInfo(
            name: s.sceneName,
            index: s.sceneIndex,
          ),
        )
        .toList();

    final audioInputs = await _readAudioInputs(obs);

    bool replayActive = false;
    bool replayAvailable = true;
    try {
      final response = await obs.sendRequest(Request('GetReplayBufferStatus'));
      if (response != null &&
          response.requestStatus.code == 100 &&
          response.responseData != null) {
        replayActive = response.responseData!['outputActive'] as bool? ?? false;
      } else {
        replayAvailable = false;
      }
    } catch (_) {
      replayAvailable = false;
    }

    return ObsSnapshot(
      scenes: scenes,
      currentProgramScene: sceneResponse.currentProgramSceneName,
      audioInputs: audioInputs,
      isReplayBufferActive: replayActive,
      replayBufferAvailable: replayAvailable,
      latencyMs: latencyMs,
    );
  }

  Future<List<ObsAudioInputInfo>> _readAudioInputs(ObsWebSocket obs) async {
    final result = <ObsAudioInputInfo>[];
    try {
      final rawInputs = await obs.inputs.getInputList(null);
      for (final input in rawInputs) {
        try {
          final response = await obs.sendRequest(
            Request(
              'GetInputMute',
              requestData: {'inputName': input.inputName},
            ),
          );
          if (response != null &&
              response.requestStatus.code == 100 &&
              response.responseData != null) {
            final muted = response.responseData!['inputMuted'] as bool? ?? false;
            result.add(
              ObsAudioInputInfo(
                name: input.inputName,
                kind: input.inputKind,
                isMuted: muted,
              ),
            );
          }
        } catch (_) {
          // Input non-audio (misal Image/Color/Window Capture tanpa audio) dilewati.
        }
      }
    } catch (_) {
      // Abaikan jika daftar input gagal dibaca sementara.
    }
    return result;
  }

  void _registerHandlers(ObsWebSocket obs) {
    obs.addHandler<CurrentProgramSceneChanged>((
      CurrentProgramSceneChanged event,
    ) {
      if (!_eventsController.isClosed) {
        _eventsController.add(ObsSceneChangedEvent(event.sceneName));
      }
    });

    obs.addHandler<SceneListChanged>((SceneListChanged _) {
      if (!_eventsController.isClosed) {
        _eventsController.add(const ObsSceneListUpdatedEvent());
      }
    });

    obs.addHandler<InputMuteStateChanged>((InputMuteStateChanged event) {
      if (!_eventsController.isClosed) {
        _eventsController.add(
          ObsInputMuteChangedEvent(event.inputName, event.inputMuted),
        );
      }
    });

    obs.addHandler<ReplayBufferStateChanged>((ReplayBufferStateChanged event) {
      if (!_eventsController.isClosed) {
        _eventsController.add(ObsReplayBufferStateEvent(event.outputActive));
      }
    });

    obs.addHandler<ReplayBufferSaved>((ReplayBufferSaved event) {
      if (!_eventsController.isClosed) {
        _eventsController.add(ObsReplayBufferSavedEvent(event.savedReplayPath));
      }
    });

    obs.addHandler<ExitStarted>((ExitStarted _) {
      if (!_eventsController.isClosed) {
        _eventsController.add(
          const ObsDisconnectedEvent('OBS Studio di PC ditutup.'),
        );
      }
    });
  }

  void _handleSocketDone() {
    _client = null;
    if (!_manualDisconnect && !_eventsController.isClosed) {
      _eventsController.add(
        const ObsDisconnectedEvent('Koneksi WebSocket OBS terputus.'),
      );
    }
  }

  @override
  Future<void> setCurrentProgramScene(String sceneName) async {
    final obs = _requireClient();
    final response = await obs.sendRequest(
      Request(
        'SetCurrentProgramScene',
        requestData: {'sceneName': sceneName},
      ),
    );
    _assertSuccess(response, fallback: 'Gagal berpindah ke scene "$sceneName".');
  }

  @override
  Future<bool> toggleInputMute(String inputName) async {
    final obs = _requireClient();
    final response = await obs.sendRequest(
      Request(
        'ToggleInputMute',
        requestData: {'inputName': inputName},
      ),
    );
    _assertSuccess(response, fallback: 'Gagal mengubah mute "$inputName".');
    return response?.responseData?['inputMuted'] as bool? ?? false;
  }

  @override
  Future<bool> toggleReplayBuffer() async {
    final obs = _requireClient();
    final response = await obs.sendRequest(Request('ToggleReplayBuffer'));
    _assertSuccess(
      response,
      fallback:
          'Replay Buffer belum diaktifkan di OBS (buka Settings → Output → Replay Buffer → Enable Replay Buffer).',
    );
    return response?.responseData?['outputActive'] as bool? ?? false;
  }

  @override
  Future<void> saveReplayBuffer() async {
    final obs = _requireClient();
    final response = await obs.sendRequest(Request('SaveReplayBuffer'));
    final code = response?.requestStatus.code;
    if (code != 100) {
      if (code == 500 || code == 501 || code == 502) {
        throw ObsActionException(
          'Replay Buffer belum aktif di OBS. Nyalakan Replay Buffer terlebih dahulu sebelum menyimpan klip.',
          obsCode: code,
        );
      }
      _assertSuccess(
        response,
        fallback: 'Gagal menyimpan klip Replay Buffer.',
      );
    }
  }

  static String formatClipDuration(int totalSeconds) {
    final clamped = totalSeconds.clamp(1, 21600);
    final hours = clamped ~/ 3600;
    final mins = (clamped % 3600) ~/ 60;
    final secs = clamped % 60;
    if (hours > 0) {
      return mins > 0 ? '$hours jam $mins mnt' : '$hours jam';
    }
    if (mins > 0) {
      return secs > 0 ? '$mins mnt $secs dtk' : '$mins menit';
    }
    return '$secs detik';
  }

  /// Memanggil plugin OBS `Replay Buffer Pro` via `CallVendorRequest` (`SaveClip`)
  /// untuk menyimpan klip dengan durasi custom (1 detik – 6 jam) tanpa re-encode.
  @override
  Future<String> saveCustomClip(int durationSeconds) async {
    final obs = _requireClient();
    final clamped = durationSeconds.clamp(1, 21600);
    final label = formatClipDuration(clamped);

    final response = await obs.sendRequest(
      Request(
        'CallVendorRequest',
        requestData: <String, dynamic>{
          'vendorName': 'replay-buffer-pro',
          'requestType': 'SaveClip',
          'requestData': <String, dynamic>{
            'duration': clamped,
          },
        },
      ),
    );

    final code = response?.requestStatus.code;
    if (code != 100) {
      final comment = response?.requestStatus.comment ?? '';
      if (comment.toLowerCase().contains('vendor') || code == 600) {
        throw ObsActionException(
          'Plugin "Replay Buffer Pro" belum termuat di OBS. Tutup lalu buka ulang OBS Studio agar plugin aktif.',
          obsCode: code,
        );
      }
      _assertSuccess(
        response,
        fallback: 'Gagal menyimpan klip $label lewat Replay Buffer Pro.',
      );
    }

    final rawVendorData = response?.responseData?['responseData'];
    if (rawVendorData is Map) {
      final accepted = rawVendorData['accepted'];
      if (accepted == false) {
        final err = rawVendorData['error']?.toString().trim();
        throw ObsActionException(
          err != null && err.isNotEmpty
              ? 'Replay Buffer Pro: $err'
              : 'Replay Buffer belum aktif di OBS. Nyalakan Replay Buffer terlebih dahulu.',
        );
      }
    }

    return 'Menyimpan klip $label via Replay Buffer Pro...';
  }

  /// Membuat `Scene 1 - TikTok Live` (Banner Atas + Area Video Tengah + Banner Bawah +
  /// Browser Source Alert Follow/Subscribe) dan `Scene 2 - Mainstream` (bersih tanpa overlay live)
  /// secara otomatis melalui OBS WebSocket v5.
  @override
  Future<String> setupTikTokAndMainstreamScenes({
    required String overlayUrl,
    required String bannerTopPath,
    required String bannerBottomPath,
    required String scene2BgPath,
  }) async {
    final obs = _requireClient();

    // 1. Baca ukuran kanvas OBS aktif agar posisi banner & alert pas di 9:16 maupun 16:9
    double baseW = 1080;
    double baseH = 1920;
    try {
      final vid = await obs.sendRequest(Request('GetVideoSettings'));
      final d = vid?.responseData;
      if (d != null) {
        final w = (d['baseWidth'] as num?)?.toDouble();
        final h = (d['baseHeight'] as num?)?.toDouble();
        if (w != null && w > 0) baseW = w;
        if (h != null && h > 0) baseH = h;
      }
    } catch (_) {}

    const scene1 = 'Scene 1 - TikTok Live';
    const scene2 = 'Scene 2 - Mainstream';

    // 2. Pastikan kedua scene tersedia (aman bila sudah pernah dibuat)
    for (final s in [scene1, scene2]) {
      try {
        await obs.sendRequest(
          Request('CreateScene', requestData: {'sceneName': s}),
        );
      } catch (_) {}
    }

    Future<int?> ensureInputInScene({
      required String sceneName,
      required String inputName,
      required String inputKind,
      required Map<String, dynamic> settings,
    }) async {
      final createRes = await obs.sendRequest(
        Request(
          'CreateInput',
          requestData: <String, dynamic>{
            'sceneName': sceneName,
            'inputName': inputName,
            'inputKind': inputKind,
            'inputSettings': settings,
            'sceneItemEnabled': true,
          },
        ),
      );
      if (createRes != null && createRes.requestStatus.code == 100) {
        return (createRes.responseData?['sceneItemId'] as num?)?.toInt();
      }
      // Jika input sudah ada sebelumnya, perbarui pengaturannya lalu ambil sceneItemId
      try {
        await obs.sendRequest(
          Request(
            'SetInputSettings',
            requestData: <String, dynamic>{
              'inputName': inputName,
              'inputSettings': settings,
              'overlay': true,
            },
          ),
        );
      } catch (_) {}
      try {
        final idRes = await obs.sendRequest(
          Request(
            'GetSceneItemId',
            requestData: <String, dynamic>{
              'sceneName': sceneName,
              'sourceName': inputName,
            },
          ),
        );
        if (idRes != null && idRes.requestStatus.code == 100) {
          return (idRes.responseData?['sceneItemId'] as num?)?.toInt();
        }
        final addRes = await obs.sendRequest(
          Request(
            'CreateSceneItem',
            requestData: <String, dynamic>{
              'sceneName': sceneName,
              'sourceName': inputName,
              'sceneItemEnabled': true,
            },
          ),
        );
        return (addRes?.responseData?['sceneItemId'] as num?)?.toInt();
      } catch (_) {
        return null;
      }
    }

    Future<void> positionItem({
      required String sceneName,
      required int? itemId,
      required double x,
      required double y,
      required double boundsW,
      required double boundsH,
      String boundsType = 'OBS_BOUNDS_SCALE_OUTER',
    }) async {
      if (itemId == null) return;
      try {
        await obs.sendRequest(
          Request(
            'SetSceneItemTransform',
            requestData: <String, dynamic>{
              'sceneName': sceneName,
              'sceneItemId': itemId,
              'sceneItemTransform': <String, dynamic>{
                'positionX': x,
                'positionY': y,
                'boundsType': boundsType,
                'boundsWidth': boundsW,
                'boundsHeight': boundsH,
                'boundsAlignment': 0,
              },
            },
          ),
        );
      } catch (_) {}
    }

    final isVertical = baseH >= baseW;
    final bannerH = isVertical ? (baseH * 0.235) : (baseH * 0.16);

    // 3. Isi Scene 1 (TikTok Live): Banner Atas + Banner Bawah + Browser Source Alert
    final topId = await ensureInputInScene(
      sceneName: scene1,
      inputName: 'TikTok Banner Atas',
      inputKind: 'image_source',
      settings: <String, dynamic>{'file': bannerTopPath},
    );
    await positionItem(
      sceneName: scene1,
      itemId: topId,
      x: 0,
      y: 0,
      boundsW: baseW,
      boundsH: bannerH,
    );

    final bottomId = await ensureInputInScene(
      sceneName: scene1,
      inputName: 'TikTok Banner Bawah',
      inputKind: 'image_source',
      settings: <String, dynamic>{'file': bannerBottomPath},
    );
    await positionItem(
      sceneName: scene1,
      itemId: bottomId,
      x: 0,
      y: baseH - bannerH,
      boundsW: baseW,
      boundsH: bannerH,
    );

    final alertW = isVertical ? (baseW * 0.85) : 640.0;
    final alertH = isVertical ? 440.0 : 420.0;
    final alertId = await ensureInputInScene(
      sceneName: scene1,
      inputName: 'Alert Follow TikTok',
      inputKind: 'browser_source',
      settings: <String, dynamic>{
        'url': overlayUrl,
        'width': 640,
        'height': 420,
        'reroute_audio': true,
        'shutdown': false,
      },
    );
    await positionItem(
      sceneName: scene1,
      itemId: alertId,
      x: (baseW - alertW) / 2,
      y: (baseH - alertH) / 2,
      boundsW: alertW,
      boundsH: alertH,
      boundsType: 'OBS_BOUNDS_SCALE_INNER',
    );

    // 4. Isi Scene 2 (Mainstream — bersih tanpa overlay live TikTok)
    final bg2Id = await ensureInputInScene(
      sceneName: scene2,
      inputName: 'Background Mainstream',
      inputKind: 'image_source',
      settings: <String, dynamic>{'file': scene2BgPath},
    );
    await positionItem(
      sceneName: scene2,
      itemId: bg2Id,
      x: 0,
      y: 0,
      boundsW: baseW,
      boundsH: baseH,
    );

    return 'Scene 1 (TikTok Live + Banner + Alert) & Scene 2 (Mainstream) berhasil dibuat di OBS!';
  }

  @override
  Future<void> disconnect() async {
    _manualDisconnect = true;
    final current = _client;
    _client = null;
    if (current != null) {
      try {
        await current.close();
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    disconnect();
    _eventsController.close();
  }

  ObsWebSocket _requireClient() {
    final obs = _client;
    if (obs == null) {
      throw const ObsActionException('OBS Studio belum terhubung.');
    }
    return obs;
  }

  void _assertSuccess(RequestResponse? response, {required String fallback}) {
    if (response == null) {
      throw ObsActionException(fallback);
    }
    if (response.requestStatus.code != 100) {
      final comment = response.requestStatus.comment;
      throw ObsActionException(
        comment != null && comment.isNotEmpty ? '$fallback ($comment)' : fallback,
        obsCode: response.requestStatus.code,
      );
    }
  }

  String _friendlyObsError(Object error) {
    final raw = error.toString();
    final lower = raw.toLowerCase();
    if (lower.contains('auth') || lower.contains('password') || lower.contains('4009')) {
      return 'Password OBS WebSocket salah. Periksa ulang di OBS → Tools → WebSocket Server Settings.';
    }
    if (lower.contains('refused') || lower.contains('failed host lookup') || lower.contains('socket')) {
      return 'Tidak dapat terhubung ke OBS. Pastikan OBS berjalan, WebSocket Server aktif (port 4455), Wi-Fi sama, dan Firewall PC mengizinkan port 4455.';
    }
    if (lower.contains('timeout')) {
      return 'Koneksi ke OBS timeout. Periksa alamat IP PC dan Windows Firewall port 4455.';
    }
    return raw.replaceFirst('Exception: ', '');
  }
}
