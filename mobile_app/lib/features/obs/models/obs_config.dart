import '../../../core/network/app_constants.dart';

/// Konfigurasi koneksi OBS WebSocket v5 (disimpan aman di flutter_secure_storage).
class ObsConfig {
  final String host;
  final int port;
  final String password;

  const ObsConfig({
    this.host = '',
    this.port = AppConstants.defaultObsPort,
    this.password = '',
  });

  bool get isConfigured => host.trim().isNotEmpty && port >= 1 && port <= 65535;

  String get wsUrl => 'ws://${host.trim()}:$port';

  /// Validasi input alamat IP/host dan port sebelum menghubungkan.
  String? validate() {
    final cleanHost = host.trim();
    if (cleanHost.isEmpty) {
      return 'Alamat IP PC OBS wajib diisi (contoh: 192.168.1.10 atau 10.0.2.2 untuk Emulator).';
    }
    if (cleanHost.contains('://') || cleanHost.contains(' ')) {
      return 'Masukkan IP/hostname saja tanpa ws:// atau spasi.';
    }
    if (port < 1 || port > 65535) {
      return 'Port harus berada di antara 1 sampai 65535 (default OBS: 4455).';
    }
    return null;
  }

  ObsConfig copyWith({
    String? host,
    int? port,
    String? password,
  }) {
    return ObsConfig(
      host: host ?? this.host,
      port: port ?? this.port,
      password: password ?? this.password,
    );
  }
}
