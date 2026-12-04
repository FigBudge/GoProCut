import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gopro_cut/app_log.dart';
import 'package:gopro_cut/bug_report.dart';
import 'package:gopro_cut/media_tools.dart';

void main() {
  test('Fehlerbericht-ZIP enthält Beschreibung, System-Infos, Protokoll und Projekt', () async {
    await Tools.init();
    await AppLog.init();
    AppLog.i('test', 'Testeintrag fürs Protokoll');
    final tmp = Directory.systemTemp.createTempSync('gopro_report_');
    try {
      final f = await BugReport.create(
        description: 'Bild bleibt am zweiten Clip stehen',
        projectJson: '{"clips": []}',
        engineState: 'Modus: timeline',
        outDir: tmp,
      );
      expect(f.existsSync(), isTrue);
      expect(f.path, contains('GoProCut_Fehlerbericht_'));
      final zip = ZipDecoder().decodeBytes(f.readAsBytesSync());
      final names = zip.files.map((e) => e.name).toList();
      expect(names, containsAll(['bericht.txt', 'projekt.gpcut', 'protokoll/gopro_cut.log']));
      final bericht = String.fromCharCodes(zip.findFile('bericht.txt')!.content as List<int>);
      expect(bericht, contains('Bild bleibt am zweiten Clip stehen'));
      expect(bericht, contains('Windows:'));
      expect(bericht, contains('FFmpeg-Version:'));
      expect(bericht, contains('Grafik:'));
      expect(bericht, contains('Modus: timeline'));
      final log = String.fromCharCodes(zip.findFile('protokoll/gopro_cut.log')!.content as List<int>);
      expect(log, contains('Testeintrag'));
      // ignore: avoid_print
      print(bericht.split('\n').where((l) => l.startsWith('Grafik') || l.startsWith('CPU')).join('\n'));
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });
}
