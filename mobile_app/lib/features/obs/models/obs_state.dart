import 'obs_config.dart';
import 'obs_connection_status.dart';

class ObsSceneInfo {
  final String name;
  final int index;

  const ObsSceneInfo({
    required this.name,
    required this.index,
  });
}

class ObsAudioInputInfo {
  final String name;
  final String kind;
  final bool isMuted;

  const ObsAudioInputInfo({
    required this.name,
    required this.kind,
    required this.isMuted,
  });

  ObsAudioInputInfo copyWith({
    String? name,
    String? kind,
    bool? isMuted,
  }) {
    return ObsAudioInputInfo(
      name: name ?? this.name,
      kind: kind ?? this.kind,
      isMuted: isMuted ?? this.isMuted,
    );
  }
}

/// Event khusus ketika OBS selesai menyimpan file Replay Buffer 30 detik.
class ObsReplaySavedNotice {
  final String savedReplayPath;
  final DateTime savedAt;
  final int sequence;

  const ObsReplaySavedNotice({
    required this.savedReplayPath,
    required this.savedAt,
    required this.sequence,
  });

  /// Ambil nama file saja dari path penuh Windows/Linux untuk ditampilkan rapi di toast.
  String get fileName {
    final normalized = savedReplayPath.replaceAll('\\', '/');
    final parts = normalized.split('/');
    return parts.isNotEmpty && parts.last.isNotEmpty
        ? parts.last
        : savedReplayPath;
  }
}

class ObsState {
  final ServiceConnectionStatus status;
  final ObsConfig config;
  final List<ObsSceneInfo> scenes;
  final String? currentProgramScene;
  final List<ObsAudioInputInfo> audioInputs;
  final bool isReplayBufferActive;
  final bool replayBufferAvailable;
  final bool isBusyAction;
  final bool autoReconnectEnabled;
  final int reconnectAttempt;
  final int? latencyMs;
  final String? errorMessage;
  final ObsReplaySavedNotice? lastReplaySaved;

  const ObsState({
    this.status = ServiceConnectionStatus.notConfigured,
    this.config = const ObsConfig(),
    this.scenes = const <ObsSceneInfo>[],
    this.currentProgramScene,
    this.audioInputs = const <ObsAudioInputInfo>[],
    this.isReplayBufferActive = false,
    this.replayBufferAvailable = true,
    this.isBusyAction = false,
    this.autoReconnectEnabled = true,
    this.reconnectAttempt = 0,
    this.latencyMs,
    this.errorMessage,
    this.lastReplaySaved,
  });

  bool get isConnected => status == ServiceConnectionStatus.connected;

  ObsState copyWith({
    ServiceConnectionStatus? status,
    ObsConfig? config,
    List<ObsSceneInfo>? scenes,
    String? currentProgramScene,
    bool clearCurrentProgramScene = false,
    List<ObsAudioInputInfo>? audioInputs,
    bool? isReplayBufferActive,
    bool? replayBufferAvailable,
    bool? isBusyAction,
    bool? autoReconnectEnabled,
    int? reconnectAttempt,
    int? latencyMs,
    bool clearLatencyMs = false,
    String? errorMessage,
    bool clearErrorMessage = false,
    ObsReplaySavedNotice? lastReplaySaved,
  }) {
    return ObsState(
      status: status ?? this.status,
      config: config ?? this.config,
      scenes: scenes ?? this.scenes,
      currentProgramScene: clearCurrentProgramScene
          ? null
          : (currentProgramScene ?? this.currentProgramScene),
      audioInputs: audioInputs ?? this.audioInputs,
      isReplayBufferActive: isReplayBufferActive ?? this.isReplayBufferActive,
      replayBufferAvailable:
          replayBufferAvailable ?? this.replayBufferAvailable,
      isBusyAction: isBusyAction ?? this.isBusyAction,
      autoReconnectEnabled: autoReconnectEnabled ?? this.autoReconnectEnabled,
      reconnectAttempt: reconnectAttempt ?? this.reconnectAttempt,
      latencyMs: clearLatencyMs ? null : (latencyMs ?? this.latencyMs),
      errorMessage:
          clearErrorMessage ? null : (errorMessage ?? this.errorMessage),
      lastReplaySaved: lastReplaySaved ?? this.lastReplaySaved,
    );
  }
}
