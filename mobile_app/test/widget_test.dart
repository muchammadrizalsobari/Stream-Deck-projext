import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/core/network/app_constants.dart';
import 'package:mobile_app/core/network/app_error_mapper.dart';
import 'package:mobile_app/core/network/reconnect_helper.dart';
import 'package:mobile_app/core/storage/secure_storage_service.dart';
import 'package:mobile_app/core/theme/app_theme.dart';
import 'package:mobile_app/main.dart';

class _InMemorySecureStore implements KeyValueSecureStore {
  final Map<String, String> _data = {};

  @override
  Future<void> delete(String key) async => _data.remove(key);

  @override
  Future<void> deleteAll() async => _data.clear();

  @override
  Future<String?> read(String key) async => _data[key];

  @override
  Future<void> write(String key, String value) async => _data[key] = value;
}

void main() {
  testWidgets('StreamDeckApp merender fondasi tema Cobalt Blue', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const StreamDeckApp());

    expect(find.text(AppConstants.appName), findsOneWidget);
    expect(AppTheme.darkTheme.colorScheme.secondary, AppTheme.cobaltBlue);
  });

  test('AppErrorMapper memetakan timeout dan socket error', () {
    expect(
      AppErrorMapper.map(TimeoutException('timeout')),
      contains('habis waktu'),
    );
    expect(
      AppErrorMapper.map(const SocketException('Connection refused')),
      contains('ditolak'),
    );
    expect(AppErrorMapper.mapHttpStatus(401), contains('Autentikasi ditolak'));
  });

  test('ReconnectHelper menerapkan backoff eksponensial dan batas percobaan', () {
    final helper = ReconnectHelper(
      initialDelay: const Duration(seconds: 1),
      maxDelay: const Duration(seconds: 4),
      maxAttempts: 2,
    );

    expect(helper.delayForAttempt(1), const Duration(seconds: 1));
    expect(helper.delayForAttempt(2), const Duration(seconds: 2));
    expect(helper.delayForAttempt(4), const Duration(seconds: 4));

    expect(helper.schedule(() {}), isTrue);
    expect(helper.schedule(() {}), isTrue);
    expect(helper.schedule(() {}), isFalse);

    helper.dispose();
  });

  test('SecureStorageService menyimpan dan membaca kredensial', () async {
    final service = SecureStorageService(store: _InMemorySecureStore());

    await service.saveObsCredentials(
      host: '192.168.1.10',
      port: 4455,
      password: 'secret',
    );
    await service.savePcAgentCredentials(
      host: '192.168.1.10',
      port: 8765,
      token: 'pair-token',
    );

    final obs = await service.readObsCredentials();
    final pc = await service.readPcAgentCredentials();

    expect(obs.host, '192.168.1.10');
    expect(obs.port, 4455);
    expect(obs.password, 'secret');
    expect(pc.token, 'pair-token');

    await service.clearAll();
    final afterClear = await service.readObsCredentials();
    expect(afterClear.host, isNull);
  });
}
