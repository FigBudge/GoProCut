import 'dart:io';

import 'package:flutter/material.dart';

import '../updater.dart';

/// Zeigt Changelog, lädt den Installer und startet ihn.
/// [confirmUnsaved] fragt nach ungespeicherten Änderungen (false = abbrechen).
Future<void> showUpdateDialog(
  BuildContext context,
  ReleaseInfo release,
  String currentVersion, {
  required Future<bool> Function() confirmUnsaved,
}) {
  return showDialog(
    context: context,
    barrierDismissible: false,
    builder: (_) => _UpdateDialog(
      release: release,
      currentVersion: currentVersion,
      confirmUnsaved: confirmUnsaved,
    ),
  );
}

enum _Phase { info, downloading, starting, error }

class _UpdateDialog extends StatefulWidget {
  final ReleaseInfo release;
  final String currentVersion;
  final Future<bool> Function() confirmUnsaved;

  const _UpdateDialog({
    required this.release,
    required this.currentVersion,
    required this.confirmUnsaved,
  });

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  _Phase phase = _Phase.info;
  int received = 0;
  int? total;
  String? error;
  bool cancelled = false;

  Future<void> _install() async {
    if (!await widget.confirmUnsaved()) return;
    if (!mounted) return;
    setState(() {
      phase = _Phase.downloading;
      cancelled = false;
      received = 0;
      error = null;
    });
    try {
      final file = await Updater.download(
        widget.release,
        (r, t) {
          if (mounted) {
            setState(() {
              received = r;
              total = t;
            });
          }
        },
        isCancelled: () => cancelled,
      );
      if (!mounted) return;
      setState(() => phase = _Phase.starting);
      await Updater.launchInstaller(file);
      // Kurz warten, damit der Installer sicher läuft, dann beenden.
      await Future.delayed(const Duration(milliseconds: 600));
      exit(0);
    } on UpdateCancelled {
      if (mounted) setState(() => phase = _Phase.info);
    } catch (e) {
      if (mounted) {
        setState(() {
          phase = _Phase.error;
          error = e.toString().replaceFirst('Exception: ', '').replaceFirst('HttpException: ', '');
        });
      }
    }
  }

  String _mb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final r = widget.release;
    final notes = r.notes.isEmpty ? 'Keine Versionshinweise.' : r.notes;

    Widget content;
    List<Widget> actions;
    switch (phase) {
      case _Phase.info:
      case _Phase.error:
        content = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Installiert: ${widget.currentVersion}   →   Neu: ${r.version}',
                style: TextStyle(color: cs.onSurfaceVariant)),
            const SizedBox(height: 12),
            const Text('Was ist neu?', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Container(
              constraints: const BoxConstraints(maxHeight: 260),
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: cs.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: SingleChildScrollView(child: SelectableText(notes, style: const TextStyle(height: 1.4))),
            ),
            if (!r.hasInstaller) ...[
              const SizedBox(height: 12),
              Text('Dieses Release enthält keinen Installer (GoProCut_Setup_*.exe).',
                  style: TextStyle(color: cs.error)),
            ],
            if (phase == _Phase.error) ...[
              const SizedBox(height: 12),
              Text('Update fehlgeschlagen: $error', style: TextStyle(color: cs.error)),
            ],
            const SizedBox(height: 12),
            Text('Das Projekt wird vorher gesichert (falls gewünscht). GoPro Cut schließt sich, '
                'installiert das Update und startet danach neu.',
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          ],
        );
        actions = [
          TextButton(onPressed: () => Updater.openInBrowser(r.htmlUrl), child: const Text('Auf GitHub ansehen')),
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Später')),
          FilledButton.icon(
            onPressed: r.hasInstaller ? _install : null,
            icon: const Icon(Icons.system_update_alt, size: 18),
            label: Text(phase == _Phase.error ? 'Erneut versuchen' : 'Jetzt installieren'),
          ),
        ];
      case _Phase.downloading:
        final t = total;
        content = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Lade ${r.assetName ?? 'Installer'} …'),
            const SizedBox(height: 12),
            LinearProgressIndicator(value: t != null && t > 0 ? received / t : null, minHeight: 8),
            const SizedBox(height: 8),
            Text(t != null
                ? '${_mb(received)} von ${_mb(t)} MB  (${(received * 100 / t).toStringAsFixed(0)} %)'
                : '${_mb(received)} MB'),
          ],
        );
        actions = [
          TextButton(onPressed: () => cancelled = true, child: const Text('Abbrechen')),
        ];
      case _Phase.starting:
        content = const Row(children: [
          SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 3)),
          SizedBox(width: 16),
          Expanded(child: Text('Installer wird gestartet – GoPro Cut wird gleich neu gestartet …')),
        ]);
        actions = const [];
    }

    return AlertDialog(
      title: Text('Update auf ${r.tag} verfügbar'),
      content: SizedBox(width: 520, child: content),
      actions: actions,
    );
  }
}
