import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/obs/models/obs_connection_status.dart';
import '../../features/obs/presentation/obs_settings_screen.dart';
import '../../features/obs/providers/obs_provider.dart';
import '../../features/pc_agent/presentation/pc_agent_settings_screen.dart';
import '../../features/pc_agent/providers/pc_agent_provider.dart';
import '../theme/app_theme.dart';

/// Label ringkas untuk status pill komersial ("Terhubung" / "Menghubungkan" / "Terputus").
String compactConnectionStatusText(ServiceConnectionStatus status) {
  return switch (status) {
    ServiceConnectionStatus.connected => 'Terhubung',
    ServiceConnectionStatus.connecting => 'Menghubungkan',
    ServiceConnectionStatus.disconnected => 'Terputus',
    ServiceConnectionStatus.notConfigured => 'Terputus',
  };
}

Color connectionStatusDotColor(ServiceConnectionStatus status) {
  return switch (status) {
    ServiceConnectionStatus.connected => AppTheme.accentGreen,
    ServiceConnectionStatus.connecting => AppTheme.accentAmber,
    ServiceConnectionStatus.disconnected => AppTheme.accentRed,
    ServiceConnectionStatus.notConfigured => AppTheme.accentRed,
  };
}

/// Pill status ringkas: hanya menampilkan `● Label : Status` (mis. `PC Agent : Terputus`).
/// Saat diketuk, memunculkan lembar penjelasan status, panduan penghubungan, dan aksi cepat.
class ConnectionStatusPill extends StatelessWidget {
  final String label;
  final ServiceConnectionStatus status;
  final VoidCallback onTap;
  final bool dense;

  const ConnectionStatusPill({
    super.key,
    required this.label,
    required this.status,
    required this.onTap,
    this.dense = false,
  });

  @override
  Widget build(BuildContext context) {
    final dotColor = connectionStatusDotColor(status);
    final statusText = compactConnectionStatusText(status);

    return Material(
      color: AppTheme.surfaceElevated,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: dense ? 9 : 11,
            vertical: dense ? 5 : 6,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: status == ServiceConnectionStatus.connected
                  ? AppTheme.accentGreen.withValues(alpha: 0.45)
                  : AppTheme.borderDark,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '$label : $statusText',
                style: TextStyle(
                  fontSize: dense ? 11 : 12,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Menampilkan penjelasan detail koneksi OBS Studio saat status pill diketuk.
Future<void> showObsConnectionSheet(BuildContext context, WidgetRef ref) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppTheme.surfaceDark,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => Consumer(
      builder: (ctx, sheetRef, _) {
        final obsState = sheetRef.watch(obsProvider);
        final dotColor = connectionStatusDotColor(obsState.status);
        final statusText = compactConnectionStatusText(obsState.status);
        final isConnecting =
            obsState.status == ServiceConnectionStatus.connecting;

        final detailText = obsState.isConnected
            ? 'Terhubung ke ${obsState.config.wsUrl} (${obsState.latencyMs ?? 0} ms • ${obsState.scenes.length} scene).'
            : obsState.errorMessage ??
                (obsState.config.isConfigured
                    ? 'OBS Studio belum merespons di ${obsState.config.wsUrl}.'
                    : 'Koneksi OBS Studio belum diatur. Masukkan alamat IP PC dan password WebSocket di Pengaturan.');

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: dotColor.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(Icons.videocam_rounded, color: dotColor),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'OBS : $statusText',
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            detailText,
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.white70,
                              height: 1.35,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppTheme.surfaceElevated,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppTheme.borderDark),
                  ),
                  child: const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Cara Menghubungkan OBS Studio',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      SizedBox(height: 6),
                      Text(
                        '1. Buka OBS di PC → menu Tools → WebSocket Server Settings → centang Enable WebSocket Server (Port 4455).\n'
                        '2. Pastikan HP & PC berada di 1 Wi-Fi yang sama, atau colok kabel USB dan jalankan start_companion.bat di PC.\n'
                        '3. Buka Pengaturan OBS di bawah, masukkan IP (127.0.0.1 untuk mode USB/Bridge) dan Password WebSocket lalu tekan Simpan & Hubungkan.',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.white70,
                          height: 1.45,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    if (obsState.isConnected)
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            sheetRef.read(obsProvider.notifier).disconnect();
                          },
                          icon: const Icon(Icons.link_off_rounded, size: 18),
                          label: const Text('Putuskan'),
                        ),
                      )
                    else if (obsState.config.isConfigured)
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: isConnecting
                              ? null
                              : () {
                                  sheetRef.read(obsProvider.notifier).connect();
                                },
                          icon: isConnecting
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.refresh_rounded, size: 18),
                          label: Text(
                            isConnecting ? 'Menghubungkan...' : 'Hubungkan',
                          ),
                        ),
                      ),
                    if (obsState.isConnected || obsState.config.isConfigured)
                      const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () {
                          Navigator.of(ctx).pop();
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => const ObsSettingsScreen(),
                            ),
                          );
                        },
                        icon: const Icon(Icons.tune_rounded, size: 18),
                        label: const Text('Pengaturan OBS'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

/// Menampilkan penjelasan detail koneksi PC Companion Agent saat status pill diketuk.
Future<void> showPcAgentConnectionSheet(
  BuildContext context,
  WidgetRef ref,
) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppTheme.surfaceDark,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => Consumer(
      builder: (ctx, sheetRef, _) {
        final pcState = sheetRef.watch(pcAgentProvider);
        final dotColor = connectionStatusDotColor(pcState.status);
        final statusText = compactConnectionStatusText(pcState.status);
        final isConnecting =
            pcState.status == ServiceConnectionStatus.connecting;

        final detailText = pcState.isConnected
            ? 'Terhubung via ${pcState.transportLabel}:${pcState.config.port} (${pcState.latencyMs ?? 0} ms • ${pcState.sounds.length} suara).'
            : pcState.errorMessage ??
                (pcState.config.isConfigured
                    ? 'PC Agent belum merespons di ${pcState.config.host}:${pcState.config.port}.'
                    : 'PC Agent belum terhubung. Jalankan PC Companion di laptop lalu lakukan Auto-Pair USB.');

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: dotColor.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(Icons.computer_rounded, color: dotColor),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'PC Agent : $statusText',
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            detailText,
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.white70,
                              height: 1.35,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppTheme.surfaceElevated,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppTheme.borderDark),
                  ),
                  child: const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Cara Menghubungkan PC Agent',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      SizedBox(height: 6),
                      Text(
                        '1. Jalankan start_companion.bat di laptop dan biarkan jendela tetap terbuka selama digunakan.\n'
                        '2. Colok kabel USB pertama kali (USB Debugging aktif), lalu tekan Auto-Pair via Kabel USB di Pengaturan PC Agent.\n'
                        '3. Setelah tersambung, kabel USB boleh dicabut — koneksi tetap berjalan lewat Wi-Fi yang sama untuk Soundboard & Hotkey PC.',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.white70,
                          height: 1.45,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    if (pcState.isConnected)
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            sheetRef.read(pcAgentProvider.notifier).disconnect();
                          },
                          icon: const Icon(Icons.link_off_rounded, size: 18),
                          label: const Text('Putuskan'),
                        ),
                      )
                    else if (pcState.config.isConfigured)
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: isConnecting
                              ? null
                              : () {
                                  sheetRef
                                      .read(pcAgentProvider.notifier)
                                      .connect();
                                },
                          icon: isConnecting
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.refresh_rounded, size: 18),
                          label: Text(
                            isConnecting ? 'Menghubungkan...' : 'Hubungkan',
                          ),
                        ),
                      ),
                    if (pcState.isConnected || pcState.config.isConfigured)
                      const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () {
                          Navigator.of(ctx).pop();
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => const PcAgentSettingsScreen(),
                            ),
                          );
                        },
                        icon: const Icon(Icons.tune_rounded, size: 18),
                        label: const Text('Pengaturan PC'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

/// Panduan ringkas penghubungan aplikasi menyeluruh (akses dari Pengaturan).
Future<void> showAppConnectionGuideSheet(BuildContext context) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppTheme.surfaceDark,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white24,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              const Row(
                children: [
                  Icon(
                    Icons.menu_book_rounded,
                    color: AppTheme.accentPrimaryLight,
                  ),
                  SizedBox(width: 10),
                  Text(
                    'Panduan Menghubungkan Aplikasi',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              _GuideStepCard(
                number: '1',
                title: 'Jalankan PC Companion di Laptop',
                body:
                    'Buka file start_companion.bat di komputer. Biarkan jendela tetap aktif di latar belakang agar Soundboard dan Hotkey PC berjalan lancar.',
              ),
              const SizedBox(height: 10),
              _GuideStepCard(
                number: '2',
                title: 'Hubungkan PC Agent (USB → Wi-Fi)',
                body:
                    'Colok kabel USB HP ke PC (USB Debugging aktif), lalu masuk ke Pengaturan → PC Companion → tekan Auto-Pair via Kabel USB. Setelah terhubung, kabel USB boleh dicabut selama tetap di 1 Wi-Fi yang sama.',
              ),
              const SizedBox(height: 10),
              _GuideStepCard(
                number: '3',
                title: 'Aktifkan OBS WebSocket',
                body:
                    'Di OBS Studio PC, buka Tools → WebSocket Server Settings → centang Enable WebSocket Server (Port 4455), lalu masukkan IP (127.0.0.1) dan password ke Pengaturan OBS di HP.',
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('Mengerti'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _GuideStepCard extends StatelessWidget {
  final String number;
  final String title;
  final String body;

  const _GuideStepCard({
    required this.number,
    required this.title,
    required this.body,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.surfaceElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.borderDark),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 12,
            backgroundColor: AppTheme.accentPrimary,
            child: Text(
              number,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  body,
                  style: const TextStyle(
                    fontSize: 12,
                    color: Colors.white70,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
