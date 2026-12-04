import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../models.dart';
import '../preview_engine.dart';

class PreviewPanel extends StatelessWidget {
  final PreviewEngine engine;
  final Project project;
  final VoidCallback onSetIn;
  final VoidCallback onSetOut;
  final VoidCallback onSplit;
  final VoidCallback onImport;

  const PreviewPanel({
    super.key,
    required this.engine,
    required this.project,
    required this.onSetIn,
    required this.onSetOut,
    required this.onSplit,
    required this.onImport,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    // Die Videotexturen werden nur einmal gebaut; neu aufgebaut wird nur,
    // wenn das aktive Deck wechselt.
    final videos = [
      for (final d in engine.decks)
        Video(
          controller: d.controller,
          controls: NoVideoControls,
          fill: Colors.black,
          fit: BoxFit.contain,
        ),
    ];

    return ListenableBuilder(
      listenable: Listenable.merge([engine, project]),
      builder: (context, _) {
        final isSource = engine.mode == PreviewMode.source;
        final empty = project.clips.isEmpty;
        return Column(
          children: [
            Expanded(
              child: Container(
                color: Colors.black,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    IndexedStack(index: engine.active, sizing: StackFit.expand, children: videos),
                    if (empty) _placeholder(context),
                    if (!empty && project.format == OutputFormat.portraitCrop && engine.currentClip != null)
                      Positioned.fill(child: _PortraitCropOverlay(clip: engine.currentClip!, project: project)),
                    if (!empty)
                      Positioned(
                        left: 12,
                        top: 10,
                        child: _badge(
                          context,
                          isSource
                              ? 'QUELLE · ${engine.sourceClip?.name ?? ''}'
                              : 'TIMELINE${engine.currentClip != null ? ' · ${engine.currentClip!.name}' : ''}',
                          isSource ? Colors.orange : cs.primary,
                        ),
                      ),
                    if (!empty)
                      Positioned(
                        right: 12,
                        top: 10,
                        child: Row(children: [
                          if (project.format.isPortrait) ...[
                            _badge(context,
                                project.format == OutputFormat.portraitCrop ? 'HOCH 9:16' : 'HOCH 9:16 · RAND',
                                Colors.amber),
                            const SizedBox(width: 6),
                          ],
                          if (engine.currentClip?.proxyPath != null && engine.useProxy)
                            _badge(context, 'PROXY', Colors.white38),
                        ]),
                      ),
                  ],
                ),
              ),
            ),
            if (isSource && engine.sourceClip != null)
              SourceScrubber(engine: engine, clip: engine.sourceClip!),
            _transport(context, isSource, empty),
          ],
        );
      },
    );
  }

  Widget _placeholder(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.video_call_outlined, size: 64, color: cs.onSurfaceVariant),
          const SizedBox(height: 12),
          const Text('GoPro-Videos hierher ziehen', style: TextStyle(fontSize: 18)),
          const SizedBox(height: 4),
          Text('Einzelne Dateien oder den ganzen DCIM-Ordner – Kapitel werden automatisch sortiert.',
              style: TextStyle(color: cs.onSurfaceVariant)),
          const SizedBox(height: 16),
          FilledButton.tonalIcon(
            onPressed: onImport,
            icon: const Icon(Icons.video_library_outlined),
            label: const Text('Videos auswählen'),
          ),
        ],
      ),
    );
  }

  Widget _badge(BuildContext context, String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: Colors.black54,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: color.withValues(alpha: 0.7)),
        ),
        child: Text(text,
            style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w600, letterSpacing: 0.6)),
      );

  Widget _transport(BuildContext context, bool isSource, bool empty) {
    final cs = Theme.of(context).colorScheme;
    final sel = project.selectedClip;
    return Container(
      height: 52,
      color: cs.surfaceContainerLow,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          SegmentedButton<PreviewMode>(
            showSelectedIcon: false,
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            segments: [
              const ButtonSegment(
                value: PreviewMode.timeline,
                label: Text('Timeline'),
                tooltip: 'Den ganzen Film abspielen',
              ),
              ButtonSegment(
                value: PreviewMode.source,
                label: const Text('Clip-Quelle'),
                tooltip: 'Ganze Originaldatei des ausgewählten Clips ansehen und Anfang/Ende setzen (Enter)',
                enabled: sel != null || isSource,
              ),
            ],
            selected: {engine.mode},
            onSelectionChanged: (s) {
              if (s.first == PreviewMode.source && sel != null) {
                engine.openSource(sel);
              } else if (s.first == PreviewMode.timeline) {
                engine.exitSource();
              }
            },
          ),
          const Spacer(),
          IconButton(
            tooltip: 'Zum Anfang (Pos1)',
            onPressed: empty ? null : engine.jumpToStart,
            icon: const Icon(Icons.skip_previous_rounded),
          ),
          IconButton(
            tooltip: '10 Sekunden zurück (Strg+←)',
            onPressed: empty ? null : () => engine.skip(const Duration(seconds: -10)),
            icon: const Icon(Icons.replay_10_rounded),
          ),
          IconButton(
            tooltip: 'Ein Bild zurück (←, Umschalt+← = 10 Bilder)',
            onPressed: empty ? null : () => engine.step(-1),
            icon: const Icon(Icons.chevron_left_rounded),
          ),
          IconButton.filled(
            tooltip: 'Abspielen / Pause (Leertaste)',
            onPressed: empty ? null : engine.togglePlay,
            iconSize: 28,
            icon: Icon(engine.playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
          ),
          IconButton(
            tooltip: 'Ein Bild vor (→)',
            onPressed: empty ? null : () => engine.step(1),
            icon: const Icon(Icons.chevron_right_rounded),
          ),
          IconButton(
            tooltip: '10 Sekunden vor (Strg+→)',
            onPressed: empty ? null : () => engine.skip(const Duration(seconds: 10)),
            icon: const Icon(Icons.forward_10_rounded),
          ),
          IconButton(
            tooltip: 'Zum Ende (Ende)',
            onPressed: empty ? null : engine.jumpToEnd,
            icon: const Icon(Icons.skip_next_rounded),
          ),
          const SizedBox(width: 12),
          ValueListenableBuilder<Duration>(
            valueListenable: isSource ? engine.sourcePos : engine.playhead,
            builder: (context, t, _) {
              final total = isSource
                  ? (engine.sourceClip?.sourceDuration ?? Duration.zero)
                  : project.totalDuration;
              return Text(
                '${formatTime(t, withFrames: true)} / ${formatTime(total, withFrames: true)}',
                style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()], fontSize: 13),
              );
            },
          ),
          const Spacer(),
          Tooltip(
            message: 'Anfang des Clips auf die aktuelle Position setzen (I)',
            child: TextButton.icon(
              onPressed: empty ? null : onSetIn,
              icon: const Icon(Icons.first_page_rounded, size: 20),
              label: const Text('Anfang'),
            ),
          ),
          Tooltip(
            message: 'Ende des Clips auf die aktuelle Position setzen (O)',
            child: TextButton.icon(
              onPressed: empty ? null : onSetOut,
              icon: const Icon(Icons.last_page_rounded, size: 20),
              label: const Text('Ende'),
            ),
          ),
          Tooltip(
            message: 'Clip an der aktuellen Position teilen (S)',
            child: TextButton.icon(
              onPressed: empty ? null : onSplit,
              icon: const Icon(Icons.content_cut_rounded, size: 18),
              label: const Text('Teilen'),
            ),
          ),
          const SizedBox(width: 4),
          Tooltip(
            message: 'GoPro-Proxydateien (.LRV) für eine flüssige Vorschau nutzen.\n'
                'Der Export verwendet immer die Originaldateien.',
            child: FilterChip(
              label: const Text('Proxy'),
              selected: engine.useProxy,
              onSelected: engine.setUseProxy,
              visualDensity: VisualDensity.compact,
            ),
          ),
        ],
      ),
    );
  }
}

/// Scrubber über die gesamte Quelldatei mit markiertem Anfang/Ende.
class SourceScrubber extends StatelessWidget {
  final PreviewEngine engine;
  final Clip clip;
  const SourceScrubber({super.key, required this.engine, required this.clip});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      color: cs.surfaceContainerLowest,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
      child: Column(
        children: [
          LayoutBuilder(builder: (context, box) {
            final w = box.maxWidth;
            final total = clip.sourceDuration.inMicroseconds.toDouble().clamp(1, double.infinity);
            void seek(double x) {
              final f = (x / w).clamp(0.0, 1.0);
              engine.seekSource(Duration(microseconds: (f * total).round()));
            }

            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) {
                engine.pause();
                seek(d.localPosition.dx);
              },
              onHorizontalDragStart: (d) {
                engine.pause();
                seek(d.localPosition.dx);
              },
              onHorizontalDragUpdate: (d) => seek(d.localPosition.dx),
              child: SizedBox(
                height: 28,
                child: ValueListenableBuilder<Duration>(
                  valueListenable: engine.sourcePos,
                  builder: (context, pos, _) => CustomPaint(
                    size: Size(w, 28),
                    painter: _ScrubPainter(
                      inF: clip.inPoint.inMicroseconds / total,
                      outF: clip.outPoint.inMicroseconds / total,
                      posF: pos.inMicroseconds / total,
                      accent: cs.primary,
                    ),
                  ),
                ),
              ),
            );
          }),
          const SizedBox(height: 4),
          DefaultTextStyle(
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            child: Row(
              children: [
                Text('Anfang ${formatTime(clip.inPoint, withFrames: true)}'),
                const SizedBox(width: 16),
                Text('Ende ${formatTime(clip.outPoint, withFrames: true)}'),
                const SizedBox(width: 16),
                Text('Länge ${formatTime(clip.length, withFrames: true)}'),
                const Spacer(),
                const Text('I = Anfang · O = Ende · Esc = zurück zur Timeline'),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ScrubPainter extends CustomPainter {
  final double inF, outF, posF;
  final Color accent;
  _ScrubPainter({required this.inF, required this.outF, required this.posF, required this.accent});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final barTop = 8.0, barH = 12.0;
    final bg = RRect.fromRectAndRadius(Rect.fromLTWH(0, barTop, w, barH), const Radius.circular(3));
    canvas.drawRRect(bg, Paint()..color = const Color(0xFF2A2F36));
    final sel = Rect.fromLTRB(inF * w, barTop, outF * w, barTop + barH);
    canvas.drawRect(sel, Paint()..color = accent.withValues(alpha: 0.55));
    final edge = Paint()
      ..color = accent
      ..strokeWidth = 3;
    canvas.drawLine(Offset(inF * w, barTop - 4), Offset(inF * w, barTop + barH + 4), edge);
    canvas.drawLine(Offset(outF * w, barTop - 4), Offset(outF * w, barTop + barH + 4), edge);
    final x = posF.clamp(0.0, 1.0) * w;
    canvas.drawLine(Offset(x, 0), Offset(x, size.height),
        Paint()
          ..color = Colors.redAccent
          ..strokeWidth = 2);
    canvas.drawCircle(Offset(x, barTop + barH / 2), 5, Paint()..color = Colors.redAccent);
  }

  @override
  bool shouldRepaint(_ScrubPainter o) =>
      o.inF != inF || o.outF != outF || o.posF != posF || o.accent != accent;
}


/// Zeigt im Hochformat den 9:16-Ausschnitt; per Maus horizontal verschiebbar.
class _PortraitCropOverlay extends StatelessWidget {
  final Clip clip;
  final Project project;
  const _PortraitCropOverlay({required this.clip, required this.project});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final iw = clip.info.width.toDouble(), ih = clip.info.height.toDouble();
      if (iw <= 0 || ih <= 0) return const SizedBox();
      final scale = (box.maxWidth / iw) < (box.maxHeight / ih) ? box.maxWidth / iw : box.maxHeight / ih;
      final vw = iw * scale, vh = ih * scale;
      final video = Rect.fromLTWH((box.maxWidth - vw) / 2, (box.maxHeight - vh) / 2, vw, vh);
      final fw = vw < vh * 9 / 16 ? vw : vh * 9 / 16;
      final fh = vh < vw * 16 / 9 ? vh : vw * 16 / 9;
      final slack = (vw - fw) / 2;
      final frame = Rect.fromLTWH(
          video.left + slack * (1 + clip.cropX.clamp(-1.0, 1.0)), video.top + (vh - fh) / 2, fw, fh);

      return MouseRegion(
        cursor: SystemMouseCursors.resizeLeftRight,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: (_) => project.checkpoint(),
          onHorizontalDragUpdate: (d) {
            if (slack <= 0) return;
            clip.cropX = (clip.cropX + d.delta.dx / slack).clamp(-1.0, 1.0);
            project.changed();
          },
          onDoubleTap: () {
            project.checkpoint();
            clip.cropX = 0;
            project.changed();
          },
          child: CustomPaint(painter: _CropPainter(video, frame)),
        ),
      );
    });
  }
}

class _CropPainter extends CustomPainter {
  final Rect video, frame;
  _CropPainter(this.video, this.frame);

  @override
  void paint(Canvas canvas, Size size) {
    final dim = Paint()..color = const Color(0xA6000000);
    canvas.drawRect(Rect.fromLTRB(video.left, video.top, frame.left, video.bottom), dim);
    canvas.drawRect(Rect.fromLTRB(frame.right, video.top, video.right, video.bottom), dim);
    canvas.drawRect(
        frame,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = Colors.amber);
    // Drittel-Hilfslinien
    final guide = Paint()
      ..color = const Color(0x55FFFFFF)
      ..strokeWidth = 1;
    for (var i = 1; i < 3; i++) {
      final x = frame.left + frame.width * i / 3;
      final y = frame.top + frame.height * i / 3;
      canvas.drawLine(Offset(x, frame.top), Offset(x, frame.bottom), guide);
      canvas.drawLine(Offset(frame.left, y), Offset(frame.right, y), guide);
    }
  }

  @override
  bool shouldRepaint(_CropPainter o) => o.video != video || o.frame != frame;
}
