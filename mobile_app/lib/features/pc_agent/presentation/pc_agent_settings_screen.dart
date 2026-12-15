import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/app_constants.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/connection_status_pill.dart';
import '../models/pc_agent_config.dart';
import '../providers/pc_agent_provider.dart';
import 'sound_upload_helper.dart';

/// Halaman Pengaturan PC Companion Agent & Pengelola Soundboard (Upload Suara dari HP).
class PcAgentSettingsScreen extends ConsumerStatefulWidget {
  const PcAgentSettingsScreen({super.key});

  @override
  ConsumerState<PcAgentSettingsScreen> createState() =>
      _PcAgentSettingsScreenState();
}

class _PcAgentSettingsScreenState extends ConsumerState<PcAgentSettingsScreen> {
  final _hostCtrl = TextEditingController();
  final _portCtrl =
      TextEditingController(text: '${AppConstants.defaultPcCompanionPort}');
  final _tokenCtrl = TextEditingController();

  bool _synced = false;
  bool _obscureToken = true;
  bool _testing = false;
  bool _connecting = false;
  bool _autoPairing = false;
  ({bool ok, String message})? _testResult;

  @override
  void initState() {
    super.initState();
    Future.microtask(() async {
      await ref.read(pcAgentProvider.notifier).loadSavedConfig();
      if (!mounted) return;
      _syncFieldsFromState();
    });
  }

  void _syncFieldsFromState() {
    if (_synced) return;
    final config = ref.read(pcAgentProvider).config;
    _hostCtrl.text = config.host;
    _portCtrl.text = '${config.port}';
    _tokenCtrl.text = config.pairingToken;
    _synced = true;
  }

  @override
  void dispose() {
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _tokenCtrl.dispose();
    super.dispose();
  }

  PcAgentConfig _readFormConfig() {
    final parsedPort = int.tryParse(_portCtrl.text.trim()) ?? -1;
    return PcAgentConfig(
      host: _hostCtrl.text.trim(),
      port: parsedPort,
      pairingToken: _tokenCtrl.text.trim(),
    );
  }

  Future<void> _onUsbAutoPair() async {
    setState(() {
      _autoPairing = true;
      _testResult = null;
    });
    final parsedPort = int.tryParse(_portCtrl.text.trim()) ??
        AppConstants.defaultPcCompanionPort;
    final res = await ref
        .read(pcAgentProvider.notifier)
        .pairViaUsbAndConnect(port: parsedPort);
    if (!mounted) return;
    if (res.info != null) {
      _hostCtrl.text = '127.0.0.1';
      _portCtrl.text = '${res.info!.port}';
      _tokenCtrl.text = res.info!.pairingToken;
      _synced = true;
    }
    setState(() {
      _autoPairing = false;
      _testResult = (ok: res.ok, message: res.message);
    });
    if (res.ok) {
      HapticFeedback.mediumImpact();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: AppTheme.accentGreen,
          content: Text(res.message),
        ),
      );
    }
  }

  Future<void> _onTest() async {
    setState(() {
      _testing = true;
      _testResult = null;
    });
    final res = await ref
        .read(pcAgentProvider.notifier)
        .testConnection(_readFormConfig());
    if (!mounted) return;
    setState(() {
      _testing = false;
      _testResult = res;
    });
  }

  Future<void> _onSaveAndConnect() async {
    setState(() {
      _connecting = true;
      _testResult = null;
    });
    final ok = await ref
        .read(pcAgentProvider.notifier)
        .saveAndConnect(_readFormConfig());
    if (!mounted) return;
    setState(() => _connecting = false);
    if (ok) {
      HapticFeedback.mediumImpact();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          backgroundColor: AppTheme.accentGreen,
          content: Text('Terhubung ke PC Companion Agent!'),
        ),
      );
    }
  }

  Future<void> _onDeleteSound(String id, String label) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Hapus Suara dari PC?'),
        content: Text('File suara "$label" ($id) akan dihapus dari folder sounds/ PC.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Hapus'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final res = await ref.read(pcAgentProvider.notifier).deleteSound(id);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: res.ok ? AppTheme.surfaceElevated : AppTheme.accentRed,
        content: Text(res.message),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pcState = ref.watch(pcAgentProvider);
    if (!_synced && pcState.config.isConfigured) {
      _syncFieldsFromState();
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('PC Agent & Soundboard'),
        actions: [
          if (pcState.isConnected)
            IconButton(
              tooltip: 'Muat ulang daftar suara & hotkey',
              onPressed: () =>
                  ref.read(pcAgentProvider.notifier).refreshCapabilities(),
              icon: const Icon(Icons.refresh_rounded),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: [
              ConnectionStatusPill(
                label: 'PC Agent',
                status: pcState.status,
                onTap: () => showPcAgentConnectionSheet(context, ref),
              ),
              const Spacer(),
              if (pcState.isConnected)
                TextButton(
                  onPressed: () =>
                      ref.read(pcAgentProvider.notifier).disconnect(),
                  child: const Text('Putuskan'),
                ),
            ],
          ),
          const SizedBox(height: 14),
          Card(
            color: AppTheme.accentBlue.withValues(alpha: 0.14),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.usb_rounded, color: AppTheme.accentBlue),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Auto-Pair Kabel USB -> Otomatis Pindah Wi-Fi',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Colok USB sekali saja lalu ketuk tombol di bawah: Pairing Token & IP Wi-Fi PC akan diambil otomatis. Saat kabel USB dicabut, aplikasi otomatis pindah ke Wi-Fi yang sama!',
                    style: TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                  const SizedBox(height: 10),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.accentGreen,
                      foregroundColor: Colors.black,
                    ),
                    onPressed: (_autoPairing || _connecting || _testing)
                        ? null
                        : _onUsbAutoPair,
                    icon: _autoPairing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.black,
                            ),
                          )
                        : const Icon(Icons.bolt_rounded),
                    label: Text(
                      _autoPairing
                          ? 'Mengambil Token & IP Wi-Fi...'
                          : 'Auto-Pair via Kabel USB (Otomatis)',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Konfigurasi Koneksi LAN',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _hostCtrl,
                    keyboardType: TextInputType.url,
                    decoration: const InputDecoration(
                      labelText: 'Alamat IP PC',
                      hintText: 'Contoh: 127.0.0.1 atau 192.168.1.10',
                      prefixIcon: Icon(Icons.computer_rounded),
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
                        onPressed: () =>
                            setState(() => _hostCtrl.text = '127.0.0.1'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _portCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Port PC Companion (Default 8765)',
                      prefixIcon: Icon(Icons.settings_ethernet_rounded),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _tokenCtrl,
                    obscureText: _obscureToken,
                    decoration: InputDecoration(
                      labelText: 'Pairing Token (tersimpan aman)',
                      prefixIcon: const Icon(Icons.vpn_key_outlined),
                      suffixIcon: IconButton(
                        tooltip: _obscureToken
                            ? 'Tampilkan token'
                            : 'Sembunyikan token',
                        onPressed: () =>
                            setState(() => _obscureToken = !_obscureToken),
                        icon: Icon(
                          _obscureToken
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'Auto-Reconnect Otomatis',
                      style:
                          TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                    value: pcState.autoReconnectEnabled,
                    onChanged: (v) =>
                        ref.read(pcAgentProvider.notifier).setAutoReconnect(v),
                  ),
                  if (_testResult != null) ...[
                    const SizedBox(height: 8),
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
                      child: Text(
                        _testResult!.message,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed:
                              (_testing || _connecting) ? null : _onTest,
                          icon: _testing
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.network_check_rounded),
                          label: const Text('Tes Koneksi'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: (_testing || _connecting)
                              ? null
                              : _onSaveAndConnect,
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
          const SizedBox(height: 16),
          // Pengelola Soundboard — Upload suara langsung dari HP!
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.music_note_rounded,
                        color: AppTheme.accentBlue,
                      ),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'Pengelola Soundboard (PC)',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                      ),
                      if (pcState.isConnected)
                        TextButton.icon(
                          onPressed: () async {
                            final res = await ref
                                .read(pcAgentProvider.notifier)
                                .stopAllSounds();
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(res.message)),
                            );
                          },
                          icon: const Icon(Icons.stop_circle_outlined,
                              size: 18, color: AppTheme.accentRed),
                          label: const Text(
                            'Stop Semua',
                            style: TextStyle(color: AppTheme.accentRed),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Unggah file .mp3 / .wav / .ogg langsung dari HP ke folder pc_companion/sounds/ di PC agar siap diputar dari Custom Deck (~0 ms ke VB-CABLE).',
                    style: TextStyle(fontSize: 12, color: Colors.white60),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.accentBlue,
                    ),
                    onPressed: pcState.isBusy
                        ? null
                        : () async {
                            // Pastikan perubahan IP/Token di form ikut tersimpan sebelum upload.
                            final formCfg = _readFormConfig();
                            if (formCfg.validate() == null) {
                              await ref
                                  .read(pcAgentProvider.notifier)
                                  .saveConfig(formCfg);
                            }
                            if (!context.mounted) return;
                            await pickAndUploadSoundFromDevice(context, ref);
                          },
                    icon: pcState.isBusy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.upload_file_rounded),
                    label: Text(
                      pcState.isBusy
                          ? 'Mengunggah ke PC...'
                          : 'Pilih & Unggah Suara dari HP',
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (pcState.sounds.isEmpty)
                    const Text(
                      'Belum ada file suara di PC. Ketuk tombol di atas untuk memasukkan suara pertamamu!',
                      style: TextStyle(fontSize: 12, color: Colors.white54),
                    )
                  else
                    ...pcState.sounds.map(
                      (sound) => ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const CircleAvatar(
                          backgroundColor: AppTheme.surfaceElevated,
                          child: Icon(
                            Icons.graphic_eq_rounded,
                            color: AppTheme.accentBlue,
                          ),
                        ),
                        title: Text(
                          sound.label,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                        ),
                        subtitle: Text(
                          'ID: ${sound.id} • ${sound.file}',
                          style: const TextStyle(
                            fontSize: 11,
                            fontFamily: 'monospace',
                            color: Colors.white54,
                          ),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'Tes Putar',
                              onPressed: pcState.isConnected
                                  ? () async {
                                      HapticFeedback.selectionClick();
                                      final res = await ref
                                          .read(pcAgentProvider.notifier)
                                          .playSound(sound.id);
                                      if (!context.mounted) return;
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        SnackBar(content: Text(res.message)),
                                      );
                                    }
                                  : null,
                              icon: const Icon(
                                Icons.play_arrow_rounded,
                                color: AppTheme.accentGreen,
                              ),
                            ),
                            IconButton(
                              tooltip: 'Hapus Suara',
                              onPressed: pcState.isBusy
                                  ? null
                                  : () => _onDeleteSound(sound.id, sound.label),
                              icon: const Icon(
                                Icons.delete_outline_rounded,
                                color: AppTheme.accentRed,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          if (pcState.hotkeys.isNotEmpty) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.keyboard_rounded, color: AppTheme.accentGreen),
                        SizedBox(width: 8),
                        Text(
                          'Shortcut Keyboard PC (Allowlist)',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    ...pcState.hotkeys.map(
                      (hk) => ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          hk.label,
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 14,
                          ),
                        ),
                        subtitle: Text(
                          'ID: ${hk.id} • ${hk.keysFormatted}',
                          style: const TextStyle(
                            fontSize: 11,
                            fontFamily: 'monospace',
                            color: Colors.white54,
                          ),
                        ),
                        trailing: OutlinedButton(
                          onPressed: pcState.isConnected
                              ? () async {
                                  HapticFeedback.mediumImpact();
                                  final res = await ref
                                      .read(pcAgentProvider.notifier)
                                      .triggerHotkey(hk.id);
                                  if (!context.mounted) return;
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text(res.message)),
                                  );
                                }
                              : null,
                          child: const Text('Tes'),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
          ],
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: const [
                  Text(
                    'Panduan Menghubungkan PC Companion',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                  ),
                  SizedBox(height: 6),
                  Text(
                    '1. Colok HP ke PC via kabel USB (USB Debugging aktif) lalu jalankan start_companion.bat di PC.\n'
                    '2. Ketuk tombol "Auto-Pair via Kabel USB" di atas agar Pairing Token & IP Wi-Fi otomatis tersimpan.\n'
                    '3. Setelah terhubung, kabel USB boleh dicabut — koneksi otomatis berpindah ke Wi-Fi yang sama.\n'
                    '4. File suara yang diunggah dari HP tersimpan permanen di folder sounds PC Anda.',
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
