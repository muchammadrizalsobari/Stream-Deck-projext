import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../../core/theme/app_theme.dart';
import '../models/pc_agent_state.dart';
import '../providers/pc_agent_provider.dart';

/// Sanitasi nama file audio menjadi ID allowlist aman (`^[a-z0-9_-]{1,40}$`).
String sanitizeSoundId(String raw) {
  final lower = raw.trim().toLowerCase();
  final replaced = lower.replaceAll(RegExp(r'[^a-z0-9_-]+'), '_');
  final collapsed = replaced
      .replaceAll(RegExp(r'_+'), '_')
      .replaceAll(RegExp(r'^_+|_+$'), '');
  if (collapsed.isEmpty) return 'sound_${DateTime.now().millisecondsSinceEpoch}';
  return collapsed.length > 40 ? collapsed.substring(0, 40) : collapsed;
}

/// Membuka pemilih file audio di HP (.mp3/.wav/.ogg), meminta konfirmasi nama & ID,
/// lalu mengunggahnya ke `pc_companion/sounds/` di PC melalui HTTP multipart aman.
Future<PcSoundCapability?> pickAndUploadSoundFromDevice(
  BuildContext context,
  WidgetRef ref,
) async {
  final pcState = ref.read(pcAgentProvider);
  if (!pcState.config.isConfigured) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        backgroundColor: AppTheme.accentRed,
        content: Text('Hubungkan PC Companion dulu sebelum mengunggah suara.'),
      ),
    );
    return null;
  }

  final picked = await FilePicker.pickFile(
    dialogTitle: 'Pilih File Audio Soundboard (.mp3 / .wav / .ogg)',
    type: FileType.custom,
    allowedExtensions: const <String>['mp3', 'wav', 'ogg'],
  );
  if (picked == null || !context.mounted) return null;

  final bytes = await picked.readAsBytes();
  if (!context.mounted) return null;

  const maxBytes = 10 * 1024 * 1024;
  if (bytes.length > maxBytes) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        backgroundColor: AppTheme.accentRed,
        content: Text('Ukuran file audio terlalu besar (maksimal 10 MB).'),
      ),
    );
    return null;
  }

  final baseName = p.basenameWithoutExtension(picked.name);
  final labelCtrl = TextEditingController(
    text: baseName.replaceAll('_', ' ').replaceAll('-', ' '),
  );
  final idCtrl = TextEditingController(text: sanitizeSoundId(baseName));

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Unggah Suara ke PC'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'File: ${picked.name} (${(bytes.length / 1024).toStringAsFixed(0)} KB)',
              style: const TextStyle(fontSize: 12, color: Colors.white60),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: labelCtrl,
              decoration: const InputDecoration(
                labelText: 'Nama Suara',
                hintText: 'Contoh: Airhorn MLG',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: idCtrl,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
              decoration: const InputDecoration(
                labelText: 'ID Suara (huruf kecil/angka/_)',
                hintText: 'airhorn_mlg',
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Batal'),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.pop(ctx, true),
          icon: const Icon(Icons.cloud_upload_rounded, size: 18),
          label: const Text('Unggah'),
        ),
      ],
    ),
  );

  final finalLabel = labelCtrl.text.trim();
  final finalId = sanitizeSoundId(idCtrl.text);
  labelCtrl.dispose();
  idCtrl.dispose();

  if (confirmed != true || !context.mounted) return null;

  final res = await ref.read(pcAgentProvider.notifier).uploadSound(
        soundId: finalId,
        label: finalLabel.isEmpty ? finalId : finalLabel,
        fileName: picked.name,
        bytes: bytes,
      );

  if (!context.mounted) return res.sound;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      backgroundColor: res.ok ? AppTheme.accentGreen : AppTheme.accentRed,
      content: Text(res.message),
    ),
  );
  return res.sound;
}
