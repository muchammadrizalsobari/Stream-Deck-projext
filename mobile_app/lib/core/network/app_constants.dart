/// Konstanta konfigurasi jaringan, port default, timeout, dan key storage.
class AppConstants {
  AppConstants._();

  // Informasi aplikasi
  static const String appName = 'Stream Deck Mobile';
  static const String appVersion = '1.0.0';

  // Konfigurasi default OBS WebSocket v5
  static const String defaultObsHost = '127.0.0.1';
  static const int defaultObsPort = 4455;
  static const int obsWebSocketRpcVersion = 1;

  // Konfigurasi default PC Companion Agent
  static const String defaultPcAgentHost = '127.0.0.1';
  static const int defaultPcAgentPort = 8765;

  // Timeout & batas percobaan ulang koneksi
  static const Duration connectionTimeout = Duration(seconds: 5);
  static const Duration requestTimeout = Duration(seconds: 8);
  static const Duration initialReconnectDelay = Duration(seconds: 2);
  static const Duration maxReconnectDelay = Duration(seconds: 30);
  static const int maxReconnectAttempts = 5;

  // Key untuk penyimpanan aman (FlutterSecureStorage)
  static const String keyObsHost = 'obs_host';
  static const String keyObsPort = 'obs_port';
  static const String keyObsPassword = 'obs_password';
  static const String keyPcAgentHost = 'pc_agent_host';
  static const String keyPcAgentPort = 'pc_agent_port';
  static const String keyPcAgentToken = 'pc_agent_token';
}
