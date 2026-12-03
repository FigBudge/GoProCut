import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;

/// Semantische Version wie "1.2.3", "v1.2.3", "1.2.3+4" oder "1.2.3-beta".
class AppVersion implements Comparable<AppVersion> {
  final List<int> parts; // immer mindestens 3 Stellen
  final String? preRelease;

  const AppVersion(this.parts, [this.preRelease]);

  static AppVersion? parse(String raw) {
    var s = raw.trim();
    if (s.startsWith('v') || s.startsWith('V')) s = s.substring(1);
    final plus = s.indexOf('+');
    if (plus >= 0) s = s.substring(0, plus); // Build-Nummer ignorieren
    String? pre;
    final dash = s.indexOf('-');
    if (dash >= 0) {
      pre = s.substring(dash + 1);
      s = s.substring(0, dash);
      if (pre.isEmpty) pre = null;
    }
    if (s.isEmpty) return null;
    final nums = <int>[];
    for (final part in s.split('.')) {
      final n = int.tryParse(part);
      if (n == null || n < 0) return null;
      nums.add(n);
    }
    while (nums.length < 3) {
      nums.add(0);
    }
    return AppVersion(nums, pre);
  }

  @override
  int compareTo(AppVersion other) {
    final len = parts.length > other.parts.length ? parts.length : other.parts.length;
    for (var i = 0; i < len; i++) {
      final a = i < parts.length ? parts[i] : 0;
      final b = i < other.parts.length ? other.parts[i] : 0;
      if (a != b) return a.compareTo(b);
    }
    // 1.2.0-beta < 1.2.0
    if (preRelease == null && other.preRelease == null) return 0;
    if (preRelease == null) return 1;
    if (other.preRelease == null) return -1;
    return preRelease!.compareTo(other.preRelease!);
  }

  bool isNewerThan(AppVersion other) => compareTo(other) > 0;

  @override
  String toString() => parts.join('.') + (preRelease != null ? '-$preRelease' : '');
}

class ReleaseInfo {
  final String tag;
  final AppVersion version;
  final String title;
  final String notes;
  final String htmlUrl;
  final String? assetName;
  final String? assetUrl;
  final int? assetSize;

  const ReleaseInfo({
    required this.tag,
    required this.version,
    required this.title,
    required this.notes,
    required this.htmlUrl,
    this.assetName,
    this.assetUrl,
    this.assetSize,
  });

  bool get hasInstaller => assetUrl != null;
}

class UpdateCancelled implements Exception {}

/// Prüft GitHub Releases auf neue Versionen und installiert sie.
class Updater {
  static const repo = 'FigBudge/GoProCut';
  static String apiUrl = 'https://api.github.com/repos/$repo/releases/latest';
  static const _userAgent = 'GoProCut-Updater';
  static final _assetPattern = RegExp(r'^GoProCut_Setup_.*\.exe$', caseSensitive: false);

  static String? _cachedVersion;

  /// Version der laufenden App (aus den EXE-Metadaten = pubspec.yaml).
  static Future<String> currentVersion() async {
    if (_cachedVersion != null) return _cachedVersion!;
    try {
      final info = await PackageInfo.fromPlatform();
      _cachedVersion = info.version;
    } catch (_) {
      _cachedVersion = '0.0.0';
    }
    return _cachedVersion!;
  }

  /// Wertet die JSON-Antwort von /releases/latest aus.
  static ReleaseInfo? parseRelease(Map<String, dynamic> j) {
    final tag = (j['tag_name'] ?? '').toString();
    final version = AppVersion.parse(tag);
    if (version == null) return null;
    Map<String, dynamic>? asset;
    for (final a in (j['assets'] as List? ?? const []).cast<Map<String, dynamic>>()) {
      if (_assetPattern.hasMatch((a['name'] ?? '').toString())) {
        asset = a;
        break;
      }
    }
    return ReleaseInfo(
      tag: tag,
      version: version,
      title: (j['name'] ?? tag).toString().trim().isEmpty ? tag : (j['name'] ?? tag).toString(),
      notes: (j['body'] ?? '').toString().trim(),
      htmlUrl: (j['html_url'] ?? 'https://github.com/$repo/releases').toString(),
      assetName: asset?['name']?.toString(),
      assetUrl: asset?['browser_download_url']?.toString(),
      assetSize: asset?['size'] is int ? asset!['size'] as int : null,
    );
  }

  /// Neuestes Release oder null (noch keins veröffentlicht).
  /// Wirft bei Netzwerkfehlern.
  static Future<ReleaseInfo?> fetchLatest({Duration timeout = const Duration(seconds: 8)}) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client.getUrl(Uri.parse(apiUrl)).timeout(timeout);
      req.headers
        ..set(HttpHeaders.userAgentHeader, _userAgent)
        ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      final res = await req.close().timeout(timeout);
      final body = await res.transform(utf8.decoder).join().timeout(timeout);
      if (res.statusCode == 404) return null;
      if (res.statusCode != 200) {
        throw HttpException('GitHub antwortet mit Status ${res.statusCode}');
      }
      return parseRelease(jsonDecode(body) as Map<String, dynamic>);
    } finally {
      client.close(force: true);
    }
  }

  /// Liefert das Release, falls es neuer als die laufende Version ist.
  static Future<ReleaseInfo?> checkForUpdate() async {
    final current = AppVersion.parse(await currentVersion());
    final latest = await fetchLatest();
    if (latest == null || current == null) return null;
    return latest.version.isNewerThan(current) ? latest : null;
  }

  /// Lädt den Installer in den Temp-Ordner.
  static Future<File> download(
    ReleaseInfo r,
    void Function(int received, int? total) onProgress, {
    bool Function()? isCancelled,
  }) async {
    if (r.assetUrl == null) throw StateError('Release enthält keinen Installer.');
    final dir = Directory(p.join(Directory.systemTemp.path, 'gopro_cut_update'));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final target = File(p.join(dir.path, r.assetName ?? 'GoProCut_Setup.exe'));
    final part = File('${target.path}.part');

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    IOSink? sink;
    try {
      final req = await client.getUrl(Uri.parse(r.assetUrl!));
      req.headers
        ..set(HttpHeaders.userAgentHeader, _userAgent)
        ..set(HttpHeaders.acceptHeader, 'application/octet-stream');
      final res = await req.close();
      if (res.statusCode != 200) {
        throw HttpException('Download fehlgeschlagen (Status ${res.statusCode})');
      }
      final total = res.contentLength > 0 ? res.contentLength : r.assetSize;
      sink = part.openWrite();
      var received = 0;
      await for (final chunk in res) {
        if (isCancelled?.call() == true) throw UpdateCancelled();
        sink.add(chunk);
        received += chunk.length;
        onProgress(received, total);
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (total != null && received != total) {
        throw HttpException('Download unvollständig ($received von $total Bytes)');
      }
      if (target.existsSync()) target.deleteSync();
      return part.renameSync(target.path);
    } catch (_) {
      await sink?.close();
      if (part.existsSync()) {
        try {
          part.deleteSync();
        } catch (_) {}
      }
      rethrow;
    } finally {
      client.close(force: true);
    }
  }

  /// Argumente für eine stille Installation über die bestehende Version.
  /// Liegt die App in "Programme", wurde sie für alle Benutzer installiert.
  static List<String> installerArgs(String exePath, Map<String, String> env) {
    final lower = exePath.toLowerCase();
    final pf = [env['ProgramFiles'], env['ProgramW6432'], env['ProgramFiles(x86)']]
        .whereType<String>()
        .map((e) => e.toLowerCase());
    final allUsers = pf.any((dir) => dir.isNotEmpty && lower.startsWith(dir));
    return [
      '/SILENT',
      '/SUPPRESSMSGBOXES',
      '/NORESTART',
      '/CLOSEAPPLICATIONS',
      allUsers ? '/ALLUSERS' : '/CURRENTUSER',
    ];
  }

  /// Startet den Installer losgelöst von der App. Die App muss sich danach beenden.
  static Future<void> launchInstaller(File installer) async {
    await Process.start(
      installer.path,
      installerArgs(Platform.resolvedExecutable, Platform.environment),
      mode: ProcessStartMode.detached,
    );
  }

  static Future<void> openInBrowser(String url) async {
    await Process.run('explorer.exe', [url]);
  }
}
