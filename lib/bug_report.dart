import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

import 'app_log.dart';
import 'media_tools.dart';
import 'updater.dart';

/// Erstellt einen Fehlerbericht als ZIP (zum Verschicken):
/// Beschreibung, System-Infos, Protokoll und optional der Projektstand.
class BugReport {
  static Future<String> systemInfo() async {
    final b = StringBuffer();
    b.writeln('GoPro Cut ${await Updater.currentVersion()}');
    b.writeln('Erstellt: ${DateTime.now().toIso8601String()}');
    b.writeln('Windows: ${Platform.operatingSystemVersion}');
    b.writeln('Prozessorkerne: ${Platform.numberOfProcessors}');
    b.writeln('Sprache: ${Platform.localeName}');
    b.writeln('Programm: ${Platform.resolvedExecutable}');
    b.writeln('FFmpeg: ${Tools.ffmpeg}');
    b.writeln('Encoder: H.264=${Tools.h264Encoder}, H.265=${Tools.hevcEncoder} '
        '(erkannt: ${Tools.encodersDetected})');
    try {
      final r = await Process.run(Tools.ffmpeg, ['-hide_banner', '-version'])
          .timeout(const Duration(seconds: 5));
      b.writeln('FFmpeg-Version: ${(r.stdout as String).split('\n').first.trim()}');
    } catch (e) {
      b.writeln('FFmpeg-Version: nicht ermittelbar ($e)');
    }
    // Hardware über WMI (Grafikkarte, CPU, RAM)
    try {
      const script = r'''
$ErrorActionPreference = 'SilentlyContinue'
$os = Get-CimInstance Win32_OperatingSystem
"Betriebssystem: $($os.Caption) $($os.Version) ($($os.OSArchitecture))"
"Arbeitsspeicher: {0:N1} GB" -f ($os.TotalVisibleMemorySize / 1MB)
"CPU: " + (Get-CimInstance Win32_Processor | Select-Object -First 1).Name
Get-CimInstance Win32_VideoController | ForEach-Object { "Grafik: $($_.Name) (Treiber $($_.DriverVersion))" }
Get-CimInstance Win32_DesktopMonitor | Select-Object -First 1 | ForEach-Object { "Monitor: $($_.ScreenWidth)x$($_.ScreenHeight)" }
''';
      final r = await Process.run('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', script],
              stdoutEncoding: utf8)
          .timeout(const Duration(seconds: 10));
      b.write(r.stdout);
    } catch (e) {
      b.writeln('Hardware: nicht ermittelbar ($e)');
    }
    return b.toString();
  }

  /// Zielordner: Desktop, sonst Dokumente, sonst Temp.
  static Directory targetDir() {
    final home = Platform.environment['USERPROFILE'];
    for (final sub in ['Desktop', 'OneDrive\\Desktop', 'Documents']) {
      if (home == null) break;
      final d = Directory(p.join(home, sub));
      if (d.existsSync()) return d;
    }
    return Directory.systemTemp;
  }

  static Future<File> create({
    required String description,
    String? projectJson,
    String? sessionJson,
    String? engineState,
    Directory? outDir,
  }) async {
    AppLog.i('report', 'Fehlerbericht wird erstellt');
    AppLog.flush();
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final stamp = '${now.year}-${two(now.month)}-${two(now.day)}_${two(now.hour)}-${two(now.minute)}';
    final archive = Archive();

    final info = await systemInfo();
    final text = StringBuffer()
      ..writeln('GoPro Cut – Fehlerbericht')
      ..writeln('=' * 40)
      ..writeln()
      ..writeln('Beschreibung:')
      ..writeln(description.trim().isEmpty ? '(keine)' : description.trim())
      ..writeln()
      ..writeln('System:')
      ..writeln(info);
    if (engineState != null) {
      text
        ..writeln()
        ..writeln('Zustand der Vorschau:')
        ..writeln(engineState);
    }
    archive.addFile(ArchiveFile.string('bericht.txt', text.toString()));

    // Protokolle
    for (final path in [AppLog.path, AppLog.oldPath]) {
      if (path == null) continue;
      final f = File(path);
      if (f.existsSync()) {
        archive.addFile(ArchiveFile.bytes('protokoll/${p.basename(path)}', f.readAsBytesSync()));
      }
    }
    if (AppLog.path == null) {
      archive.addFile(ArchiveFile.string('protokoll/sitzung.log', AppLog.recent.join('\n')));
    }
    if (projectJson != null) archive.addFile(ArchiveFile.string('projekt.gpcut', projectJson));
    if (sessionJson != null) archive.addFile(ArchiveFile.string('session.json', sessionJson));

    final dir = outDir ?? targetDir();
    final out = File(p.join(dir.path, 'GoProCut_Fehlerbericht_$stamp.zip'));
    await out.writeAsBytes(ZipEncoder().encodeBytes(archive), flush: true);
    AppLog.i('report', 'Fehlerbericht gespeichert: ${out.path}');
    return out;
  }

  /// Öffnet ein neues GitHub-Issue mit vorausgefülltem Text.
  static Future<void> openGitHubIssue(String description, String version) async {
    final first = description.trim().split('\n').first.trim();
    final short = first.isEmpty ? 'Problem' : (first.length > 70 ? '${first.substring(0, 70)}…' : first);
    final title = Uri.encodeComponent('Fehler: $short');
    final body = Uri.encodeComponent('**Version:** $version\n\n**Was ist passiert?**\n${description.trim()}\n\n'
        '_Bitte die Datei GoProCut_Fehlerbericht_*.zip vom Desktop hier hineinziehen._');
    await Updater.openInBrowser('https://github.com/${Updater.repo}/issues/new?title=$title&body=$body');
  }
}
