import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import 'app_log.dart';
import 'media_tools.dart';
import 'updater.dart';
import 'ui/editor_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppLog.init();
  AppLog.i('app', '=== GoPro Cut ${await Updater.currentVersion()} gestartet · '
      '${Platform.operatingSystemVersion} · ${Platform.numberOfProcessors} Kerne');
  // Alle unbehandelten Fehler ins Protokoll (für Fehlerberichte)
  FlutterError.onError = (details) {
    AppLog.e('flutter', details.exceptionAsString(), null, details.stack);
    FlutterError.presentError(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    AppLog.e('uncaught', 'Unbehandelter Fehler', error, stack);
    return true;
  };
  MediaKit.ensureInitialized();
  await Tools.init();
  AppLog.i('app', 'FFmpeg: ${Tools.ffmpeg}');
  runApp(const GoProCutApp());
}

const accent = Color(0xFF1EA7FD);

class GoProCutApp extends StatelessWidget {
  const GoProCutApp({super.key});

  @override
  Widget build(BuildContext context) {
    // Leertaste & Pfeiltasten gehören dem Editor (Play/Pause, Bildschritt),
    // nicht den gerade fokussierten Buttons.
    final shortcuts = Map<ShortcutActivator, Intent>.of(WidgetsApp.defaultShortcuts)
      ..remove(const SingleActivator(LogicalKeyboardKey.space))
      ..remove(const SingleActivator(LogicalKeyboardKey.arrowLeft))
      ..remove(const SingleActivator(LogicalKeyboardKey.arrowRight))
      ..remove(const SingleActivator(LogicalKeyboardKey.arrowUp))
      ..remove(const SingleActivator(LogicalKeyboardKey.arrowDown));

    return MaterialApp(
      title: 'GoPro Cut',
      debugShowCheckedModeBanner: false,
      shortcuts: shortcuts,
      theme: buildAppTheme(),
      home: const EditorPage(),
    );
  }
}

/// Dunkles App-Design (auch für Tests).
ThemeData buildAppTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: accent,
    brightness: Brightness.dark,
  ).copyWith(
    primary: accent,
    surface: const Color(0xFF16191D),
    surfaceContainerLowest: const Color(0xFF0E1013),
    surfaceContainerLow: const Color(0xFF1B1F24),
    surfaceContainer: const Color(0xFF20252B),
    surfaceContainerHigh: const Color(0xFF272D34),
  );
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    scaffoldBackgroundColor: const Color(0xFF121418),
    visualDensity: VisualDensity.compact,
    sliderTheme: const SliderThemeData(
      trackHeight: 3,
      showValueIndicator: ShowValueIndicator.never,
    ),
    tooltipTheme: const TooltipThemeData(waitDuration: Duration(milliseconds: 500)),
  );
}
