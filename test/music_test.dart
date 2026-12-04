import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gopro_cut/exporter.dart';
import 'package:gopro_cut/models.dart';

const _s = Duration(seconds: 1);
Duration sec(num v) => Duration(microseconds: (v * 1e6).round());

const _info = MediaInfo(
    duration: Duration(seconds: 10), width: 1920, height: 1080, frameRate: '30', hasAudio: true, codec: 'h264');

MusicTrack song({Duration offset = Duration.zero}) =>
    MusicTrack(path: r'C:\Musik\song.mp3', duration: sec(120), offset: offset, volume: 1.0);

void main() {
  group('Lautstärkekurve & Blenden', () {
    test('ohne Punkte unverändert, sonst weicher Verlauf zwischen den Punkten', () {
      final m = song();
      expect(m.envelopeAt(sec(5)), 1.0);
      m.points = [VolumePoint(sec(10), 1.0), VolumePoint(sec(20), 0.2)];
      expect(m.envelopeAt(sec(0)), 1.0); // vor dem ersten Punkt
      expect(m.envelopeAt(sec(10)), 1.0);
      expect(m.envelopeAt(sec(15)), closeTo(0.6, 1e-9)); // Mitte
      expect(m.envelopeAt(sec(12)), greaterThan(0.6)); // weich: anfangs langsam
      expect(m.envelopeAt(sec(30)), 0.2); // nach dem letzten Punkt
    });

    test('Ein-/Ausblenden', () {
      final m = song()
        ..songEnd = sec(20)
        ..fadeIn = sec(2)
        ..fadeOut = sec(4);
      expect(m.fadeAt(Duration.zero, m.length), 0.0);
      expect(m.fadeAt(sec(1), m.length), closeTo(0.5, 1e-9));
      expect(m.fadeAt(sec(10), m.length), 1.0);
      expect(m.fadeAt(sec(18), m.length), closeTo(0.5, 1e-9));
      expect(m.fadeAt(sec(20), m.length), 0.0);
    });

    test('Ausblenden endet mit dem Film, wenn die Musik länger ist', () {
      final m = song()..fadeOut = sec(4); // 120 s Musik
      // Film ist 10 s lang -> bei 8 s halb, bei 10 s aus
      expect(m.gainAt(sec(8), sec(10)), closeTo(0.5, 1e-9));
      expect(m.gainAt(sec(10), sec(10)), closeTo(0.0, 1e-9));
    });

    test('Punkte bleiben beim Zuschneiden an ihrer Stelle im Song', () {
      final m = song()..points = [VolumePoint(sec(30), 0.5)];
      m.songStart = sec(20);
      m.offset = sec(5);
      // Song-Sekunde 30 liegt jetzt bei Timeline 15 s
      expect(m.songTimeAt(sec(15)), sec(30));
    });
  });

  group('Musik schneiden', () {
    test('Teilen am Playhead', () {
      final p = Project()..musicClips = [song()..fadeIn = sec(2)..fadeOut = sec(3)];
      expect(p.splitMusic(sec(30)), isTrue);
      expect(p.musicClips.length, 2);
      final a = p.musicClips[0], b = p.musicClips[1];
      expect((a.offset, a.songStart, a.songEnd), (Duration.zero, Duration.zero, sec(30)));
      expect((b.offset, b.songStart, b.songEnd), (sec(30), sec(30), sec(120)));
      expect((a.fadeIn, a.fadeOut), (sec(2), Duration.zero));
      expect((b.fadeIn, b.fadeOut), (Duration.zero, sec(3)));
      expect(p.canUndo, isTrue);
      p.undo();
      expect(p.musicClips.length, 1);
    });

    test('"Musik mitschneiden": Video teilen teilt auch die Musik', () {
      final p = Project()
        ..clips = [Clip(path: 'a.mp4', info: _info)]
        ..musicClips = [song()]
        ..linkMusic = true;
      p.splitClip(0, sec(4));
      expect(p.clips.length, 2);
      expect(p.musicClips.length, 2);
      expect(p.musicClips[1].offset, sec(4));
    });

    test('"Musik mitschneiden": Video löschen schneidet den Bereich aus der Musik', () {
      final p = Project()
        ..clips = [
          Clip(path: 'a.mp4', info: _info, outPoint: sec(4)), // 0–4
          Clip(path: 'b.mp4', info: _info, outPoint: sec(3)), // 4–7
          Clip(path: 'c.mp4', info: _info, outPoint: sec(5)), // 7–12
        ]
        ..musicClips = [song()]
        ..linkMusic = true;
      p.removeClips({p.clips[1].id});
      expect(p.totalDuration, sec(9));
      expect(p.musicClips.length, 2);
      final a = p.musicClips[0], b = p.musicClips[1];
      expect((a.offset, a.songStart, a.songEnd), (Duration.zero, Duration.zero, sec(4)));
      // Song-Sekunde 7 folgt direkt bei Timeline 4 s
      expect((b.offset, b.songStart), (sec(4), sec(7)));
      expect(b.songTimeAt(sec(4)), sec(7));
    });

    test('ohne "Musik mitschneiden" bleibt die Musik unverändert', () {
      final p = Project()
        ..clips = [Clip(path: 'a.mp4', info: _info, outPoint: sec(4)), Clip(path: 'b.mp4', info: _info)]
        ..musicClips = [song()];
      p.removeClips({p.clips[0].id});
      expect(p.musicClips.single.songStart, Duration.zero);
      expect(p.musicClips.single.length, sec(120));
    });

    test('Bereich ausschneiden: alle Fälle', () {
      final p = Project()
        ..musicClips = [
          song()..songEnd = sec(5), // 0–5: ragt hinein
          song(offset: sec(6))..songEnd = sec(2), // 6–8: komplett drin
          song(offset: sec(9))..songEnd = sec(10), // 9–19: beginnt drin
          song(offset: sec(25))..songEnd = sec(5), // 25–30: dahinter
        ];
      p.cutMusicRange(sec(4), sec(10)); // 6 s raus
      final r = p.musicClips.map((m) => (m.offset.inSeconds, m.length.inSeconds)).toList();
      expect(r, [(0, 4), (4, 9), (19, 5)]);
    });

    test('neue Musik wird hinter vorhandene gesetzt statt zu überlappen', () {
      final p = Project()..musicClips = [song()..songEnd = sec(30)];
      p.addMusic(song());
      expect(p.musicClips[1].offset, sec(30));
      expect(p.selectedMusic?.id, p.musicClips[1].id);
    });
  });

  test('alte Projekte (bis 1.1.3, eine Musik) werden übernommen', () {
    final old = jsonEncode({
      'clips': [],
      'music': {
        'path': r'C:\Musik\alt.mp3',
        'durationUs': 60 * 1000000,
        'offsetUs': 2000000,
        'songStartUs': 5000000,
        'volume': 0.7,
        'fadeOut': true,
      },
    });
    final p = Project()..loadJsonString(old);
    expect(p.musicClips.length, 1);
    final m = p.musicClips.single;
    expect((m.offset, m.songStart, m.songEnd, m.volume), (sec(2), sec(5), sec(60), 0.7));
    expect(m.fadeOut, sec(3));
    // und wieder speicherbar/ladbar
    final again = Project()..loadJsonString(p.toJsonString());
    expect(again.musicClips.single.songEnd, sec(60));
  });

  test('FFmpeg-Ausdruck der Lautstärkekurve', () {
    final m = song()
      ..songStart = sec(10)
      ..points = [VolumePoint(sec(12), 1.0), VolumePoint(sec(14), 0.0)];
    final e = Exporter.volumeExpression(m)!;
    // relative Zeiten: 2 s und 4 s
    expect(e, startsWith('if(lt(t,2.0000),1.0000,'));
    expect(e, contains('if(lt(t,4.0000),1.0000+(-1.0000)*(1-cos(PI*(t-2.0000)/2.0000))/2,0.0000)'));
    final f = Exporter.musicFilter(m..fadeIn = _s, sec(30));
    expect(f, contains("volume='"));
    expect(f, contains('afade=t=in:st=0:d=1.000000:curve=hsin'));
  });
}
