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
const double _musicH = 60;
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

enum _HitKind {
  ruler,
  empty,
  clipBody,
  trimIn,
  trimOut,
  musicBody,
  musicTrimIn,
  musicTrimOut,
  musicFadeIn,
  musicFadeOut,
  musicPoint,
}

class _Hit {
  final _HitKind kind;
  final int index;
  final String? musicId;
  final int point;
  const _Hit(this.kind, [this.index = -1, this.musicId, this.point = -1]);
}

class _Drag {
  final _HitKind kind;
  final int index;
  final double startX;
  final Duration origIn, origOut, origOffset;
  double curX;
  double curY = 0;
  int insertIndex;
  // Musik
  final String? musicId;
  final int point;
  Duration origSongStart = Duration.zero;
  Duration origSongEnd = Duration.zero;
  Duration origFade = Duration.zero;
  Duration origPointT = Duration.zero;
  _Drag({
    required this.kind,
    required this.index,
    required this.startX,
    this.origIn = Duration.zero,
    this.origOut = Duration.zero,
    this.origOffset = Duration.zero,
    this.musicId,
    this.point = -1,
  })  : curX = startX,
        insertIndex = index;
}

// Lautstärkekurve: 0 .. 150 % über die Höhe der Musikspur
const double _envTop = _musicTop + 6;
const double _envBottom = _musicTop + _musicH - 6;
double _gainToY(double g) => _envBottom - (g.clamp(0.0, 1.5) / 1.5) * (_envBottom - _envTop);
double _yToGain(double y) {
  var g = ((_envBottom - y) / (_envBottom - _envTop) * 1.5).clamp(0.0, 1.5);
  if ((g - 1.0).abs() < 0.04) g = 1.0; // bei 100 % einrasten
  return g;
}

/// Hörbares Ende eines Musikstücks (endet mit dem Film, falls früher).
Duration _effEnd(MusicTrack m, Duration filmEnd) =>
    (filmEnd > m.offset && filmEnd < m.end) ? filmEnd : m.end;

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
  Offset _lastTapPos = Offset.zero;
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

  Duration get _filmEnd => project.totalDuration > Duration.zero ? project.totalDuration : project.musicEnd;

  MusicTrack? _musicById(String? id) {
    for (final m in project.musicClips) {
      if (m.id == id) return m;
    }
    return null;
  }

  double get _contentW {
    var end = project.totalDuration;
    if (project.musicEnd > end) end = project.musicEnd;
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
    if (y >= _musicTop - 4 && y <= _musicTop + _musicH) {
      for (final m in project.musicClips) {
        final x0 = _x(m.offset), x1 = _x(m.end);
        if (x < x0 - 6 || x > x1 + 6) continue;
        // 1. Lautstärkepunkte
        for (var i = 0; i < m.points.length; i++) {
          final pt = m.points[i];
          if (pt.t < m.songStart || pt.t > m.songEnd) continue;
          final px = _x(m.offset + (pt.t - m.songStart)), py = _gainToY(pt.gain);
          if ((px - x).abs() <= 7 && (py - y).abs() <= 7) return _Hit(_HitKind.musicPoint, -1, m.id, i);
        }
        // 2. Blenden-Griffe oben an den Ecken
        final effX1 = _x(_effEnd(m, _filmEnd));
        final fiX = x0 + m.fadeIn.inMicroseconds / 1e6 * pps;
        final foX = effX1 - m.fadeOut.inMicroseconds / 1e6 * pps;
        if (y <= _musicTop + 12) {
          if ((x - fiX).abs() <= 7) return _Hit(_HitKind.musicFadeIn, -1, m.id);
          if ((x - foX).abs() <= 7) return _Hit(_HitKind.musicFadeOut, -1, m.id);
        }
        if (x < x0 || x > x1) continue;
        // 3. Ränder zum Zuschneiden
        final e = math.min(_edge, (x1 - x0) / 3);
        if (x - x0 < e) return _Hit(_HitKind.musicTrimIn, -1, m.id);
        if (x1 - x < e) return _Hit(_HitKind.musicTrimOut, -1, m.id);
        return _Hit(_HitKind.musicBody, -1, m.id);
      }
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
      _HitKind.trimIn ||
      _HitKind.trimOut ||
      _HitKind.musicTrimIn ||
      _HitKind.musicTrimOut ||
      _HitKind.musicFadeIn ||
      _HitKind.musicFadeOut =>
        SystemMouseCursors.resizeLeftRight,
      _HitKind.musicPoint => SystemMouseCursors.move,
      _HitKind.clipBody || _HitKind.musicBody => SystemMouseCursors.grab,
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
      case _HitKind.musicBody:
      case _HitKind.musicPoint:
      case _HitKind.musicTrimIn:
      case _HitKind.musicTrimOut:
      case _HitKind.musicFadeIn:
      case _HitKind.musicFadeOut:
        final m = _musicById(h.musicId);
        if (m == null) return;
        final now = DateTime.now();
        final isDouble = _lastTapClip == 'm:${m.id}' &&
            now.difference(_lastTap) < const Duration(milliseconds: 350) &&
            (_lastTapPos - d.localPosition).distance < 8;
        _lastTap = now;
        _lastTapClip = 'm:${m.id}';
        _lastTapPos = d.localPosition;
        project.selectMusic(m.id);
        if (!isDouble) return;
        if (h.kind == _HitKind.musicPoint) {
          // Doppelklick auf Punkt: entfernen
          project.checkpoint();
          m.points.removeAt(h.point);
          project.changed();
        } else if (h.kind == _HitKind.musicBody) {
          // Doppelklick: Lautstärkepunkt setzen (Höhe = Lautstärke)
          project.checkpoint();
          final songT = m.songTimeAt(_t(d.localPosition.dx));
          m.points.add(VolumePoint(songT, _yToGain(d.localPosition.dy)));
          m.sortPoints();
          project.changed();
        }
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
      case _HitKind.musicBody:
      case _HitKind.musicTrimIn:
      case _HitKind.musicTrimOut:
      case _HitKind.musicFadeIn:
      case _HitKind.musicFadeOut:
      case _HitKind.musicPoint:
        final m = _musicById(h.musicId);
        if (m == null) return;
        project.checkpoint();
        project.selectMusic(m.id);
        final dr = _Drag(kind: h.kind, index: -1, startX: pos.dx, origOffset: m.offset, musicId: m.id, point: h.point)
          ..curY = pos.dy
          ..origSongStart = m.songStart
          ..origSongEnd = m.songEnd
          ..origFade = h.kind == _HitKind.musicFadeOut ? m.fadeOut : m.fadeIn;
        if (h.point >= 0) dr.origPointT = m.points[h.point].t;
        drag = dr;
        if (h.kind == _HitKind.musicBody) setState(() => cursor = SystemMouseCursors.grabbing);
    }
  }

  /// Musik-Bearbeitung beim Ziehen (Verschieben, Zuschneiden, Blenden, Kurvenpunkte).
  void _dragMusic(_Drag dr, Duration dt, double y) {
    final m = _musicById(dr.musicId);
    if (m == null) return;
    final (prevEnd, nextStart) = project.musicNeighbors(m.id);
    const minLen = Duration(milliseconds: 500);
    Duration clampD(Duration v, Duration lo, Duration hi) => v < lo ? lo : (v > hi ? hi : v);
    switch (dr.kind) {
      case _HitKind.musicBody:
        var off = dr.origOffset + dt;
        final maxOff = nextStart == null ? null : nextStart - m.length;
        // an Filmanfang, Nachbarn und Playhead einrasten
        for (final snap in [Duration.zero, prevEnd, engine.playhead.value, if (maxOff != null) maxOff]) {
          if ((off - snap).inMicroseconds.abs() / 1e6 * pps < 8) off = snap;
        }
        if (off < prevEnd) off = prevEnd;
        if (maxOff != null && off > maxOff) off = maxOff < prevEnd ? prevEnd : maxOff;
        m.offset = off;
      case _HitKind.musicTrimIn:
        // linker Rand: Song-Start und Position verschieben sich gemeinsam
        var d = dt;
        final lo = -[dr.origSongStart, dr.origOffset - prevEnd].reduce((a, b) => a < b ? a : b);
        final hi = dr.origSongEnd - minLen - dr.origSongStart;
        d = clampD(d, lo, hi);
        m.songStart = dr.origSongStart + d;
        m.offset = dr.origOffset + d;
      case _HitKind.musicTrimOut:
        var end = dr.origSongEnd + dt;
        var hi = m.duration;
        if (nextStart != null) {
          final room = m.songStart + (nextStart - m.offset);
          if (room < hi) hi = room;
        }
        m.songEnd = clampD(end, m.songStart + minLen, hi);
      case _HitKind.musicFadeIn:
        final eff = _effEnd(m, _filmEnd) - m.offset;
        m.fadeIn = clampD(dr.origFade + dt, Duration.zero, eff - m.fadeOut);
      case _HitKind.musicFadeOut:
        final eff = _effEnd(m, _filmEnd) - m.offset;
        m.fadeOut = clampD(dr.origFade - dt, Duration.zero, eff - m.fadeIn);
      case _HitKind.musicPoint:
        if (dr.point < 0 || dr.point >= m.points.length) return;
        final pt = m.points[dr.point];
        final lo = dr.point > 0 ? m.points[dr.point - 1].t : m.songStart;
        final hi = dr.point < m.points.length - 1 ? m.points[dr.point + 1].t : m.songEnd;
        pt.t = clampD(dr.origPointT + dt, lo, hi);
        pt.gain = _yToGain(y);
      default:
        break;
    }
    project.touch();
    setState(() {});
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
      case _HitKind.musicBody:
      case _HitKind.musicTrimIn:
      case _HitKind.musicTrimOut:
      case _HitKind.musicFadeIn:
      case _HitKind.musicFadeOut:
      case _HitKind.musicPoint:
        dr.curY = d.localPosition.dy;
        _dragMusic(dr, dt, d.localPosition.dy);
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
      case _HitKind.musicBody:
      case _HitKind.musicTrimIn:
      case _HitKind.musicTrimOut:
      case _HitKind.musicFadeIn:
      case _HitKind.musicFadeOut:
      case _HitKind.musicPoint:
        project.sortMusic();
        _musicById(dr.musicId)?.sortPoints();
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
              label: Text(project.hasMusic ? 'Musik hinzufügen' : 'Musik'),
            ),
            const SizedBox(width: 6),
            Tooltip(
              message: 'An: Teilen (S) und Löschen von Video wirkt auch auf die Musik darunter –\n'
                  'gelöschte Stellen werden aus der Musik mit herausgeschnitten.\n'
                  'Aus: Die Musik läuft unabhängig vom Videoschnitt weiter.',
              child: FilterChip(
                avatar: Icon(project.linkMusic ? Icons.link : Icons.link_off, size: 16),
                label: const Text('Musik mitschneiden'),
                selected: project.linkMusic,
                showCheckmark: false,
                visualDensity: VisualDensity.compact,
                onSelected: project.setLinkMusic,
              ),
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
  Duration _t(double x) => Duration(microseconds: (math.max(0, x - _leftPad) / pps * 1e6).round());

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

  Duration get _filmEnd => project.totalDuration > Duration.zero ? project.totalDuration : project.musicEnd;

  void _paintMusic(Canvas canvas, double visL, double visR) {
    if (!project.hasMusic) {
      _text(canvas, 'Musik hierher ziehen oder oben auf „Musik“ klicken',
          Offset(visL + 16, _musicTop + _musicH / 2 - 8), textColor.withValues(alpha: 0.7), 12, viewportW - 32);
      return;
    }
    for (final m in project.musicClips) {
      final x0 = _x(m.offset), x1 = _x(m.end);
      if (x1 < visL - 10 || x0 > visR + 10) continue;
      _paintMusicClip(canvas, m, x0, x1, visL, visR);
    }
  }

  void _paintMusicClip(Canvas canvas, MusicTrack m, double x0, double x1, double visL, double visR) {
    final r = Rect.fromLTRB(x0 + 1, _musicTop, x1 - 1, _musicTop + _musicH);
    if (r.width < 1) return;
    final rr = RRect.fromRectAndRadius(r, const Radius.circular(5));
    final selected = project.selection == Selection.music && project.selectedMusicId == m.id;
    final filmEnd = _filmEnd;
    final eff = _effEnd(m, filmEnd);
    final effX = _x(eff);

    canvas.save();
    canvas.clipRRect(rr);
    canvas.drawRect(r, Paint()..color = _musicColor.withValues(alpha: selected ? 0.62 : 0.48));

    // Blenden als abgedunkelte Rampen
    final fadePaint = Paint()..color = const Color(0x66000000);
    if (m.fadeIn > Duration.zero) {
      final fx = x0 + m.fadeIn.inMicroseconds / 1e6 * pps;
      canvas.drawPath(
          Path()
            ..moveTo(x0, r.top)
            ..lineTo(fx, r.top)
            ..lineTo(x0, r.bottom)
            ..close(),
          fadePaint);
    }
    if (m.fadeOut > Duration.zero) {
      final fx = effX - m.fadeOut.inMicroseconds / 1e6 * pps;
      canvas.drawPath(
          Path()
            ..moveTo(fx, r.top)
            ..lineTo(effX, r.top)
            ..lineTo(effX, r.bottom)
            ..close(),
          fadePaint);
    }
    // Teil hinter dem Filmende abdunkeln (wird nicht exportiert)
    final endX = _x(project.totalDuration);
    if (project.totalDuration > Duration.zero && endX < r.right) {
      canvas.drawRect(Rect.fromLTRB(math.max(endX, r.left), r.top, r.right, r.bottom),
          Paint()..color = const Color(0xAA000000));
    }

    // 100-%-Linie als Orientierung
    final y100 = _gainToY(1.0);
    canvas.drawLine(Offset(math.max(x0, visL), y100), Offset(math.min(x1, visR), y100),
        Paint()
          ..color = const Color(0x22FFFFFF)
          ..strokeWidth = 1);

    // Lautstärkekurve (Kurvenpunkte × Blenden)
    final curve = Path();
    var first = true;
    final from = math.max(x0, visL - 4), to = math.min(x1, visR + 4);
    for (var x = from; x <= to; x += 3) {
      final t = _t(x);
      final rel = t - m.offset;
      final g = m.envelopeAt(m.songTimeAt(t)) * m.fadeAt(rel, eff - m.offset);
      final y = _gainToY(g);
      if (first) {
        curve.moveTo(x, y);
        first = false;
      } else {
        curve.lineTo(x, y);
      }
    }
    canvas.drawPath(
        curve,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..color = const Color(0xFFFFD54F));

    final textLeft = math.max(r.left + 6, visL + 6);
    final textW = math.max(0.0, math.min(r.right, visR) - textLeft - 6);
    _text(canvas, '♪  ${m.name}', Offset(textLeft, r.top + 3), Colors.white, 11, textW);
    _text(canvas, '${formatTime(m.length)} · ${(m.volume * 100).round()} %', Offset(textLeft, r.bottom - 15),
        Colors.white60, 10, textW);
    canvas.restore();

    // Kurvenpunkte
    for (var i = 0; i < m.points.length; i++) {
      final pt = m.points[i];
      if (pt.t < m.songStart || pt.t > m.songEnd) continue;
      final px = _x(m.offset + (pt.t - m.songStart));
      if (px < visL - 8 || px > visR + 8) continue;
      final py = _gainToY(pt.gain);
      final active = drag != null && drag!.musicId == m.id && drag!.point == i;
      canvas.drawCircle(Offset(px, py), active ? 5.5 : 4.5, Paint()..color = const Color(0xFFFFD54F));
      canvas.drawCircle(
          Offset(px, py),
          active ? 5.5 : 4.5,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2
            ..color = Colors.black87);
      if (active) {
        _text(canvas, '${(pt.gain * 100).round()} %', Offset(px + 8, py - 16), Colors.white, 11, 60);
      }
    }

    // Blenden-Griffe
    final handle = Paint()..color = Colors.white;
    final fiX = x0 + m.fadeIn.inMicroseconds / 1e6 * pps;
    final foX = effX - m.fadeOut.inMicroseconds / 1e6 * pps;
    for (final hx in [fiX, foX]) {
      canvas.drawRect(Rect.fromCenter(center: Offset(hx, r.top + 4), width: 8, height: 8), handle);
    }
    final dr = drag;
    if (dr != null && dr.musicId == m.id && (dr.kind == _HitKind.musicFadeIn || dr.kind == _HitKind.musicFadeOut)) {
      final secs = (dr.kind == _HitKind.musicFadeIn ? m.fadeIn : m.fadeOut).inMilliseconds / 1000;
      final hx = dr.kind == _HitKind.musicFadeIn ? fiX : foX;
      _text(canvas, '${dr.kind == _HitKind.musicFadeIn ? 'Einblenden' : 'Ausblenden'} '
          '${secs.toStringAsFixed(1).replaceAll('.', ',')} s', Offset(hx + 8, r.top + 12), Colors.white, 11, 140);
    }

    canvas.drawRRect(
        rr,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = selected ? 2 : 1
          ..color = selected ? Colors.white : const Color(0x55FFFFFF));
    if (selected && r.width > 20) {
      final h = Paint()..color = Colors.white;
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(r.left, r.top + 14, 3, r.height - 28), const Radius.circular(2)), h);
      canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(r.right - 3, r.top + 14, 3, r.height - 28), const Radius.circular(2)), h);
    }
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
