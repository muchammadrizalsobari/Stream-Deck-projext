import 'dart:async';

import 'app_constants.dart';

/// Mengelola penjadwalan ulang koneksi dengan backoff eksponensial.
class ReconnectHelper {
  ReconnectHelper({
    this.initialDelay = AppConstants.initialReconnectDelay,
    this.maxDelay = AppConstants.maxReconnectDelay,
    this.maxAttempts = AppConstants.maxReconnectAttempts,
  });

  final Duration initialDelay;
  final Duration maxDelay;
  final int maxAttempts;

  Timer? _timer;
  int _attempt = 0;

  /// Jumlah percobaan reconnect yang sudah dijadwalkan sejak reset terakhir.
  int get attempt => _attempt;

  /// Menandakan apakah masih ada kuota percobaan reconnect.
  bool get canRetry => _attempt < maxAttempts;

  /// Menghitung jeda backoff untuk percobaan ke-[attemptNumber] (berbasis 1).
  Duration delayForAttempt(int attemptNumber) {
    if (attemptNumber <= 1) return initialDelay;
    final multiplier = 1 << (attemptNumber - 1).clamp(0, 10);
    final millis = initialDelay.inMilliseconds * multiplier;
    final clamped = millis.clamp(
      initialDelay.inMilliseconds,
      maxDelay.inMilliseconds,
    );
    return Duration(milliseconds: clamped);
  }

  /// Menjadwalkan [action] untuk percobaan berikutnya; mengembalikan `false` jika batas tercapai.
  bool schedule(FutureOr<void> Function() action) {
    if (!canRetry) return false;

    _timer?.cancel();
    _attempt += 1;
    final delay = delayForAttempt(_attempt);
    _timer = Timer(delay, () {
      action();
    });
    return true;
  }

  /// Menghentikan timer aktif tanpa mereset penghitung percobaan.
  void cancel() {
    _timer?.cancel();
    _timer = null;
  }

  /// Membatalkan timer aktif dan mengembalikan penghitung percobaan ke nol.
  void reset() {
    cancel();
    _attempt = 0;
  }

  /// Membersihkan resource timer ketika helper tidak lagi digunakan.
  void dispose() {
    reset();
  }
}
