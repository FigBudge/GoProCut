// Musik in der echten App: Lautstärkekurve, Blenden und mehrere Stücke in der
// Vorschau + Bild der Timeline zur Sichtprüfung.
//
//   flutter test integration_test\music_preview_test.dart -d windows --dart-define=MEDIA=<Testordner>
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gopro_cut/main.dart' show buildAppTheme;
import 'package:gopro_cut/media_tools.dart';
import 'package:gopro_cut/models.dart';
import 'package:gopro_cut/preview_engine.dart';
import 'package:gopro_cut/ui/inspector.dart';
import 'package:gopro_cut/ui/timeline.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;

const media = String.fromEnvironment('MEDIA');
const shot = String.fromEnvironment('SHOT');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Lautstärkekurve, Blenden und mehrere Musikstücke in der Vorschau', (tester) async {
    MediaKit.ensureInitialized();
    await Tools.init();
    final v = await Tools.loadClip(p.join(media, 'GX010042.MP4'));
    final song = p.join(media, 'song.mp3');
    final proj = Project()
      ..clips = [v.copy(id: 'v')..outPoint = const Duration(seconds: 9)]
      ..musicClips = [
        MusicTrack(
          id: 'm1',
          path: song,
          duration: const Duration(seconds: 40),
          songEnd: const Duration(seconds: 4),
          volume: 1.0,
          fadeIn: const Duration(seconds: 1),
          points: [
            VolumePoint(const Duration(seconds: 2), 1.0),
            VolumePoint(const Duration(milliseconds: 3200), 0.2),
          ],
        ),
        MusicTrack(
          id: 'm2',
          path: song,
          duration: const Duration(seconds: 40),
          offset: const Duration(seconds: 5),
          songStart: const Duration(seconds: 20),
          songEnd: const Duration(seconds: 24),
          volume: 0.6,
          fadeOut: const Duration(seconds: 2),
        ),
      ]
      ..linkMusic = true;
    proj.changed();
    proj.selectMusic('m1');

    final engine = PreviewEngine(proj);
    final key = GlobalKey();
    tester.view.physicalSize = const Size(1500, 560);
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      home: Scaffold(
        body: RepaintBoundary(
          key: key,
          child: Column(children: [
            Expanded(
              child: Row(children: [
                Expanded(
                  child: Video(controller: engine.decks[0].controller, controls: NoVideoControls),
                ),
                SizedBox(
                  width: 320,
                  child: Inspector(
                    project: proj,
                    engine: engine,
                    onExportClip: (_) {},
                    onExportSelection: ({required bool combined}) async {},
                    onPickMusic: () {},
                    onDelete: () {},
                  ),
                ),
              ]),
            ),
            SizedBox(
              height: 250,
              child: TimelineView(project: proj, engine: engine, onAddMusic: () {}, onImport: () {}),
            ),
          ]),
        ),
      ),
    ));
    await tester.pump(const Duration(seconds: 2));

    // Abspielen und Musik-Lautstärke/-Position messen
    engine.scrubTo(Duration.zero);
    await tester.pump(const Duration(seconds: 1));
    final samples = <(double, double, bool, double)>[]; // (Playhead, Lautstärke, spielt, Musikposition)
    await engine.play();
    final sw = Stopwatch()..start();
    while (sw.elapsed < const Duration(seconds: 10) && engine.playing) {
      await tester.pump(const Duration(milliseconds: 100));
      final m = engine.musicPlayer.state;
      samples.add((
        engine.playhead.value.inMilliseconds / 1000,
        m.volume,
        m.playing,
        m.position.inMilliseconds / 1000,
      ));
    }
    engine.pause();
    (double, double, bool, double) at(double t) =>
        samples.reduce((a, b) => (a.$1 - t).abs() < (b.$1 - t).abs() ? a : b);
    for (final t in [0.2, 0.5, 1.5, 2.6, 3.6, 4.5, 5.5, 7.0, 8.7]) {
      final s = at(t);
      // ignore: avoid_print
      print('t=${s.$1.toStringAsFixed(2)} s  Lautstärke=${s.$2.toStringAsFixed(0)}  '
          'spielt=${s.$3}  Song-Position=${s.$4.toStringAsFixed(2)} s');
    }
    expect(at(0.2).$2, lessThan(40), reason: 'Einblenden: anfangs leise');
    expect(at(1.5).$2, closeTo(100, 3), reason: 'nach dem Einblenden voll');
    expect(at(2.6).$2, inExclusiveRange(25, 95), reason: 'Kurve fällt');
    expect(at(3.6).$2, closeTo(20, 3), reason: 'Kurve unten bei 20 %');
    expect(at(4.5).$3, isFalse, reason: 'Lücke zwischen den Stücken: Musik pausiert');
    expect(at(5.5).$3, isTrue, reason: 'zweites Stück spielt');
    expect(at(5.5).$4, closeTo(20.5, 0.4), reason: 'zweites Stück ab Song-Sekunde 20');
    expect(at(5.5).$2, closeTo(60, 3), reason: 'zweites Stück mit 60 %');
    expect(at(8.7).$2, lessThan(at(7.0).$2), reason: 'Ausblenden am Filmende');

    // Bild der Oberfläche (Musikstück ausgewählt, Playhead auf 2,6 s)
    if (shot.isNotEmpty) {
      engine.scrubTo(const Duration(milliseconds: 2600));
      proj.selectMusic('m1');
      await tester.pump(const Duration(seconds: 1));
      final boundary = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final img = await boundary.toImage(pixelRatio: 1);
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      File(shot).writeAsBytesSync(png!.buffer.asUint8List());
    }
    engine.dispose();
  });
}
