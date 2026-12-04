import 'dart:io';

import 'package:path/path.dart' as p;

/// Einfaches Protokoll für Fehlerberichte.
/// Datei: %APPDATA%\GoProCut\logs\gopro_cut.log (max. ~2 MB, dann rotiert).
class AppLog {
  static File? _file;
  static RandomAccessFile? _raf;
  static final List<String> recent = [];
  static const _maxRecent = 3000;
  static const _maxBytes = 2 * 1024 * 1024;

  static String get directory {
    final base = Platform.environment['APPDATA'] ?? Directory.systemTemp.path;
    return p.join(base, 'GoProCut', 'logs');
  }

  static String? get path => _file?.path;
  static String get oldPath => p.join(directory, 'gopro_cut.old.log');

  static Future<void> init() async {
    try {
      final dir = Directory(directory);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final f = File(p.join(dir.path, 'gopro_cut.log'));
      if (f.existsSync() && f.lengthSync() > _maxBytes) {
        final old = File(oldPath);
        if (old.existsSync()) old.deleteSync();
        f.renameSync(old.path);
      }
      _file = File(p.join(dir.path, 'gopro_cut.log'));
      _raf = _file!.openSync(mode: FileMode.append);
    } catch (_) {
      _raf = null; // Protokoll ist optional
    }
  }

  static String _ts() {
    final n = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${n.year}-${two(n.month)}-${two(n.day)} ${two(n.hour)}:${two(n.minute)}:${two(n.second)}.'
        '${n.millisecond.toString().padLeft(3, '0')}';
  }

  static void _write(String level, String tag, String msg) {
    final line = '${_ts()} $level [$tag] $msg';
    recent.add(line);
    if (recent.length > _maxRecent) recent.removeRange(0, recent.length - _maxRecent);
    try {
      _raf?.writeStringSync('$line\n');
    } catch (_) {}
  }

  static void i(String tag, String msg) => _write('INFO ', tag, msg);
  static void w(String tag, String msg) => _write('WARN ', tag, msg);
  static void e(String tag, String msg, [Object? error, StackTrace? stack]) {
    final buf = StringBuffer(msg);
    if (error != null) buf.write(' | $error');
    if (stack != null) buf.write('\n$stack');
    _write('ERROR', tag, buf.toString());
  }

  static void flush() {
    try {
      _raf?.flushSync();
    } catch (_) {}
  }
}
