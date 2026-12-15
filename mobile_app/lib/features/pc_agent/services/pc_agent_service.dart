import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../../core/network/app_constants.dart';
import '../../deck/models/deck_button.dart';
import '../models/pc_agent_config.dart';
import '../models/pc_agent_state.dart';

class PcAgentException implements Exception {
  final String message;
  final String? code;

  const PcAgentException(this.message, {this.code});

  @override
  String toString() => message;
}

class PcAgentCommandAck {
  final String requestId;
  final bool ok;
  final String type;
  final String message;
  final String? code;
  final Map<String, dynamic> data;

  const PcAgentCommandAck({
    required this.requestId,
    required this.ok,
    required this.type,
    required this.message,
    this.code,
    this.data = const <String, dynamic>{},
  });

  factory PcAgentCommandAck.fromJson(Map<String, dynamic> json) {
    final rawData = json['data'];
    return PcAgentCommandAck(
      requestId: json['requestId']?.toString() ?? '',
      ok: json['status']?.toString() == 'ok',
      type: json['type']?.toString() ?? '',
      message: json['message']?.toString() ?? '',
      code: json['code']?.toString(),
      data: rawData is Map
          ? rawData.map((k, v) => MapEntry(k.toString(), v))
          : const <String, dynamic>{},
    );
  }
}

/// Kontrak layanan PC Companion Agent (mudah di-mock pada unit & widget test).
abstract class PcAgentGateway {
  Stream<String> get disconnects;
  Stream<Set<String>> get activeSoundsUpdates;

  Future<PcAgentCapabilities> connect(PcAgentConfig config);
  Future<PcAgentCapabilities> testConnection(PcAgentConfig config);
  Future<PcUsbPairingInfo> pairViaUsb({
    int port = AppConstants.defaultPcCompanionPort,
  });
  Future<PcLanDiscoveryResult?> discoverOnLan({int discoveryPort = 8766});
  Future<PcAgentCapabilities> listCapabilities();
  Future<PcAgentCommandAck> triggerHotkey(String id);
  Future<PcAgentCommandAck> playSound(
    String id, {
    double volume = 1.0,
    String mode = 'restart',
    int fadeOutMs = 200,
  });
  Future<PcAgentCommandAck> stopAllSounds({int fadeOutMs = 200});
  Future<PcSoundCapability> uploadSound({
    required PcAgentConfig config,
    required String soundId,
    required String label,
    required String fileName,
    required Uint8List bytes,
    double volume = 1.0,
  });
  Future<void> deleteSound({
    required PcAgentConfig config,
    required String soundId,
  });
  Future<DeckButtonModel> savePreset({
    required PcAgentConfig config,
    required DeckButtonModel preset,
  });
  Future<void> deletePreset({
    required PcAgentConfig config,
    required String presetId,
  });
  Future<void> disconnect();
  void dispose();
}

/// Implementasi nyata klien WebSocket + HTTP Upload ke Python `pc_companion/main.py`.
class WebSocketPcAgentService implements PcAgentGateway {
  final StreamController<String> _disconnectController =
      StreamController<String>.broadcast();
  final StreamController<Set<String>> _activeSoundsController =
      StreamController<Set<String>>.broadcast();
  final Map<String, Completer<PcAgentCommandAck>> _pending =
      <String, Completer<PcAgentCommandAck>>{};

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _sub;
  Timer? _heartbeatTimer;
  PcAgentConfig? _activeConfig;
  bool _manualDisconnect = false;
  int _reqCounter = 0;

  @override
  Stream<String> get disconnects => _disconnectController.stream;

  @override
  Stream<Set<String>> get activeSoundsUpdates =>
      _activeSoundsController.stream;

  @override
  Future<PcAgentCapabilities> connect(PcAgentConfig config) async {
    final validation = config.validate();
    if (validation != null) {
      throw PcAgentException(validation, code: 'INVALID_CONFIG');
    }

    await disconnect();
    _manualDisconnect = false;
    _activeConfig = config;

    final stopwatch = Stopwatch()..start();
    final isLoopback = config.host.trim() == '127.0.0.1';
    final connectTimeout =
        isLoopback ? const Duration(seconds: 3) : const Duration(seconds: 5);
    try {
      final channel = WebSocketChannel.connect(Uri.parse(config.wsUrl));
      await channel.ready.timeout(connectTimeout);

      _channel = channel;
      _sub = channel.stream.listen(
        _onMessage,
        onError: (Object error) =>
            _handleConnectionLost('Error WebSocket PC Companion: $error'),
        onDone: () => _handleConnectionLost('Koneksi ke PC Companion terputus.'),
      );

      final caps = await listCapabilities();
      stopwatch.stop();
      _startHeartbeat();

      return PcAgentCapabilities(
        hotkeys: caps.hotkeys,
        sounds: caps.sounds,
        presets: caps.presets,
        activeSoundIds: caps.activeSoundIds,
        audioDevice: caps.audioDevice,
        latencyMs: stopwatch.elapsedMilliseconds,
        lanIp: caps.lanIp,
        lanIps: caps.lanIps,
      );
    } catch (e) {
      stopwatch.stop();
      await disconnect();
      if (e is PcAgentException) rethrow;
      throw PcAgentException(_friendlyError(e));
    }
  }

  @override
  Future<PcAgentCapabilities> testConnection(PcAgentConfig config) async {
    final validation = config.validate();
    if (validation != null) {
      throw PcAgentException(validation, code: 'INVALID_CONFIG');
    }

    final stopwatch = Stopwatch()..start();
    WebSocketChannel? temp;
    try {
      temp = WebSocketChannel.connect(Uri.parse(config.wsUrl));
      await temp.ready.timeout(const Duration(seconds: 6));

      final completer = Completer<PcAgentCommandAck>();
      final sub = temp.stream.listen(
        (dynamic raw) {
          if (completer.isCompleted) return;
          try {
            final decoded = jsonDecode(raw.toString()) as Map<String, dynamic>;
            completer.complete(PcAgentCommandAck.fromJson(decoded));
          } catch (e) {
            completer.completeError(e);
          }
        },
        onError: (Object e) {
          if (!completer.isCompleted) completer.completeError(e);
        },
        onDone: () {
          if (!completer.isCompleted) {
            completer.completeError(
              const PcAgentException(
                'Koneksi ditutup oleh PC Companion (periksa Pairing Token).',
                code: 'UNAUTHORIZED',
              ),
            );
          }
        },
      );

      temp.sink.add(
        jsonEncode(<String, dynamic>{
          'requestId': 'test_${DateTime.now().millisecondsSinceEpoch}',
          'token': config.pairingToken.trim(),
          'type': 'list_capabilities',
        }),
      );

      final ack = await completer.future.timeout(const Duration(seconds: 6));
      await sub.cancel();
      stopwatch.stop();

      if (!ack.ok) {
        throw PcAgentException(
          ack.message.isNotEmpty ? ack.message : 'Autentikasi gagal.',
          code: ack.code,
        );
      }

      return PcAgentCapabilities.fromDataJson(
        ack.data,
        latencyMs: stopwatch.elapsedMilliseconds,
      );
    } catch (e) {
      stopwatch.stop();
      throw PcAgentException(_friendlyError(e));
    } finally {
      try {
        await temp?.sink.close();
      } catch (_) {}
    }
  }

  @override
  Future<PcUsbPairingInfo> pairViaUsb({
    int port = AppConstants.defaultPcCompanionPort,
  }) async {
    final uri = Uri.parse('http://127.0.0.1:$port/api/usb-pair');
    try {
      final response = await http.get(uri).timeout(const Duration(seconds: 4));
      final body = response.body.isNotEmpty ? jsonDecode(response.body) : null;
      if (response.statusCode != 200) {
        final detail = body is Map ? body['detail']?.toString() : null;
        throw PcAgentException(
          detail ?? 'Auto-pairing USB gagal (HTTP ${response.statusCode}).',
          code: response.statusCode == 403 ? 'USB_ONLY' : 'PAIR_FAILED',
        );
      }
      final data = (body is Map && body['data'] is Map)
          ? (body['data'] as Map).map((k, v) => MapEntry(k.toString(), v))
          : <String, dynamic>{};
      final info = PcUsbPairingInfo.fromJson(data);
      if (info.pairingToken.isEmpty) {
        throw const PcAgentException(
          'PC Companion tidak mengembalikan Pairing Token.',
          code: 'PAIR_FAILED',
        );
      }
      return info;
    } catch (e) {
      if (e is PcAgentException) rethrow;
      throw const PcAgentException(
        'Kabel USB belum tersambung ke PC Companion. Pastikan kabel tercolok & start_companion.bat aktif.',
        code: 'USB_NOT_FOUND',
      );
    }
  }

  @override
  Future<PcLanDiscoveryResult?> discoverOnLan({int discoveryPort = 8766}) async {
    RawDatagramSocket? socket;
    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket.broadcastEnabled = true;

      final completer = Completer<PcLanDiscoveryResult?>();
      late final StreamSubscription<RawSocketEvent> sub;
      sub = socket.listen((event) {
        if (event != RawSocketEvent.read || completer.isCompleted) return;
        final datagram = socket?.receive();
        if (datagram == null) return;
        try {
          final decoded = jsonDecode(utf8.decode(datagram.data));
          if (decoded is Map &&
              decoded['service']?.toString() == 'yt-stream-deck-pc-companion') {
            final map = decoded.map((k, v) => MapEntry(k.toString(), v));
            var result = PcLanDiscoveryResult.fromJson(map);
            if (result.lanIp.isEmpty) {
              result = PcLanDiscoveryResult(
                lanIp: datagram.address.address,
                lanIps: <String>[datagram.address.address],
                port: result.port,
                obsPort: result.obsPort,
              );
            }
            completer.complete(result);
            sub.cancel();
          }
        } catch (_) {}
      });

      final probe = utf8.encode('YT_STREAM_DECK_DISCOVER');
      socket.send(probe, InternetAddress('255.255.255.255'), discoveryPort);
      // Kirim ulang sekali setelah 400ms untuk menghindari packet drop UDP di Wi-Fi.
      Future<void>.delayed(const Duration(milliseconds: 400), () {
        try {
          if (!completer.isCompleted) {
            socket?.send(
              probe,
              InternetAddress('255.255.255.255'),
              discoveryPort,
            );
          }
        } catch (_) {}
      });

      final found = await completer.future.timeout(
        const Duration(milliseconds: 2200),
        onTimeout: () => null,
      );
      await sub.cancel();
      return found;
    } catch (_) {
      return null;
    } finally {
      try {
        socket?.close();
      } catch (_) {}
    }
  }

  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 3), (_) async {
      if (_channel == null || _activeConfig == null) return;
      try {
        final ack = await _sendCommand(type: 'ping');
        _emitActiveSoundsFromAck(ack);
      } catch (_) {
        _handleConnectionLost('Heartbeat PC Companion timeout.');
      }
    });
  }

  void _emitActiveSoundsFromAck(PcAgentCommandAck ack) {
    final raw = ack.data['activeSoundIds'];
    if (raw is List && !_activeSoundsController.isClosed) {
      final ids = raw
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toSet();
      _activeSoundsController.add(ids);
    }
  }

  void _onMessage(dynamic raw) {
    try {
      final decoded = jsonDecode(raw.toString());
      if (decoded is! Map<String, dynamic>) return;
      final ack = PcAgentCommandAck.fromJson(decoded);
      final completer = _pending.remove(ack.requestId);
      if (completer != null && !completer.isCompleted) {
        completer.complete(ack);
      }
    } catch (_) {
      // Abaikan frame non-JSON
    }
  }

  void _handleConnectionLost(String reason) {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _sub = null;
    _channel = null;

    for (final c in _pending.values) {
      if (!c.isCompleted) {
        c.completeError(PcAgentException(reason, code: 'DISCONNECTED'));
      }
    }
    _pending.clear();

    if (!_manualDisconnect && !_disconnectController.isClosed) {
      _disconnectController.add(reason);
    }
  }

  Future<PcAgentCommandAck> _sendCommand({
    required String type,
    String? id,
    double? volume,
    String? mode,
    int? fadeOutMs,
  }) async {
    final channel = _channel;
    final config = _activeConfig;
    if (channel == null || config == null) {
      throw const PcAgentException(
        'PC Companion belum terhubung.',
        code: 'NOT_CONNECTED',
      );
    }

    _reqCounter++;
    final reqId = 'req_${DateTime.now().millisecondsSinceEpoch}_$_reqCounter';
    final completer = Completer<PcAgentCommandAck>();
    _pending[reqId] = completer;

    final payload = <String, dynamic>{
      'requestId': reqId,
      'token': config.pairingToken.trim(),
      'type': type,
      'id': ?id,
      'volume': ?volume,
      'mode': ?mode,
      'fadeOutMs': ?fadeOutMs,
    };

    channel.sink.add(jsonEncode(payload));
    try {
      final ack = await completer.future.timeout(const Duration(seconds: 6));
      if (!ack.ok) {
        throw PcAgentException(
          ack.message.isNotEmpty ? ack.message : 'Perintah ditolak PC Companion.',
          code: ack.code,
        );
      }
      _emitActiveSoundsFromAck(ack);
      return ack;
    } finally {
      _pending.remove(reqId);
    }
  }

  @override
  Future<PcAgentCapabilities> listCapabilities() async {
    final stopwatch = Stopwatch()..start();
    final ack = await _sendCommand(type: 'list_capabilities');
    stopwatch.stop();
    return PcAgentCapabilities.fromDataJson(
      ack.data,
      latencyMs: stopwatch.elapsedMilliseconds,
    );
  }

  @override
  Future<PcAgentCommandAck> triggerHotkey(String id) {
    return _sendCommand(type: 'hotkey', id: id);
  }

  @override
  Future<PcAgentCommandAck> playSound(
    String id, {
    double volume = 1.0,
    String mode = 'restart',
    int fadeOutMs = 200,
  }) {
    return _sendCommand(
      type: 'play_sound',
      id: id,
      volume: volume,
      mode: mode,
      fadeOutMs: fadeOutMs,
    );
  }

  @override
  Future<PcAgentCommandAck> stopAllSounds({int fadeOutMs = 200}) {
    return _sendCommand(type: 'stop_all_sounds', fadeOutMs: fadeOutMs);
  }

  @override
  Future<PcSoundCapability> uploadSound({
    required PcAgentConfig config,
    required String soundId,
    required String label,
    required String fileName,
    required Uint8List bytes,
    double volume = 1.0,
  }) async {
    final uri = Uri.parse('${config.httpBaseUrl}/api/sounds/upload');
    final request = http.MultipartRequest('POST', uri)
      ..headers['X-Pairing-Token'] = config.pairingToken.trim()
      ..fields['sound_id'] = soundId.trim()
      ..fields['label'] = label.trim()
      ..fields['volume'] = volume.toStringAsFixed(2)
      ..files.add(
        http.MultipartFile.fromBytes(
          'file',
          bytes,
          filename: fileName,
        ),
      );

    final streamed = await request.send().timeout(const Duration(seconds: 25));
    final response = await http.Response.fromStream(streamed);
    final body = response.body.isNotEmpty ? jsonDecode(response.body) : null;

    if (response.statusCode != 200) {
      final detail = body is Map ? body['detail']?.toString() : null;
      throw PcAgentException(
        detail ?? 'Gagal mengunggah suara (HTTP ${response.statusCode}).',
        code: response.statusCode == 401 ? 'UNAUTHORIZED' : 'UPLOAD_FAILED',
      );
    }

    final data = (body is Map && body['data'] is Map)
        ? (body['data'] as Map).map((k, v) => MapEntry(k.toString(), v))
        : <String, dynamic>{};
    return PcSoundCapability.fromJson(data);
  }

  @override
  Future<void> deleteSound({
    required PcAgentConfig config,
    required String soundId,
  }) async {
    final uri = Uri.parse('${config.httpBaseUrl}/api/sounds/$soundId');
    final response = await http
        .delete(
          uri,
          headers: <String, String>{
            'X-Pairing-Token': config.pairingToken.trim(),
          },
        )
        .timeout(const Duration(seconds: 10));

    if (response.statusCode != 200) {
      String? detail;
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map) detail = decoded['detail']?.toString();
      } catch (_) {}
      throw PcAgentException(
        detail ?? 'Gagal menghapus suara (HTTP ${response.statusCode}).',
      );
    }
  }

  @override
  Future<DeckButtonModel> savePreset({
    required PcAgentConfig config,
    required DeckButtonModel preset,
  }) async {
    final uri = Uri.parse('${config.httpBaseUrl}/api/presets');
    final response = await http
        .post(
          uri,
          headers: <String, String>{
            'Content-Type': 'application/json',
            'X-Pairing-Token': config.pairingToken.trim(),
          },
          body: jsonEncode(preset.toJson()),
        )
        .timeout(const Duration(seconds: 8));

    final body = response.body.isNotEmpty ? jsonDecode(response.body) : null;
    if (response.statusCode != 200) {
      final detail = body is Map ? body['detail']?.toString() : null;
      throw PcAgentException(
        detail ?? 'Gagal menyimpan preset tombol ke PC (HTTP ${response.statusCode}).',
      );
    }
    final data = (body is Map && body['data'] is Map)
        ? (body['data'] as Map).map((k, v) => MapEntry(k.toString(), v))
        : preset.toJson();
    return DeckButtonModel.fromJson(data);
  }

  @override
  Future<void> deletePreset({
    required PcAgentConfig config,
    required String presetId,
  }) async {
    final uri = Uri.parse('${config.httpBaseUrl}/api/presets/$presetId');
    final response = await http
        .delete(
          uri,
          headers: <String, String>{
            'X-Pairing-Token': config.pairingToken.trim(),
          },
        )
        .timeout(const Duration(seconds: 8));
    if (response.statusCode != 200) {
      throw PcAgentException(
        'Gagal menghapus preset dari PC (HTTP ${response.statusCode}).',
      );
    }
  }

  @override
  Future<void> disconnect() async {
    _manualDisconnect = true;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    await _sub?.cancel();
    _sub = null;
    final current = _channel;
    _channel = null;
    if (current != null) {
      try {
        await current.sink.close();
      } catch (_) {}
    }
    _pending.clear();
  }

  @override
  void dispose() {
    disconnect();
    _disconnectController.close();
    _activeSoundsController.close();
  }

  String _friendlyError(Object error) {
    if (error is PcAgentException) return error.message;
    final raw = error.toString();
    final lower = raw.toLowerCase();
    if (lower.contains('unauthorized') || lower.contains('4001')) {
      return 'Pairing Token salah. Salin ulang Pairing Token dari terminal PC Companion.';
    }
    if (lower.contains('refused') ||
        lower.contains('socket') ||
        lower.contains('failed host lookup')) {
      return 'Tidak dapat menghubungi PC Companion. Pastikan start_companion.bat berjalan, HP & PC 1 Wi-Fi, dan Windows Firewall mengizinkan port 8765.';
    }
    if (lower.contains('timeout')) {
      return 'Koneksi ke PC Companion timeout. Periksa alamat IP PC dan port 8765.';
    }
    return raw.replaceFirst('Exception: ', '');
  }
}
