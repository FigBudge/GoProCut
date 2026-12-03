import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'models.dart';

const videoExtensions = {'.mp4', '.mov', '.m4v', '.mkv', '.avi', '.mts'};
const audioExtensions = {'.mp3', '.wav', '.m4a', '.aac', '.flac', '.ogg', '.opus', '.wma'};

/// Zugriff auf die mitgelieferten FFmpeg-/FFprobe-Programme.
class Tools {
  static String ffmpeg = 'ffmpeg';
  static String ffprobe = 'ffprobe';
  static late Directory tempDir;

  /// Bestes verfügbares H.264- bzw. H.265-Encoder (Hardware wenn möglich).
  static String h264Encoder = 'libx264';
  static String hevcEncoder = 'libx265';
  static bool encodersDetected = false;

  static Future<void> init() async {
    final exeDir = p.dirname(Platform.resolvedExecutable);
    final candidates = [
      p.join(exeDir, 'ffmpeg'),
      // Beim Entwickeln: Projektordner/third_party/ffmpeg
      p.join(Directory.current.path, 'third_party', 'ffmpeg'),
    ];
    for (final dir in candidates) {
      final f = File(p.join(dir, 'ffmpeg.exe'));
      if (f.existsSync()) {
        ffmpeg = f.path;
        ffprobe = p.join(dir, 'ffprobe.exe');
        break;
      }
    }
    tempDir = Directory(p.join(Directory.systemTemp.path, 'gopro_cut'));
    if (!tempDir.existsSync()) tempDir.createSync(recursive: true);
  }

  static Future<bool> ffmpegAvailable() async {
    try {
      final r = await Process.run(ffmpeg, ['-hide_banner', '-version']);
      return r.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  /// Testet kurz, welche Hardware-Encoder tatsächlich funktionieren.
  static Future<void> detectEncoders() async {
    Future<bool> test(String enc) async {
      try {
        final r = await Process.run(ffmpeg, [
          '-hide_banner', '-loglevel', 'error',
          '-f', 'lavfi', '-i', 'color=black:s=640x360:d=0.3',
          '-pix_fmt', enc.endsWith('_qsv') ? 'nv12' : 'yuv420p',
          '-c:v', enc, '-f', 'null', '-',
        ]).timeout(const Duration(seconds: 15));
        return r.exitCode == 0;
      } catch (_) {
        return false;
      }
    }

    for (final hw in ['nvenc', 'qsv', 'amf']) {
      if (await test('h264_$hw')) {
        h264Encoder = 'h264_$hw';
        if (await test('hevc_$hw')) hevcEncoder = 'hevc_$hw';
        break;
      }
    }
    encodersDetected = true;
  }

  static Future<MediaInfo> probe(String path) async {
    final r = await Process.run(ffprobe, [
      '-v', 'error',
      '-print_format', 'json',
      '-show_streams', '-show_format',
      path,
    ], stdoutEncoding: utf8);
    if (r.exitCode != 0) {
      throw Exception('ffprobe konnte "${p.basename(path)}" nicht lesen.\n${r.stderr}');
    }
    final j = jsonDecode(r.stdout as String) as Map<String, dynamic>;
    final streams = (j['streams'] as List? ?? []).cast<Map<String, dynamic>>();
    final format = j['format'] as Map<String, dynamic>? ?? {};
    Map<String, dynamic>? v;
    var hasAudio = false;
    for (final s in streams) {
      final type = s['codec_type'];
      final disposition = s['disposition'] as Map<String, dynamic>?;
      final isCover = disposition?['attached_pic'] == 1;
      if (type == 'video' && v == null && !isCover) v = s;
      if (type == 'audio') hasAudio = true;
    }
    final durStr = (format['duration'] ?? v?['duration'] ?? '0').toString();
    final dur = Duration(microseconds: ((double.tryParse(durStr) ?? 0) * 1e6).round());
    var rate = (v?['avg_frame_rate'] ?? '30/1').toString();
    if (rate == '0/0') rate = (v?['r_frame_rate'] ?? '30/1').toString();
    return MediaInfo(
      duration: dur,
      width: (v?['width'] ?? 0) as int,
      height: (v?['height'] ?? 0) as int,
      frameRate: rate,
      hasAudio: hasAudio,
      codec: (v?['codec_name'] ?? '').toString(),
    );
  }

  static Future<Duration> probeAudioDuration(String path) async {
    final info = await probe(path);
    return info.duration;
  }

  /// Sucht die GoPro-Proxydatei (.LRV) zu einer Videodatei.
  /// GX010123.MP4 -> GL010123.LRV  (HERO6+),  GOPR0123.MP4 -> GOPR0123.LRV
  static String? findProxy(String videoPath) {
    final dir = p.dirname(videoPath);
    final base = p.basenameWithoutExtension(videoPath);
    final names = <String>{'$base.LRV'};
    if (base.length >= 2 && base.toUpperCase().startsWith('G')) {
      names.add('${base[0]}L${base.substring(2)}.LRV');
    }
    for (final n in names) {
      final f = File(p.join(dir, n));
      if (f.existsSync()) return f.path;
    }
    return null;
  }

  /// GoPro-Vorschaubild (.THM ist ein kleines JPEG).
  static String? findThm(String videoPath) {
    final f = File(p.setExtension(videoPath, '.THM'));
    return f.existsSync() ? f.path : null;
  }

  static Future<String?> makeThumbnail(String videoPath, Duration at) async {
    final out = p.join(tempDir.path,
        '${videoPath.hashCode.toUnsigned(32).toRadixString(16)}_${at.inMilliseconds}.jpg');
    if (File(out).existsSync()) return out;
    try {
      final r = await Process.run(ffmpeg, [
        '-hide_banner', '-loglevel', 'error', '-y',
        '-ss', (at.inMilliseconds / 1000).toStringAsFixed(3),
        '-i', videoPath,
        '-frames:v', '1',
        '-vf', 'scale=240:-2',
        '-q:v', '5',
        out,
      ]);
      if (r.exitCode == 0 && File(out).existsSync()) return out;
    } catch (_) {}
    return null;
  }

  /// Sortierschlüssel für GoPro-Dateinamen, damit Kapitel einer Aufnahme
  /// in der richtigen Reihenfolge landen.
  static int compareGoPro(String a, String b) {
    final ka = _goProKey(p.basename(a));
    final kb = _goProKey(p.basename(b));
    if (ka != null && kb != null) {
      final c = ka.$1.compareTo(kb.$1);
      if (c != 0) return c;
      return ka.$2.compareTo(kb.$2);
    }
    if (ka != null) return -1;
    if (kb != null) return 1;
    return p.basename(a).toLowerCase().compareTo(p.basename(b).toLowerCase());
  }

  static final _newGoPro = RegExp(r'^G[A-Z](\d{2})(\d{4})\.', caseSensitive: false);
  static final _oldGoPro = RegExp(r'^GOPR(\d{4})\.', caseSensitive: false);
  static final _oldChapter = RegExp(r'^GP(\d{2})(\d{4})\.', caseSensitive: false);

  /// (Dateinummer, Kapitel)
  static (int, int)? _goProKey(String name) {
    var m = _oldGoPro.firstMatch(name);
    if (m != null) return (int.parse(m.group(1)!), 0);
    m = _oldChapter.firstMatch(name);
    if (m != null) return (int.parse(m.group(2)!), int.parse(m.group(1)!));
    m = _newGoPro.firstMatch(name);
    if (m != null) return (int.parse(m.group(2)!), int.parse(m.group(1)!));
    return null;
  }

  /// Sammelt Videodateien aus Dateien und (rekursiv) Ordnern.
  static List<String> collectVideos(Iterable<String> paths) {
    final out = <String>[];
    for (final path in paths) {
      final type = FileSystemEntity.typeSync(path);
      if (type == FileSystemEntityType.directory) {
        for (final e in Directory(path).listSync(recursive: true)) {
          if (e is File && videoExtensions.contains(p.extension(e.path).toLowerCase())) {
            out.add(e.path);
          }
        }
      } else if (videoExtensions.contains(p.extension(path).toLowerCase())) {
        out.add(path);
      }
    }
    out.sort(compareGoPro);
    return out;
  }

  static Future<Clip> loadClip(String path) async {
    final info = await probe(path);
    if (info.width == 0) {
      throw Exception('"${p.basename(path)}" enthält keine Videospur.');
    }
    var thumb = findThm(path);
    thumb ??= await makeThumbnail(
        path, info.duration > const Duration(seconds: 2) ? const Duration(seconds: 1) : Duration.zero);
    return Clip(path: path, info: info, proxyPath: findProxy(path), thumbPath: thumb);
  }
}
