import 'package:flutter/material.dart';

import '../models.dart';
import '../preview_engine.dart';

class Inspector extends StatelessWidget {
  final Project project;
  final PreviewEngine engine;
  final void Function(Clip) onExportClip;
  final Future<void> Function({required bool combined}) onExportSelection;
  final VoidCallback onPickMusic;
  final VoidCallback onDelete;

  const Inspector({
    super.key,
    required this.project,
    required this.engine,
    required this.onExportClip,
    required this.onExportSelection,
    required this.onPickMusic,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      color: cs.surfaceContainerLow,
      child: ListenableBuilder(
        listenable: project,
        builder: (context, _) {
          final clip = project.selectedClip;
          final multi = project.selectedClips;
          Widget child;
          if (multi.length > 1) {
            child = _MultiInspector(
                clips: multi, project: project, onExport: onExportSelection, onDelete: onDelete);
          } else if (clip != null) {
            child = _ClipInspector(
                key: ValueKey(clip.id),
                clip: clip,
                project: project,
                engine: engine,
                onExport: () => onExportClip(clip),
                onDelete: onDelete);
          } else if (project.selectedMusic != null) {
            child = _MusicInspector(
                key: ValueKey(project.selectedMusic!.id),
                music: project.selectedMusic!,
                project: project,
                engine: engine,
                onAdd: onPickMusic,
                onDelete: onDelete);
          } else {
            child = _Overview(project: project, onPickMusic: onPickMusic);
          }
          return SingleChildScrollView(padding: const EdgeInsets.all(16), child: child);
        },
      ),
    );
  }
}

Widget _sectionTitle(BuildContext context, String text, {Widget? trailing}) {
  final cs = Theme.of(context).colorScheme;
  return Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 6),
    child: Row(
      children: [
        Text(text.toUpperCase(),
            style: TextStyle(
                fontSize: 11, letterSpacing: 1.1, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant)),
        const Spacer(),
        if (trailing != null) trailing,
      ],
    ),
  );
}

/// Slider mit Beschriftung, Wert und Doppelklick zum Zurücksetzen.
class LabeledSlider extends StatelessWidget {
  final String label;
  final double value;
  final double min, max;
  final double resetValue;
  final String Function(double) format;
  final VoidCallback onStart;
  final ValueChanged<double> onChanged;

  const LabeledSlider({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onStart,
    required this.onChanged,
    this.resetValue = 0,
    String Function(double)? format,
  }) : format = format ?? _defaultFormat;

  static String _defaultFormat(double v) => v > 0 ? '+${v.round()}' : '${v.round()}';

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(label, style: const TextStyle(fontSize: 13)),
            const Spacer(),
            GestureDetector(
              onDoubleTap: () {
                onStart();
                onChanged(resetValue);
              },
              child: Tooltip(
                message: 'Doppelklick: zurücksetzen',
                child: Text(format(value),
                    style: TextStyle(
                        fontSize: 12,
                        color: value == resetValue ? cs.onSurfaceVariant : cs.primary,
                        fontFeatures: const [FontFeature.tabularFigures()])),
              ),
            ),
          ],
        ),
        SizedBox(
          height: 28,
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            onChangeStart: (_) => onStart(),
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }
}

class _ClipInspector extends StatelessWidget {
  final Clip clip;
  final Project project;
  final PreviewEngine engine;
  final VoidCallback onExport;
  final VoidCallback onDelete;

  const _ClipInspector({
    super.key,
    required this.clip,
    required this.project,
    required this.engine,
    required this.onExport,
    required this.onDelete,
  });

  void _apply(void Function(ColorGrade g) f) {
    f(clip.color);
    project.changed();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final info = clip.info;
    final g = clip.color;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(clip.name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        Text(
          '${info.width}×${info.height} · ${info.fps.toStringAsFixed(info.fps % 1 == 0 ? 0 : 2)} fps · '
          '${info.codec.toUpperCase()}${clip.proxyPath != null ? ' · Proxy ✓' : ''}',
          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
        ),
        _sectionTitle(context, 'Schnitt'),
        _row('Anfang', formatTime(clip.inPoint, withFrames: true)),
        _row('Ende', formatTime(clip.outPoint, withFrames: true)),
        _row('Länge', formatTime(clip.length, withFrames: true)),
        _row('Original', formatTime(clip.sourceDuration, withFrames: true)),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => engine.mode == PreviewMode.source && engine.sourceClip?.id == clip.id
                    ? engine.exitSource()
                    : engine.openSource(clip),
                icon: const Icon(Icons.open_in_full_rounded, size: 16),
                label: Text(engine.mode == PreviewMode.source && engine.sourceClip?.id == clip.id
                    ? 'Zur Timeline'
                    : 'Quelle öffnen'),
              ),
            ),
            const SizedBox(width: 8),
            Tooltip(
              message: 'Schnitt zurücksetzen (ganze Datei)',
              child: OutlinedButton(
                onPressed: () {
                  project.checkpoint();
                  clip.inPoint = Duration.zero;
                  clip.outPoint = clip.sourceDuration;
                  project.changed();
                },
                child: const Icon(Icons.restart_alt_rounded, size: 18),
              ),
            ),
          ],
        ),
        if (project.format == OutputFormat.portraitCrop) ...[
          _sectionTitle(context, 'Bildausschnitt (Hochformat)'),
          LabeledSlider(
            label: 'Links  ←  →  Rechts',
            value: clip.cropX * 100,
            min: -100,
            max: 100,
            format: (v) => v.round() == 0 ? 'Mitte' : (v < 0 ? '${(-v).round()} % links' : '${v.round()} % rechts'),
            onStart: project.checkpoint,
            onChanged: (v) {
              clip.cropX = v / 100;
              project.changed();
            },
          ),
          Text('Tipp: Du kannst den Ausschnitt auch direkt in der Vorschau mit der Maus verschieben.',
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
        ],
        _sectionTitle(context, 'Ton'),
        LabeledSlider(
          label: 'Originalton',
          value: clip.volume * 100,
          min: 0,
          max: 150,
          resetValue: 100,
          format: (v) => v == 0 ? 'stumm' : '${v.round()} %',
          onStart: project.checkpoint,
          onChanged: (v) {
            clip.volume = v / 100;
            project.changed();
          },
        ),
        _sectionTitle(
          context,
          'Farbe',
          trailing: g.isNeutral
              ? null
              : TextButton(
                  onPressed: () {
                    project.checkpoint();
                    _apply((g) => g.reset());
                  },
                  child: const Text('Zurücksetzen'),
                ),
        ),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final preset in _presets)
              ActionChip(
                label: Text(preset.$1),
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  project.checkpoint();
                  _apply((g) {
                    g.brightness = preset.$2.brightness;
                    g.contrast = preset.$2.contrast;
                    g.saturation = preset.$2.saturation;
                    g.gamma = preset.$2.gamma;
                  });
                },
              ),
          ],
        ),
        const SizedBox(height: 10),
        LabeledSlider(
          label: 'Helligkeit',
          value: g.brightness,
          min: -50,
          max: 50,
          onStart: project.checkpoint,
          onChanged: (v) => _apply((g) => g.brightness = v.roundToDouble()),
        ),
        LabeledSlider(
          label: 'Kontrast',
          value: g.contrast,
          min: -50,
          max: 50,
          onStart: project.checkpoint,
          onChanged: (v) => _apply((g) => g.contrast = v.roundToDouble()),
        ),
        LabeledSlider(
          label: 'Sättigung',
          value: g.saturation,
          min: -100,
          max: 100,
          onStart: project.checkpoint,
          onChanged: (v) => _apply((g) => g.saturation = v.roundToDouble()),
        ),
        LabeledSlider(
          label: 'Gamma (Mitteltöne)',
          value: g.gamma,
          min: -50,
          max: 50,
          onStart: project.checkpoint,
          onChanged: (v) => _apply((g) => g.gamma = v.roundToDouble()),
        ),
        const SizedBox(height: 4),
        TextButton.icon(
          onPressed: project.clips.length < 2
              ? null
              : () {
                  project.checkpoint();
                  for (final c in project.clips) {
                    c.color = g.copy();
                  }
                  project.changed();
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                      content: Text('Farbe auf alle Clips übertragen'),
                      behavior: SnackBarBehavior.floating,
                      width: 400));
                },
          icon: const Icon(Icons.copy_all_rounded, size: 18),
          label: const Text('Farbe auf alle Clips anwenden'),
        ),
        const Divider(height: 28),
        FilledButton.tonalIcon(
          onPressed: onExport,
          icon: const Icon(Icons.file_upload_outlined, size: 18),
          label: const Text('Diesen Clip exportieren'),
        ),
        const SizedBox(height: 8),
        TextButton.icon(
          onPressed: onDelete,
          style: TextButton.styleFrom(foregroundColor: cs.error),
          icon: const Icon(Icons.delete_outline_rounded, size: 18),
          label: const Text('Aus Timeline entfernen (Entf)'),
        ),
      ],
    );
  }

  static final _presets = <(String, ColorGrade)>[
    ('Neutral', ColorGrade()),
    ('Kräftig', ColorGrade(contrast: 12, saturation: 25)),
    ('Hell', ColorGrade(brightness: 5, gamma: 12)),
    ('Kino', ColorGrade(contrast: 18, saturation: -15, gamma: -6)),
    ('Schwarzweiß', ColorGrade(contrast: 15, saturation: -100)),
  ];

  Widget _row(String a, String b) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(children: [
          SizedBox(width: 80, child: Text(a, style: const TextStyle(fontSize: 13))),
          Text(b, style: const TextStyle(fontSize: 13, fontFeatures: [FontFeature.tabularFigures()])),
        ]),
      );
}

class _MultiInspector extends StatelessWidget {
  final List<Clip> clips;
  final Project project;
  final Future<void> Function({required bool combined}) onExport;
  final VoidCallback onDelete;

  const _MultiInspector({
    required this.clips,
    required this.project,
    required this.onExport,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final total = clips.fold(Duration.zero, (Duration a, c) => a + c.length);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('${clips.length} Clips ausgewählt',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        Text('Zusammen ${formatTime(total, withFrames: true)} · Format: ${project.format.label}',
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
        const SizedBox(height: 12),
        for (final c in clips)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(children: [
              Icon(Icons.movie_outlined, size: 16, color: cs.primary),
              const SizedBox(width: 6),
              Expanded(child: Text(c.name, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13))),
              Text(formatTime(c.length), style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            ]),
          ),
        _sectionTitle(context, 'Export'),
        FilledButton.tonalIcon(
          onPressed: () => onExport(combined: false),
          icon: const Icon(Icons.burst_mode_outlined, size: 18),
          label: const Text('Einzeln exportieren'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () => onExport(combined: true),
          icon: const Icon(Icons.merge_type_rounded, size: 18),
          label: const Text('Als ein Video exportieren'),
        ),
        const Divider(height: 28),
        TextButton.icon(
          onPressed: () {
            final src = project.clips.firstWhere((c) => c.id == project.selectedClipId,
                orElse: () => clips.first);
            project.checkpoint();
            for (final c in clips) {
              c.color = src.color.copy();
            }
            project.changed();
          },
          icon: const Icon(Icons.palette_outlined, size: 18),
          label: const Text('Farbe vom zuletzt geklickten übernehmen'),
        ),
        TextButton.icon(
          onPressed: onDelete,
          style: TextButton.styleFrom(foregroundColor: cs.error),
          icon: const Icon(Icons.delete_outline_rounded, size: 18),
          label: const Text('Auswahl entfernen (Entf)'),
        ),
        const SizedBox(height: 8),
        Text('Strg+Klick fügt Clips hinzu oder entfernt sie, Strg+A wählt alle.',
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
      ],
    );
  }
}

class _MusicInspector extends StatelessWidget {
  final MusicTrack music;
  final Project project;
  final PreviewEngine engine;
  final VoidCallback onAdd;
  final VoidCallback onDelete;

  const _MusicInspector({
    super.key,
    required this.music,
    required this.project,
    required this.engine,
    required this.onAdd,
    required this.onDelete,
  });

  String _secs(double v) => '${v.toStringAsFixed(1).replaceAll('.', ',')} s';

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final m = music;
    final (prevEnd, nextStart) = project.musicNeighbors(m.id);
    final lenS = m.length.inMilliseconds / 1000.0;
    final maxFade = (lenS / 2).clamp(0.5, 15.0);
    // Startposition: zwischen vorigem Stück und nächstem Stück
    final minOff = prevEnd.inMilliseconds / 1000.0;
    final maxOffD = nextStart != null
        ? (nextStart - m.length)
        : (project.totalDuration > Duration.zero ? project.totalDuration : m.offset + const Duration(seconds: 60));
    final maxOff = maxOffD.inMilliseconds / 1000.0;
    // Ausschnitt im Song verschieben (Länge bleibt)
    final maxShift = (m.duration - m.length).inMilliseconds / 1000.0;
    final ph = engine.playhead.value;
    final canSplit = m.covers(ph) && ph - m.offset > const Duration(milliseconds: 200) && m.end - ph > const Duration(milliseconds: 200);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          Icon(Icons.music_note_rounded, color: Colors.purple.shade200),
          const SizedBox(width: 8),
          Expanded(
            child: Text(m.name,
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis),
          ),
        ]),
        const SizedBox(height: 4),
        Text('Im Song ${formatTime(m.songStart)} – ${formatTime(m.songEnd)} · Länge ${formatTime(m.length)} '
            '(Song ${formatTime(m.duration)})',
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
        _sectionTitle(context, 'Lautstärke'),
        LabeledSlider(
          label: 'Lautstärke',
          value: m.volume * 100,
          min: 0,
          max: 150,
          resetValue: 80,
          format: (v) => v == 0 ? 'stumm' : '${v.round()} %',
          onStart: project.checkpoint,
          onChanged: (v) {
            m.volume = v / 100;
            project.changed();
          },
        ),
        LabeledSlider(
          label: 'Einblenden',
          value: (m.fadeIn.inMilliseconds / 1000.0).clamp(0, maxFade),
          min: 0,
          max: maxFade,
          format: (v) => v < 0.05 ? 'aus' : _secs(v),
          onStart: project.checkpoint,
          onChanged: (v) {
            m.fadeIn = Duration(milliseconds: (v * 1000).round());
            project.changed();
          },
        ),
        LabeledSlider(
          label: 'Ausblenden',
          value: (m.fadeOut.inMilliseconds / 1000.0).clamp(0, maxFade),
          min: 0,
          max: maxFade,
          format: (v) => v < 0.05 ? 'aus' : _secs(v),
          onStart: project.checkpoint,
          onChanged: (v) {
            m.fadeOut = Duration(milliseconds: (v * 1000).round());
            project.changed();
          },
        ),
        Row(children: [
          Expanded(
            child: Text(
              m.points.isEmpty
                  ? 'Lautstärkekurve: keine Punkte'
                  : 'Lautstärkekurve: ${m.points.length} Punkt${m.points.length == 1 ? '' : 'e'}',
              style: const TextStyle(fontSize: 13),
            ),
          ),
          if (m.points.isNotEmpty)
            TextButton(
              onPressed: () {
                project.checkpoint();
                m.points.clear();
                project.changed();
              },
              child: const Text('Zurücksetzen'),
            ),
        ]),
        Text('Doppelklick auf die Musik in der Timeline setzt einen Punkt (Höhe = Lautstärke). '
            'Punkte ziehen zum Verschieben, Doppelklick auf einen Punkt entfernt ihn. '
            'Die weißen Griffe an den oberen Ecken stellen das Ein-/Ausblenden ein.',
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
        _sectionTitle(context, 'Position & Ausschnitt'),
        if (maxOff > minOff)
          LabeledSlider(
            label: 'Startet im Film bei',
            value: (m.offset.inMilliseconds / 1000.0).clamp(minOff, maxOff),
            min: minOff,
            max: maxOff,
            resetValue: minOff,
            format: (v) => formatTime(Duration(milliseconds: (v * 1000).round())),
            onStart: project.checkpoint,
            onChanged: (v) {
              m.offset = Duration(milliseconds: (v * 1000).round());
              project.changed();
            },
          ),
        if (maxShift > 0.1)
          LabeledSlider(
            label: 'Stelle im Song',
            value: (m.songStart.inMilliseconds / 1000.0).clamp(0, maxShift),
            min: 0,
            max: maxShift,
            format: (v) => 'ab ${formatTime(Duration(milliseconds: (v * 1000).round()))}',
            onStart: project.checkpoint,
            onChanged: (v) {
              final len = m.length;
              m.songStart = Duration(milliseconds: (v * 1000).round());
              m.songEnd = m.songStart + len;
              project.changed();
            },
          ),
        Text('Zuschneiden: Ränder des Musikstücks in der Timeline ziehen.',
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
        const Divider(height: 28),
        OutlinedButton.icon(
          onPressed: canSplit ? () => project.splitMusic(engine.playhead.value) : null,
          icon: const Icon(Icons.content_cut_rounded, size: 18),
          label: const Text('Am Playhead teilen (S)'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: onAdd,
          icon: const Icon(Icons.add, size: 18),
          label: const Text('Weitere Musik hinzufügen'),
        ),
        const SizedBox(height: 8),
        TextButton.icon(
          onPressed: onDelete,
          style: TextButton.styleFrom(foregroundColor: cs.error),
          icon: const Icon(Icons.delete_outline_rounded, size: 18),
          label: const Text('Musikstück entfernen (Entf)'),
        ),
      ],
    );
  }
}

class _Overview extends StatelessWidget {
  final Project project;
  final VoidCallback onPickMusic;
  const _Overview({required this.project, required this.onPickMusic});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tips = const [
      ('Leertaste', 'Abspielen / Pause'),
      ('← →', 'Bild für Bild'),
      ('Strg+← →', '10 Sekunden springen'),
      ('I / O', 'Anfang / Ende setzen'),
      ('S', 'Clip teilen'),
      ('Entf', 'Clip entfernen'),
      ('Enter', 'Quelle öffnen / schließen'),
      ('Strg+Klick', 'Mehrere Clips auswählen'),
      ('Strg+A', 'Alle Clips auswählen'),
      ('Strg+Z', 'Rückgängig'),
      ('Strg+Mausrad', 'Timeline zoomen'),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Projekt', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Text('${project.clips.length} Clip(s) · ${formatTime(project.totalDuration)}',
            style: TextStyle(color: cs.onSurfaceVariant)),
        if (!project.hasMusic) ...[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: onPickMusic,
            icon: const Icon(Icons.music_note_outlined, size: 18),
            label: const Text('Musik hinterlegen'),
          ),
        ],
        _sectionTitle(context, 'So geht\'s'),
        Text(
          '1. GoPro-Videos hineinziehen\n'
          '2. Clip anklicken → Anfang/Ende setzen oder Ränder in der Timeline ziehen\n'
          '3. Reihenfolge per Drag & Drop ändern\n'
          '4. Optional Farbe & Musik\n'
          '5. Exportieren',
          style: TextStyle(fontSize: 13, height: 1.5, color: cs.onSurface),
        ),
        _sectionTitle(context, 'Tastenkürzel'),
        for (final t in tips)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(children: [
              Container(
                width: 104,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                child: Text(t.$1,
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: cs.primary)),
              ),
              Expanded(child: Text(t.$2, style: const TextStyle(fontSize: 12))),
            ]),
          ),
      ],
    );
  }
}
