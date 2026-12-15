/// Status koneksi generik untuk indikator bar atas (YouTube, OBS, PC Companion).
enum ServiceConnectionStatus {
  connected,
  connecting,
  disconnected,
  notConfigured,
}

extension ServiceConnectionStatusLabel on ServiceConnectionStatus {
  String get label {
    switch (this) {
      case ServiceConnectionStatus.connected:
        return 'Terhubung';
      case ServiceConnectionStatus.connecting:
        return 'Menghubungkan';
      case ServiceConnectionStatus.disconnected:
        return 'Terputus';
      case ServiceConnectionStatus.notConfigured:
        return 'Belum diatur';
    }
  }
}
