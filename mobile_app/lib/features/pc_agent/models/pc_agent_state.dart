import '../../deck/models/deck_button.dart';
import '../../obs/models/obs_connection_status.dart';
import 'pc_agent_config.dart';

class PcHotkeyCapability {
  final String id;
  final String label;
  final List<String> keys;

  const PcHotkeyCapability({
    required this.id,
    required this.label,
    required this.keys,
  });

  factory PcHotkeyCapability.fromJson(Map<String, dynamic> json) {
    final rawKeys = json['keys'];
    final keys = rawKeys is List
        ? rawKeys.map((e) => e.toString()).toList()
        : const <String>[];
    return PcHotkeyCapability(
      id: json['id']?.toString() ?? '',
      label: json['label']?.toString() ?? json['id']?.toString() ?? 'Hotkey',
      keys: keys,
    );
  }

  String get keysFormatted => keys.map((k) => k.toUpperCase()).join(' + ');
}

class PcSoundCapability {
  final String id;
  final String label;
  final String file;
  final double volume;

  const PcSoundCapability({
    required this.id,
    required this.label,
    required this.file,
    this.volume = 1.0,
  });

  factory PcSoundCapability.fromJson(Map<String, dynamic> json) {
    return PcSoundCapability(
      id: json['id']?.toString() ?? '',
      label: json['label']?.toString() ?? json['id']?.toString() ?? 'Sound',
      file: json['file']?.toString() ?? '',
      volume: ((json['volume'] as num?)?.toDouble() ?? 1.0).clamp(0.0, 1.0),
    );
  }
}

class PcUsbPairingInfo {
  final String pairingToken;
  final int port;
  final String lanIp;
  final List<String> lanIps;
  final int obsPort;
  final int discoveryPort;

  const PcUsbPairingInfo({
    required this.pairingToken,
    required this.port,
    this.lanIp = '',
    this.lanIps = const <String>[],
    this.obsPort = 4455,
    this.discoveryPort = 8766,
  });

  factory PcUsbPairingInfo.fromJson(Map<String, dynamic> json) {
    final rawIps = json['lanIps'];
    final ips = rawIps is List
        ? rawIps
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList()
        : const <String>[];
    final primary = (json['lanIp']?.toString() ?? '').trim();
    return PcUsbPairingInfo(
      pairingToken: (json['pairingToken']?.toString() ?? '').trim(),
      port: (json['port'] as num?)?.toInt() ?? 8765,
      lanIp: primary.isNotEmpty ? primary : (ips.isNotEmpty ? ips.first : ''),
      lanIps: ips,
      obsPort: (json['obsPort'] as num?)?.toInt() ?? 4455,
      discoveryPort: (json['discoveryPort'] as num?)?.toInt() ?? 8766,
    );
  }
}

class PcLanDiscoveryResult {
  final String lanIp;
  final List<String> lanIps;
  final int port;
  final int obsPort;

  const PcLanDiscoveryResult({
    required this.lanIp,
    this.lanIps = const <String>[],
    this.port = 8765,
    this.obsPort = 4455,
  });

  factory PcLanDiscoveryResult.fromJson(Map<String, dynamic> json) {
    final rawIps = json['lanIps'];
    final ips = rawIps is List
        ? rawIps
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList()
        : const <String>[];
    final primary = (json['lanIp']?.toString() ?? '').trim();
    return PcLanDiscoveryResult(
      lanIp: primary.isNotEmpty ? primary : (ips.isNotEmpty ? ips.first : ''),
      lanIps: ips,
      port: (json['port'] as num?)?.toInt() ?? 8765,
      obsPort: (json['obsPort'] as num?)?.toInt() ?? 4455,
    );
  }
}

class PcAgentCapabilities {
  final List<PcHotkeyCapability> hotkeys;
  final List<PcSoundCapability> sounds;
  final List<DeckButtonModel> presets;
  final Set<String> activeSoundIds;
  final String audioDevice;
  final int latencyMs;
  final String lanIp;
  final List<String> lanIps;

  const PcAgentCapabilities({
    required this.hotkeys,
    required this.sounds,
    this.presets = const <DeckButtonModel>[],
    this.activeSoundIds = const <String>{},
    required this.audioDevice,
    this.latencyMs = 0,
    this.lanIp = '',
    this.lanIps = const <String>[],
  });

  factory PcAgentCapabilities.fromDataJson(
    Map<String, dynamic> data, {
    int latencyMs = 0,
  }) {
    final rawHotkeys = data['hotkeys'] as List? ?? const <dynamic>[];
    final rawSounds = data['sounds'] as List? ?? const <dynamic>[];
    final rawPresets = data['presets'] as List? ?? const <dynamic>[];
    final rawActive = data['activeSoundIds'] as List? ?? const <dynamic>[];
    final rawNetwork = data['network'];
    String lanIp = '';
    List<String> lanIps = const <String>[];
    if (rawNetwork is Map) {
      lanIp = (rawNetwork['lanIp']?.toString() ?? '').trim();
      final rawIps = rawNetwork['lanIps'];
      if (rawIps is List) {
        lanIps = rawIps
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList();
      }
      if (lanIp.isEmpty && lanIps.isNotEmpty) {
        lanIp = lanIps.first;
      }
    }
    return PcAgentCapabilities(
      hotkeys: rawHotkeys
          .whereType<Map>()
          .map(
            (e) => PcHotkeyCapability.fromJson(
              e.map((k, v) => MapEntry(k.toString(), v)),
            ),
          )
          .toList(),
      sounds: rawSounds
          .whereType<Map>()
          .map(
            (e) => PcSoundCapability.fromJson(
              e.map((k, v) => MapEntry(k.toString(), v)),
            ),
          )
          .toList(),
      presets: rawPresets
          .whereType<Map>()
          .map(
            (e) => DeckButtonModel.fromJson(
              e.map((k, v) => MapEntry(k.toString(), v)),
            ),
          )
          .toList(),
      activeSoundIds: rawActive
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toSet(),
      audioDevice: data['audioDevice']?.toString() ?? '(Default)',
      latencyMs: latencyMs,
      lanIp: lanIp,
      lanIps: lanIps,
    );
  }
}

class PcAgentState {
  final ServiceConnectionStatus status;
  final PcAgentConfig config;
  final String? savedWifiHost;
  final String? activeHost;
  final List<PcHotkeyCapability> hotkeys;
  final List<PcSoundCapability> sounds;
  final List<DeckButtonModel> presets;
  final Set<String> playingSoundIds;
  final String audioDevice;
  final int? latencyMs;
  final bool autoReconnectEnabled;
  final int reconnectAttempt;
  final bool isBusy;
  final String? errorMessage;

  const PcAgentState({
    this.status = ServiceConnectionStatus.notConfigured,
    this.config = const PcAgentConfig(),
    this.savedWifiHost,
    this.activeHost,
    this.hotkeys = const <PcHotkeyCapability>[],
    this.sounds = const <PcSoundCapability>[],
    this.presets = const <DeckButtonModel>[],
    this.playingSoundIds = const <String>{},
    this.audioDevice = '',
    this.latencyMs,
    this.autoReconnectEnabled = true,
    this.reconnectAttempt = 0,
    this.isBusy = false,
    this.errorMessage,
  });

  bool get isConnected => status == ServiceConnectionStatus.connected;

  String get effectiveHost => (activeHost ?? config.host).trim();

  bool get isUsingUsb => effectiveHost == '127.0.0.1';

  String get transportLabel =>
      isUsingUsb ? 'Kabel USB (127.0.0.1)' : 'Wi-Fi ($effectiveHost)';

  PcAgentState copyWith({
    ServiceConnectionStatus? status,
    PcAgentConfig? config,
    String? savedWifiHost,
    String? activeHost,
    List<PcHotkeyCapability>? hotkeys,
    List<PcSoundCapability>? sounds,
    List<DeckButtonModel>? presets,
    Set<String>? playingSoundIds,
    String? audioDevice,
    int? latencyMs,
    bool clearLatencyMs = false,
    bool? autoReconnectEnabled,
    int? reconnectAttempt,
    bool? isBusy,
    String? errorMessage,
    bool clearErrorMessage = false,
  }) {
    return PcAgentState(
      status: status ?? this.status,
      config: config ?? this.config,
      savedWifiHost: savedWifiHost ?? this.savedWifiHost,
      activeHost: activeHost ?? this.activeHost,
      hotkeys: hotkeys ?? this.hotkeys,
      sounds: sounds ?? this.sounds,
      presets: presets ?? this.presets,
      playingSoundIds: playingSoundIds ?? this.playingSoundIds,
      audioDevice: audioDevice ?? this.audioDevice,
      latencyMs: clearLatencyMs ? null : (latencyMs ?? this.latencyMs),
      autoReconnectEnabled: autoReconnectEnabled ?? this.autoReconnectEnabled,
      reconnectAttempt: reconnectAttempt ?? this.reconnectAttempt,
      isBusy: isBusy ?? this.isBusy,
      errorMessage:
          clearErrorMessage ? null : (errorMessage ?? this.errorMessage),
    );
  }
}
