import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../exporter.dart';
import '../media_tools.dart';
import '../models.dart';
import '../app_log.dart';
import '../preview_engine.dart';
import '../session.dart';
import '../updater.dart';
import 'bug_report_dialog.dart';
import 'export_dialog.dart';
import 'inspector.dart';
import 'preview_panel.dart';
import 'timeline.dart';
import 'update_dialog.dart';

class EditorPage extends StatefulWidget {
  const EditorPage({super.key});

  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<EditorPage> {
  final project = Project();
  late final PreviewEngine engine;
  late final SessionStore session;
  late final AppLifecycleListener _lifecycle;
  bool _exitConfirmed = false;
  final timelineKey = GlobalKey<TimelineViewState>();

  bool dragging = false;
  String? busyText;
  bool ffmpegOk = true;
  String? projectPath;
  String appVersion = '';
  bool _checkingUpdate = false;

  static const _videoGroup = XTypeGroup(
    label: 'Videos (GoPro MP4, MOV …)',
    extensions: ['mp4', 'mov', 'm4v', 'mkv', 'avi', 'mts'],
  );
  static const _audioGroup = XTypeGroup(
    label: 'Musik',
    extensions: ['mp3', 'wav', 'm4a', 'aac', 'flac', 'ogg', 'opus', 'wma'],
  );
  static const _projectGroup = XTypeGroup(label: 'GoPro Cut Projekt', extensions: ['gpcut']);

  @override
  void initState() {
    super.initState();
    engine = PreviewEngine(project);
    HardwareKeyboard.instance.addHandler(_onKey);
    session = SessionStore(project, projectPath: () => projectPath);
    _lifecycle = AppLifecycleListener(onExitRequested: _onExitRequested);
    _restoreSession();
    _checkTools();
    // Update-Prüfung im Hintergrund, ohne den Start zu verzögern.
    Updater.currentVersion().then((v) {
      if (mounted) setState(() => appVersion = v);
    });
    Future.delayed(const Duration(seconds: 3), () => checkForUpdates(silent: true));
  }

  Future<void> _checkTools() async {
    ffmpegOk = await Tools.ffmpegAvailable();
    if (mounted) setState(() {});
    if (ffmpegOk) Tools.detectEncoders();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    session.dispose();
    HardwareKeyboard.instance.removeHandler(_onKey);
    engine.dispose();
    project.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------------
  // Tastatur
  // ------------------------------------------------------------------

  bool _onKey(KeyEvent e) {
    if (e is KeyUpEvent) return false;
    if (ModalRoute.of(context)?.isCurrent != true) return false; // Dialog offen
    final focusWidget = FocusManager.instance.primaryFocus?.context?.widget;
    if (focusWidget is EditableText) return false;

    final k = e.logicalKey;
    final ctrl = HardwareKeyboard.instance.isControlPressed;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    final repeat = e is KeyRepeatEvent;

    if (ctrl) {
      // Strg+← / Strg+→: 10 Sekunden springen (gedrückt halten = mehrfach)
      if (k == LogicalKeyboardKey.arrowLeft) {
        engine.skip(const Duration(seconds: -10));
        return true;
      }
      if (k == LogicalKeyboardKey.arrowRight) {
        engine.skip(const Duration(seconds: 10));
        return true;
      }
      if (repeat) return false;
      if (k == LogicalKeyboardKey.keyZ) {
        shift ? project.redo() : project.undo();
        return true;
      }
      if (k == LogicalKeyboardKey.keyY) {
        project.redo();
        return true;
      }
      if (k == LogicalKeyboardKey.keyS) {
        saveProject();
        return true;
      }
      if (k == LogicalKeyboardKey.keyO) {
        openProject();
        return true;
      }
      if (k == LogicalKeyboardKey.keyN) {
        newProject();
        return true;
      }
      if (k == LogicalKeyboardKey.keyI) {
        importFiles();
        return true;
      }
      if (k == LogicalKeyboardKey.keyE) {
        exportTimeline();
        return true;
      }
      if (k == LogicalKeyboardKey.keyA) {
        project.selectAll();
        return true;
      }
      return false;
    }

    if (k == LogicalKeyboardKey.arrowLeft) {
      engine.step(shift ? -10 : -1);
      return true;
    }
    if (k == LogicalKeyboardKey.arrowRight) {
      engine.step(shift ? 10 : 1);
      return true;
    }
    if (repeat) return false;
    if (k == LogicalKeyboardKey.space) {
      engine.togglePlay();
      return true;
    }
    if (k == LogicalKeyboardKey.keyI) {
      setInPoint();
      return true;
    }
    if (k == LogicalKeyboardKey.keyO) {
      setOutPoint();
      return true;
    }
    if (k == LogicalKeyboardKey.keyS) {
      splitAtPlayhead();
      return true;
    }
    if (k == LogicalKeyboardKey.delete || k == LogicalKeyboardKey.backspace) {
      deleteSelection();
      return true;
    }
    if (k == LogicalKeyboardKey.home) {
      engine.jumpToStart();
      return true;
    }
    if (k == LogicalKeyboardKey.end) {
      engine.jumpToEnd();
      return true;
    }
    if (k == LogicalKeyboardKey.escape && engine.mode == PreviewMode.source) {
      engine.exitSource();
      return true;
    }
    if (k == LogicalKeyboardKey.enter) {
      final c = project.selectedClip;
      if (c != null) {
        engine.mode == PreviewMode.source ? engine.exitSource() : engine.openSource(c);
        return true;
      }
    }
    return false;
  }

  // ------------------------------------------------------------------
  // Schneiden
  // ------------------------------------------------------------------

  /// Clip + Quellzeit an der aktuellen Position (Quellansicht oder Timeline).
  (Clip, Duration, int)? _target() {
    if (engine.mode == PreviewMode.source) {
      final c = engine.sourceClip;
      if (c == null) return null;
      return (c, engine.sourcePos.value, project.indexOfId(c.id));
    }
    final loc = project.locate(engine.playhead.value);
    if (loc == null) return null;
    return (project.clips[loc.index], loc.sourceTime, loc.index);
  }

  void setInPoint() {
    final t = _target();
    if (t == null) return;
    final (c, time, idx) = t;
    if (time >= c.outPoint - const Duration(milliseconds: 100)) {
      _toast('Anfang muss vor dem Ende liegen.');
      return;
    }
    project.checkpoint();
    project.setIn(c, time);
    project.selectClip(c.id);
    if (engine.mode == PreviewMode.timeline) engine.scrubTo(project.clipStart(idx));
  }

  void setOutPoint() {
    final t = _target();
    if (t == null) return;
    final (c, time, idx) = t;
    if (time <= c.inPoint + const Duration(milliseconds: 100)) {
      _toast('Ende muss nach dem Anfang liegen.');
      return;
    }
    project.checkpoint();
    project.setOut(c, time);
    project.selectClip(c.id);
    if (engine.mode == PreviewMode.timeline) {
      engine.scrubTo(project.clipStart(idx) + c.length - const Duration(milliseconds: 1));
    }
  }

  void splitAtPlayhead() {
    // Musikstück ausgewählt -> nur die Musik am Playhead teilen
    if (project.selection == Selection.music && engine.mode == PreviewMode.timeline) {
      if (project.splitMusic(engine.playhead.value)) {
        final m = project.musicAt(engine.playhead.value);
        if (m != null) project.selectMusic(m.id);
      } else {
        _toast('Zum Teilen muss der Playhead innerhalb eines Musikstücks liegen.');
      }
      return;
    }
    final t = _target();
    if (t == null) return;
    final (c, time, idx) = t;
    if (time <= c.inPoint || time >= c.outPoint) {
      _toast('Zum Teilen muss die Position innerhalb des Clips liegen.');
      return;
    }
    if (project.splitClip(idx, time)) {
      project.selectClip(project.clips[idx + 1].id);
      if (engine.mode == PreviewMode.source) engine.exitSource();
    }
  }

  void deleteSelection() {
    if (project.selection == Selection.music) {
      final m = project.selectedMusic;
      if (m != null) project.removeMusic(m.id);
    } else if (project.selectedIds.isNotEmpty && project.selection == Selection.clip) {
      if (engine.mode == PreviewMode.source) engine.exitSource();
      project.removeClips({...project.selectedIds});
    }
  }

  // ------------------------------------------------------------------
  // Import
  // ------------------------------------------------------------------

  Future<void> importFiles() async {
    final files = await openFiles(acceptedTypeGroups: [_videoGroup]);
    if (files.isEmpty) return;
    await importPaths(files.map((f) => f.path).toList());
  }

  Future<void> importFolder() async {
    final dir = await getDirectoryPath(confirmButtonText: 'Ordner importieren');
    if (dir == null) return;
    await importPaths([dir]);
  }

  Future<void> importPaths(List<String> paths) async {
    if (!ffmpegOk) {
      _toast('FFmpeg wurde nicht gefunden – Import nicht möglich.');
      return;
    }
    final audio = paths
        .where((x) => audioExtensions.contains(p.extension(x).toLowerCase()))
        .toList();
    for (final a in audio) {
      await addMusicFile(a);
    }

    final videos = Tools.collectVideos(paths);
    if (videos.isEmpty) {
      if (audio.isEmpty) _toast('Keine Videodateien gefunden.');
      return;
    }
    final wasEmpty = project.clips.isEmpty;
    final loaded = List<Clip?>.filled(videos.length, null);
    final errors = <String>[];
    var done = 0;
    setState(() => busyText = 'Importiere 0 / ${videos.length} …');

    // Parallel (4 gleichzeitig) einlesen, Reihenfolge bleibt erhalten.
    var next = 0;
    Future<void> worker() async {
      while (next < videos.length) {
        final i = next++;
        try {
          loaded[i] = await Tools.loadClip(videos[i]);
        } catch (e) {
          errors.add(e.toString().replaceFirst('Exception: ', ''));
        }
        done++;
        if (mounted) setState(() => busyText = 'Importiere $done / ${videos.length} …');
      }
    }

    await Future.wait(List.generate(4, (_) => worker()));
    final clips = loaded.whereType<Clip>().toList();
    AppLog.i('import', '${clips.length} von ${videos.length} Videos importiert'
        '${errors.isNotEmpty ? ', Fehler: ${errors.join(' | ')}' : ''}');
    project.addClips(clips);
    setState(() => busyText = null);
    if (clips.isNotEmpty) {
      if (wasEmpty) {
        project.selectClip(clips.first.id);
        engine.scrubTo(Duration.zero);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) => timelineKey.currentState?.fit());
      final proxies = clips.where((c) => c.proxyPath != null).length;
      _toast('${clips.length} Clip(s) importiert'
          '${proxies > 0 ? ' · $proxies mit GoPro-Proxy (flüssige Vorschau)' : ''}');
    }
    if (errors.isNotEmpty) _showError('Einige Dateien konnten nicht geladen werden', errors.join('\n\n'));
  }

  Future<void> pickMusic() async {
    final files = await openFiles(acceptedTypeGroups: [_audioGroup]);
    for (final f in files) {
      await addMusicFile(f.path);
    }
  }

  /// Fügt ein Musikstück hinzu – hinter das letzte vorhandene Stück.
  Future<void> addMusicFile(String path) async {
    try {
      setState(() => busyText = 'Lade Musik …');
      final dur = await Tools.probeAudioDuration(path);
      project.addMusic(MusicTrack(path: path, duration: dur, offset: project.musicEnd));
      AppLog.i('import', 'Musik hinzugefügt: $path (${formatTime(dur)})');
    } catch (e) {
      AppLog.e('import', 'Musik konnte nicht geladen werden: $path', e);
      _showError('Musik konnte nicht geladen werden', e.toString());
    } finally {
      if (mounted) setState(() => busyText = null);
    }
  }

  void openBugReport() {
    engine.pause();
    showBugReportDialog(
      context,
      projectJson: () => project.clips.isEmpty && !project.hasMusic ? null : project.toJsonString(),
      sessionJson: () {
        try {
          return session.file.existsSync() ? session.file.readAsStringSync() : null;
        } catch (_) {
          return null;
        }
      },
      engineState: engine.describeState,
    );
  }

  // ------------------------------------------------------------------
  // Projekt speichern / öffnen
  // ------------------------------------------------------------------

  /// Speichert das Projekt; false, wenn abgebrochen oder fehlgeschlagen.
  Future<bool> saveProject({bool saveAs = false}) async {
    var path = saveAs ? null : projectPath;
    if (path == null) {
      final loc = await getSaveLocation(
        acceptedTypeGroups: [_projectGroup],
        suggestedName: projectPath != null ? p.basename(projectPath!) : 'Projekt.gpcut',
      );
      if (loc == null) return false;
      path = loc.path;
      if (p.extension(path).toLowerCase() != '.gpcut') path = '$path.gpcut';
    }
    try {
      await File(path).writeAsString(project.toJsonString());
    } catch (e) {
      _showError('Projekt konnte nicht gespeichert werden', e.toString());
      return false;
    }
    project.markSaved();
    setState(() => projectPath = path);
    _toast('Projekt gespeichert: ${p.basename(path)}');
    return true;
  }

  /// Fragt bei ungespeicherten Änderungen nach. true = weitermachen.
  /// [when] ergänzt den Satz, z. B. "vor dem Update".
  Future<bool> confirmUnsaved({String when = 'vorher'}) async {
    if (!project.isDirty) return true;
    final choice = await _askSave(when);
    if (choice == 'discard') return true;
    if (choice == 'save') return saveProject();
    return false;
  }

  /// 'save', 'discard' oder 'cancel'
  Future<String> _askSave(String when) async {
    final name = projectPath == null ? 'Dein Projekt' : '„${p.basenameWithoutExtension(projectPath!)}“';
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.save_outlined, size: 32),
        title: const Text('Änderungen speichern?'),
        content: Text('$name hat ungespeicherte Änderungen '
            '(${project.clips.length} Clip${project.clips.length == 1 ? '' : 's'}, '
            '${formatTime(project.totalDuration)}). Möchtest du sie $when speichern?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, 'cancel'), child: const Text('Abbrechen')),
          TextButton(onPressed: () => Navigator.pop(ctx, 'discard'), child: const Text('Nicht speichern')),
          FilledButton(
            autofocus: true,
            onPressed: () => Navigator.pop(ctx, 'save'),
            child: Text(projectPath == null ? 'Speichern …' : 'Speichern'),
          ),
        ],
      ),
    );
    return choice ?? 'cancel';
  }

  // ------------------------------------------------------------------
  // Sitzung: automatisch sichern, beim Start wiederherstellen,
  // beim Schließen nachfragen
  // ------------------------------------------------------------------

  Future<void> _restoreSession() async {
    final s = await session.restoreInto();
    session.start();
    if (s == null || !mounted) return;
    AppLog.i('session', 'Wiederhergestellt: ${project.clips.length} Clips, ${project.musicClips.length} Musik, '
        'ungespeichert=${s.dirty}, Projekt=${s.projectPath ?? '-'}');
    setState(() => projectPath = s.projectPath);
    if (project.clips.isEmpty && !project.hasMusic) return;
    engine.scrubTo(Duration.zero);
    WidgetsBinding.instance.addPostFrameCallback((_) => timelineKey.currentState?.fit());
    final missing = project.clips.where((c) => !File(c.path).existsSync()).length;
    final what = s.dirty
        ? 'Letzter Bearbeitungsstand wiederhergestellt (noch nicht gespeichert)'
        : 'Projekt „${p.basenameWithoutExtension(s.projectPath ?? 'Projekt')}“ wieder geöffnet';
    _toast(missing > 0 ? '$what · $missing Videodatei(en) fehlen' : what);
  }

  Future<AppExitResponse> _onExitRequested() async {
    AppLog.i('app', 'Beenden angefordert (ungespeichert=${project.isDirty})');
    AppLog.flush();
    if (_exitConfirmed) return AppExitResponse.exit;
    engine.pause();
    if (project.isDirty) {
      final choice = await _askSave('vor dem Schließen');
      if (choice == 'cancel') return AppExitResponse.cancel;
      if (choice == 'save' && !await saveProject()) return AppExitResponse.cancel;
      if (choice == 'discard') {
        await session.discardChanges();
        _exitConfirmed = true;
        return AppExitResponse.exit;
      }
    }
    await session.save();
    _exitConfirmed = true;
    return AppExitResponse.exit;
  }

  Future<void> newProject() async {
    if (!await confirmUnsaved()) return;
    if (engine.mode == PreviewMode.source) await engine.exitSource();
    engine.pause();
    project.loadJsonString('{"clips": [], "musicClips": []}');
    setState(() => projectPath = null);
    await session.clear();
    engine.scrubTo(Duration.zero);
  }

  // ------------------------------------------------------------------
  // Updates
  // ------------------------------------------------------------------

  /// [silent]: beim Start – ohne Internet o. Ä. kein Hinweis.
  Future<void> checkForUpdates({bool silent = false}) async {
    if (_checkingUpdate) return;
    _checkingUpdate = true;
    try {
      final release = await Updater.checkForUpdate();
      AppLog.i('update', 'Prüfung: ${release == null ? 'aktuell' : 'neu: ${release.tag}'}');
      if (!mounted) return;
      if (release == null) {
        if (!silent) _toast('GoPro Cut ist aktuell (Version $appVersion).');
        return;
      }
      if (silent) {
        _showUpdateSnack(release);
      } else {
        _openUpdateDialog(release);
      }
    } catch (e) {
      AppLog.w('update', 'Prüfung nicht möglich: $e');
      if (!silent) _toast('Update-Prüfung nicht möglich – keine Verbindung zu GitHub.');
    } finally {
      _checkingUpdate = false;
    }
  }

  void _showUpdateSnack(ReleaseInfo r) {
    final firstLines = r.notes
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty && !l.startsWith('#'))
        .take(3)
        .join('\n');
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        width: 560,
        duration: const Duration(seconds: 20),
        showCloseIcon: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Update auf ${r.tag} verfügbar – jetzt installieren?',
                style: const TextStyle(fontWeight: FontWeight.w600)),
            if (firstLines.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(firstLines, maxLines: 3, overflow: TextOverflow.ellipsis),
            ],
          ],
        ),
        action: SnackBarAction(label: 'Details & Installieren', onPressed: () => _openUpdateDialog(r)),
      ));
  }

  void _openUpdateDialog(ReleaseInfo r) {
    engine.pause();
    showUpdateDialog(context, r, appVersion, confirmUnsaved: () async {
      final ok = await confirmUnsaved(when: 'vor dem Update');
      // Stand sichern, damit er nach dem Neustart wieder da ist.
      if (ok) await session.save();
      return ok;
    });
  }

  Future<void> openProject() async {
    if (!await confirmUnsaved()) return;
    final f = await openFile(acceptedTypeGroups: [_projectGroup]);
    if (f == null) return;
    try {
      if (engine.mode == PreviewMode.source) await engine.exitSource();
      project.loadJsonString(await File(f.path).readAsString());
      final missing = project.clips.where((c) => !File(c.path).existsSync()).length;
      setState(() => projectPath = f.path);
      engine.scrubTo(Duration.zero);
      WidgetsBinding.instance.addPostFrameCallback((_) => timelineKey.currentState?.fit());
      if (missing > 0) _toast('$missing Videodatei(en) wurden nicht gefunden.');
    } catch (e) {
      _showError('Projekt konnte nicht geöffnet werden', e.toString());
    }
  }

  // ------------------------------------------------------------------
  // Export
  // ------------------------------------------------------------------

  Clip? _clipForExport() {
    final sel = project.selectedClips;
    if (sel.isNotEmpty) return sel.last;
    final loc = project.locate(engine.playhead.value);
    return loc == null ? null : project.clips[loc.index];
  }

  String _ensureMp4(String path) =>
      p.extension(path).toLowerCase() == '.mp4' ? path : '$path.mp4';

  /// Export-Button: bei Mehrfachauswahl die Auswahl, sonst den Clip.
  Future<void> exportClipOrSelection() async {
    if (project.selectedClips.length > 1) {
      await exportSelection(combined: false);
    } else {
      await exportClip();
    }
  }

  /// Mehrere ausgewählte Clips: einzeln in einen Ordner oder als ein Video.
  Future<void> exportSelection({required bool combined}) async {
    final sel = project.selectedClips;
    if (sel.isEmpty) return;
    engine.pause();
    final s = await showExportDialog(
        context, combined ? ExportKind.selectionCombined : ExportKind.allClips, project,
        count: sel.length);
    if (s == null) return;
    if (combined) {
      final loc = await getSaveLocation(
        acceptedTypeGroups: [const XTypeGroup(label: 'MP4-Video', extensions: ['mp4'])],
        suggestedName: 'Auswahl.mp4',
        initialDirectory: p.dirname(sel.first.path),
      );
      if (loc == null) return;
      await _runJobs([Exporter.timelineJob(project, _ensureMp4(loc.path), s, only: sel)]);
    } else {
      final dir = await getDirectoryPath(confirmButtonText: 'Hier speichern');
      if (dir == null) return;
      await _runJobs(_clipJobs(sel, dir, s));
    }
  }

  List<ExportJob> _clipJobs(List<Clip> clips, String dir, ExportSettings s) {
    final jobs = <ExportJob>[];
    final used = <String>{};
    for (final c in clips) {
      final i = project.indexOfId(c.id);
      final base = p.basenameWithoutExtension(c.path);
      final prefix = (i + 1).toString().padLeft(2, '0');
      var name = '${prefix}_$base.mp4';
      var n = 2;
      while (used.contains(name.toLowerCase())) {
        name = '${prefix}_${base}_$n.mp4';
        n++;
      }
      used.add(name.toLowerCase());
      jobs.add(Exporter.clipJob(c, p.join(dir, name), s, format: project.format));
    }
    return jobs;
  }

  Future<void> exportClip([Clip? clip]) async {
    clip ??= _clipForExport();
    if (clip == null) {
      _toast('Kein Clip ausgewählt.');
      return;
    }
    engine.pause();
    final s = await showExportDialog(context, ExportKind.singleClip, project);
    if (s == null) return;
    final base = p.basenameWithoutExtension(clip.path);
    final loc = await getSaveLocation(
      acceptedTypeGroups: [const XTypeGroup(label: 'MP4-Video', extensions: ['mp4'])],
      suggestedName: '${base}_schnitt.mp4',
      initialDirectory: p.dirname(clip.path),
    );
    if (loc == null) return;
    await _runJobs([Exporter.clipJob(clip, _ensureMp4(loc.path), s, format: project.format)]);
  }

  Future<void> exportAllClips() async {
    if (project.clips.isEmpty) return;
    engine.pause();
    final s = await showExportDialog(context, ExportKind.allClips, project,
        count: project.clips.length);
    if (s == null) return;
    final dir = await getDirectoryPath(confirmButtonText: 'Hier speichern');
    if (dir == null) return;
    await _runJobs(_clipJobs(project.clips, dir, s));
  }

  Future<void> exportTimeline() async {
    if (project.clips.isEmpty) {
      _toast('Die Timeline ist leer.');
      return;
    }
    engine.pause();
    final s = await showExportDialog(context, ExportKind.timeline, project);
    if (s == null) return;
    final loc = await getSaveLocation(
      acceptedTypeGroups: [const XTypeGroup(label: 'MP4-Video', extensions: ['mp4'])],
      suggestedName: 'GoPro_Film.mp4',
      initialDirectory: p.dirname(project.clips.first.path),
    );
    if (loc == null) return;
    await _runJobs([Exporter.timelineJob(project, _ensureMp4(loc.path), s)]);
  }

  Future<void> _runJobs(List<ExportJob> jobs) async {
    if (!mounted) return;
    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => ExportProgressDialog(jobs: jobs),
    );
  }

  // ------------------------------------------------------------------
  // UI-Helfer
  // ------------------------------------------------------------------

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(msg),
        behavior: SnackBarBehavior.floating,
        width: 520,
        duration: const Duration(seconds: 3),
      ));
  }

  void _showError(String title, String text) {
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(child: SelectableText(text)),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: DropTarget(
        onDragEntered: (_) => setState(() => dragging = true),
        onDragExited: (_) => setState(() => dragging = false),
        onDragDone: (d) {
          setState(() => dragging = false);
          importPaths(d.files.map((f) => f.path).toList());
        },
        child: Stack(
          children: [
            Column(
              children: [
                _toolbar(),
                if (!ffmpegOk)
                  MaterialBanner(
                    content: const Text(
                        'FFmpeg wurde nicht gefunden. Import und Export funktionieren erst, '
                        'wenn ffmpeg.exe im Ordner "ffmpeg" neben dem Programm liegt.'),
                    actions: [TextButton(onPressed: _checkTools, child: const Text('Erneut prüfen'))],
                  ),
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: PreviewPanel(
                          engine: engine,
                          project: project,
                          onSetIn: setInPoint,
                          onSetOut: setOutPoint,
                          onSplit: splitAtPlayhead,
                          onImport: importFiles,
                        ),
                      ),
                      const VerticalDivider(width: 1),
                      SizedBox(
                        width: 320,
                        child: Inspector(
                          project: project,
                          engine: engine,
                          onExportClip: exportClip,
                          onExportSelection: exportSelection,
                          onPickMusic: pickMusic,
                          onDelete: deleteSelection,
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                SizedBox(
                  height: 236,
                  child: TimelineView(
                    key: timelineKey,
                    project: project,
                    engine: engine,
                    onAddMusic: pickMusic,
                    onImport: importFiles,
                  ),
                ),
              ],
            ),
            if (dragging)
              Positioned.fill(
                child: IgnorePointer(
                  child: Container(
                    color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.18),
                    alignment: Alignment.center,
                    child: const Card(
                      child: Padding(
                        padding: EdgeInsets.all(24),
                        child: Text('Videos, Ordner oder Musik hier loslassen',
                            style: TextStyle(fontSize: 20)),
                      ),
                    ),
                  ),
                ),
              ),
            if (busyText != null)
              Positioned.fill(
                child: Container(
                  color: Colors.black45,
                  alignment: Alignment.center,
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        const SizedBox(
                            width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 3)),
                        const SizedBox(width: 16),
                        Text(busyText!),
                      ]),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _toolbar() {
    final cs = Theme.of(context).colorScheme;
    return Container(
      height: 48,
      color: cs.surfaceContainerLowest,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: ListenableBuilder(
        listenable: project,
        builder: (context, _) {
          final hasClips = project.clips.isNotEmpty;
          final nSel = project.selectedClips.length;
          return Row(
            children: [
              Icon(Icons.movie_filter_rounded, color: cs.primary),
              const SizedBox(width: 8),
              const Text('GoPro Cut', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
              if (projectPath != null || hasClips) ...[
                const SizedBox(width: 10),
                Tooltip(
                  message: project.isDirty
                      ? 'Ungespeicherte Änderungen – werden automatisch gesichert und beim Schließen nachgefragt'
                      : 'Alles gespeichert',
                  child: Text(
                    '· ${projectPath == null ? 'Unbenanntes Projekt' : p.basenameWithoutExtension(projectPath!)}'
                    '${project.isDirty ? '  •' : ''}',
                    style: TextStyle(color: cs.onSurfaceVariant),
                  ),
                ),
              ],
              const SizedBox(width: 20),
              _tb(Icons.video_library_outlined, 'Videos importieren', importFiles, tip: 'Strg+I'),
              _tb(Icons.folder_open_outlined, 'Ordner', importFolder,
                  tip: 'Ganzen GoPro-Ordner (z. B. DCIM\\100GOPRO) importieren'),
              _tb(Icons.music_note_outlined, 'Musik', pickMusic),
              const SizedBox(width: 6),
              _iconBtn(Icons.undo, 'Rückgängig (Strg+Z)', project.canUndo ? project.undo : null),
              _iconBtn(Icons.redo, 'Wiederholen (Strg+Y)', project.canRedo ? project.redo : null),
              const Spacer(),
              PopupMenuButton<String>(
                tooltip: 'Menü',
                icon: Badge(
                  isLabelVisible: project.isDirty,
                  smallSize: 7,
                  child: const Icon(Icons.menu_rounded),
                ),
                onSelected: (v) {
                  if (v == 'save') saveProject();
                  if (v == 'saveas') saveProject(saveAs: true);
                  if (v == 'open') openProject();
                  if (v == 'new') newProject();
                  if (v == 'update') checkForUpdates();
                  if (v == 'bug') openBugReport();
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'new', child: Text('Neues Projekt  (Strg+N)')),
                  const PopupMenuItem(value: 'open', child: Text('Projekt öffnen …  (Strg+O)')),
                  const PopupMenuItem(value: 'save', child: Text('Projekt speichern  (Strg+S)')),
                  const PopupMenuItem(value: 'saveas', child: Text('Speichern unter …')),
                  const PopupMenuDivider(),
                  const PopupMenuItem(
                    value: 'bug',
                    child: Row(children: [
                      Icon(Icons.bug_report_outlined, size: 18),
                      SizedBox(width: 10),
                      Text('Fehlerbericht erstellen …'),
                    ]),
                  ),
                  const PopupMenuItem(
                    value: 'update',
                    child: Row(children: [
                      Icon(Icons.system_update_alt, size: 18),
                      SizedBox(width: 10),
                      Text('Nach Updates suchen'),
                    ]),
                  ),
                  PopupMenuItem(
                    enabled: false,
                    height: 28,
                    child: Text('GoPro Cut ${appVersion.isEmpty ? '' : 'Version $appVersion'}',
                        style: const TextStyle(fontSize: 12)),
                  ),
                ],
              ),
              const SizedBox(width: 8),
              _formatMenu(),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: hasClips ? exportClipOrSelection : null,
                icon: const Icon(Icons.content_cut, size: 18),
                label: Text(nSel > 1 ? 'Auswahl exportieren ($nSel)' : 'Clip exportieren'),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: hasClips ? exportAllClips : null,
                icon: const Icon(Icons.burst_mode_outlined, size: 18),
                label: const Text('Alle Clips einzeln'),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: hasClips ? exportTimeline : null,
                icon: const Icon(Icons.file_upload_outlined, size: 18),
                label: const Text('Film exportieren'),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _formatMenu() {
    final f = project.format;
    return PopupMenuButton<OutputFormat>(
      tooltip: 'Ausgabeformat (Quer oder Hochformat)',
      initialValue: f,
      onSelected: project.setFormat,
      itemBuilder: (_) => [
        for (final o in OutputFormat.values)
          PopupMenuItem(
            value: o,
            child: Row(children: [
              Icon(o.isPortrait ? Icons.stay_current_portrait : Icons.stay_current_landscape, size: 18),
              const SizedBox(width: 10),
              Text(o.label),
            ]),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(f.isPortrait ? Icons.stay_current_portrait : Icons.stay_current_landscape, size: 18),
          const SizedBox(width: 6),
          Text(f.isPortrait ? 'Hoch 9:16' : 'Quer'),
          const Icon(Icons.arrow_drop_down, size: 20),
        ]),
      ),
    );
  }

  Widget _tb(IconData icon, String label, VoidCallback onTap, {String? tip}) {
    final b = TextButton.icon(onPressed: onTap, icon: Icon(icon, size: 19), label: Text(label));
    return tip == null ? b : Tooltip(message: tip, child: b);
  }

  Widget _iconBtn(IconData icon, String tip, VoidCallback? onTap) =>
      IconButton(onPressed: onTap, icon: Icon(icon, size: 20), tooltip: tip);
}
