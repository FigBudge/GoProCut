// Spielt in der echten App (echte mpv-Player) eine Timeline mit Schnitten ab
// und prüft, ob das Bild an jedem Schnitt weiterläuft.
//
//   flutter test integration_test\playback_test.dart -d windows --dart-define=MEDIA=<Testordner>
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gopro_cut/app_log.dart';
import 'package:gopro_cut/media_tools.dart';
import 'package:gopro_cut/models.dart';
import 'package:gopro_cut/preview_engine.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;

const media = String.fromEnvironment('MEDIA');

class _Preview extends StatelessWidget {
  final PreviewEngine engine;
  const _Preview(this.engine);
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: engine,
        builder: (_, __) => IndexedStack(
          index: engine.active,
          sizing: StackFit.expand,
          children: [
            for (final d in engine.decks) Video(controller: d.controller, controls: NoVideoControls),
          ],
        ),
      );
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Wiedergabe läuft über Schnitte weiter (mit Musik)', (tester) async {
    expect(media, isNotEmpty, reason: '--dart-define=MEDIA=... fehlt');
    MediaKit.ensureInitialized();
    await Tools.init();
    final a = await Tools.loadClip(p.join(media, 'GX010042.MP4'));
    final c = await Tools.loadClip(p.join(media, 'GX020042.MP4'));
    final proj = Project()
      ..clips = [
        // Ein Video in Clips zerlegt, Mittelteil gelöscht -> nicht zusammenhängend
        a.copy(id: 'A')
          ..inPoint = Duration.zero
          ..outPoint = const Duration(seconds: 3),
        a.copy(id: 'B')
          ..inPoint = const Duration(seconds: 5)
          ..outPoint = const Duration(seconds: 8),
        // direkt anschließend geteilt (zusammenhängend), läuft bis zum Dateiende
        a.copy(id: 'B2')
          ..inPoint = const Duration(seconds: 8)
          ..outPoint = a.sourceDuration,
        // anderes Video
        c.copy(id: 'C')
          ..inPoint = const Duration(seconds: 1)
          ..outPoint = const Duration(seconds: 4),
      ]
      ..musicClips = [MusicTrack(path: p.join(media, 'song.mp3'), duration: const Duration(seconds: 40))];
    proj.changed();

    final engine = PreviewEngine(proj);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: _Preview(engine))));
    await tester.pump(const Duration(seconds: 2));
    engine.scrubTo(Duration.zero);
    await tester.pump(const Duration(seconds: 2));

    final total = proj.totalDuration;
    final log = <String>[];
    var lastPh = Duration.zero;
    var stalledSince = DateTime.now();
    var maxStall = Duration.zero;
    String? stallAt;
    final sw = Stopwatch()..start();

    await engine.play();
    while (sw.elapsed < total + const Duration(seconds: 6)) {
      await tester.pump(const Duration(milliseconds: 100));
      final ph = engine.playhead.value;
      final cur = engine.currentClip?.id ?? '-';
      final d0 = engine.decks[0].player.state, d1 = engine.decks[1].player.state;
      log.add('${sw.elapsedMilliseconds.toString().padLeft(6)}ms ph=${formatTime(ph, withFrames: true)} '
          'clip=$cur active=${engine.active} playing=${engine.playing} '
          'd0=${d0.playing ? '▶' : '⏸'}${formatTime(d0.position, withFrames: true)} '
          'd1=${d1.playing ? '▶' : '⏸'}${formatTime(d1.position, withFrames: true)} '
          'music=${engine.musicPlayer.state.playing ? '▶' : '⏸'}${formatTime(engine.musicPlayer.state.position, withFrames: true)}');
      final now = DateTime.now();
      if (ph != lastPh) {
        lastPh = ph;
        stalledSince = now;
      } else if (engine.playing) {
        final st = now.difference(stalledSince);
        if (st > maxStall) {
          maxStall = st;
          stallAt = '${formatTime(ph, withFrames: true)} (Clip $cur)';
        }
      }
      if (!engine.playing && ph >= total - const Duration(milliseconds: 100)) break;
    }
    // ignore: avoid_print
    print(log.join('\n'));
    // ignore: avoid_print
    print('ERGEBNIS: Ende erreicht=${engine.playhead.value >= total - const Duration(milliseconds: 200)} '
        'Playhead=${formatTime(engine.playhead.value, withFrames: true)} / ${formatTime(total, withFrames: true)}, '
        'längster Hänger=${maxStall.inMilliseconds} ms bei $stallAt');

    expect(engine.playhead.value, greaterThanOrEqualTo(total - const Duration(milliseconds: 200)),
        reason: 'Wiedergabe ist vor dem Ende stehen geblieben');
    expect(maxStall, lessThan(const Duration(milliseconds: 700)), reason: 'Bild hing bei $stallAt');

    // 10-Sekunden-Sprünge (Strg+← / Strg+→)
    AppLog.recent.clear();
    engine.scrubTo(Duration.zero);
    await tester.pump(const Duration(milliseconds: 500));
    engine.skip(const Duration(seconds: 10));
    await tester.pump(const Duration(milliseconds: 600));
    final afterFwd = engine.playhead.value;
    engine.skip(const Duration(seconds: 10)); // über das Ende hinaus -> Ende
    await tester.pump(const Duration(milliseconds: 600));
    final atEnd = engine.playhead.value;
    engine.skip(const Duration(seconds: -10));
    engine.skip(const Duration(seconds: -10)); // schnell hintereinander -> Anfang
    await tester.pump(const Duration(milliseconds: 600));
    final atStart = engine.playhead.value;
    // Sprung während der Wiedergabe: läuft weiter
    await engine.play();
    await tester.pump(const Duration(milliseconds: 300));
    engine.skip(const Duration(seconds: 10));
    await tester.pump(const Duration(milliseconds: 800));
    final whilePlaying = engine.playhead.value;
    final stillPlaying = engine.playing && engine.activeDeck.player.state.playing;
    // ignore: avoid_print
    print('PROTOKOLL:\n${AppLog.recent.join('\n')}');
    // ignore: avoid_print
    print('SPRUNG: +10 ->${formatTime(afterFwd, withFrames: true)}, +10 -> ${formatTime(atEnd, withFrames: true)}, '
        '-10 -10 -> ${formatTime(atStart, withFrames: true)}, beim Abspielen +10 -> '
        '${formatTime(whilePlaying, withFrames: true)} (spielt weiter: $stillPlaying, Clip ${engine.currentClip?.id})');
    expect((afterFwd - const Duration(seconds: 10)).inMilliseconds.abs(), lessThan(50));
    expect(atEnd, total);
    expect(atStart, Duration.zero);
    expect(whilePlaying.inMilliseconds, inInclusiveRange(10500, 11800));
    expect(stillPlaying, isTrue);
    engine.pause();
    engine.dispose();
  });
}
