import '../../../core/network/app_constants.dart';

/// Konfigurasi koneksi PC Companion Agent (disimpan aman di flutter_secure_storage).
class PcAgentConfig {
  final String host;
  final int port;
  final String pairingToken;

  const PcAgentConfig({
    this.host = '',
    this.port = AppConstants.defaultPcCompanionPort,
    this.pairingToken = '',
  });

  bool get isConfigured =>
      host.trim().isNotEmpty &&
      port >= 1 &&
      port <= 65535 &&
      pairingToken.trim().isNotEmpty;

  String get wsUrl => 'ws://${host.trim()}:$port/ws';

  String get httpBaseUrl => 'http://${host.trim()}:$port';

  String? validate() {
    final cleanHost = host.trim();
    if (cleanHost.isEmpty) {
      return 'Alamat IP PC Companion wajib diisi (contoh: 192.168.1.10 atau 10.0.2.2 untuk Emulator).';
    }
    if (cleanHost.contains('://') || cleanHost.contains(' ')) {
      return 'Masukkan IP/hostname saja tanpa ws:// atau spasi.';
    }
    if (port < 1 || port > 65535) {
      return 'Port harus berada di antara 1 sampai 65535 (default: 8765).';
    }
    if (pairingToken.trim().isEmpty) {
      return 'Pairing Token wajib diisi (salin dari terminal PC Companion saat dijalankan).';
    }
    return null;
  }

  PcAgentConfig copyWith({
    String? host,
    int? port,
    String? pairingToken,
  }) {
    return PcAgentConfig(
      host: host ?? this.host,
      port: port ?? this.port,
      pairingToken: pairingToken ?? this.pairingToken,
    );
  }
}
