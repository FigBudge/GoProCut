import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import 'media_tools.dart';
import 'ui/editor_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  await Tools.init();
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

    return MaterialApp(
      title: 'GoPro Cut',
      debugShowCheckedModeBanner: false,
      shortcuts: shortcuts,
      theme: ThemeData(
        colorScheme: scheme,
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xFF121418),
        visualDensity: VisualDensity.compact,
        sliderTheme: const SliderThemeData(
          trackHeight: 3,
          showValueIndicator: ShowValueIndicator.never,
        ),
        tooltipTheme: const TooltipThemeData(waitDuration: Duration(milliseconds: 500)),
      ),
      home: const EditorPage(),
    );
  }
}
