import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../exporter.dart';
import '../media_tools.dart';
import '../models.dart';

enum ExportKind { singleClip, allClips, selectionCombined, timeline }

/// Merkt sich die letzten Einstellungen.
final ExportSettings _last = ExportSettings();

Future<ExportSettings?> showExportDialog(BuildContext context, ExportKind kind, Project project,
    {int count = 1}) {
  return showDialog<ExportSettings>(
    context: context,
    builder: (_) => _ExportDialog(kind: kind, project: project, count: count),
  );
}

String _encoderName(String enc) {
  if (enc.endsWith('_nvenc')) return 'NVIDIA NVENC';
  if (enc.endsWith('_qsv')) return 'Intel Quick Sync';
  if (enc.endsWith('_amf')) return 'AMD AMF';
  return 'keine – Prozessor';
}

class _ExportDialog extends StatefulWidget {
  final ExportKind kind;
  final Project project;
  final int count;
  const _ExportDialog({required this.kind, required this.project, required this.count});

  @override
  State<_ExportDialog> createState() => _ExportDialogState();
}

class _ExportDialogState extends State<_ExportDialog> {
  late VideoCodec codec = _last.codec;
  late Quality quality = _last.quality;
  late bool hardware = _last.hardware;
  late bool fastCopy = _last.fastCopy;

  late OutputFormat format = widget.project.format;

  bool get isClip => widget.kind == ExportKind.singleClip || widget.kind == ExportKind.allClips;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hwEnc = codec == VideoCodec.h264 ? Tools.h264Encoder : Tools.hevcEncoder;
    final hwAvailable = !hwEnc.startsWith('lib');
    final title = switch (widget.kind) {
      ExportKind.singleClip => 'Clip exportieren',
      ExportKind.allClips => '${widget.count} Clips einzeln exportieren',
      ExportKind.selectionCombined => '${widget.count} Clips als ein Video exportieren',
      ExportKind.timeline => 'Film exportieren',
    };
    final copyAllowed = isClip && !format.isPortrait;
    final copy = copyAllowed && fastCopy;
    final first = widget.project.clips.isEmpty ? null : widget.project.clips.first.info;
    final size = first == null ? null : Exporter.outputSize(format, first);

    return AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.kind == ExportKind.timeline)
              Text('Alle Clips werden hintereinander inklusive Farbkorrektur und Musik '
                  'zu einem Video zusammengefügt.',
                  style: TextStyle(color: cs.onSurfaceVariant)),
            if (widget.kind == ExportKind.selectionCombined)
              Text('Die ausgewählten Clips werden in Timeline-Reihenfolge zu einem Video '
                  'zusammengefügt (ohne Musik).',
                  style: TextStyle(color: cs.onSurfaceVariant)),
            const SizedBox(height: 12),
            const Text('Bildformat'),
            const SizedBox(height: 6),
            SegmentedButton<OutputFormat>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(
                    value: OutputFormat.landscape,
                    icon: Icon(Icons.stay_current_landscape, size: 18),
                    label: Text('Quer')),
                ButtonSegment(
                    value: OutputFormat.portraitCrop,
                    icon: Icon(Icons.stay_current_portrait, size: 18),
                    label: Text('Hoch – Zuschnitt')),
                ButtonSegment(
                    value: OutputFormat.portraitBlur,
                    icon: Icon(Icons.blur_on, size: 18),
                    label: Text('Hoch – Rand')),
              ],
              selected: {format},
              onSelectionChanged: (s) => setState(() => format = s.first),
            ),
            const SizedBox(height: 4),
            Text(
              switch (format) {
                OutputFormat.landscape => 'Originalformat der GoPro',
                OutputFormat.portraitCrop =>
                  '9:16 für Handy/Reels – der Ausschnitt lässt sich pro Clip verschieben',
                OutputFormat.portraitBlur => '9:16 – ganzes Bild, oben/unten unscharfer Hintergrund',
              } +
                  (size != null ? '  ·  ${size.$1}×${size.$2}' : ''),
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
            if (isClip) ...[
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: copy,
                onChanged: copyAllowed ? (v) => setState(() => fastCopy = v) : null,
                title: const Text('Schnell & verlustfrei (ohne Neukodierung)'),
                subtitle: Text(copyAllowed
                    ? 'Blitzschnell und Originalqualität. Der Schnitt springt aber auf den '
                        'nächsten Keyframe (bis ~1 s ungenau), Farbe & Lautstärke werden ignoriert.'
                    : 'Im Hochformat nicht möglich – das Bild muss neu berechnet werden.'),
              ),
              const SizedBox(height: 8),
            ],
            const SizedBox(height: 12),
            Opacity(
              opacity: copy ? 0.35 : 1,
              child: IgnorePointer(
                ignoring: copy,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Format'),
                    const SizedBox(height: 6),
                    SegmentedButton<VideoCodec>(
                      segments: const [
                        ButtonSegment(value: VideoCodec.h264, label: Text('H.264 (überall abspielbar)')),
                        ButtonSegment(value: VideoCodec.hevc, label: Text('H.265 (kleinere Datei)')),
                      ],
                      selected: {codec},
                      onSelectionChanged: (s) => setState(() => codec = s.first),
                    ),
                    const SizedBox(height: 16),
                    const Text('Qualität'),
                    const SizedBox(height: 6),
                    SegmentedButton<Quality>(
                      segments: const [
                        ButtonSegment(value: Quality.high, label: Text('Hoch')),
                        ButtonSegment(value: Quality.standard, label: Text('Standard')),
                        ButtonSegment(value: Quality.small, label: Text('Klein')),
                      ],
                      selected: {quality},
                      onSelectionChanged: (s) => setState(() => quality = s.first),
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: hardware && hwAvailable,
                      onChanged: hwAvailable ? (v) => setState(() => hardware = v) : null,
                      title: const Text('Grafikkarte zum Kodieren nutzen'),
                      subtitle: Text(Tools.encodersDetected
                          ? 'Erkannt: ${_encoderName(hwEnc)}'
                          : 'Hardware wird noch erkannt …'),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Abbrechen')),
        FilledButton(
          onPressed: () {
            widget.project.setFormat(format);
            _last
              ..codec = codec
              ..quality = quality
              ..hardware = hardware
              ..fastCopy = fastCopy;
            Navigator.pop(
              context,
              ExportSettings(
                codec: codec,
                quality: quality,
                hardware: hardware && hwAvailable,
                fastCopy: copy,
              ),
            );
          },
          child: const Text('Weiter …'),
        ),
      ],
    );
  }
}

/// Führt die Export-Jobs nacheinander aus und zeigt den Fortschritt.
class ExportProgressDialog extends StatefulWidget {
  final List<ExportJob> jobs;
  const ExportProgressDialog({super.key, required this.jobs});

  @override
  State<ExportProgressDialog> createState() => _ExportProgressDialogState();
}

class _ExportProgressDialogState extends State<ExportProgressDialog> {
  final proc = ExportProcess();
  int current = 0;
  double progress = 0;
  bool done = false;
  bool cancelled = false;
  String? error;
  final sw = Stopwatch();

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    sw.start();
    for (var i = 0; i < widget.jobs.length; i++) {
      setState(() {
        current = i;
        progress = 0;
      });
      try {
        await proc.run(widget.jobs[i], (v) {
          if (mounted) setState(() => progress = v);
        });
      } on ExportCancelled {
        if (mounted) setState(() => cancelled = true);
        return;
      } catch (e) {
        if (mounted) setState(() => error = e.toString().replaceFirst('Exception: ', ''));
        return;
      }
    }
    sw.stop();
    if (mounted) {
      setState(() {
        done = true;
        progress = 1;
      });
    }
  }

  String _eta() {
    final n = widget.jobs.length;
    final overall = (current + progress) / n;
    if (overall < 0.02) return '';
    final elapsed = sw.elapsed.inSeconds;
    final remaining = (elapsed / overall - elapsed).round();
    if (remaining < 1) return '';
    return ' · noch ca. ${remaining ~/ 60} min ${remaining % 60} s';
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.jobs.length;
    final job = widget.jobs[current];
    final overall = (current + progress) / n;
    final finished = done || cancelled || error != null;

    return AlertDialog(
      title: Text(done
          ? 'Export fertig'
          : cancelled
              ? 'Export abgebrochen'
              : error != null
                  ? 'Export fehlgeschlagen'
                  : 'Exportiere …'),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (error != null)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 260),
                child: SingleChildScrollView(child: SelectableText(error!)),
              )
            else ...[
              Text(n > 1 ? 'Clip ${current + 1} von $n: ${job.label}' : p.basename(job.output)),
              const SizedBox(height: 12),
              LinearProgressIndicator(value: done ? 1 : overall, minHeight: 8),
              const SizedBox(height: 8),
              Text(done
                  ? '${n > 1 ? '$n Dateien' : 'Datei'} gespeichert in ${p.dirname(job.output)} '
                      '(${sw.elapsed.inSeconds} s)'
                  : '${(overall * 100).toStringAsFixed(0)} %${_eta()}'),
            ],
          ],
        ),
      ),
      actions: [
        if (!finished)
          TextButton(
            onPressed: () => proc.cancel(),
            child: const Text('Abbrechen'),
          ),
        if (done)
          TextButton(
            onPressed: () {
              Process.run('explorer.exe', ['/select,', widget.jobs.last.output]);
            },
            child: const Text('Im Ordner zeigen'),
          ),
        if (finished)
          FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Schließen')),
      ],
    );
  }
}
