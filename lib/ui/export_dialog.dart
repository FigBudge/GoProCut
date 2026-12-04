import 'dart:async';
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


// ======================================================================
// Fortschritt
// ======================================================================

String _num(double v, int digits) => v.toStringAsFixed(digits).replaceAll('.', ',');

String _bytes(num b) {
  if (b >= 1024 * 1024 * 1024) return '${_num(b / (1024 * 1024 * 1024), 2)} GB';
  if (b >= 1024 * 1024) return '${_num(b / (1024 * 1024), 1)} MB';
  if (b >= 1024) return '${_num(b / 1024, 0)} KB';
  return '$b B';
}

String _bitrate(double kbps) =>
    kbps >= 1000 ? '${_num(kbps / 1000, 1)} Mbit/s' : '${_num(kbps, 0)} kbit/s';

String _clock(Duration d) {
  final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
}

/// Führt die Export-Jobs nacheinander aus und zeigt Fortschritt und Live-Statistiken.
class ExportProgressDialog extends StatefulWidget {
  final List<ExportJob> jobs;
  const ExportProgressDialog({super.key, required this.jobs});

  @override
  State<ExportProgressDialog> createState() => _ExportProgressDialogState();
}

class _ExportProgressDialogState extends State<ExportProgressDialog> with SingleTickerProviderStateMixin {
  final proc = ExportProcess();
  final sw = Stopwatch();
  late final AnimationController pulse =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))..repeat(reverse: true);
  Timer? ticker;

  int current = 0;
  ExportStats stats = ExportStats();
  bool done = false;
  bool cancelled = false;
  String? error;

  // Für die Zusammenfassung
  final List<double> _speeds = [];
  int finalBytes = 0;

  Duration get _totalMedia => widget.jobs.fold(Duration.zero, (a, j) => a + j.duration);

  /// Gesamtfortschritt, gewichtet nach Videolänge der Jobs.
  double get overall {
    final total = _totalMedia.inMicroseconds;
    if (total == 0) return done ? 1 : 0;
    var doneUs = 0;
    for (var i = 0; i < current && i < widget.jobs.length; i++) {
      doneUs += widget.jobs[i].duration.inMicroseconds;
    }
    final cur = current < widget.jobs.length ? widget.jobs[current].duration.inMicroseconds : 0;
    return ((doneUs + cur * stats.progress) / total).clamp(0.0, 1.0);
  }

  Duration? get remaining {
    final o = overall;
    if (o < 0.02 || done) return null;
    final elapsed = sw.elapsedMilliseconds;
    return Duration(milliseconds: (elapsed / o - elapsed).round());
  }

  @override
  void initState() {
    super.initState();
    ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && !done) setState(() {});
    });
    _run();
  }

  @override
  void dispose() {
    ticker?.cancel();
    pulse.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    sw.start();
    for (var i = 0; i < widget.jobs.length; i++) {
      setState(() {
        current = i;
        stats = ExportStats();
      });
      try {
        await proc.run(widget.jobs[i], (s) {
          if (s.speed > 0) _speeds.add(s.speed);
          if (mounted) setState(() => stats = s);
        });
      } on ExportCancelled {
        sw.stop();
        if (mounted) setState(() => cancelled = true);
        return;
      } catch (e) {
        sw.stop();
        if (mounted) setState(() => error = e.toString().replaceFirst('Exception: ', ''));
        return;
      }
    }
    sw.stop();
    var bytes = 0;
    for (final j in widget.jobs) {
      try {
        bytes += File(j.output).lengthSync();
      } catch (_) {}
    }
    ticker?.cancel();
    pulse.stop();
    if (mounted) {
      setState(() {
        finalBytes = bytes;
        done = true;
        current = widget.jobs.length - 1;
        stats.progress = 1;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final finished = done || cancelled || error != null;
    final accent = error != null
        ? cs.error
        : cancelled
            ? Colors.orange
            : done
                ? const Color(0xFF3DDC84)
                : cs.primary;

    return Dialog(
      backgroundColor: cs.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: SizedBox(
        width: 640,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(26, 24, 26, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _header(context, accent),
              const SizedBox(height: 18),
              if (error != null)
                _errorBox(context)
              else ...[
                _progress(context, accent),
                const SizedBox(height: 16),
                _chips(context),
                const SizedBox(height: 16),
                done ? _summary(context) : _liveStats(context),
              ],
              const SizedBox(height: 18),
              _actions(context, finished),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context, Color accent) {
    final cs = Theme.of(context).colorScheme;
    final n = widget.jobs.length;
    final job = widget.jobs[current];
    final title = error != null
        ? 'Export fehlgeschlagen'
        : cancelled
            ? 'Export abgebrochen'
            : done
                ? 'Export abgeschlossen'
                : n > 1
                    ? 'Exportiere ${job.label == 'Film' ? 'Film' : 'Clips'} …'
                    : 'Exportiere ${job.label == 'Film' ? 'Film' : job.label == 'Auswahl' ? 'Auswahl' : 'Clip'} …';
    final icon = error != null
        ? Icons.error_outline_rounded
        : cancelled
            ? Icons.cancel_outlined
            : done
                ? Icons.check_circle_rounded
                : Icons.movie_creation_outlined;

    return Row(
      children: [
        AnimatedBuilder(
          animation: pulse,
          builder: (context, child) => Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: accent.withValues(alpha: 0.14),
              boxShadow: [
                if (!done && error == null && !cancelled)
                  BoxShadow(
                    color: accent.withValues(alpha: 0.35 * pulse.value),
                    blurRadius: 18 * pulse.value + 2,
                    spreadRadius: 1,
                  ),
              ],
            ),
            child: Icon(icon, color: accent, size: 28),
          ),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
              const SizedBox(height: 2),
              Text(
                n > 1 && !done
                    ? 'Datei ${current + 1} von $n  ·  ${p.basename(job.output)}'
                    : n > 1
                        ? '$n Dateien in ${p.dirname(job.output)}'
                        : p.basename(job.output),
                style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13),
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
        if (error == null)
          Text(
            '${(overall * 100).floor()} %',
            style: TextStyle(
              fontSize: 34,
              fontWeight: FontWeight.w800,
              color: accent,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
      ],
    );
  }

  Widget _progress(BuildContext context, Color accent) {
    final cs = Theme.of(context).colorScheme;
    final job = widget.jobs[current];
    final n = widget.jobs.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: overall),
            duration: const Duration(milliseconds: 400),
            builder: (context, v, _) => LinearProgressIndicator(
              value: v,
              minHeight: 12,
              color: accent,
              backgroundColor: cs.surfaceContainerHighest,
            ),
          ),
        ),
        const SizedBox(height: 8),
        DefaultTextStyle.merge(
          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant, fontFeatures: const [FontFeature.tabularFigures()]),
          child: Row(
            children: [
              Text(done
                  ? 'Videolänge ${_clock(_totalMedia)}'
                  : 'Videozeit ${formatTime(stats.outTime, withFrames: true)} / ${formatTime(job.duration, withFrames: true)}'),
              if (n > 1 && !done) ...[
                const SizedBox(width: 12),
                Text('·  diese Datei ${(stats.progress * 100).floor()} %'),
              ],
              const Spacer(),
              if (stats.frame > 0) Text('Bild ${stats.frame}'),
            ],
          ),
        ),
      ],
    );
  }

  Widget _chips(BuildContext context) {
    final info = widget.jobs[current].info;
    if (info == null) return const SizedBox.shrink();
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        _chip(context, Icons.videocam_outlined, info.codec),
        _chip(context, info.gpu ? Icons.bolt_rounded : Icons.memory_rounded,
            info.gpu ? '${info.encoder} · GPU' : info.encoder,
            highlight: info.gpu),
        _chip(context, Icons.aspect_ratio_rounded, info.resolutionLabel),
        _chip(context, Icons.speed_rounded, info.fpsLabel),
        _chip(context, info.height > info.width ? Icons.stay_current_portrait : Icons.stay_current_landscape,
            info.format),
        if (info.clips > 1) _chip(context, Icons.view_timeline_outlined, '${info.clips} Clips'),
        if (info.music) _chip(context, Icons.music_note_rounded, 'mit Musik'),
        if (info.color) _chip(context, Icons.palette_outlined, 'Farbkorrektur'),
        _chip(context, Icons.graphic_eq_rounded, 'AAC 192 kbit/s'),
      ],
    );
  }

  Widget _chip(BuildContext context, IconData icon, String text, {bool highlight = false}) {
    final cs = Theme.of(context).colorScheme;
    final color = highlight ? const Color(0xFF76B900) : cs.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: highlight ? color.withValues(alpha: 0.6) : Colors.transparent),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 15, color: color),
        const SizedBox(width: 6),
        Text(text, style: TextStyle(fontSize: 12, color: highlight ? color : cs.onSurface)),
      ]),
    );
  }

  Widget _liveStats(BuildContext context) {
    final est = stats.estimatedSize;
    final rem = remaining;
    return _grid(context, [
      _Stat(Icons.rocket_launch_outlined, 'Tempo',
          stats.speed > 0 ? '${_num(stats.speed, 1)}×' : '–', 'schneller als Echtzeit'),
      _Stat(Icons.burst_mode_outlined, 'Verarbeitung', _procFps(), 'Bilder pro Sekunde'),
      _Stat(Icons.stacked_line_chart_rounded, 'Bitrate',
          stats.bitrateKbps > 0 ? _bitrate(stats.bitrateKbps) : '–', 'Video + Ton'),
      _Stat(Icons.save_outlined, 'Dateigröße', stats.sizeBytes > 0 ? _bytes(stats.sizeBytes) : '–',
          est != null ? '≈ ${_bytes(est)} am Ende' : 'wird berechnet …'),
      _Stat(Icons.timer_outlined, 'Verstrichen', _clock(sw.elapsed), 'seit Start'),
      _Stat(Icons.hourglass_bottom_rounded, 'Restzeit', rem != null ? '≈ ${_clock(rem)}' : '–',
          rem != null ? 'fertig ca. ${_eta(rem)}' : 'wird geschätzt …'),
    ]);
  }

  /// FFmpeg meldet anfangs oft fps=0 – dann aus Tempo × Bildrate des Videos schätzen.
  String _procFps() {
    if (stats.fps > 0) return '${_num(stats.fps, 0)} fps';
    final info = widget.jobs[current].info;
    if (stats.speed > 0 && info != null) return '≈ ${_num(stats.speed * info.fps, 0)} fps';
    return '–';
  }

  String _eta(Duration rem) {
    final t = DateTime.now().add(rem);
    return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')} Uhr';
  }

  Widget _summary(BuildContext context) {
    final media = _totalMedia;
    final secs = sw.elapsedMilliseconds / 1000;
    final factor = secs > 0 ? media.inMilliseconds / 1000 / secs : 0.0;
    final avgBitrate = media.inMilliseconds > 0 ? finalBytes * 8 / (media.inMilliseconds / 1000) / 1000 : 0.0;
    final peak = _speeds.isEmpty ? 0.0 : _speeds.reduce((a, b) => a > b ? a : b);
    return _grid(context, [
      _Stat(Icons.save_rounded, 'Dateigröße', _bytes(finalBytes),
          widget.jobs.length > 1 ? '${widget.jobs.length} Dateien' : 'MP4'),
      _Stat(Icons.movie_outlined, 'Videolänge', _clock(media), formatTime(media, withFrames: true)),
      _Stat(Icons.timer_outlined, 'Exportdauer', _clock(sw.elapsed), '${_num(secs, 1)} Sekunden'),
      _Stat(Icons.rocket_launch_outlined, 'Ø Tempo', '${_num(factor, 1)}×',
          peak > 0 ? 'Spitze ${_num(peak, 1)}×' : 'schneller als Echtzeit'),
      _Stat(Icons.stacked_line_chart_rounded, 'Ø Bitrate', _bitrate(avgBitrate), 'Video + Ton'),
      _Stat(Icons.folder_open_outlined, 'Gespeichert in', p.basename(p.dirname(widget.jobs.last.output)),
          p.dirname(widget.jobs.last.output)),
    ]);
  }

  Widget _grid(BuildContext context, List<_Stat> items) {
    final cs = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (context, box) {
      const gap = 10.0;
      final w = (box.maxWidth - 2 * gap) / 3;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final s in items)
            Container(
              width: w,
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                color: cs.surfaceContainer,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.35)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Icon(s.icon, size: 14, color: cs.primary),
                    const SizedBox(width: 6),
                    Text(s.label.toUpperCase(),
                        style: TextStyle(
                            fontSize: 10, letterSpacing: 0.8, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant)),
                  ]),
                  const SizedBox(height: 6),
                  Text(s.value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 19, fontWeight: FontWeight.w700, fontFeatures: [FontFeature.tabularFigures()])),
                  const SizedBox(height: 2),
                  Text(s.sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                ],
              ),
            ),
        ],
      );
    });
  }

  Widget _errorBox(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      constraints: const BoxConstraints(maxHeight: 260),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: cs.errorContainer.withValues(alpha: 0.25), borderRadius: BorderRadius.circular(10)),
      child: SingleChildScrollView(child: SelectableText(error!, style: const TextStyle(fontSize: 12))),
    );
  }

  Widget _actions(BuildContext context, bool finished) {
    final last = widget.jobs.last.output;
    return Row(
      children: [
        if (!finished)
          Text('Läuft mit voller Leistung – gleich geschafft.',
              style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant)),
        const Spacer(),
        if (!finished)
          OutlinedButton.icon(
            onPressed: () => proc.cancel(),
            icon: const Icon(Icons.stop_rounded, size: 18),
            label: const Text('Abbrechen'),
          ),
        if (done) ...[
          TextButton.icon(
            onPressed: () => Process.run('explorer.exe', ['/select,', last]),
            icon: const Icon(Icons.folder_open_outlined, size: 18),
            label: const Text('Im Ordner zeigen'),
          ),
          const SizedBox(width: 6),
          if (widget.jobs.length == 1)
            TextButton.icon(
              onPressed: () => Process.run('explorer.exe', [last]),
              icon: const Icon(Icons.play_circle_outline_rounded, size: 18),
              label: const Text('Abspielen'),
            ),
          const SizedBox(width: 6),
        ],
        if (finished) FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Schließen')),
      ],
    );
  }
}

class _Stat {
  final IconData icon;
  final String label, value, sub;
  const _Stat(this.icon, this.label, this.value, this.sub);
}
