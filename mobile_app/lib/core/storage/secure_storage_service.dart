import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../network/app_constants.dart';

/// Abstraksi baca/tulis penyimpanan aman agar mudah diuji secara terisolasi.
abstract class KeyValueSecureStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
  Future<void> deleteAll();
}

/// Implementasi [KeyValueSecureStore] berbasis [FlutterSecureStorage].
class FlutterKeyValueSecureStore implements KeyValueSecureStore {
  FlutterKeyValueSecureStore([FlutterSecureStorage? storage])
    : _storage =
          storage ??
          const FlutterSecureStorage(
            aOptions: AndroidOptions(),
          );

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);

  @override
  Future<void> deleteAll() => _storage.deleteAll();
}

/// Layanan penyimpanan aman untuk kredensial OBS Studio dan token PC Agent.
class SecureStorageService {
  SecureStorageService({KeyValueSecureStore? store})
    : _store = store ?? FlutterKeyValueSecureStore();

  final KeyValueSecureStore _store;

  /// Menyimpan konfigurasi koneksi OBS Studio.
  Future<void> saveObsCredentials({
    required String host,
    required int port,
    String? password,
  }) async {
    await _store.write(AppConstants.keyObsHost, host);
    await _store.write(AppConstants.keyObsPort, port.toString());
    if (password == null || password.isEmpty) {
      await _store.delete(AppConstants.keyObsPassword);
    } else {
      await _store.write(AppConstants.keyObsPassword, password);
    }
  }

  /// Membaca konfigurasi koneksi OBS Studio yang tersimpan.
  Future<({String? host, int? port, String? password})>
  readObsCredentials() async {
    final host = await _store.read(AppConstants.keyObsHost);
    final portRaw = await _store.read(AppConstants.keyObsPort);
    final password = await _store.read(AppConstants.keyObsPassword);
    return (
      host: host,
      port: portRaw != null ? int.tryParse(portRaw) : null,
      password: password,
    );
  }

  /// Menyimpan konfigurasi dan token pairing PC Companion Agent.
  Future<void> savePcAgentCredentials({
    required String host,
    required int port,
    String? token,
  }) async {
    await _store.write(AppConstants.keyPcAgentHost, host);
    await _store.write(AppConstants.keyPcAgentPort, port.toString());
    if (token == null || token.isEmpty) {
      await _store.delete(AppConstants.keyPcAgentToken);
    } else {
      await _store.write(AppConstants.keyPcAgentToken, token);
    }
  }

  /// Membaca konfigurasi dan token pairing PC Companion Agent yang tersimpan.
  Future<({String? host, int? port, String? token})>
  readPcAgentCredentials() async {
    final host = await _store.read(AppConstants.keyPcAgentHost);
    final portRaw = await _store.read(AppConstants.keyPcAgentPort);
    final token = await _store.read(AppConstants.keyPcAgentToken);
    return (
      host: host,
      port: portRaw != null ? int.tryParse(portRaw) : null,
      token: token,
    );
  }

  /// Menghapus seluruh kredensial dan token yang tersimpan.
  Future<void> clearAll() => _store.deleteAll();
}
