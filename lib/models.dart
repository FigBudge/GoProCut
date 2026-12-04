import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// Einfache Farbkorrektur. Alle Werte im Bereich -100..100, 0 = neutral.
/// Die Werte entsprechen den mpv-Equalizer-Eigenschaften (Vorschau) und
/// werden für den Export in FFmpeg-`eq`-Parameter umgerechnet.
class ColorGrade {
  double brightness;
  double contrast;
  double saturation;
  double gamma;

  ColorGrade({
    this.brightness = 0,
    this.contrast = 0,
    this.saturation = 0,
    this.gamma = 0,
  });

  bool get isNeutral =>
      brightness == 0 && contrast == 0 && saturation == 0 && gamma == 0;

  ColorGrade copy() => ColorGrade(
        brightness: brightness,
        contrast: contrast,
        saturation: saturation,
        gamma: gamma,
      );

  void reset() {
    brightness = 0;
    contrast = 0;
    saturation = 0;
    gamma = 0;
  }

  /// FFmpeg-Filter, der der mpv-Vorschau möglichst nahe kommt.
  String? toFfmpegFilter() {
    if (isNeutral) return null;
    final b = (brightness / 100.0).clamp(-1.0, 1.0);
    final c = (1 + contrast / 100.0).clamp(0.0, 2.0);
    final s = (1 + saturation / 100.0).clamp(0.0, 3.0);
    // mpv: gamma-Faktor = 8^(gamma/100)  ->  Bild wird mit 1/Faktor potenziert
    final g = math.pow(8.0, gamma / 100.0).toDouble().clamp(0.1, 10.0);
    return 'eq=brightness=${b.toStringAsFixed(3)}'
        ':contrast=${c.toStringAsFixed(3)}'
        ':saturation=${s.toStringAsFixed(3)}'
        ':gamma=${g.toStringAsFixed(3)}';
  }

  Map<String, dynamic> toJson() => {
        'brightness': brightness,
        'contrast': contrast,
        'saturation': saturation,
        'gamma': gamma,
      };

  factory ColorGrade.fromJson(Map<String, dynamic> j) => ColorGrade(
        brightness: (j['brightness'] ?? 0).toDouble(),
        contrast: (j['contrast'] ?? 0).toDouble(),
        saturation: (j['saturation'] ?? 0).toDouble(),
        gamma: (j['gamma'] ?? 0).toDouble(),
      );
}

/// Technische Infos einer Videodatei (per ffprobe ermittelt).
class MediaInfo {
  final Duration duration;
  final int width;
  final int height;
  final String frameRate; // z. B. "60000/1001"
  final bool hasAudio;
  final String codec;

  const MediaInfo({
    required this.duration,
    required this.width,
    required this.height,
    required this.frameRate,
    required this.hasAudio,
    required this.codec,
  });

  double get fps {
    final parts = frameRate.split('/');
    if (parts.length == 2) {
      final n = double.tryParse(parts[0]) ?? 30;
      final d = double.tryParse(parts[1]) ?? 1;
      if (d > 0 && n > 0) return n / d;
    }
    return double.tryParse(frameRate) ?? 30;
  }

  Map<String, dynamic> toJson() => {
        'durationUs': duration.inMicroseconds,
        'width': width,
        'height': height,
        'frameRate': frameRate,
        'hasAudio': hasAudio,
        'codec': codec,
      };

  factory MediaInfo.fromJson(Map<String, dynamic> j) => MediaInfo(
        duration: Duration(microseconds: j['durationUs']),
        width: j['width'],
        height: j['height'],
        frameRate: j['frameRate'],
        hasAudio: j['hasAudio'],
        codec: j['codec'] ?? '',
      );
}

int _idCounter = 0;
String newId() =>
    '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}_${_idCounter++}';

class Clip {
  final String id;
  final String path;

  /// GoPro-Proxy (.LRV) für flüssige Vorschau, falls vorhanden.
  final String? proxyPath;

  /// Vorschaubild (.THM von der GoPro oder per FFmpeg erzeugt).
  String? thumbPath;
  final MediaInfo info;

  Duration inPoint;
  Duration outPoint;
  ColorGrade color;

  /// Lautstärke des Originaltons, 0..1.5
  double volume;

  /// Horizontaler Bildausschnitt im Hochformat: -1 = ganz links, 0 = Mitte, 1 = ganz rechts.
  double cropX;

  Clip({
    String? id,
    required this.path,
    required this.info,
    this.proxyPath,
    this.thumbPath,
    Duration? inPoint,
    Duration? outPoint,
    ColorGrade? color,
    this.volume = 1.0,
    this.cropX = 0,
  })  : id = id ?? newId(),
        inPoint = inPoint ?? Duration.zero,
        outPoint = outPoint ?? info.duration,
        color = color ?? ColorGrade();

  String get name => p.basename(path);
  Duration get length => outPoint - inPoint;
  Duration get sourceDuration => info.duration;

  String previewPath(bool useProxy) =>
      (useProxy && proxyPath != null) ? proxyPath! : path;

  Clip copy({String? id}) => Clip(
        id: id ?? this.id,
        path: path,
        info: info,
        proxyPath: proxyPath,
        thumbPath: thumbPath,
        inPoint: inPoint,
        outPoint: outPoint,
        color: color.copy(),
        volume: volume,
        cropX: cropX,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'path': path,
        'proxyPath': proxyPath,
        'thumbPath': thumbPath,
        'info': info.toJson(),
        'inUs': inPoint.inMicroseconds,
        'outUs': outPoint.inMicroseconds,
        'color': color.toJson(),
        'volume': volume,
        'cropX': cropX,
      };

  factory Clip.fromJson(Map<String, dynamic> j) => Clip(
        id: j['id'],
        path: j['path'],
        proxyPath: j['proxyPath'],
        thumbPath: j['thumbPath'],
        info: MediaInfo.fromJson(j['info']),
        inPoint: Duration(microseconds: j['inUs']),
        outPoint: Duration(microseconds: j['outUs']),
        color: ColorGrade.fromJson(j['color']),
        volume: (j['volume'] ?? 1.0).toDouble(),
        cropX: (j['cropX'] ?? 0).toDouble(),
      );
}

/// Lautstärkepunkt der Musik. [t] ist die Zeit im Song (nicht auf der Timeline),
/// damit Punkte beim Zuschneiden an ihrer Stelle im Lied bleiben.
class VolumePoint {
  Duration t;
  double gain; // 0..1.5, 1 = unverändert
  VolumePoint(this.t, this.gain);

  VolumePoint copy() => VolumePoint(t, gain);
  Map<String, dynamic> toJson() => {'tUs': t.inMicroseconds, 'gain': gain};
  factory VolumePoint.fromJson(Map<String, dynamic> j) =>
      VolumePoint(Duration(microseconds: j['tUs']), (j['gain'] ?? 1.0).toDouble());
}

/// Weicher Übergang 0..1 (wie FFmpegs afade curve=hsin).
double smoothStep(double x) {
  final c = x.clamp(0.0, 1.0);
  return (1 - math.cos(math.pi * c)) / 2;
}

/// Ein Musikstück auf der Musikspur (zuschneidbar, mehrere pro Projekt möglich).
class MusicTrack {
  final String id;
  final String path;

  /// Länge der ganzen Musikdatei.
  final Duration duration;

  /// Wo das Stück auf der Timeline beginnt.
  Duration offset;

  /// Ausschnitt im Song: von [songStart] bis [songEnd].
  Duration songStart;
  Duration songEnd;

  /// Grundlautstärke 0..1.5
  double volume;

  /// Ein- und Ausblenden (0 = aus).
  Duration fadeIn;
  Duration fadeOut;

  /// Lautstärkekurve (sortiert nach Zeit im Song).
  List<VolumePoint> points;

  MusicTrack({
    String? id,
    required this.path,
    required this.duration,
    this.offset = Duration.zero,
    this.songStart = Duration.zero,
    Duration? songEnd,
    this.volume = 0.8,
    this.fadeIn = Duration.zero,
    this.fadeOut = Duration.zero,
    List<VolumePoint>? points,
  })  : id = id ?? newId(),
        songEnd = songEnd ?? duration,
        points = points ?? [];

  String get name => p.basename(path);

  /// Länge, die auf der Timeline belegt wird.
  Duration get length => songEnd - songStart;
  Duration get end => offset + length;

  /// Zeit im Song an einer Timeline-Position.
  Duration songTimeAt(Duration timeline) => songStart + (timeline - offset);

  bool covers(Duration timeline) => timeline >= offset && timeline < end;

  void sortPoints() => points.sort((a, b) => a.t.compareTo(b.t));

  /// Wert der Lautstärkekurve (ohne Grundlautstärke/Blenden) an einer Song-Zeit.
  double envelopeAt(Duration songTime) {
    if (points.isEmpty) return 1.0;
    if (songTime <= points.first.t) return points.first.gain;
    if (songTime >= points.last.t) return points.last.gain;
    for (var i = 0; i < points.length - 1; i++) {
      final a = points[i], b = points[i + 1];
      if (songTime < b.t) {
        final span = (b.t - a.t).inMicroseconds;
        if (span <= 0) return b.gain;
        final f = (songTime - a.t).inMicroseconds / span;
        return a.gain + (b.gain - a.gain) * smoothStep(f);
      }
    }
    return points.last.gain;
  }

  /// Faktor der Ein-/Ausblendung. [effectiveLength] = hörbare Länge
  /// (endet ggf. früher, wenn der Film vorher aufhört).
  double fadeAt(Duration rel, Duration effectiveLength) {
    var f = 1.0;
    if (fadeIn > Duration.zero && rel < fadeIn) {
      f *= smoothStep(rel.inMicroseconds / fadeIn.inMicroseconds);
    }
    final outStart = effectiveLength - fadeOut;
    if (fadeOut > Duration.zero && rel > outStart) {
      f *= smoothStep((effectiveLength - rel).inMicroseconds / fadeOut.inMicroseconds);
    }
    return f;
  }

  /// Gesamte Lautstärke an einer Timeline-Position (für die Vorschau).
  double gainAt(Duration timeline, Duration filmEnd) {
    final rel = timeline - offset;
    final effEnd = (end < filmEnd ? end : filmEnd) - offset;
    return volume * envelopeAt(songTimeAt(timeline)) * fadeAt(rel, effEnd);
  }

  MusicTrack copy({String? id}) => MusicTrack(
        id: id ?? this.id,
        path: path,
        duration: duration,
        offset: offset,
        songStart: songStart,
        songEnd: songEnd,
        volume: volume,
        fadeIn: fadeIn,
        fadeOut: fadeOut,
        points: points.map((e) => e.copy()).toList(),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'path': path,
        'durationUs': duration.inMicroseconds,
        'offsetUs': offset.inMicroseconds,
        'songStartUs': songStart.inMicroseconds,
        'songEndUs': songEnd.inMicroseconds,
        'volume': volume,
        'fadeInUs': fadeIn.inMicroseconds,
        'fadeOutUs': fadeOut.inMicroseconds,
        'points': points.map((e) => e.toJson()).toList(),
      };

  factory MusicTrack.fromJson(Map<String, dynamic> j) {
    final dur = Duration(microseconds: j['durationUs']);
    // Alte Projekte (bis 1.1.3): fadeOut war ein Schalter "am Ende 3 s ausblenden"
    final fo = j['fadeOutUs'] != null
        ? Duration(microseconds: j['fadeOutUs'])
        : (j['fadeOut'] == true ? const Duration(seconds: 3) : Duration.zero);
    return MusicTrack(
      id: j['id'],
      path: j['path'],
      duration: dur,
      offset: Duration(microseconds: j['offsetUs'] ?? 0),
      songStart: Duration(microseconds: j['songStartUs'] ?? 0),
      songEnd: j['songEndUs'] != null ? Duration(microseconds: j['songEndUs']) : dur,
      volume: (j['volume'] ?? 0.8).toDouble(),
      fadeIn: Duration(microseconds: j['fadeInUs'] ?? 0),
      fadeOut: fo,
      points: [
        for (final e in (j['points'] as List? ?? const []))
          VolumePoint.fromJson(e as Map<String, dynamic>)
      ]..sort((a, b) => a.t.compareTo(b.t)),
    );
  }
}

enum Selection { none, clip, music }

/// Ausgabeformat des Exports.
enum OutputFormat {
  landscape('Quer (Original)'),
  portraitCrop('Hoch 9:16 – zugeschnitten'),
  portraitBlur('Hoch 9:16 – unscharfer Rand');

  final String label;
  const OutputFormat(this.label);

  bool get isPortrait => this != OutputFormat.landscape;
}

/// Position auf der Timeline, aufgelöst auf Clip + Zeit in der Quelldatei.
class TimelineLocation {
  final int index;
  final Duration clipStart; // Start des Clips auf der Timeline
  final Duration sourceTime; // Zeit innerhalb der Quelldatei
  const TimelineLocation(this.index, this.clipStart, this.sourceTime);
}

/// Das gesamte Projekt: Clips in Reihenfolge + Musikstücke auf der Musikspur.
class Project extends ChangeNotifier {
  List<Clip> clips = [];

  /// Musikstücke, sortiert nach Startzeit, ohne Überlappung.
  List<MusicTrack> musicClips = [];

  /// "Musik mitschneiden": Teilen/Löschen von Video wirkt auch auf die Musik.
  bool linkMusic = false;

  /// Ausgewähltes Musikstück.
  String? selectedMusicId;

  OutputFormat format = OutputFormat.landscape;

  Selection selection = Selection.none;

  /// Zuletzt angeklickter Clip.
  String? selectedClipId;

  /// Alle ausgewählten Clips (Strg+Klick).
  final Set<String> selectedIds = {};

  final List<String> _undo = [];
  final List<String> _redo = [];

  /// Wird erhöht, wenn sich Schnitt/Farbe ändern (für die Vorschau).
  int revision = 0;
  int _savedRevision = 0;

  /// Gibt es Änderungen seit dem letzten Speichern/Öffnen?
  bool get isDirty => revision != _savedRevision && (clips.isNotEmpty || hasMusic);

  bool get hasMusic => musicClips.isNotEmpty;

  MusicTrack? get selectedMusic {
    if (selection != Selection.music) return null;
    for (final m in musicClips) {
      if (m.id == selectedMusicId) return m;
    }
    return null;
  }

  /// Musikstück, das an dieser Timeline-Position läuft.
  MusicTrack? musicAt(Duration t) {
    for (final m in musicClips) {
      if (m.covers(t)) return m;
    }
    return null;
  }

  Duration get musicEnd => musicClips.fold(Duration.zero, (a, m) => m.end > a ? m.end : a);

  void sortMusic() => musicClips.sort((a, b) => a.offset.compareTo(b.offset));

  /// Freier Bereich um ein Musikstück (Ende des vorigen, Start des nächsten).
  (Duration, Duration?) musicNeighbors(String id) {
    sortMusic();
    final i = musicClips.indexWhere((m) => m.id == id);
    final prevEnd = i > 0 ? musicClips[i - 1].end : Duration.zero;
    final nextStart = i >= 0 && i < musicClips.length - 1 ? musicClips[i + 1].offset : null;
    return (prevEnd, nextStart);
  }

  void markSaved() {
    _savedRevision = revision;
    notifyListeners();
  }

  /// Gesicherte Sitzung laden (ohne Rückgängig-Schritt).
  /// [dirty] = es gab ungespeicherte Änderungen.
  void restoreSession(String json, {required bool dirty}) {
    _restore(json);
    _undo.clear();
    _redo.clear();
    selection = Selection.none;
    selectedClipId = null;
    selectedIds.clear();
    revision++;
    _savedRevision = dirty ? revision - 1 : revision;
    notifyListeners();
  }

  Duration get totalDuration =>
      clips.fold(Duration.zero, (sum, c) => sum + c.length);

  /// Genau ein ausgewählter Clip (sonst null).
  Clip? get selectedClip {
    if (selection != Selection.clip || selectedIds.length != 1) return null;
    for (final c in clips) {
      if (c.id == selectedClipId) return c;
    }
    return null;
  }

  /// Alle ausgewählten Clips in Timeline-Reihenfolge.
  List<Clip> get selectedClips => selection == Selection.clip
      ? clips.where((c) => selectedIds.contains(c.id)).toList()
      : const [];

  bool isSelected(String id) => selection == Selection.clip && selectedIds.contains(id);

  int indexOfId(String id) => clips.indexWhere((c) => c.id == id);

  Duration clipStart(int index) {
    var t = Duration.zero;
    for (var i = 0; i < index && i < clips.length; i++) {
      t += clips[i].length;
    }
    return t;
  }

  TimelineLocation? locate(Duration t) {
    if (clips.isEmpty) return null;
    var start = Duration.zero;
    for (var i = 0; i < clips.length; i++) {
      final c = clips[i];
      final end = start + c.length;
      if (t < end || i == clips.length - 1) {
        var local = t - start;
        if (local < Duration.zero) local = Duration.zero;
        if (local > c.length) local = c.length;
        return TimelineLocation(i, start, c.inPoint + local);
      }
      start = end;
    }
    return null;
  }

  // ---------- Undo / Redo ----------

  String _snapshot() => jsonEncode({
        'clips': clips.map((c) => c.toJson()).toList(),
        'musicClips': musicClips.map((m) => m.toJson()).toList(),
        'linkMusic': linkMusic,
        'format': format.name,
      });

  void _restore(String s) {
    final j = jsonDecode(s) as Map<String, dynamic>;
    clips = (j['clips'] as List)
        .map((e) => Clip.fromJson(e as Map<String, dynamic>))
        .toList();
    if (j['musicClips'] is List) {
      musicClips = [
        for (final e in j['musicClips'] as List) MusicTrack.fromJson(e as Map<String, dynamic>)
      ];
    } else if (j['music'] is Map<String, dynamic>) {
      // Projekte bis 1.1.3: eine einzelne Musik
      musicClips = [MusicTrack.fromJson(j['music'] as Map<String, dynamic>)];
    } else {
      musicClips = [];
    }
    sortMusic();
    linkMusic = j['linkMusic'] == true;
    format = OutputFormat.values.firstWhere((f) => f.name == j['format'],
        orElse: () => OutputFormat.landscape);
    selectedIds.removeWhere((id) => indexOfId(id) < 0);
    if (selectedClipId != null && indexOfId(selectedClipId!) < 0) {
      selectedClipId = selectedIds.isEmpty ? null : selectedIds.first;
    }
    if (selection == Selection.clip && selectedIds.isEmpty) {
      selection = Selection.none;
      selectedClipId = null;
    }
    if (selectedMusicId != null && !musicClips.any((m) => m.id == selectedMusicId)) {
      selectedMusicId = null;
      if (selection == Selection.music) selection = Selection.none;
    }
  }

  /// Vor jeder Änderung aufrufen, damit sie rückgängig gemacht werden kann.
  void checkpoint() {
    _undo.add(_snapshot());
    if (_undo.length > 100) _undo.removeAt(0);
    _redo.clear();
  }

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  void undo() {
    if (_undo.isEmpty) return;
    _redo.add(_snapshot());
    _restore(_undo.removeLast());
    changed();
  }

  void redo() {
    if (_redo.isEmpty) return;
    _undo.add(_snapshot());
    _restore(_redo.removeLast());
    changed();
  }

  void changed() {
    revision++;
    notifyListeners();
  }

  /// Nur neu zeichnen (z. B. während des Ziehens), ohne Änderung zu zählen.
  void touch() => notifyListeners();

  // ---------- Bearbeitung ----------

  void addClips(List<Clip> newClips) {
    if (newClips.isEmpty) return;
    checkpoint();
    clips.addAll(newClips);
    changed();
  }

  void removeClip(String id) => removeClips({id});

  void removeClips(Set<String> ids) {
    if (!clips.any((c) => ids.contains(c.id))) return;
    checkpoint();
    if (linkMusic) {
      // Von hinten nach vorne, damit die Bereiche gültig bleiben.
      final ranges = <(Duration, Duration)>[];
      var t = Duration.zero;
      for (final c in clips) {
        if (ids.contains(c.id)) ranges.add((t, t + c.length));
        t += c.length;
      }
      for (final r in ranges.reversed) {
        cutMusicRange(r.$1, r.$2);
      }
    }
    clips.removeWhere((c) => ids.contains(c.id));
    selectedIds.removeAll(ids);
    if (selectedClipId != null && ids.contains(selectedClipId)) {
      selectedClipId = selectedIds.isEmpty ? null : selectedIds.first;
    }
    if (selectedIds.isEmpty && selection == Selection.clip) selection = Selection.none;
    changed();
  }

  void moveClip(int from, int to) {
    if (from == to || from < 0 || from >= clips.length) return;
    checkpoint();
    final c = clips.removeAt(from);
    to = to.clamp(0, clips.length);
    clips.insert(to, c);
    changed();
  }

  /// Teilt den Clip an der Quellzeit [at] in zwei Clips.
  bool splitClip(int index, Duration at) {
    if (index < 0 || index >= clips.length) return false;
    final c = clips[index];
    const minLen = Duration(milliseconds: 100);
    if (at - c.inPoint < minLen || c.outPoint - at < minLen) return false;
    checkpoint();
    if (linkMusic) _splitMusicAt(clipStart(index) + (at - c.inPoint));
    final second = c.copy(id: newId())..inPoint = at;
    c.outPoint = at;
    clips.insert(index + 1, second);
    changed();
    return true;
  }

  // ---------- Musik ----------

  /// Fügt ein Musikstück hinzu (bei Überlappung hinter das letzte Stück).
  void addMusic(MusicTrack m) {
    checkpoint();
    if (musicClips.any((o) => m.offset < o.end && o.offset < m.end)) {
      m.offset = musicEnd;
    }
    musicClips.add(m);
    sortMusic();
    selection = Selection.music;
    selectedMusicId = m.id;
    selectedClipId = null;
    selectedIds.clear();
    changed();
  }

  void removeMusic(String id) {
    if (!musicClips.any((m) => m.id == id)) return;
    checkpoint();
    musicClips.removeWhere((m) => m.id == id);
    if (selectedMusicId == id) {
      selectedMusicId = null;
      if (selection == Selection.music) selection = Selection.none;
    }
    changed();
  }

  /// Teilt das Musikstück, das an [t] (Timeline) läuft. Ohne Checkpoint.
  bool _splitMusicAt(Duration t) {
    final m = musicAt(t);
    if (m == null) return false;
    const minLen = Duration(milliseconds: 200);
    if (t - m.offset < minLen || m.end - t < minLen) return false;
    final st = m.songTimeAt(t);
    final second = m.copy(id: newId())
      ..offset = t
      ..songStart = st
      ..fadeIn = Duration.zero;
    m.songEnd = st;
    m.fadeOut = Duration.zero;
    musicClips.add(second);
    sortMusic();
    return true;
  }

  /// Musik an der Timeline-Position [t] teilen.
  bool splitMusic(Duration t) {
    final m = musicAt(t);
    if (m == null) return false;
    const minLen = Duration(milliseconds: 200);
    if (t - m.offset < minLen || m.end - t < minLen) return false;
    checkpoint();
    _splitMusicAt(t);
    changed();
    return true;
  }

  /// Entfernt den Timeline-Bereich [a, b) aus der Musik und rückt alles
  /// Spätere nach (für "Musik mitschneiden" beim Löschen von Video).
  void cutMusicRange(Duration a, Duration b) {
    if (b <= a) return;
    final gap = b - a;
    final result = <MusicTrack>[];
    for (final m in musicClips) {
      final s = m.offset, e = m.end;
      if (e <= a) {
        result.add(m); // davor
      } else if (s >= b) {
        result.add(m..offset = s - gap); // dahinter: nachrücken
      } else if (s >= a && e <= b) {
        // komplett im gelöschten Bereich -> weg
      } else if (s < a && e > b) {
        // überspannt den Bereich -> zwei Teile
        final right = m.copy(id: newId())
          ..songStart = m.songTimeAt(b)
          ..offset = a
          ..fadeIn = Duration.zero;
        m.songEnd = m.songTimeAt(a);
        m.fadeOut = Duration.zero;
        result..add(m)..add(right);
      } else if (s < a) {
        // ragt hinein -> hinten kürzen
        m.songEnd = m.songTimeAt(a);
        result.add(m);
      } else {
        // beginnt im Bereich -> vorne kürzen und nachrücken
        m.songStart = m.songTimeAt(b);
        m.offset = a;
        result.add(m);
      }
    }
    musicClips = result..sort((x, y) => x.offset.compareTo(y.offset));
    if (selectedMusicId != null && !musicClips.any((m) => m.id == selectedMusicId)) {
      selectedMusicId = null;
      if (selection == Selection.music) selection = Selection.none;
    }
  }

  void setLinkMusic(bool v) {
    if (linkMusic == v) return;
    checkpoint();
    linkMusic = v;
    changed();
  }

  void setIn(Clip c, Duration t) {
    t = _clampDur(t, Duration.zero, c.outPoint - const Duration(milliseconds: 100));
    c.inPoint = t;
    changed();
  }

  void setOut(Clip c, Duration t) {
    t = _clampDur(t, c.inPoint + const Duration(milliseconds: 100), c.sourceDuration);
    c.outPoint = t;
    changed();
  }

  void selectClip(String? id) {
    selection = id == null ? Selection.none : Selection.clip;
    selectedMusicId = null;
    selectedClipId = id;
    selectedIds
      ..clear()
      ..addAll(id == null ? const [] : [id]);
    notifyListeners();
  }

  /// Strg+Klick: Clip zur Auswahl hinzufügen bzw. entfernen.
  void toggleClip(String id) {
    if (selection != Selection.clip) selectedIds.clear();
    if (!selectedIds.remove(id)) {
      selectedIds.add(id);
      selectedClipId = id;
    } else if (selectedClipId == id) {
      selectedClipId = selectedIds.isEmpty ? null : selectedIds.last;
    }
    selection = selectedIds.isEmpty ? Selection.none : Selection.clip;
    notifyListeners();
  }

  void selectAll() {
    if (clips.isEmpty) return;
    selection = Selection.clip;
    selectedIds
      ..clear()
      ..addAll(clips.map((c) => c.id));
    selectedClipId ??= clips.first.id;
    notifyListeners();
  }

  void selectMusic(String? id) {
    final ok = id != null && musicClips.any((m) => m.id == id);
    selection = ok ? Selection.music : Selection.none;
    selectedMusicId = ok ? id : null;
    selectedClipId = null;
    selectedIds.clear();
    notifyListeners();
  }

  void setFormat(OutputFormat f) {
    if (f == format) return;
    checkpoint();
    format = f;
    changed();
  }

  // ---------- Speichern / Laden ----------

  String toJsonString() => const JsonEncoder.withIndent('  ').convert({
        'app': 'GoPro Cut',
        'version': 2,
        'clips': clips.map((c) => c.toJson()).toList(),
        'musicClips': musicClips.map((m) => m.toJson()).toList(),
        'linkMusic': linkMusic,
        'format': format.name,
      });

  void loadJsonString(String s) {
    checkpoint();
    _restore(s);
    selection = Selection.none;
    selectedClipId = null;
    selectedIds.clear();
    changed();
    markSaved();
  }
}

Duration _clampDur(Duration v, Duration lo, Duration hi) {
  if (v < lo) return lo;
  if (v > hi) return hi;
  return v;
}

String formatTime(Duration d, {bool withFrames = false, double fps = 30}) {
  if (d.isNegative) d = Duration.zero;
  final h = d.inHours;
  final m = d.inMinutes % 60;
  final s = d.inSeconds % 60;
  final two = (int v) => v.toString().padLeft(2, '0');
  final base = h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  if (!withFrames) return base;
  final cs = (d.inMilliseconds % 1000) ~/ 10;
  return '$base.${two(cs)}';
}
