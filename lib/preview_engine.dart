import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'models.dart';

/// Ein Abspieler (mpv-Instanz) mit eigener Videotextur.
class Deck {
  final Player player;
  late final VideoController controller;
  String? path;
  Future<void>? op;
  bool busy = false;

  Deck()
      : player = Player(
          configuration: const PlayerConfiguration(
            title: 'GoPro Cut',
            bufferSize: 64 * 1024 * 1024,
          ),
        ) {
    controller = VideoController(player);
    final n = native;
    n.setProperty('keep-open', 'yes');
    n.setProperty('audio-display', 'no');
    n.setProperty('hr-seek', 'yes');
    n.setProperty('hr-seek-framedrop', 'yes');
  }

  NativePlayer get native => player.platform as NativePlayer;
}

enum PreviewMode { timeline, source }

/// Steuert die Vorschau: Abspielen der Timeline (nahtlos über zwei Decks),
/// Quellansicht eines einzelnen Clips und Musik-Synchronisation.
class PreviewEngine extends ChangeNotifier {
  final Project project;
  bool useProxy = true;

  final List<Deck> decks = [Deck(), Deck()];
  int active = 0;
  Deck get activeDeck => decks[active];
  Deck get otherDeck => decks[1 - active];

  final Player musicPlayer = Player();
  String? _musicPath;
  DateTime _musicSeekAt = DateTime.fromMillisecondsSinceEpoch(0);

  PreviewMode mode = PreviewMode.timeline;

  /// Abspielposition auf der Timeline.
  final ValueNotifier<Duration> playhead = ValueNotifier(Duration.zero);

  /// Position in der Quelldatei (Quellansicht).
  final ValueNotifier<Duration> sourcePos = ValueNotifier(Duration.zero);

  bool playing = false;

  int _curIdx = -1;
  String? _curClipId;
  int _preloadIdx = -1;
  String? _preloadId;
  String? _sourceClipId;
  bool _switching = false;
  bool _trimming = false;

  int _lastRevision = -1;
  Timer? _refreshTimer;

  Duration? _pendingSeek;
  bool _seeking = false;

  final List<StreamSubscription> _subs = [];

  PreviewEngine(this.project) {
    for (var i = 0; i < decks.length; i++) {
      final idx = i;
      _subs.add(decks[i].player.stream.position.listen((pos) => _onPos(idx, pos)));
    }
    final mn = musicPlayer.platform as NativePlayer;
    mn.setProperty('vid', 'no');
    mn.setProperty('audio-display', 'no');
    project.addListener(_onProject);
  }

  Clip? get currentClip {
    if (mode == PreviewMode.source) return sourceClip;
    if (_curIdx >= 0 && _curIdx < project.clips.length) return project.clips[_curIdx];
    return null;
  }

  Clip? get sourceClip {
    if (_sourceClipId == null) return null;
    final i = project.indexOfId(_sourceClipId!);
    return i >= 0 ? project.clips[i] : null;
  }

  // ------------------------------------------------------------------
  // Laden & Eigenschaften
  // ------------------------------------------------------------------

  Future<void> _loadOn(Deck d, Clip c, Duration t) async {
    if (d.op != null) await d.op;
    final completer = Completer<void>();
    d.op = completer.future;
    d.busy = true;
    try {
      final path = c.previewPath(useProxy);
      if (d.path != path) {
        d.path = path;
        await d.player.open(Media(path, start: t), play: false);
      } else {
        await d.player.seek(t);
      }
      await _applyClip(d, c);
    } finally {
      d.busy = false;
      d.op = null;
      completer.complete();
    }
  }

  Future<void> _applyClip(Deck d, Clip c) async {
    final n = d.native;
    final g = c.color;
    await n.setProperty('brightness', g.brightness.round().toString());
    await n.setProperty('contrast', g.contrast.round().toString());
    await n.setProperty('saturation', g.saturation.round().toString());
    await n.setProperty('gamma', g.gamma.round().toString());
    await d.player.setVolume((c.volume * 100).clamp(0, 150).toDouble());
  }

  Future<void> _ensureMusic() async {
    final m = project.music;
    if (m == null) {
      if (_musicPath != null) {
        _musicPath = null;
        await musicPlayer.stop();
      }
      return;
    }
    if (_musicPath != m.path) {
      _musicPath = m.path;
      await musicPlayer.open(Media(m.path), play: false);
    }
    await musicPlayer.setVolume((m.volume * 100).clamp(0, 150).toDouble());
  }

  // ------------------------------------------------------------------
  // Projektänderungen
  // ------------------------------------------------------------------

  void _onProject() {
    if (project.revision == _lastRevision) return;
    _lastRevision = project.revision;
    final c = currentClip;
    if (c != null) _applyClip(activeDeck, c);
    _refreshTimer?.cancel();
    _refreshTimer = Timer(const Duration(milliseconds: 50), _refresh);
  }

  Future<void> _refresh() async {
    _preloadIdx = -1;
    _preloadId = null;
    await _ensureMusic();
    if (_trimming) return;
    if (mode == PreviewMode.source) {
      if (sourceClip == null) await exitSource();
      return;
    }
    if (project.clips.isEmpty) {
      _curIdx = -1;
      _curClipId = null;
      playhead.value = Duration.zero;
      if (playing) pause();
      for (final d in decks) {
        d.path = null;
        await d.player.stop();
      }
      notifyListeners();
      return;
    }
    if (playing) {
      final i = _curClipId == null ? -1 : project.indexOfId(_curClipId!);
      if (i < 0) {
        pause();
        scrubTo(playhead.value);
      } else {
        _curIdx = i;
        _preloadNext();
      }
    } else {
      scrubTo(playhead.value);
    }
    notifyListeners();
  }

  // ------------------------------------------------------------------
  // Timeline
  // ------------------------------------------------------------------

  /// Springt auf der Timeline; schnelle Folgen (Scrubben) werden zusammengefasst.
  void scrubTo(Duration t) {
    final total = project.totalDuration;
    if (t < Duration.zero) t = Duration.zero;
    if (t > total) t = total;
    playhead.value = t;
    _pendingSeek = t;
    if (!_seeking) _drainSeeks();
  }

  Future<void> _drainSeeks() async {
    _seeking = true;
    while (_pendingSeek != null) {
      final t = _pendingSeek!;
      _pendingSeek = null;
      await _seekTimeline(t);
    }
    _seeking = false;
  }

  Future<void> _seekTimeline(Duration t) async {
    if (mode != PreviewMode.timeline) {
      mode = PreviewMode.timeline;
      _sourceClipId = null;
      notifyListeners();
    }
    final loc = project.locate(t);
    if (loc == null) return;
    final c = project.clips[loc.index];
    final changedClip = _curClipId != c.id;
    _curIdx = loc.index;
    _curClipId = c.id;
    await _loadOn(activeDeck, c, loc.sourceTime);
    if (playing) await activeDeck.player.play();
    if (changedClip) notifyListeners();
    _syncMusic(force: true);
    _preloadNext();
  }

  Future<void> _preloadNext() async {
    final next = _curIdx + 1;
    if (_curIdx < 0 || next >= project.clips.length) return;
    final cur = project.clips[_curIdx];
    final n = project.clips[next];
    if (_isContiguous(cur, n)) return;
    if (_preloadIdx == next && _preloadId == n.id) return;
    _preloadIdx = next;
    _preloadId = n.id;
    await _loadOn(otherDeck, n, n.inPoint);
  }

  bool _isContiguous(Clip a, Clip b) =>
      a.previewPath(useProxy) == b.previewPath(useProxy) &&
      (b.inPoint - a.outPoint).inMilliseconds.abs() < 60;

  Future<void> _advance() async {
    if (_switching) return;
    _switching = true;
    try {
      final next = _curIdx + 1;
      if (next >= project.clips.length) {
        pause();
        playhead.value = project.totalDuration;
        return;
      }
      final cur = project.clips[_curIdx];
      final n = project.clips[next];
      if (_isContiguous(cur, n)) {
        _curIdx = next;
        _curClipId = n.id;
        await _applyClip(activeDeck, n);
        notifyListeners();
        _preloadNext();
        return;
      }
      final old = activeDeck;
      final other = otherDeck;
      if (other.op != null) await other.op;
      if (_preloadIdx != next || _preloadId != n.id) {
        await old.player.pause();
        await _loadOn(other, n, n.inPoint);
      }
      active = 1 - active;
      _curIdx = next;
      _curClipId = n.id;
      _preloadIdx = -1;
      _preloadId = null;
      if (playing) await other.player.play();
      notifyListeners();
      await old.player.pause();
      _preloadNext();
    } finally {
      _switching = false;
    }
  }

  void _onPos(int deckIdx, Duration pos) {
    if (deckIdx != active) return;
    final d = decks[deckIdx];
    if (d.busy) return;

    if (mode == PreviewMode.source) {
      sourcePos.value = pos;
      final c = sourceClip;
      if (playing && c != null && pos >= c.sourceDuration - const Duration(milliseconds: 60)) {
        pause();
      }
      return;
    }

    if (_curIdx < 0 || _curIdx >= project.clips.length) return;
    var c = project.clips[_curIdx];
    if (c.id != _curClipId) {
      final i = _curClipId == null ? -1 : project.indexOfId(_curClipId!);
      if (i < 0) return;
      _curIdx = i;
      c = project.clips[i];
    }
    if (_seeking || _switching) return;
    var local = pos - c.inPoint;
    if (local < Duration.zero) local = Duration.zero;
    if (local > c.length) local = c.length;
    playhead.value = project.clipStart(_curIdx) + local;

    if (playing) {
      if (pos >= c.outPoint - const Duration(milliseconds: 15)) {
        _advance();
      }
      _syncMusic();
    }
  }

  void _syncMusic({bool force = false}) {
    final m = project.music;
    if (m == null || _musicPath == null) return;
    final rel = playhead.value - m.offset;
    final inRange = rel >= Duration.zero && rel < m.length;
    final target = m.songStart + rel;
    final mp = musicPlayer.state;
    if (!playing || mode != PreviewMode.timeline || !inRange) {
      if (mp.playing) musicPlayer.pause();
      if (force && inRange) musicPlayer.seek(target);
      return;
    }
    final now = DateTime.now();
    final sinceSeek = now.difference(_musicSeekAt);
    final drift = (mp.position - target).inMilliseconds.abs();
    if (force || (!mp.playing && sinceSeek.inMilliseconds > 300) ||
        (drift > 250 && sinceSeek.inMilliseconds > 800)) {
      _musicSeekAt = now;
      musicPlayer.seek(target);
    }
    if (!mp.playing) musicPlayer.play();
  }

  // ------------------------------------------------------------------
  // Transport
  // ------------------------------------------------------------------

  Future<void> play() async {
    if (mode == PreviewMode.timeline) {
      if (project.clips.isEmpty) return;
      if (playhead.value >= project.totalDuration - const Duration(milliseconds: 40)) {
        playhead.value = Duration.zero;
      }
      playing = true;
      notifyListeners();
      if (_curIdx < 0 || _pendingSeek != null || _seeking) {
        scrubTo(playhead.value);
      } else {
        await activeDeck.player.play();
        _syncMusic(force: true);
        _preloadNext();
      }
    } else {
      final c = sourceClip;
      if (c == null) return;
      if (sourcePos.value >= c.sourceDuration - const Duration(milliseconds: 80)) {
        await seekSource(Duration.zero);
      }
      playing = true;
      notifyListeners();
      await activeDeck.player.play();
    }
  }

  void pause() {
    playing = false;
    for (final d in decks) {
      d.player.pause();
    }
    musicPlayer.pause();
    notifyListeners();
  }

  void togglePlay() => playing ? pause() : play();

  /// Bild für Bild (negativ = zurück).
  void step(int frames) {
    if (playing) pause();
    final fps = currentClip?.info.fps ?? 30;
    final dt = Duration(microseconds: (frames * 1e6 / fps).round());
    if (mode == PreviewMode.timeline) {
      scrubTo(playhead.value + dt);
    } else {
      seekSource(sourcePos.value + dt);
    }
  }

  void jumpToStart() {
    if (mode == PreviewMode.timeline) {
      scrubTo(Duration.zero);
    } else {
      seekSource(sourceClip?.inPoint ?? Duration.zero);
    }
  }

  void jumpToEnd() {
    if (mode == PreviewMode.timeline) {
      scrubTo(project.totalDuration);
    } else {
      final c = sourceClip;
      if (c != null) seekSource(c.outPoint);
    }
  }

  // ------------------------------------------------------------------
  // Quellansicht (ganzer Clip, Anfang/Ende setzen)
  // ------------------------------------------------------------------

  Future<void> openSource(Clip c) async {
    if (playing) pause();
    mode = PreviewMode.source;
    _sourceClipId = c.id;
    project.selectClip(c.id);
    sourcePos.value = c.inPoint;
    notifyListeners();
    await _loadOn(activeDeck, c, c.inPoint);
    _preloadIdx = -1;
  }

  Duration? _pendingSourceSeek;
  bool _sourceSeeking = false;

  Future<void> seekSource(Duration t) async {
    final c = sourceClip;
    if (c == null) return;
    if (t < Duration.zero) t = Duration.zero;
    if (t > c.sourceDuration) t = c.sourceDuration;
    sourcePos.value = t;
    _pendingSourceSeek = t;
    if (_sourceSeeking) return;
    _sourceSeeking = true;
    while (_pendingSourceSeek != null) {
      final target = _pendingSourceSeek!;
      _pendingSourceSeek = null;
      final cc = sourceClip;
      if (cc == null) break;
      await _loadOn(activeDeck, cc, target);
    }
    _sourceSeeking = false;
  }

  Future<void> exitSource() async {
    if (playing) pause();
    final id = _sourceClipId;
    mode = PreviewMode.timeline;
    _sourceClipId = null;
    notifyListeners();
    final i = id == null ? -1 : project.indexOfId(id);
    scrubTo(i >= 0 ? project.clipStart(i) : playhead.value);
  }

  // ------------------------------------------------------------------
  // Trimmen in der Timeline: Schnittkante live anzeigen
  // ------------------------------------------------------------------

  void beginTrim() {
    if (playing) pause();
    _trimming = true;
  }

  Duration? _pendingTrim;
  Clip? _pendingTrimClip;
  bool _trimSeeking = false;

  Future<void> showSourceFrame(Clip c, Duration t) async {
    _pendingTrim = t;
    _pendingTrimClip = c;
    if (_trimSeeking) return;
    _trimSeeking = true;
    while (_pendingTrim != null) {
      final tt = _pendingTrim!;
      final cc = _pendingTrimClip!;
      _pendingTrim = null;
      await _loadOn(activeDeck, cc, tt);
    }
    _trimSeeking = false;
  }

  void endTrim() {
    _trimming = false;
    _refreshTimer?.cancel();
    _refresh();
  }

  /// Proxy (.LRV) an/aus – lädt die aktuelle Ansicht neu.
  void setUseProxy(bool v) {
    if (useProxy == v) return;
    useProxy = v;
    for (final d in decks) {
      d.path = null;
    }
    _preloadIdx = -1;
    if (mode == PreviewMode.source) {
      final c = sourceClip;
      if (c != null) _loadOn(activeDeck, c, sourcePos.value);
    } else {
      scrubTo(playhead.value);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    project.removeListener(_onProject);
    _refreshTimer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    for (final d in decks) {
      d.player.dispose();
    }
    musicPlayer.dispose();
    super.dispose();
  }
}
