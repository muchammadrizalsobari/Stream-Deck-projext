import 'dart:async';
import 'dart:io';

/// Memetakan error jaringan atau sistem menjadi pesan yang mudah dipahami pengguna.
class AppErrorMapper {
  AppErrorMapper._();

  /// Mengubah [error] menjadi pesan singkat berbahasa Indonesia.
  static String map(Object error) {
    if (error is TimeoutException) {
      return 'Koneksi habis waktu. Pastikan host dan port dapat dijangkau.';
    }
    if (error is SocketException) {
      return _mapSocketException(error);
    }
    if (error is HandshakeException) {
      return 'Gagal melakukan handshake keamanan dengan server.';
    }
    if (error is HttpException) {
      return 'Permintaan HTTP gagal: ${error.message}';
    }
    if (error is FormatException) {
      return 'Format respons dari server tidak valid.';
    }

    final raw = error.toString();
    if (raw.contains('Connection refused')) {
      return 'Koneksi ditolak oleh server tujuan.';
    }
    if (raw.contains('401') || raw.toLowerCase().contains('unauthorized')) {
      return 'Autentikasi gagal. Periksa password atau token pairing.';
    }
    if (raw.contains('404')) {
      return 'Endpoint tujuan tidak ditemukan di server.';
    }

    return 'Terjadi kesalahan koneksi: $raw';
  }

  /// Memetakan kode status HTTP menjadi pesan error yang sesuai.
  static String mapHttpStatus(int statusCode, {String? detail}) {
    final suffix = (detail != null && detail.isNotEmpty) ? ' ($detail)' : '';
    switch (statusCode) {
      case 400:
        return 'Permintaan tidak valid$suffix.';
      case 401:
      case 403:
        return 'Autentikasi ditolak. Periksa token atau password$suffix.';
      case 404:
        return 'Layanan tidak ditemukan di server$suffix.';
      case 413:
        return 'Ukuran file terlalu besar untuk diunggah.';
      case >= 500:
        return 'Terjadi kesalahan internal pada server$suffix.';
      default:
        return 'Permintaan gagal dengan kode $statusCode$suffix.';
    }
  }

  static String _mapSocketException(SocketException error) {
    final msg = error.message.toLowerCase();
    if (msg.contains('connection refused')) {
      return 'Koneksi ditolak. Pastikan OBS atau PC Companion sudah berjalan.';
    }
    if (msg.contains('network is unreachable') ||
        msg.contains('no route to host')) {
      return 'Jaringan tidak terjangkau. Pastikan HP dan PC berada di Wi-Fi yang sama atau USB ADB aktif.';
    }
    if (msg.contains('timed out')) {
      return 'Waktu koneksi ke host habis. Periksa alamat IP dan firewall.';
    }
    return 'Gagal terhubung ke jaringan: ${error.message}';
  }
}
