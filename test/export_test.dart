// Integrationstest für Import & Export (nutzt das mitgelieferte FFmpeg).
// Testmedien-Ordner per Umgebungsvariable GOPRO_TEST_MEDIA angeben.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gopro_cut/exporter.dart';
import 'package:gopro_cut/media_tools.dart';
import 'package:gopro_cut/models.dart';
import 'package:path/path.dart' as p;

void main() {
  final media = Platform.environment['GOPRO_TEST_MEDIA'];

  test('GoPro-Sortierung', () {
    final sorted = ['GX020042.MP4', 'GOPR0007.MP4', 'GX010042.MP4', 'GP010007.MP4', 'urlaub.mp4']
      ..sort(Tools.compareGoPro);
    expect(sorted, ['GOPR0007.MP4', 'GP010007.MP4', 'GX010042.MP4', 'GX020042.MP4', 'urlaub.mp4']);
  });

  test('Mehrfachauswahl', () {
    MediaInfo info() => const MediaInfo(
        duration: Duration(seconds: 5), width: 1920, height: 1080, frameRate: '30', hasAudio: true, codec: 'h264');
    final proj = Project()..clips = [for (var i = 0; i < 4; i++) Clip(path: 'c$i.mp4', info: info())];
    final ids = proj.clips.map((c) => c.id).toList();
    proj.selectClip(ids[0]);
    expect(proj.selectedClip?.id, ids[0]);
    proj.toggleClip(ids[2]);
    expect(proj.selectedClips.length, 2);
    expect(proj.selectedClip, isNull); // Inspector zeigt Mehrfachansicht
    proj.toggleClip(ids[0]);
    expect(proj.selectedClip?.id, ids[2]);
    proj.selectAll();
    expect(proj.selectedClips.length, 4);
    proj.removeClips({ids[1], ids[3]});
    expect(proj.clips.length, 2);
    expect(proj.selectedClips.length, 2);
    proj.undo();
    expect(proj.clips.length, 4);
    proj.selectMusic();
    expect(proj.selectedClips, isEmpty);
  });

  test('Farbfilter', () {
    expect(ColorGrade().toFfmpegFilter(), isNull);
    expect(ColorGrade(contrast: 20).toFfmpegFilter(), contains('contrast=1.200'));
  });

  group('mit Testmedien', skip: media == null ? 'GOPRO_TEST_MEDIA nicht gesetzt' : null, () {
    late List<Clip> clips;
    late Directory out;

    setUpAll(() async {
      await Tools.init();
      await Tools.detectEncoders();
      out = Directory(p.join(media!, 'out'));
      if (out.existsSync()) out.deleteSync(recursive: true);
      final paths = Tools.collectVideos([media]);
      out.createSync(recursive: true);
      clips = [for (final x in paths) await Tools.loadClip(x)];
    });

    Future<double> dur(String f) async =>
        (await Tools.probe(f)).duration.inMilliseconds / 1000;

    test('Import', () {
      expect(clips.map((c) => c.name), ['GOPR0007.MP4', 'GX010042.MP4', 'GX020042.MP4']);
      expect(clips[1].proxyPath, isNotNull);
      expect(clips[1].info.hasAudio, isTrue);
      expect(clips[0].info.hasAudio, isFalse);
      expect(clips.every((c) => c.thumbPath != null), isTrue);
      print('Encoder: ${Tools.h264Encoder} / ${Tools.hevcEncoder}');
    });

    test('Clip exportieren (neu kodiert, Farbe)', () async {
      final c = clips[1].copy()
        ..inPoint = const Duration(seconds: 2)
        ..outPoint = const Duration(seconds: 7)
        ..color = ColorGrade(saturation: 30, contrast: 10);
      final o = p.join(out.path, 'clip.mp4');
      double last = 0;
      await ExportProcess().run(Exporter.clipJob(c, o, ExportSettings()), (v) => last = v);
      expect(await dur(o), closeTo(5, 0.15));
      expect(last, greaterThan(0.9));
    });

    test('Clip exportieren (schnell, ohne Neukodierung)', () async {
      final c = clips[2].copy()..outPoint = const Duration(seconds: 4);
      final o = p.join(out.path, 'clip_copy.mp4');
      await ExportProcess().run(Exporter.clipJob(c, o, ExportSettings(fastCopy: true)), (_) {});
      expect(await dur(o), closeTo(4, 1.1));
    });

    test('Film exportieren (Timeline + Musik, H.265)', () async {
      final proj = Project()..clips = [for (final c in clips) c.copy()];
      proj.clips[1]
        ..inPoint = const Duration(seconds: 1)
        ..outPoint = const Duration(seconds: 5);
      proj.clips[2].color = ColorGrade(brightness: 10);
      proj.music = MusicTrack(
          path: p.join(media!, 'song.mp3'),
          duration: const Duration(seconds: 40),
          offset: const Duration(seconds: 2),
          songStart: const Duration(seconds: 3));
      final o = p.join(out.path, 'film.mp4');
      final total = proj.totalDuration.inMilliseconds / 1000;
      await ExportProcess().run(
          Exporter.timelineJob(proj, o, ExportSettings(codec: VideoCodec.hevc, quality: Quality.standard)),
          (_) {});
      final info = await Tools.probe(o);
      expect(info.duration.inMilliseconds / 1000, closeTo(total, 0.2));
      expect(info.width, 1280); // Auflösung des ersten Clips
      expect(info.hasAudio, isTrue);
      expect(info.codec, 'hevc');
    });

    test('Clip im Hochformat (Zuschnitt, links)', () async {
      final c = clips[1].copy()
        ..outPoint = const Duration(seconds: 3)
        ..cropX = -1;
      final o = p.join(out.path, 'hoch_crop.mp4');
      await ExportProcess().run(
          Exporter.clipJob(c, o, ExportSettings(fastCopy: true), format: OutputFormat.portraitCrop),
          (_) {});
      final info = await Tools.probe(o);
      expect((info.width, info.height), (1080, 1920));
      expect(info.duration.inMilliseconds / 1000, closeTo(3, 0.15));
    });

    test('Film im Hochformat (unscharfer Rand)', () async {
      final proj = Project()
        ..clips = [for (final c in clips) c.copy()]
        ..format = OutputFormat.portraitBlur;
      final o = p.join(out.path, 'hoch_blur.mp4');
      await ExportProcess().run(Exporter.timelineJob(proj, o, ExportSettings()), (_) {});
      final info = await Tools.probe(o);
      // erster Clip ist 1280×720 -> 720×1280
      expect((info.width, info.height), (720, 1280));
      expect(info.duration.inMilliseconds / 1000, closeTo(proj.totalDuration.inMilliseconds / 1000, 0.2));
    });

    test('Auswahl als ein Video', () async {
      final proj = Project()..clips = [for (final c in clips) c.copy()];
      proj.music = MusicTrack(path: p.join(media!, 'song.mp3'), duration: const Duration(seconds: 40));
      proj.selectClip(proj.clips[2].id);
      proj.toggleClip(proj.clips[1].id);
      final sel = proj.selectedClips;
      expect(sel.map((c) => c.name), ['GX010042.MP4', 'GX020042.MP4']); // Timeline-Reihenfolge
      final o = p.join(out.path, 'auswahl.mp4');
      await ExportProcess().run(Exporter.timelineJob(proj, o, ExportSettings(), only: sel), (_) {});
      final info = await Tools.probe(o);
      expect(info.duration.inMilliseconds / 1000, closeTo(20, 0.2));
      expect(info.width, 1920);
    });

    test('Abbrechen', () async {
      final proj = Project()..clips = [for (final c in clips) c.copy()];
      final proc = ExportProcess();
      final o = p.join(out.path, 'abbruch.mp4');
      final f = proc.run(Exporter.timelineJob(proj, o, ExportSettings(hardware: false)), (_) {});
      await Future.delayed(const Duration(milliseconds: 300));
      proc.cancel();
      await expectLater(f, throwsA(isA<ExportCancelled>()));
    });
  });
}
