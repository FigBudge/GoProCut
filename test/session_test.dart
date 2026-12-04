import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gopro_cut/models.dart';
import 'package:gopro_cut/session.dart';
import 'package:path/path.dart' as p;

const _info = MediaInfo(
    duration: Duration(seconds: 10), width: 1920, height: 1080, frameRate: '60', hasAudio: true, codec: 'h264');

Project _project() => Project()
  ..clips = [
    Clip(path: r'C:\GoPro\GX010001.MP4', info: _info, inPoint: const Duration(seconds: 2)),
    Clip(path: r'C:\GoPro\GX020001.MP4', info: _info),
  ];

void main() {
  late Directory tmp;
  late File file;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('gopro_session_');
    file = File(p.join(tmp.path, 'GoProCut', 'session.json'));
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test('Bearbeitungsstand wird gesichert und beim nächsten Start wiederhergestellt', () async {
    final a = _project();
    a.checkpoint();
    a.clips[0].outPoint = const Duration(seconds: 7);
    a.clips[1].color = ColorGrade(saturation: 30);
    a.format = OutputFormat.portraitCrop;
    a.musicClips = [MusicTrack(path: r'C:\Musik\song.mp3', duration: const Duration(minutes: 3), volume: 0.5)];
    a.changed();
    expect(a.isDirty, isTrue);
    final storeA = SessionStore(a, projectPath: () => null, file: file);
    await storeA.save();
    expect(file.existsSync(), isTrue);

    // "Neuer Programmstart"
    final b = Project();
    final storeB = SessionStore(b, projectPath: () => null, file: file);
    final s = await storeB.restoreInto();
    expect(s, isNotNull);
    expect(s!.dirty, isTrue);
    expect(b.isDirty, isTrue, reason: 'ungespeichert bleibt ungespeichert');
    expect(b.clips.length, 2);
    expect(b.clips[0].inPoint, const Duration(seconds: 2));
    expect(b.clips[0].outPoint, const Duration(seconds: 7));
    expect(b.clips[1].color.saturation, 30);
    expect(b.format, OutputFormat.portraitCrop);
    expect(b.musicClips.single.volume, 0.5);
    expect(b.canUndo, isFalse);
  });

  test('gespeichertes Projekt kommt als "gespeichert" zurück, mit Pfad', () async {
    final a = _project()..changed();
    a.markSaved();
    final store = SessionStore(a, projectPath: () => r'C:\Projekte\Urlaub.gpcut', file: file);
    await store.save();
    final b = Project();
    final s = await SessionStore(b, projectPath: () => null, file: file).restoreInto();
    expect(s!.projectPath, r'C:\Projekte\Urlaub.gpcut');
    expect(b.isDirty, isFalse);
    expect(b.clips.length, 2);
  });

  test('Änderungen werden automatisch (verzögert) gesichert', () async {
    final a = Project();
    final store = SessionStore(a, projectPath: () => null, file: file, delay: const Duration(milliseconds: 50))
      ..start();
    a.addClips(_project().clips);
    expect(file.existsSync(), isFalse);
    await Future.delayed(const Duration(milliseconds: 200));
    expect(file.existsSync(), isTrue);
    expect(store.upToDate, isTrue);
    store.dispose();
  });

  test('"Nicht speichern" ohne Projektdatei verwirft die Sitzung', () async {
    final a = _project()..changed();
    final store = SessionStore(a, projectPath: () => null, file: file);
    await store.save();
    await store.discardChanges();
    expect(file.existsSync(), isFalse);
    expect(await SessionStore(Project(), projectPath: () => null, file: file).restoreInto(), isNull);
  });

  test('"Nicht speichern" mit Projektdatei öffnet beim nächsten Start den gespeicherten Stand', () async {
    final saved = _project();
    final projFile = File(p.join(tmp.path, 'Urlaub.gpcut'))..writeAsStringSync(saved.toJsonString());
    final a = Project()..loadJsonString(projFile.readAsStringSync());
    a.checkpoint();
    a.clips.removeLast(); // ungespeicherte Änderung
    a.changed();
    final store = SessionStore(a, projectPath: () => projFile.path, file: file);
    await store.save();
    await store.discardChanges();

    final b = Project();
    final s = await SessionStore(b, projectPath: () => null, file: file).restoreInto();
    expect(s!.projectPath, projFile.path);
    expect(b.clips.length, 2, reason: 'Stand der Projektdatei, nicht die verworfene Änderung');
    expect(b.isDirty, isFalse);
  });

  test('leeres Projekt ohne Pfad hinterlässt keine Sitzung', () async {
    final store = SessionStore(Project(), projectPath: () => null, file: file);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('{}');
    await store.save();
    expect(file.existsSync(), isFalse);
  });

  test('kaputte Sitzungsdatei wird ignoriert', () async {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('{ kaputt');
    final b = Project();
    expect(await SessionStore(b, projectPath: () => null, file: file).restoreInto(), isNull);
    expect(b.clips, isEmpty);
  });
}
