import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:yt_stream_deck/core/storage/secure_storage_service.dart';
import 'package:yt_stream_deck/core/theme/app_theme.dart';
import 'package:yt_stream_deck/features/deck/models/deck_button.dart';
import 'package:yt_stream_deck/features/deck/providers/deck_provider.dart';
import 'package:yt_stream_deck/features/obs/models/obs_config.dart';
import 'package:yt_stream_deck/features/obs/models/obs_connection_status.dart';
import 'package:yt_stream_deck/features/obs/providers/obs_provider.dart';
import 'package:yt_stream_deck/features/pc_agent/models/pc_agent_config.dart';
import 'package:yt_stream_deck/features/pc_agent/models/pc_agent_state.dart';
import 'package:yt_stream_deck/features/pc_agent/presentation/pc_agent_settings_screen.dart';
import 'package:yt_stream_deck/features/pc_agent/presentation/sound_upload_helper.dart';
import 'package:yt_stream_deck/features/pc_agent/providers/pc_agent_provider.dart';
import 'package:yt_stream_deck/features/pc_agent/services/pc_agent_service.dart';

import 'deck_test.dart';
import 'obs_test.dart';

class FakePcAgentGateway implements PcAgentGateway {
  final StreamController<String> _disconnectCtrl =
      StreamController<String>.broadcast();
  final StreamController<Set<String>> _activeSoundsCtrl =
      StreamController<Set<String>>.broadcast();

  final List<String> triggeredHotkeys = <String>[];
  final List<(String, double)> playedSounds = <(String, double)>[];
  final List<Map<String, dynamic>> soundCalls = <Map<String, dynamic>>[];
  final List<DeckButtonModel> savedPresets = <DeckButtonModel>[];
  final Set<String> activeSoundIds = <String>{};
  final Set<String> failingHosts = <String>{};
  final List<String> connectAttempts = <String>[];
  int stopAllCount = 0;

  PcUsbPairingInfo usbPairingInfo = const PcUsbPairingInfo(
    pairingToken: 'AUTO_USB_TOKEN_999',
    port: 8765,
    lanIp: '192.168.1.6',
    lanIps: <String>['192.168.1.6'],
    obsPort: 4455,
  );
  PcLanDiscoveryResult? lanDiscoveryResult;

  PcAgentCapabilities capabilities = const PcAgentCapabilities(
    hotkeys: <PcHotkeyCapability>[
      PcHotkeyCapability(
        id: 'mute_discord',
        label: 'Mute Discord',
        keys: <String>['ctrl', 'shift', 'm'],
      ),
    ],
    sounds: <PcSoundCapability>[
      PcSoundCapability(
        id: 'airhorn',
        label: 'Airhorn',
        file: 'airhorn.mp3',
        volume: 0.9,
      ),
    ],
    audioDevice: 'CABLE Input (VB-Audio Virtual Cable)',
    latencyMs: 9,
    lanIp: '192.168.1.6',
    lanIps: <String>['192.168.1.6'],
  );

  @override
  Stream<String> get disconnects => _disconnectCtrl.stream;

  @override
  Stream<Set<String>> get activeSoundsUpdates => _activeSoundsCtrl.stream;

  @override
  Future<PcAgentCapabilities> connect(PcAgentConfig config) async {
    connectAttempts.add(config.host);
    if (failingHosts.contains(config.host)) {
      throw PcAgentException('Host ${config.host} tidak dapat dihubungi');
    }
    return capabilities;
  }

  @override
  Future<PcAgentCapabilities> testConnection(PcAgentConfig config) async =>
      capabilities;

  @override
  Future<PcUsbPairingInfo> pairViaUsb({int port = 8765}) async =>
      usbPairingInfo;

  @override
  Future<PcLanDiscoveryResult?> discoverOnLan({
    int discoveryPort = 8766,
  }) async =>
      lanDiscoveryResult;

  @override
  Future<PcAgentCapabilities> listCapabilities() async => capabilities;

  @override
  Future<PcAgentCommandAck> triggerHotkey(String id) async {
    triggeredHotkeys.add(id);
    return PcAgentCommandAck(
      requestId: 'r1',
      ok: true,
      type: 'hotkey',
      message: 'Hotkey $id dieksekusi.',
    );
  }

  @override
  Future<PcAgentCommandAck> playSound(
    String id, {
    double volume = 1.0,
    String mode = 'restart',
    int fadeOutMs = 200,
  }) async {
    playedSounds.add((id, volume));
    soundCalls.add(<String, dynamic>{
      'id': id,
      'volume': volume,
      'mode': mode,
      'fadeOutMs': fadeOutMs,
    });
    bool playing = true;
    if ((mode == 'play_stop' || mode == 'loop_stop') &&
        activeSoundIds.contains(id)) {
      activeSoundIds.remove(id);
      playing = false;
    } else {
      activeSoundIds.add(id);
    }
    return PcAgentCommandAck(
      requestId: 'r2',
      ok: true,
      type: 'play_sound',
      message: playing ? 'Memutar $id' : 'Menghentikan $id',
      data: <String, dynamic>{
        'id': id,
        'playing': playing,
        'activeSoundIds': activeSoundIds.toList(),
      },
    );
  }

  @override
  Future<PcAgentCommandAck> stopAllSounds({int fadeOutMs = 200}) async {
    stopAllCount++;
    activeSoundIds.clear();
    return const PcAgentCommandAck(
      requestId: 'r3',
      ok: true,
      type: 'stop_all_sounds',
      message: 'Semua suara dihentikan.',
      data: <String, dynamic>{'activeSoundIds': <String>[]},
    );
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
    return PcSoundCapability(
      id: soundId,
      label: label,
      file: '$soundId.mp3',
      volume: volume,
    );
  }

  @override
  Future<void> deleteSound({
    required PcAgentConfig config,
    required String soundId,
  }) async {}

  @override
  Future<DeckButtonModel> savePreset({
    required PcAgentConfig config,
    required DeckButtonModel preset,
  }) async {
    savedPresets.add(preset);
    return preset;
  }

  @override
  Future<void> deletePreset({
    required PcAgentConfig config,
    required String presetId,
  }) async {
    savedPresets.removeWhere((p) => p.id == presetId);
  }

  @override
  Future<void> disconnect() async {}

  @override
  void dispose() {
    _disconnectCtrl.close();
    _activeSoundsCtrl.close();
  }
}

void main() {
  group('PcAgentConfig & sanitizeSoundId Tests', () {
    test('validasi host, port, dan pairing token berjalan ketat', () {
      expect(const PcAgentConfig(host: '').validate(), isNotNull);
      expect(
        const PcAgentConfig(host: '192.168.1.5', pairingToken: '').validate(),
        isNotNull,
      );
      expect(
        const PcAgentConfig(
          host: '192.168.1.5',
          port: 8765,
          pairingToken: 'tok_123',
        ).validate(),
        isNull,
      );
      expect(sanitizeSoundId('Airhorn MLG!! (2026)'), 'airhorn_mlg_2026');
    });
  });

  group('PcAgentNotifier & Deck Integration Tests', () {
    test('saveAndConnect, uploadSound, deleteSound, dan eksekusi dari DeckController',
        () async {
      final storage = InMemorySecureStorage();
      final pcGateway = FakePcAgentGateway();
      final deckRepo = InMemoryDeckRepository();

      final container = ProviderContainer(
        overrides: [
          secureStorageProvider.overrideWithValue(storage),
          pcAgentServiceProvider.overrideWithValue(pcGateway),
          deckRepositoryProvider.overrideWithValue(deckRepo),
        ],
      );
      addTearDown(() {
        deckRepo.dispose();
        container.dispose();
      });

      const cfg = PcAgentConfig(
        host: '10.0.2.2',
        port: 8765,
        pairingToken: 'TOKEN_AMAN',
      );
      final ok = await container.read(pcAgentProvider.notifier).saveAndConnect(cfg);
      expect(ok, isTrue);
      expect(storage.data[SecureStorageKeys.pcAgentPairingToken], 'TOKEN_AMAN');
      expect(container.read(pcAgentProvider).status, ServiceConnectionStatus.connected);

      // Upload suara baru dari HP
      final up = await container.read(pcAgentProvider.notifier).uploadSound(
            soundId: 'applause',
            label: 'Tepuk Tangan',
            fileName: 'applause.mp3',
            bytes: Uint8List.fromList(<int>[1, 2, 3]),
          );
      expect(up.ok, isTrue);
      expect(
        container.read(pcAgentProvider).sounds.any((s) => s.id == 'applause'),
        isTrue,
      );

      // Eksekusi tombol Deck bertipe pc_agent (hotkey + play_sound + stop_all_sounds)
      final rHotkey = await container.read(deckControllerProvider).executeButton(
            const DeckButtonModel(
              id: 'b1',
              pageIndex: 0,
              gridPosition: 0,
              label: 'Mute Discord',
              target: DeckTarget.pcAgent,
              actionType: 'hotkey',
              payload: <String, dynamic>{'id': 'mute_discord'},
            ),
          );
      expect(rHotkey.ok, isTrue);
      expect(pcGateway.triggeredHotkeys, <String>['mute_discord']);

      final rSound = await container.read(deckControllerProvider).executeButton(
            const DeckButtonModel(
              id: 'b2',
              pageIndex: 0,
              gridPosition: 1,
              label: 'Tepuk Tangan',
              target: DeckTarget.pcAgent,
              actionType: 'play_sound',
              payload: <String, dynamic>{'id': 'applause', 'volume': 0.7},
            ),
          );
      expect(rSound.ok, isTrue);
      expect(pcGateway.playedSounds, <(String, double)>[('applause', 0.7)]);

      // Hapus suara
      final del = await container.read(pcAgentProvider.notifier).deleteSound('applause');
      expect(del.ok, isTrue);
      expect(
        container.read(pcAgentProvider).sounds.any((s) => s.id == 'applause'),
        isFalse,
      );
    });

    test('USB Auto-Pair mengambil token otomatis lalu failover ke Wi-Fi & UDP saat USB dicabut',
        () async {
      final storage = InMemorySecureStorage();
      final pcGateway = FakePcAgentGateway();

      final container = ProviderContainer(
        overrides: [
          secureStorageProvider.overrideWithValue(storage),
          pcAgentServiceProvider.overrideWithValue(pcGateway),
        ],
      );
      addTearDown(container.dispose);

      // 1. Auto-Pair lewat USB -> dapat token & IP Wi-Fi 192.168.1.6 otomatis
      final pairRes =
          await container.read(pcAgentProvider.notifier).pairViaUsbAndConnect();
      expect(pairRes.ok, isTrue);
      var pcState = container.read(pcAgentProvider);
      expect(pcState.isConnected, isTrue);
      expect(pcState.isUsingUsb, isTrue);
      expect(pcState.config.pairingToken, 'AUTO_USB_TOKEN_999');
      expect(pcState.savedWifiHost, '192.168.1.6');
      expect(await storage.read(SecureStorageKeys.pcAgentWifiHost), '192.168.1.6');
      expect(await storage.read(SecureStorageKeys.obsWifiHost), '192.168.1.6');

      // 2. Simulasikan kabel USB dicabut (127.0.0.1 gagal) -> otomatis pindah ke Wi-Fi 192.168.1.6!
      pcGateway.failingHosts.add('127.0.0.1');
      final okWifi = await container.read(pcAgentProvider.notifier).connect();
      expect(okWifi, isTrue);
      pcState = container.read(pcAgentProvider);
      expect(pcState.isConnected, isTrue);
      expect(pcState.isUsingUsb, isFalse);
      expect(pcState.effectiveHost, '192.168.1.6');

      // 3. Simulasikan IP Wi-Fi laptop berubah karena DHCP -> UDP Discovery menemukan 192.168.1.25!
      pcGateway.failingHosts.add('192.168.1.6');
      pcGateway.lanDiscoveryResult = const PcLanDiscoveryResult(
        lanIp: '192.168.1.25',
        lanIps: <String>['192.168.1.25'],
        port: 8765,
        obsPort: 4455,
      );
      final okDiscovered = await container.read(pcAgentProvider.notifier).connect();
      expect(okDiscovered, isTrue);
      expect(container.read(pcAgentProvider).effectiveHost, '192.168.1.25');
    });

    test('Play Mode (loop_stop), Active Glow state, & Multi-Action berjalan mulus',
        () async {
      final storage = InMemorySecureStorage();
      final pcGateway = FakePcAgentGateway();
      final obsGateway = FakeObsGateway();

      final container = ProviderContainer(
        overrides: [
          secureStorageProvider.overrideWithValue(storage),
          pcAgentServiceProvider.overrideWithValue(pcGateway),
          obsServiceProvider.overrideWithValue(obsGateway),
          deckRepositoryProvider.overrideWithValue(InMemoryDeckRepository()),
        ],
      );
      addTearDown(container.dispose);

      await container.read(obsProvider.notifier).saveAndConnect(
            const ObsConfig(host: '127.0.0.1', port: 4455, password: ''),
          );
      await container.read(pcAgentProvider.notifier).saveAndConnect(
            const PcAgentConfig(
              host: '127.0.0.1',
              port: 8765,
              pairingToken: 'TOK',
            ),
          );

      // 1. Multi-Action: pindah scene OBS + putar soundboard loop_stop
      const multiBtn = DeckButtonModel(
        id: 'btn_multi_intro',
        pageIndex: 0,
        gridPosition: 4,
        label: 'Mulai Live',
        target: DeckTarget.multiAction,
        actionType: 'multi_action',
        payload: <String, dynamic>{
          'steps': <Map<String, dynamic>>[
            <String, dynamic>{
              'target': 'obs',
              'actionType': 'switch_scene',
              'payload': <String, dynamic>{'sceneName': 'Gameplay'},
              'delayMs': 0,
            },
            <String, dynamic>{
              'target': 'pc_agent',
              'actionType': 'play_sound',
              'payload': <String, dynamic>{
                'id': 'airhorn',
                'volume': 0.6,
                'mode': 'loop_stop',
                'fadeOutMs': 300,
              },
              'delayMs': 0,
            },
          ],
        },
      );

      final res =
          await container.read(deckControllerProvider).executeButton(multiBtn);
      expect(res.ok, isTrue);
      expect(container.read(obsProvider).currentProgramScene, 'Gameplay');
      expect(container.read(pcAgentProvider).playingSoundIds, contains('airhorn'));
      expect(pcGateway.soundCalls.last['mode'], 'loop_stop');
      expect(pcGateway.soundCalls.last['fadeOutMs'], 300);

      // 2. Tekan lagi -> loop_stop mematikan suara & membersihkan Active Glow
      await container.read(deckControllerProvider).executeButton(multiBtn);
      expect(
        container.read(pcAgentProvider).playingSoundIds,
        isNot(contains('airhorn')),
      );
    });
  });

  group('PcAgentSettingsScreen Widget Tests', () {
    testWidgets('mengisi IP 10.0.2.2 + token, tes koneksi, dan menampilkan daftar suara',
        (WidgetTester tester) async {
      final storage = InMemorySecureStorage();
      final pcGateway = FakePcAgentGateway();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            secureStorageProvider.overrideWithValue(storage),
            pcAgentServiceProvider.overrideWithValue(pcGateway),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const PcAgentSettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Auto-Pair via Kabel USB (Otomatis)'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Mode USB / Bridge (127.0.0.1)'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Mode USB / Bridge (127.0.0.1)'), findsOneWidget);
      await tester.tap(find.text('Mode USB / Bridge (127.0.0.1)'));
      await tester.enterText(
        find.widgetWithText(TextField, 'Pairing Token (tersimpan aman)'),
        'TOKEN_TEST',
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Simpan & Hubungkan'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Simpan & Hubungkan'));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Airhorn'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Airhorn'), findsOneWidget);
      expect(find.text('Pilih & Unggah Suara dari HP'), findsOneWidget);
    });
  });
}
