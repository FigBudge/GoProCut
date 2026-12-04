import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'models.dart';

/// Gesicherter Stand der letzten Sitzung.
class SessionData {
  final String projectJson;
  final String? projectPath;
  final bool dirty;
  final DateTime? savedAt;
  const SessionData(this.projectJson, this.projectPath, this.dirty, this.savedAt);
}

/// Sichert den Bearbeitungsstand automatisch, damit nach dem Schließen,
/// einem Absturz oder einem Update nichts verloren geht.
///
/// Datei: %APPDATA%\GoProCut\session.json
class SessionStore {
  final Project project;
  final File file;
  String? Function() projectPath;
  final Duration delay;

  Timer? _timer;
  int _lastWrittenRevision = -1;
  bool _paused = false;

  SessionStore(this.project, {required this.projectPath, File? file, this.delay = const Duration(seconds: 1)})
      : file = file ?? defaultFile();

  static File defaultFile() {
    final base = Platform.environment['APPDATA'] ?? Directory.systemTemp.path;
    return File(p.join(base, 'GoProCut', 'session.json'));
  }

  void start() {
    project.addListener(_onChange);
  }

  void dispose() {
    _timer?.cancel();
    project.removeListener(_onChange);
  }

  void _onChange() {
    if (_paused) return;
    // Nur Inhaltsänderungen (revision) und Speichern (dirty-Wechsel) sichern,
    // reine Auswahl-Änderungen nicht.
    _timer?.cancel();
    _timer = Timer(delay, () => save());
  }

  /// Sofort sichern (z. B. vor dem Beenden).
  Future<void> save() async {
    _timer?.cancel();
    final hasContent = project.clips.isNotEmpty || project.music != null;
    if (!hasContent && projectPath() == null) {
      await clear();
      return;
    }
    final data = jsonEncode({
      'app': 'GoPro Cut',
      'version': 1,
      'savedAt': DateTime.now().toIso8601String(),
      'projectPath': projectPath(),
      'dirty': project.isDirty,
      'project': jsonDecode(project.toJsonString()),
    });
    try {
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(data, flush: true);
      if (await file.exists()) await file.delete();
      await tmp.rename(file.path);
      _lastWrittenRevision = project.revision;
    } catch (_) {
      // Sicherung ist "best effort" – nie die Bedienung stören.
    }
  }

  bool get upToDate => _lastWrittenRevision == project.revision && _timer?.isActive != true;

  Future<void> clear() async {
    _timer?.cancel();
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  /// Letzte Sitzung lesen (null, wenn keine oder unlesbar).
  Future<SessionData?> load() async {
    try {
      if (!await file.exists()) return null;
      final j = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final proj = j['project'];
      if (proj is! Map<String, dynamic>) return null;
      return SessionData(
        jsonEncode(proj),
        j['projectPath'] as String?,
        j['dirty'] == true,
        DateTime.tryParse(j['savedAt']?.toString() ?? ''),
      );
    } catch (_) {
      return null;
    }
  }

  /// Wiederherstellen, ohne dabei sofort neu zu sichern.
  Future<SessionData?> restoreInto() async {
    final s = await load();
    if (s == null) return null;
    _paused = true;
    try {
      project.restoreSession(s.projectJson, dirty: s.dirty);
    } catch (_) {
      return null;
    } finally {
      _paused = false;
    }
    _lastWrittenRevision = project.revision;
    return s;
  }

  /// "Nicht speichern" beim Beenden: Änderungen verwerfen. War ein Projekt
  /// gespeichert, öffnet der nächste Start wieder dessen gespeicherten Stand.
  Future<void> discardChanges() async {
    _timer?.cancel();
    _paused = true;
    final path = projectPath();
    if (path != null && await File(path).exists()) {
      try {
        final saved = await File(path).readAsString();
        final data = jsonEncode({
          'app': 'GoPro Cut',
          'version': 1,
          'savedAt': DateTime.now().toIso8601String(),
          'projectPath': path,
          'dirty': false,
          'project': jsonDecode(saved),
        });
        await file.parent.create(recursive: true);
        await file.writeAsString(data, flush: true);
        return;
      } catch (_) {}
    }
    await clear();
  }
}
