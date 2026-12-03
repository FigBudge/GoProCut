import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models.dart';
import '../preview_engine.dart';

// Layout der Spuren (in Pixeln)
const double _leftPad = 14;
const double _rulerH = 24;
const double _videoTop = _rulerH + 8;
const double _videoH = 72;
const double _musicTop = _videoTop + _videoH + 10;
const double _musicH = 44;
const double _contentH = _musicTop + _musicH + 10;
const double _edge = 8; // Greifbreite der Schnittkanten

const _musicColor = Color(0xFF7E57C2);

/// Lädt Vorschaubilder asynchron für den Timeline-Painter.
class ThumbCache extends ChangeNotifier {
  final Map<String, ui.Image?> _imgs = {};
  final Set<String> _loading = {};

  ui.Image? get(String? path) {
    if (path == null) return null;
    if (_imgs.containsKey(path)) return _imgs[path];
    if (_loading.add(path)) _load(path);
    return null;
  }

  Future<void> _load(String path) async {
    try {
      final bytes = await File(path).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes, targetWidth: 200);
      final frame = await codec.getNextFrame();
      _imgs[path] = frame.image;
    } catch (_) {
      _imgs[path] = null;
    }
    _loading.remove(path);
    notifyListeners();
  }
}

enum _HitKind { ruler, empty, clipBody, trimIn, trimOut, music }

class _Hit {
  final _HitKind kind;
  final int index;
  const _Hit(this.kind, [this.index = -1]);
}

class _Drag {
  final _HitKind kind;
  final int index;
  final double startX;
  final Duration origIn, origOut, origOffset;
  double curX;
  int insertIndex;
  _Drag({
    required this.kind,
    required this.index,
    required this.startX,
    this.origIn = Duration.zero,
    this.origOut = Duration.zero,
    this.origOffset = Duration.zero,
  })  : curX = startX,
        insertIndex = index;
}

class TimelineView extends StatefulWidget {
  final Project project;
  final PreviewEngine engine;
  final VoidCallback onAddMusic;
  final VoidCallback onImport;

  const TimelineView({
    super.key,
    required this.project,
    required this.engine,
    required this.onAddMusic,
    required this.onImport,
  });

  @override
  State<TimelineView> createState() => TimelineViewState();
}

class TimelineViewState extends State<TimelineView> {
  double pps = 20; // Pixel pro Sekunde
  final hScroll = ScrollController();
  final thumbs = ThumbCache();
  double viewportW = 800;

  _Drag? drag;
  Offset? _downPos;
  DateTime _lastTap = DateTime.fromMillisecondsSinceEpoch(0);
  String? _lastTapClip;
  MouseCursor cursor = SystemMouseCursors.basic;

  Project get project => widget.project;
  PreviewEngine get engine => widget.engine;

  @override
  void initState() {
    super.initState();
    engine.playhead.addListener(_follow);
  }

  @override
  void dispose() {
    engine.playhead.removeListener(_follow);
    hScroll.dispose();
    thumbs.dispose();
    super.dispose();
  }

  double _x(Duration t) => _leftPad + t.inMicroseconds / 1e6 * pps;
  Duration _t(double x) =>
      Duration(microseconds: (math.max(0, x - _leftPad) / pps * 1e6).round());

  double get _contentW {
    var end = project.totalDuration;
    final m = project.music;
    if (m != null && m.offset + m.length > end) end = m.offset + m.length;
    return math.max(viewportW, _x(end) + 30 * pps.clamp(2, 30) + 60);
  }

  /// Zoom so einstellen, dass der ganze Film sichtbar ist.
  void fit() {
    final secs = project.totalDuration.inMilliseconds / 1000.0;
    if (secs <= 0) return;
    setState(() => pps = ((viewportW - _leftPad - 40) / secs).clamp(0.3, 400.0));
    if (hScroll.hasClients) hScroll.jumpTo(0);
  }

  void _zoom(double factor, {double? anchorViewportX}) {
    final ax = anchorViewportX ?? viewportW / 2;
    final offset = hScroll.hasClients ? hScroll.offset : 0.0;
    final tAnchor = (offset + ax - _leftPad) / pps;
    final newPps = (pps * factor).clamp(0.3, 400.0);
    setState(() => pps = newPps);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!hScroll.hasClients) return;
      final target = _leftPad + tAnchor * newPps - ax;
      hScroll.jumpTo(target.clamp(0, hScroll.position.maxScrollExtent));
    });
  }

  /// Beim Abspielen mitscrollen.
  void _follow() {
    if (!engine.playing || !hScroll.hasClients || drag != null) return;
    final x = _x(engine.playhead.value);
    final off = hScroll.offset;
    if (x > off + viewportW - 40 || x < off) {
      hScroll.jumpTo((x - 80).clamp(0, hScroll.position.maxScrollExtent));
    }
  }

  // ------------------------------------------------------------------
  // Treffertest
  // ------------------------------------------------------------------

  _Hit _hit(Offset pos) {
    final y = pos.dy, x = pos.dx;
    if (y < _rulerH) return const _Hit(_HitKind.ruler);
    if (y >= _videoTop && y <= _videoTop + _videoH) {
      var start = Duration.zero;
      for (var i = 0; i < project.clips.length; i++) {
        final c = project.clips[i];
        final x0 = _x(start), x1 = _x(start + c.length);
        if (x >= x0 && x < x1) {
          final e = math.min(_edge, (x1 - x0) / 3);
          if (x - x0 < e) return _Hit(_HitKind.trimIn, i);
          if (x1 - x < e) return _Hit(_HitKind.trimOut, i);
          return _Hit(_HitKind.clipBody, i);
        }
        start += c.length;
      }
    }
    final m = project.music;
    if (m != null && y >= _musicTop && y <= _musicTop + _musicH) {
      final x0 = _x(m.offset), x1 = _x(m.offset + m.length);
      if (x >= x0 && x <= x1) return const _Hit(_HitKind.music);
    }
    return const _Hit(_HitKind.empty);
  }

  int _insertIndexAt(double x) {
    var start = Duration.zero;
    for (var i = 0; i < project.clips.length; i++) {
      final len = project.clips[i].length;
      final mid = _x(start + len ~/ 2);
      if (x < mid) return i;
      start += len;
    }
    return project.clips.length;
  }

  // ------------------------------------------------------------------
  // Maus
  // ------------------------------------------------------------------

  void _onHover(PointerHoverEvent e) {
    final h = _hit(e.localPosition);
    final c = switch (h.kind) {
      _HitKind.trimIn || _HitKind.trimOut => SystemMouseCursors.resizeLeftRight,
      _HitKind.clipBody || _HitKind.music => SystemMouseCursors.grab,
      _ => SystemMouseCursors.basic,
    };
    if (c != cursor) setState(() => cursor = c);
  }

  void _onTapDown(TapDownDetails d) {
    final h = _hit(d.localPosition);
    switch (h.kind) {
      case _HitKind.ruler:
        engine.scrubTo(_t(d.localPosition.dx));
      case _HitKind.empty:
        if (HardwareKeyboard.instance.isControlPressed) return;
        project.selectClip(null);
        if (engine.mode == PreviewMode.timeline) engine.scrubTo(_t(d.localPosition.dx));
      case _HitKind.clipBody:
      case _HitKind.trimIn:
      case _HitKind.trimOut:
        final c = project.clips[h.index];
        if (HardwareKeyboard.instance.isControlPressed) {
          project.toggleClip(c.id);
          return;
        }
        final now = DateTime.now();
        final isDouble =
            _lastTapClip == c.id && now.difference(_lastTap) < const Duration(milliseconds: 350);
        _lastTap = now;
        _lastTapClip = c.id;
        project.selectClip(c.id);
        if (isDouble || engine.mode == PreviewMode.source) {
          engine.openSource(c);
        } else if (h.kind == _HitKind.clipBody) {
          engine.scrubTo(_t(d.localPosition.dx));
        }
      case _HitKind.music:
        project.selectMusic();
    }
  }

  void _onPanStart(DragStartDetails d) {
    final pos = _downPos ?? d.localPosition;
    final h = _hit(pos);
    switch (h.kind) {
      case _HitKind.ruler:
      case _HitKind.empty:
        drag = _Drag(kind: _HitKind.ruler, index: -1, startX: pos.dx);
        engine.scrubTo(_t(d.localPosition.dx));
      case _HitKind.trimIn:
      case _HitKind.trimOut:
        final c = project.clips[h.index];
        engine.beginTrim();
        project.checkpoint();
        project.selectClip(c.id);
        drag = _Drag(kind: h.kind, index: h.index, startX: pos.dx, origIn: c.inPoint, origOut: c.outPoint);
      case _HitKind.clipBody:
        if (!project.isSelected(project.clips[h.index].id)) {
          project.selectClip(project.clips[h.index].id);
        }
        drag = _Drag(kind: _HitKind.clipBody, index: h.index, startX: pos.dx);
        setState(() => cursor = SystemMouseCursors.grabbing);
      case _HitKind.music:
        project.checkpoint();
        project.selectMusic();
        drag = _Drag(
            kind: _HitKind.music, index: -1, startX: pos.dx, origOffset: project.music!.offset);
        setState(() => cursor = SystemMouseCursors.grabbing);
    }
  }

  void _onPanUpdate(DragUpdateDetails d) {
    final dr = drag;
    if (dr == null) return;
    dr.curX = d.localPosition.dx;
    final dt = Duration(microseconds: ((dr.curX - dr.startX) / pps * 1e6).round());
    switch (dr.kind) {
      case _HitKind.ruler:
        engine.scrubTo(_t(dr.curX));
      case _HitKind.trimIn:
        if (dr.index >= project.clips.length) return;
        final c = project.clips[dr.index];
        project.setIn(c, dr.origIn + dt);
        engine.showSourceFrame(c, c.inPoint);
      case _HitKind.trimOut:
        if (dr.index >= project.clips.length) return;
        final c = project.clips[dr.index];
        project.setOut(c, dr.origOut + dt);
        final frame = Duration(microseconds: (1e6 / c.info.fps).round());
        engine.showSourceFrame(c, c.outPoint - frame);
      case _HitKind.clipBody:
        setState(() => dr.insertIndex = _insertIndexAt(dr.curX));
        _autoScroll(d.globalPosition);
      case _HitKind.music:
        var off = dr.origOffset + dt;
        if (off < Duration.zero) off = Duration.zero;
        // Am Filmanfang einrasten
        if (off.inMilliseconds.abs() * pps / 1000 < 8) off = Duration.zero;
        project.music!.offset = off;
        setState(() {});
      default:
        break;
    }
  }

  void _autoScroll(Offset global) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !hScroll.hasClients) return;
    final local = box.globalToLocal(global);
    const zone = 50.0;
    final viewLeft = 86.0;
    if (local.dx > viewLeft + viewportW - zone) {
      hScroll.jumpTo((hScroll.offset + 12).clamp(0, hScroll.position.maxScrollExtent));
    } else if (local.dx < viewLeft + zone) {
      hScroll.jumpTo((hScroll.offset - 12).clamp(0, hScroll.position.maxScrollExtent));
    }
  }

  void _onPanEnd([DragEndDetails? _]) {
    final dr = drag;
    drag = null;
    _downPos = null;
    if (dr == null) return;
    switch (dr.kind) {
      case _HitKind.trimIn:
      case _HitKind.trimOut:
        engine.endTrim();
      case _HitKind.clipBody:
        var to = dr.insertIndex;
        if (to > dr.index) to -= 1;
        if (to != dr.index) {
          final id = project.clips[dr.index].id;
          project.moveClip(dr.index, to);
          engine.scrubTo(project.clipStart(project.indexOfId(id)));
        }
      case _HitKind.music:
        project.changed();
      default:
        break;
    }
    setState(() => cursor = SystemMouseCursors.basic);
  }

  void _onSignal(PointerSignalEvent e) {
    if (e is! PointerScrollEvent) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (ev) {
      final s = ev as PointerScrollEvent;
      if (HardwareKeyboard.instance.isControlPressed) {
        final viewportX = s.localPosition.dx - (hScroll.hasClients ? hScroll.offset : 0);
        _zoom(s.scrollDelta.dy < 0 ? 1.2 : 1 / 1.2, anchorViewportX: viewportX);
      } else if (hScroll.hasClients) {
        final delta = s.scrollDelta.dx != 0 ? s.scrollDelta.dx : s.scrollDelta.dy;
        hScroll.jumpTo((hScroll.offset + delta).clamp(0, hScroll.position.maxScrollExtent));
      }
    });
  }

  // ------------------------------------------------------------------
  // Aufbau
  // ------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      color: cs.surfaceContainerLowest,
      child: Column(
        children: [
          _header(context),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _trackHeaders(context),
                Expanded(
                  child: LayoutBuilder(builder: (context, box) {
                    viewportW = box.maxWidth;
                    return ListenableBuilder(
                      listenable: project,
                      builder: (context, _) => Scrollbar(
                        controller: hScroll,
                        thumbVisibility: true,
                        child: SingleChildScrollView(
                          controller: hScroll,
                          scrollDirection: Axis.horizontal,
                          physics: const ClampingScrollPhysics(),
                          child: Listener(
                            onPointerSignal: _onSignal,
                            child: MouseRegion(
                              cursor: cursor,
                              onHover: _onHover,
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTapDown: _onTapDown,
                                onPanDown: (d) => _downPos = d.localPosition,
                                onPanStart: _onPanStart,
                                onPanUpdate: _onPanUpdate,
                                onPanEnd: _onPanEnd,
                                onPanCancel: () => _onPanEnd(),
                                child: SizedBox(
                                  width: _contentW,
                                  height: _contentH,
                                  child: Stack(
                                    children: [
                                      Positioned.fill(
                                        child: CustomPaint(
                                          painter: _TracksPainter(
                                            project: project,
                                            pps: pps,
                                            thumbs: thumbs,
                                            scroll: hScroll,
                                            viewportW: viewportW,
                                            drag: drag,
                                            accent: cs.primary,
                                            textColor: cs.onSurfaceVariant,
                                          ),
                                        ),
                                      ),
                                      Positioned.fill(
                                        child: IgnorePointer(
                                          child: CustomPaint(
                                            painter: _PlayheadPainter(engine.playhead, pps),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _header(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        border: Border(bottom: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.4))),
      ),
      child: ListenableBuilder(
        listenable: project,
        builder: (context, _) => Row(
          children: [
            const Icon(Icons.view_timeline_outlined, size: 18),
            const SizedBox(width: 8),
            const Text('Timeline', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(width: 12),
            Text('${project.clips.length} Clips · ${formatTime(project.totalDuration)}',
                style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12)),
            const SizedBox(width: 12),
            TextButton.icon(
              onPressed: widget.onImport,
              icon: const Icon(Icons.add, size: 16),
              label: const Text('Videos'),
            ),
            TextButton.icon(
              onPressed: widget.onAddMusic,
              icon: const Icon(Icons.music_note_outlined, size: 16),
              label: Text(project.music == null ? 'Musik' : 'Musik ändern'),
            ),
            const Spacer(),
            IconButton(
              tooltip: 'Herauszoomen',
              onPressed: () => _zoom(1 / 1.5),
              icon: const Icon(Icons.zoom_out, size: 18),
            ),
            SizedBox(
              width: 140,
              child: Slider(
                value: math.log(pps.clamp(0.3, 400.0)),
                min: math.log(0.3),
                max: math.log(400),
                onChanged: (v) => _zoom(math.exp(v) / pps),
              ),
            ),
            IconButton(
              tooltip: 'Hineinzoomen (Strg+Mausrad)',
              onPressed: () => _zoom(1.5),
              icon: const Icon(Icons.zoom_in, size: 18),
            ),
            TextButton(onPressed: fit, child: const Text('Einpassen')),
          ],
        ),
      ),
    );
  }

  Widget _trackHeaders(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    Widget label(IconData icon, String text, double top, double h, Color color) => Positioned(
          left: 0,
          right: 0,
          top: top,
          height: h,
          child: Container(
            margin: const EdgeInsets.only(left: 6, right: 4),
            decoration: BoxDecoration(
              color: cs.surfaceContainer,
              borderRadius: BorderRadius.circular(6),
              border: Border(left: BorderSide(color: color, width: 3)),
            ),
            padding: const EdgeInsets.only(left: 8),
            alignment: Alignment.centerLeft,
            child: Row(children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: 6),
              Text(text, style: const TextStyle(fontSize: 12)),
            ]),
          ),
        );
    return SizedBox(
      width: 86,
      height: _contentH,
      child: Stack(children: [
        label(Icons.videocam_outlined, 'Video', _videoTop, _videoH, cs.primary),
        label(Icons.music_note_outlined, 'Musik', _musicTop, _musicH, _musicColor),
      ]),
    );
  }
}

// ----------------------------------------------------------------------
// Zeichnen
// ----------------------------------------------------------------------

class _PlayheadPainter extends CustomPainter {
  final ValueNotifier<Duration> playhead;
  final double pps;
  _PlayheadPainter(this.playhead, this.pps) : super(repaint: playhead);

  @override
  void paint(Canvas canvas, Size size) {
    final x = _leftPad + playhead.value.inMicroseconds / 1e6 * pps;
    final p = Paint()
      ..color = const Color(0xFFFF4D4D)
      ..strokeWidth = 1.6;
    canvas.drawLine(Offset(x, 0), Offset(x, size.height), p);
    final path = Path()
      ..moveTo(x - 6, 0)
      ..lineTo(x + 6, 0)
      ..lineTo(x + 6, 8)
      ..lineTo(x, 14)
      ..lineTo(x - 6, 8)
      ..close();
    canvas.drawPath(path, Paint()..color = const Color(0xFFFF4D4D));
  }

  @override
  bool shouldRepaint(_PlayheadPainter o) => o.pps != pps || o.playhead != playhead;
}

class _TracksPainter extends CustomPainter {
  final Project project;
  final double pps;
  final ThumbCache thumbs;
  final ScrollController scroll;
  final double viewportW;
  final _Drag? drag;
  final Color accent;
  final Color textColor;

  _TracksPainter({
    required this.project,
    required this.pps,
    required this.thumbs,
    required this.scroll,
    required this.viewportW,
    required this.drag,
    required this.accent,
    required this.textColor,
  }) : super(repaint: Listenable.merge([project, thumbs, scroll]));

  double _x(Duration t) => _leftPad + t.inMicroseconds / 1e6 * pps;

  @override
  void paint(Canvas canvas, Size size) {
    final visL = scroll.hasClients ? scroll.offset : 0.0;
    final visR = visL + viewportW;

    // Spurhintergründe
    final lane = Paint()..color = const Color(0xFF171A1F);
    canvas.drawRect(Rect.fromLTRB(visL, _videoTop, visR, _videoTop + _videoH), lane);
    canvas.drawRect(Rect.fromLTRB(visL, _musicTop, visR, _musicTop + _musicH), lane);

    _paintRuler(canvas, visL, visR);

    final hasClips = project.clips.isNotEmpty;
    if (!hasClips) {
      _text(canvas, 'Videos hierher ziehen – GoPro-Kapitel werden automatisch sortiert',
          Offset(visL + 16, _videoTop + _videoH / 2 - 8), textColor, 13, viewportW - 32);
    }

    // Clips
    var start = Duration.zero;
    final dr = drag;
    for (var i = 0; i < project.clips.length; i++) {
      final c = project.clips[i];
      final x0 = _x(start), x1 = _x(start + c.length);
      if (x1 >= visL - 2 && x0 <= visR + 2) {
        final moving = dr != null && dr.kind == _HitKind.clipBody && dr.index == i;
        _paintClip(canvas, c, Rect.fromLTRB(x0 + 1, _videoTop, x1 - 1, _videoTop + _videoH),
            visL, visR, dim: moving);
      }
      start += c.length;
    }

    // Verschieben: Einfügemarke + Geisterbild
    if (dr != null && dr.kind == _HitKind.clipBody && dr.index < project.clips.length) {
      final ix = _x(project.clipStart(dr.insertIndex));
      canvas.drawRect(Rect.fromLTWH(ix - 2, _videoTop - 6, 4, _videoH + 12), Paint()..color = accent);
      final c = project.clips[dr.index];
      final w = math.max(30.0, c.length.inMicroseconds / 1e6 * pps);
      final gw = math.min(w, 240.0);
      final r = Rect.fromLTWH(dr.curX - gw / 2, _videoTop + 6, gw, _videoH - 12);
      canvas.saveLayer(r.inflate(4), Paint()..color = const Color(0xCCFFFFFF));
      _paintClip(canvas, c, r, visL, visR, dim: false);
      canvas.restore();
    }

    _paintMusic(canvas, visL, visR);
  }

  void _paintRuler(Canvas canvas, double visL, double visR) {
    canvas.drawRect(Rect.fromLTRB(visL, 0, visR, _rulerH), Paint()..color = const Color(0xFF1C2026));
    const steps = [0.1, 0.5, 1.0, 2.0, 5.0, 10.0, 15.0, 30.0, 60.0, 120.0, 300.0, 600.0, 1200.0, 1800.0, 3600.0];
    var major = steps.last;
    for (final s in steps) {
      if (s * pps >= 70) {
        major = s;
        break;
      }
    }
    var minor = major / 5;
    if (minor * pps < 7) minor = major / 2;
    final tick = Paint()
      ..color = const Color(0xFF59616B)
      ..strokeWidth = 1;
    final firstT = math.max(0.0, ((visL - _leftPad) / pps / minor).floor() * minor);
    for (var t = firstT;; t += minor) {
      final x = _leftPad + t * pps;
      if (x > visR) break;
      final isMajor = ((t / major) - (t / major).round()).abs() < 1e-6;
      canvas.drawLine(Offset(x, _rulerH - (isMajor ? 10 : 5)), Offset(x, _rulerH), tick);
      if (isMajor) {
        final d = Duration(milliseconds: (t * 1000).round());
        final label = major < 1 ? '${formatTime(d)}.${(d.inMilliseconds % 1000) ~/ 100}' : formatTime(d);
        _text(canvas, label, Offset(x + 3, 2), textColor, 10, 80);
      }
    }
  }

  void _paintClip(Canvas canvas, Clip c, Rect r, double visL, double visR, {required bool dim}) {
    if (r.width < 1) return;
    final selected = project.isSelected(c.id);
    final rr = RRect.fromRectAndRadius(r, const Radius.circular(5));
    canvas.save();
    canvas.clipRRect(rr);
    canvas.drawRect(r, Paint()..color = const Color(0xFF2C3A4A));

    final img = thumbs.get(c.thumbPath);
    if (img != null) {
      final tileW = r.height * img.width / img.height;
      final src = Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble());
      final paint = Paint()
        ..filterQuality = FilterQuality.low
        ..color = Color.fromRGBO(255, 255, 255, dim ? 0.25 : 0.85);
      var x = r.left;
      if (x < visL - tileW) x += ((visL - tileW - x) / tileW).floor() * tileW;
      for (; x < r.right && x < visR; x += tileW) {
        canvas.drawImageRect(img, src, Rect.fromLTWH(x, r.top, tileW, r.height), paint);
      }
    }
    // Lesbarkeit
    canvas.drawRect(Rect.fromLTWH(r.left, r.top, r.width, 18), Paint()..color = const Color(0xAA000000));
    canvas.drawRect(Rect.fromLTWH(r.left, r.bottom - 16, r.width, 16), Paint()..color = const Color(0x88000000));
    if (r.width > 24) {
      final textLeft = math.max(r.left + 5, visL + 5);
      _text(canvas, c.name, Offset(textLeft, r.top + 2), Colors.white, 11, r.right - textLeft - 6);
      _text(canvas, formatTime(c.length, withFrames: true), Offset(textLeft, r.bottom - 15),
          Colors.white70, 10, r.right - textLeft - 6);
    }
    if (!c.color.isNeutral && r.width > 40) {
      canvas.drawCircle(Offset(r.right - 9, r.bottom - 8), 4, Paint()..color = const Color(0xFFFFB74D));
    }
    if (c.volume == 0 && r.width > 56) {
      _text(canvas, '🔇', Offset(r.right - 32, r.bottom - 16), Colors.white70, 10, 20);
    }
    canvas.restore();

    final border = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = selected ? 2 : 1
      ..color = selected ? accent : const Color(0x33FFFFFF);
    canvas.drawRRect(rr, border);
    if (selected && r.width > 20) {
      final h = Paint()..color = accent;
      canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(r.left, r.top + 18, 4, r.height - 36), const Radius.circular(2)), h);
      canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(r.right - 4, r.top + 18, 4, r.height - 36), const Radius.circular(2)),
          h);
    }
  }

  void _paintMusic(Canvas canvas, double visL, double visR) {
    final m = project.music;
    if (m == null) {
      _text(canvas, 'Musik hierher ziehen oder oben auf „Musik“ klicken',
          Offset(visL + 16, _musicTop + _musicH / 2 - 8), textColor.withValues(alpha: 0.7), 12, viewportW - 32);
      return;
    }
    final x0 = _x(m.offset), x1 = _x(m.offset + m.length);
    final r = Rect.fromLTRB(x0, _musicTop, x1, _musicTop + _musicH);
    final rr = RRect.fromRectAndRadius(r, const Radius.circular(5));
    final selected = project.selection == Selection.music;
    canvas.save();
    canvas.clipRRect(rr);
    canvas.drawRect(r, Paint()..color = _musicColor.withValues(alpha: 0.55));
    // Teil hinter dem Filmende abdunkeln (wird nicht exportiert)
    final endX = _x(project.totalDuration);
    if (endX < r.right) {
      canvas.drawRect(Rect.fromLTRB(math.max(endX, r.left), r.top, r.right, r.bottom),
          Paint()..color = const Color(0xAA000000));
    }
    final textLeft = math.max(r.left + 6, visL + 6);
    _text(canvas, '♪  ${m.name}', Offset(textLeft, r.top + 6), Colors.white, 11,
        math.max(0, math.min(r.right, visR) - textLeft - 6));
    _text(canvas, 'Lautstärke ${(m.volume * 100).round()} %', Offset(textLeft, r.top + 24),
        Colors.white60, 10, math.max(0, math.min(r.right, visR) - textLeft - 6));
    canvas.restore();
    canvas.drawRRect(
        rr,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = selected ? 2 : 1
          ..color = selected ? Colors.white : const Color(0x55FFFFFF));
  }

  void _text(Canvas canvas, String s, Offset at, Color color, double size, double maxW) {
    if (maxW < 8) return;
    final tp = TextPainter(
      text: TextSpan(text: s, style: TextStyle(color: color, fontSize: size)),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: maxW);
    tp.paint(canvas, at);
  }

  @override
  bool shouldRepaint(_TracksPainter o) => true;
}
