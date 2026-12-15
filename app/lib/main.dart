import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'core/db/database.dart';
import 'features/library/library_repository.dart';
import 'features/library/shelf_screen.dart';
import 'features/settings/settings.dart';
import 'features/tts/now_playing.dart';
import 'features/tts/neural_tts_engine.dart';
import 'features/tts/playback_service.dart';
import 'features/tts/routing_tts_engine.dart';
import 'features/tts/widget_bridge.dart';
import 'features/voices/voice_manager.dart';
import 'features/tts/tts_engine.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final settings = await AppSettings.load();
  final db = AppDatabase();
  final systemTts = SystemTtsEngine();
  await systemTts.init();
  final voiceManager = VoiceManager(settings);
  await voiceManager.init();
  final tts = RoutingTtsEngine(
    system: systemTts,
    neural: NeuralTtsEngine(),
    voiceManager: voiceManager,
    settings: settings,
  );
  final audio = await ArcAudioHandler.init()..settings = settings;
  final repo = LibraryRepository(db)..detectSeries = settings.detectSeries;
  settings.addListener(() => repo.detectSeries = settings.detectSeries);
  // Background library upkeep: series for older imports, watched folders.
  unawaited(() async {
    if (settings.detectSeries) await repo.detectMissingSeries();
    if (settings.scanOnStart && settings.importFolders.isNotEmpty) {
      await repo.scanFolders(settings.importFolders);
    }
  }().catchError((Object e) => debugPrint('library upkeep: $e')));

  // Created up front (not lazily in the tree) so the home-screen widget can
  // drive playback even when the app runs without a screen.
  final nowPlaying =
      NowPlaying(db: db, settings: settings, tts: tts, audio: audio);
  unawaited(WidgetBridge(nowPlaying: nowPlaying, db: db)
      .start()
      .catchError((Object e) => debugPrint('widget bridge: $e')));

  runApp(MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: settings),
      Provider.value(value: db),
      Provider.value(value: repo),
      Provider<TtsEngine>.value(value: tts),
      ChangeNotifierProvider.value(value: voiceManager),
      Provider.value(value: audio),
      ChangeNotifierProvider.value(value: nowPlaying),
    ],
    child: const ArcReaderApp(),
  ));
}

class ArcReaderApp extends StatelessWidget {
  const ArcReaderApp({super.key});

  /// 60-30-10: neutral surfaces (60), tinted containers (30), vivid accent
  /// (10). "fidelity" keeps the accent as picked instead of pastel tones.
  static ThemeData _theme(Color accent, Brightness b) {
    final scheme = ColorScheme.fromSeed(
      seedColor: accent,
      brightness: b,
      dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
    );
    return ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surfaceContainer,
        titleTextStyle: TextStyle(
            fontSize: 22, fontWeight: FontWeight.w700, color: scheme.onSurface),
      ),
      tabBarTheme: TabBarThemeData(
        labelStyle: const TextStyle(fontWeight: FontWeight.w700),
        indicatorColor: scheme.primary,
        labelColor: scheme.primary,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Only theme changes rebuild the app (not every slider move).
    final (mode, accent) = context.select(
        (AppSettings s) => (s.themeMode, s.accent));
    return MaterialApp(
      title: 'ArcReader',
      debugShowCheckedModeBanner: false,
      themeMode: mode,
      theme: _theme(accent, Brightness.light),
      darkTheme: _theme(accent, Brightness.dark),
      home: const ShelfScreen(),
    );
  }
}
