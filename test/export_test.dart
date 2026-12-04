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
    proj.selectMusic(null);
    expect(proj.selectedClips, isEmpty);
  });

  test('FFmpeg-Fortschritt parsen', () {
    final s = ExportStats();
    const total = Duration(seconds: 10);
    final block = [
      'frame=300', 'fps=148.5', 'stream_0_0_q=19.0', 'bitrate=24321.4kbits/s',
      'total_size=15204352', 'out_time_us=5000000', 'out_time=00:00:05.000000',
      'dup_frames=0', 'drop_frames=0', 'speed=2.47x',
    ];
    for (final l in block) {
      expect(s.parseLine(l, total), isFalse);
    }
    expect(s.parseLine('progress=continue', total), isTrue);
    expect(s.progress, 0.5);
    expect(s.frame, 300);
    expect(s.fps, 148.5);
    expect(s.bitrateKbps, closeTo(24321.4, 0.01));
    expect(s.speed, 2.47);
    expect(s.estimatedSize, 15204352 * 2);
    // N/A-Werte am Anfang dürfen nichts kaputt machen
    s.parseLine('bitrate=N/A', total);
    s.parseLine('speed=N/A', total);
    expect(s.speed, 2.47);
    s.parseLine('progress=end', total);
    expect(s.done, isTrue);
    expect(s.progress, 1.0);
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
      final job = Exporter.clipJob(c, o, ExportSettings());
      late ExportStats last;
      var updates = 0;
      await ExportProcess().run(job, (s) {
        last = s;
        updates++;
      });
      expect(await dur(o), closeTo(5, 0.15));
      // Live-Statistiken für die Export-Anzeige
      expect(updates, greaterThan(0));
      expect(last.done, isTrue);
      expect(last.progress, 1.0);
      expect(last.frame, greaterThan(250)); // 5 s bei 59,94 fps
      expect(last.sizeBytes, greaterThan(0));
      expect(last.speed, greaterThan(0));
      expect(last.outTime.inMilliseconds, closeTo(5000, 150));
      // Eckdaten
      final info = job.info!;
      expect((info.width, info.height), (1920, 1080));
      expect(info.resolutionLabel, contains('Full HD'));
      expect(info.color, isTrue);
      expect(info.codec, startsWith('H.264'));
      print('Export-Info: ${info.encoder}, GPU ${info.gpu}, ${info.fpsLabel}, '
          'Tempo ${last.speed}x, ${last.fps} fps, ${last.bitrateKbps} kbit/s');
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
      proj.musicClips = [MusicTrack(
          path: p.join(media!, 'song.mp3'),
          duration: const Duration(seconds: 40),
          offset: const Duration(seconds: 2),
          songStart: const Duration(seconds: 3))];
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
      proj.musicClips = [MusicTrack(path: p.join(media!, 'song.mp3'), duration: const Duration(seconds: 40))];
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

    test('Musik: Einblenden, Lautstärkekurve und zweites Stück kommen im Export an', () async {
      final proj = Project()
        ..clips = [
          clips[1].copy(id: 'v')
            ..outPoint = const Duration(seconds: 8)
            ..volume = 0, // Videoton stumm -> nur Musik messen
        ];
      final song = p.join(media!, 'song.mp3');
      proj.musicClips = [
        MusicTrack(
            path: song,
            duration: const Duration(seconds: 40),
            songEnd: const Duration(seconds: 6),
            volume: 1.0,
            fadeIn: const Duration(seconds: 1),
            points: [
              VolumePoint(const Duration(seconds: 3), 1.0),
              VolumePoint(const Duration(seconds: 4), 0.0),
            ]),
        MusicTrack(
            path: song,
            duration: const Duration(seconds: 40),
            offset: const Duration(seconds: 6),
            songStart: const Duration(seconds: 10),
            songEnd: const Duration(seconds: 12),
            volume: 1.0),
      ];
      final o = p.join(out.path, 'musik.mp4');
      await ExportProcess().run(Exporter.timelineJob(proj, o, ExportSettings()), (_) {});

      Future<double> meanDb(double from, double len) async {
        final r = await Process.run(Tools.ffmpeg, [
          '-hide_banner', '-ss', '$from', '-t', '$len', '-i', o, '-vn', '-af', 'volumedetect', '-f', 'null', '-',
        ]);
        final m = RegExp(r'mean_volume:\s*(-?[\d.]+|-inf) dB').firstMatch(r.stderr as String);
        final v = m?.group(1);
        return v == null || v == '-inf' ? -200 : double.parse(v);
      }

      final fadeStart = await meanDb(0.0, 0.3);
      final full = await meanDb(1.5, 1.0);
      final afterCurve = await meanDb(4.5, 1.0);
      final second = await meanDb(6.5, 1.0);
      print('Pegel: Einblenden $fadeStart dB, voll $full dB, nach Kurve $afterCurve dB, 2. Stück $second dB');
      expect(full, greaterThan(-40)); // Musik hörbar (Testton ist ein leiser Sinus, ca. -30 dB)
      expect(fadeStart, lessThan(full - 6)); // Einblenden leiser
      expect(afterCurve, lessThan(-60)); // Kurve auf 0 % -> still
      expect(second, closeTo(full, 1.5)); // zweites Stück wieder voll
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
