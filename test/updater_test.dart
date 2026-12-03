import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gopro_cut/updater.dart';

AppVersion v(String s) => AppVersion.parse(s)!;

void main() {
  group('Versionsvergleich', () {
    test('parst Tags und pubspec-Versionen', () {
      expect(v('v1.0.1').toString(), '1.0.1');
      expect(v('V2.3').toString(), '2.3.0');
      expect(v('1.1.0+2').toString(), '1.1.0'); // Build-Nummer ignoriert
      expect(v('1.2.0-beta.1').toString(), '1.2.0-beta.1');
      expect(AppVersion.parse(''), isNull);
      expect(AppVersion.parse('latest'), isNull);
      expect(AppVersion.parse('v1.x'), isNull);
    });

    test('neuere Versionen werden erkannt', () {
      expect(v('v1.0.1').isNewerThan(v('1.0.0')), isTrue);
      expect(v('v1.1.0').isNewerThan(v('1.0.9')), isTrue);
      expect(v('v2.0.0').isNewerThan(v('1.99.99')), isTrue);
      expect(v('v1.10.0').isNewerThan(v('1.9.0')), isTrue); // numerisch, nicht alphabetisch
      expect(v('1.0.0.1').isNewerThan(v('1.0.0')), isTrue);
    });

    test('gleiche oder ältere Versionen sind kein Update', () {
      expect(v('v1.1.0').isNewerThan(v('1.1.0+2')), isFalse);
      expect(v('v1.0').isNewerThan(v('1.0.0')), isFalse);
      expect(v('v1.0.9').isNewerThan(v('1.1.0')), isFalse);
      expect(v('1.0.0').compareTo(v('1.0.0.0')), 0);
    });

    test('Vorabversionen', () {
      expect(v('1.2.0').isNewerThan(v('1.2.0-beta')), isTrue);
      expect(v('1.2.0-beta').isNewerThan(v('1.1.9')), isTrue);
      expect(v('1.2.0-rc').isNewerThan(v('1.2.0-beta')), isTrue);
    });
  });

  group('Release auswerten', () {
    Map<String, dynamic> release(List<String> assets) => {
          'tag_name': 'v1.2.0',
          'name': 'GoPro Cut 1.2.0',
          'body': '- Neu: Updates\n- Fix: Export',
          'html_url': 'https://github.com/FigBudge/GoProCut/releases/tag/v1.2.0',
          'assets': [
            for (final a in assets)
              {'name': a, 'browser_download_url': 'https://example.invalid/$a', 'size': 1234},
          ],
        };

    test('findet den Installer unter den Anhängen', () {
      final r = Updater.parseRelease(release(['notes.txt', 'GoProCut_Setup_1.2.0.exe']))!;
      expect(r.version.toString(), '1.2.0');
      expect(r.assetName, 'GoProCut_Setup_1.2.0.exe');
      expect(r.assetSize, 1234);
      expect(r.notes, contains('Neu: Updates'));
      expect(r.hasInstaller, isTrue);
    });

    test('ohne passenden Anhang kein Installer', () {
      final r = Updater.parseRelease(release(['Source.zip']))!;
      expect(r.hasInstaller, isFalse);
    });

    test('ungültiger Tag wird ignoriert', () {
      expect(Updater.parseRelease({'tag_name': 'nightly'}), isNull);
    });
  });

  group('Installer-Argumente', () {
    const env = {'ProgramFiles': r'C:\Program Files', 'ProgramFiles(x86)': r'C:\Program Files (x86)'};

    test('Benutzerinstallation', () {
      final a = Updater.installerArgs(
          r'C:\Users\x\AppData\Local\Programs\GoPro Cut\gopro_cut.exe', env);
      expect(a, containsAll(['/SILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/CURRENTUSER']));
      expect(a, isNot(contains('/ALLUSERS')));
    });

    test('Installation für alle Benutzer', () {
      final a = Updater.installerArgs(r'C:\Program Files\GoPro Cut\gopro_cut.exe', env);
      expect(a, contains('/ALLUSERS'));
    });
  });

  group('Netzwerk (lokaler Testserver)', () {
    late HttpServer server;
    late List<int> payload;
    var latestStatus = 200;

    setUp(() async {
      payload = List.generate(300 * 1024, (i) => i % 251);
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final base = 'http://127.0.0.1:${server.port}';
      server.listen((req) async {
        if (req.uri.path == '/latest') {
          req.response.statusCode = latestStatus;
          req.response.write(jsonEncode({
            'tag_name': 'v99.0.0',
            'body': 'Testversion',
            'html_url': base,
            'assets': [
              {'name': 'GoProCut_Setup_99.0.0.exe', 'browser_download_url': '$base/redirect', 'size': payload.length},
            ],
          }));
        } else if (req.uri.path == '/redirect') {
          // GitHub leitet Downloads weiter – das muss funktionieren
          req.response.redirect(Uri.parse('$base/file'));
          return;
        } else if (req.uri.path == '/file') {
          req.response.contentLength = payload.length;
          req.response.add(payload);
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });
      Updater.apiUrl = '$base/latest';
    });

    tearDown(() => server.close(force: true));

    test('meldet neue Version und lädt den Installer mit Fortschritt', () async {
      final r = await Updater.checkForUpdate();
      expect(r, isNotNull);
      expect(r!.tag, 'v99.0.0');
      final progress = <int>[];
      final f = await Updater.download(r, (rec, total) {
        progress.add(rec);
        expect(total, payload.length);
      });
      expect(await f.length(), payload.length);
      expect(progress.last, payload.length);
      expect(progress.length, greaterThan(1));
      expect(File('${f.path}.part').existsSync(), isFalse);
      f.deleteSync();
    });

    test('Download lässt sich abbrechen und hinterlässt keine Reste', () async {
      final r = (await Updater.fetchLatest())!;
      var calls = 0;
      await expectLater(
        Updater.download(r, (_, __) => calls++, isCancelled: () => calls > 0),
        throwsA(isA<UpdateCancelled>()),
      );
      final dir = Directory('${Directory.systemTemp.path}${Platform.pathSeparator}gopro_cut_update');
      expect(File('${dir.path}${Platform.pathSeparator}GoProCut_Setup_99.0.0.exe.part').existsSync(), isFalse);
    });

    test('noch kein Release (404) ist kein Fehler', () async {
      latestStatus = 404;
      expect(await Updater.fetchLatest(), isNull);
      latestStatus = 200;
    });

    test('ohne Verbindung gibt es eine Exception (wird beim Start still ignoriert)', () async {
      Updater.apiUrl = 'http://127.0.0.1:1/latest';
      await expectLater(Updater.fetchLatest(timeout: const Duration(seconds: 2)), throwsA(anything));
    });
  });
}
