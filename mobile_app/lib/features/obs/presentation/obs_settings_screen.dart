import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/app_constants.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/connection_status_pill.dart';
import '../models/obs_config.dart';
import '../providers/obs_provider.dart';

/// Halaman pengaturan koneksi OBS WebSocket v5 (IP PC, Port 4455, Password aman, Tes Koneksi).
class ObsSettingsScreen extends ConsumerStatefulWidget {
  const ObsSettingsScreen({super.key});

  @override
  ConsumerState<ObsSettingsScreen> createState() => _ObsSettingsScreenState();
}

class _ObsSettingsScreenState extends ConsumerState<ObsSettingsScreen> {
  final _hostCtrl = TextEditingController();
  final _portCtrl = TextEditingController(text: '${AppConstants.defaultObsPort}');
  final _passwordCtrl = TextEditingController();

  bool _synced = false;
  bool _obscurePassword = true;
  bool _testing = false;
  bool _connecting = false;
  ({bool ok, String message})? _testResult;

  @override
  void initState() {
    super.initState();
    Future.microtask(() async {
      await ref.read(obsProvider.notifier).loadSavedConfig();
      if (!mounted) return;
      _syncFieldsFromState();
    });
  }

  void _syncFieldsFromState() {
    if (_synced) return;
    final config = ref.read(obsProvider).config;
    _hostCtrl.text = config.host;
    _portCtrl.text = '${config.port}';
    _passwordCtrl.text = config.password;
    _synced = true;
  }

  @override
  void dispose() {
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  ObsConfig _readFormConfig() {
    final parsedPort = int.tryParse(_portCtrl.text.trim()) ?? -1;
    return ObsConfig(
      host: _hostCtrl.text.trim(),
      port: parsedPort,
      password: _passwordCtrl.text,
    );
  }

  Future<void> _onTestConnection() async {
    setState(() {
      _testing = true;
      _testResult = null;
    });
    final res = await ref.read(obsProvider.notifier).testConnection(
          _readFormConfig(),
        );
    if (!mounted) return;
    setState(() {
      _testing = false;
      _testResult = (ok: res.ok, message: res.message);
    });
  }

  Future<void> _onSaveAndConnect() async {
    setState(() {
      _connecting = true;
      _testResult = null;
    });
    final ok = await ref.read(obsProvider.notifier).saveAndConnect(
          _readFormConfig(),
        );
    if (!mounted) return;
    setState(() => _connecting = false);
    if (ok) {
      HapticFeedback.mediumImpact();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Berhasil terhubung ke OBS Studio!'),
          backgroundColor: AppTheme.accentGreen,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final obsState = ref.watch(obsProvider);
    if (!_synced && obsState.config.isConfigured) {
      _syncFieldsFromState();
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Koneksi OBS Studio'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: [
              ConnectionStatusPill(
                label: 'OBS',
                status: obsState.status,
                onTap: () => showObsConnectionSheet(context, ref),
              ),
              const Spacer(),
              if (obsState.isConnected)
                TextButton(
                  onPressed: () => ref.read(obsProvider.notifier).disconnect(),
                  child: const Text('Putuskan'),
                ),
            ],
          ),
          const SizedBox(height: 14),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Konfigurasi WebSocket Server',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _hostCtrl,
                    keyboardType: TextInputType.url,
                    decoration: const InputDecoration(
                      labelText: 'Alamat IP PC',
                      hintText: 'Contoh: 127.0.0.1 atau 192.168.1.10',
                      prefixIcon: Icon(Icons.dns_rounded),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      ActionChip(
                        avatar: const Icon(Icons.usb_rounded, size: 16),
                        label: const Text('Mode USB / Bridge (127.0.0.1)'),
                        onPressed: () => setState(() {
                          _hostCtrl.text = '127.0.0.1';
                        }),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _portCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Port WebSocket (Default 4455)',
                      prefixIcon: Icon(Icons.settings_ethernet_rounded),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _passwordCtrl,
                    obscureText: _obscurePassword,
                    decoration: InputDecoration(
                      labelText: 'Password OBS WebSocket (tersimpan aman)',
                      prefixIcon: const Icon(Icons.lock_outline_rounded),
                      suffixIcon: IconButton(
                        tooltip: _obscurePassword
                            ? 'Tampilkan password'
                            : 'Sembunyikan password',
                        onPressed: () => setState(
                          () => _obscurePassword = !_obscurePassword,
                        ),
                        icon: Icon(
                          _obscurePassword
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'Auto-Reconnect Otomatis',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                    subtitle: const Text(
                      'Sambung ulang otomatis dengan exponential backoff jika Wi-Fi terputus.',
                      style: TextStyle(fontSize: 12, color: Colors.white60),
                    ),
                    value: obsState.autoReconnectEnabled,
                    onChanged: (v) =>
                        ref.read(obsProvider.notifier).setAutoReconnect(v),
                  ),
                  if (_testResult != null) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: (_testResult!.ok
                                ? AppTheme.accentGreen
                                : AppTheme.accentRed)
                            .withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: (_testResult!.ok
                                  ? AppTheme.accentGreen
                                  : AppTheme.accentRed)
                              .withValues(alpha: 0.6),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _testResult!.ok
                                ? Icons.check_circle_rounded
                                : Icons.error_outline_rounded,
                            color: _testResult!.ok
                                ? AppTheme.accentGreen
                                : AppTheme.accentRed,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              _testResult!.message,
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed:
                              (_testing || _connecting) ? null : _onTestConnection,
                          icon: _testing
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.network_check_rounded),
                          label: const Text('Tes Koneksi'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed:
                              (_testing || _connecting) ? null : _onSaveAndConnect,
                          icon: _connecting
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.link_rounded),
                          label: const Text('Simpan & Hubungkan'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: const [
                  Row(
                    children: [
                      Icon(
                        Icons.info_outline_rounded,
                        size: 18,
                        color: AppTheme.accentBlue,
                      ),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Panduan Persiapan OBS Studio di PC',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: 8),
                  Text(
                    '1. Di OBS Studio → Tools → WebSocket Server Settings → centang Enable WebSocket Server (port 4455) dan salin password.\n'
                    '2. Untuk fitur Klip Replay: buka Settings → Output → Replay Buffer → centang Enable Replay Buffer.\n'
                    '3. Mode Paling Stabil: jalankan start_companion.bat di PC → pilih "Mode USB / Bridge (127.0.0.1)" (tetap aktif lewat 1 Wi-Fi walau kabel USB dicabut).\n'
                    '4. Mode Wi-Fi Langsung: masukkan alamat IPv4 Wi-Fi PC Anda.',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.white70,
                      height: 1.45,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
