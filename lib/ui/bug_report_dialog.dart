import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../app_log.dart';
import '../bug_report.dart';
import '../updater.dart';

/// Dialog "Fehlerbericht erstellen": Beschreibung eingeben, ZIP erzeugen.
Future<void> showBugReportDialog(
  BuildContext context, {
  required String? Function() projectJson,
  required String? Function() sessionJson,
  required String Function() engineState,
}) {
  return showDialog(
    context: context,
    builder: (_) => _BugReportDialog(
      projectJson: projectJson,
      sessionJson: sessionJson,
      engineState: engineState,
    ),
  );
}

class _BugReportDialog extends StatefulWidget {
  final String? Function() projectJson;
  final String? Function() sessionJson;
  final String Function() engineState;
  const _BugReportDialog({required this.projectJson, required this.sessionJson, required this.engineState});

  @override
  State<_BugReportDialog> createState() => _BugReportDialogState();
}

class _BugReportDialogState extends State<_BugReportDialog> {
  final text = TextEditingController();
  bool includeProject = true;
  bool working = false;
  File? result;
  String? error;

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    setState(() {
      working = true;
      error = null;
    });
    try {
      AppLog.i('report', 'Beschreibung: ${text.text.trim().replaceAll('\n', ' / ')}');
      final f = await BugReport.create(
        description: text.text,
        projectJson: includeProject ? widget.projectJson() : null,
        sessionJson: includeProject ? widget.sessionJson() : null,
        engineState: widget.engineState(),
      );
      if (mounted) setState(() => result = f);
    } catch (e, st) {
      AppLog.e('report', 'Fehlerbericht fehlgeschlagen', e, st);
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final r = result;
    return AlertDialog(
      icon: Icon(r == null ? Icons.bug_report_outlined : Icons.check_circle_outline, size: 32,
          color: r == null ? null : const Color(0xFF3DDC84)),
      title: Text(r == null ? 'Fehlerbericht erstellen' : 'Fehlerbericht gespeichert'),
      content: SizedBox(
        width: 520,
        child: r == null
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Beschreibe kurz, was passiert ist und was du vorher gemacht hast. '
                      'Der Bericht enthält das Protokoll der letzten Sitzungen und Infos zu deinem PC '
                      '(Windows-Version, Grafikkarte) – aber keine Videos.',
                      style: TextStyle(color: cs.onSurfaceVariant)),
                  const SizedBox(height: 14),
                  TextField(
                    controller: text,
                    autofocus: true,
                    minLines: 4,
                    maxLines: 8,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      hintText: 'z. B. „Beim Abspielen bleibt das Bild am zweiten Clip stehen, '
                          'die Musik läuft weiter.“',
                    ),
                  ),
                  const SizedBox(height: 6),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: includeProject,
                    onChanged: (v) => setState(() => includeProject = v ?? true),
                    controlAffinity: ListTileControlAffinity.leading,
                    title: const Text('Projektstand mitschicken'),
                    subtitle: const Text('Schnitte, Einstellungen und Dateinamen – hilft beim Nachstellen'),
                  ),
                  if (error != null) Text(error!, style: TextStyle(color: cs.error)),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Die Datei liegt hier:'),
                  const SizedBox(height: 6),
                  SelectableText(r.path, style: const TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 12),
                  Text('Schick diese ZIP-Datei an den Entwickler (z. B. per E-Mail oder Messenger) '
                      'oder hänge sie an ein GitHub-Issue an.',
                      style: TextStyle(color: cs.onSurfaceVariant)),
                ],
              ),
      ),
      actions: r == null
          ? [
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Abbrechen')),
              FilledButton.icon(
                onPressed: working ? null : _create,
                icon: working
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.archive_outlined, size: 18),
                label: const Text('Bericht erstellen'),
              ),
            ]
          : [
              TextButton.icon(
                onPressed: () async =>
                    BugReport.openGitHubIssue(text.text, await Updater.currentVersion()),
                icon: const Icon(Icons.open_in_new, size: 18),
                label: const Text('GitHub-Issue öffnen'),
              ),
              TextButton.icon(
                onPressed: () => Process.run('explorer.exe', ['/select,', r.path]),
                icon: const Icon(Icons.folder_open_outlined, size: 18),
                label: Text('Im Ordner zeigen (${p.basename(p.dirname(r.path))})'),
              ),
              FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Fertig')),
            ],
    );
  }
}
