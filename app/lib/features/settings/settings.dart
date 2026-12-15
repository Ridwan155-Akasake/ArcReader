import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Reader page themes, built on the 60-30-10 rule:
/// 60% [background] (the page), 30% [surface] (bars, player, drawer),
/// 10% [accent] (links, highlight, active controls). Text is high-contrast.
enum PageTheme {
  day('Day', Color(0xFFFBFAF7), Color(0xFF151515), Color(0xFFE3EAF6), Color(0xFF0B57D0)),
  sepia('Sepia', Color(0xFFF4ECD8), Color(0xFF2B2014), Color(0xFFE2D0A8), Color(0xFFB3401A)),
  mint('Mint', Color(0xFFE9F6EE), Color(0xFF0F2A1C), Color(0xFFC9E7D4), Color(0xFF00796B)),
  night('Night', Color(0xFF16181D), Color(0xFFE8E8E8), Color(0xFF262B36), Color(0xFF4FC3F7)),
  ocean('Ocean', Color(0xFF0E1A2B), Color(0xFFE4EDF8), Color(0xFF1C2E48), Color(0xFFFF8A65)),
  amoled('AMOLED', Color(0xFF000000), Color(0xFFE2E2E2), Color(0xFF151515), Color(0xFFFFC107));

  final String label;
  final Color background;
  final Color text;
  final Color surface;
  final Color accent;
  const PageTheme(this.label, this.background, this.text, this.surface, this.accent);

  bool get isDark => background.computeLuminance() < 0.3;

  /// Sentence being read aloud.
  Color get highlight => accent.withValues(alpha: isDark ? 0.32 : 0.22);

  /// Links: accent, kept readable on the page.
  Color get link => accent;

  Color get onAccent =>
      accent.computeLuminance() > 0.45 ? Colors.black : Colors.white;

  /// Material scheme for bars/sheets on this page: surface = the 30%,
  /// primary = the 10% accent (fidelity keeps it vivid, not pastel).
  ColorScheme get scheme {
    final base = ColorScheme.fromSeed(
      seedColor: accent,
      brightness: isDark ? Brightness.dark : Brightness.light,
      dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
    );
    final up = isDark ? Colors.white : Colors.black;
    return base.copyWith(
      primary: accent,
      onPrimary: onAccent,
      surface: background,
      onSurface: text,
      surfaceContainerLowest: background,
      surfaceContainerLow: Color.alphaBlend(up.withValues(alpha: 0.02), surface),
      surfaceContainer: surface,
      surfaceContainerHigh: Color.alphaBlend(up.withValues(alpha: 0.05), surface),
      surfaceContainerHighest: Color.alphaBlend(up.withValues(alpha: 0.09), surface),
      onSurfaceVariant: text.withValues(alpha: 0.75),
    );
  }
}

/// Highlight colors (stored as ARGB ints in the DB).
const highlightColors = <int>[0xFFFFD54F, 0xFF81C784, 0xFF64B5F6, 0xFFF06292];

/// App accent choices (the 10%). Vivid on purpose.
const accentChoices = <(String, Color)>[
  ('Indigo', Color(0xFF3D5AFE)),
  ('Teal', Color(0xFF00897B)),
  ('Orange', Color(0xFFF4511E)),
  ('Pink', Color(0xFFD81B60)),
  ('Green', Color(0xFF2E7D32)),
  ('Purple', Color(0xFF8E24AA)),
];

enum PauseKind { comma, sentence, paragraph, heading, sceneBreak, chapter }

extension PauseKindLabel on PauseKind {
  String get label => switch (this) {
        PauseKind.comma => 'Comma ; :',
        PauseKind.sentence => 'Sentence end',
        PauseKind.paragraph => 'Paragraph',
        PauseKind.heading => 'After heading',
        PauseKind.sceneBreak => 'Scene break',
        PauseKind.chapter => 'Chapter',
      };
}

class PausePreset {
  final String name;
  final Map<PauseKind, int> ms;
  const PausePreset(this.name, this.ms);
}

const pausePresets = [
  PausePreset('Tight', {
    PauseKind.comma: 0, PauseKind.sentence: 0, PauseKind.paragraph: 150,
    PauseKind.heading: 300, PauseKind.sceneBreak: 600, PauseKind.chapter: 1000,
  }),
  PausePreset('Natural', {
    PauseKind.comma: 0, PauseKind.sentence: 120, PauseKind.paragraph: 450,
    PauseKind.heading: 700, PauseKind.sceneBreak: 1200, PauseKind.chapter: 2000,
  }),
  PausePreset('Relaxed', {
    PauseKind.comma: 150, PauseKind.sentence: 300, PauseKind.paragraph: 800,
    PauseKind.heading: 1000, PauseKind.sceneBreak: 1800, PauseKind.chapter: 3000,
  }),
  PausePreset('Study', {
    PauseKind.comma: 250, PauseKind.sentence: 900, PauseKind.paragraph: 1500,
    PauseKind.heading: 1500, PauseKind.sceneBreak: 2500, PauseKind.chapter: 4000,
  }),
];

/// All user settings, persisted with shared_preferences.
class AppSettings extends ChangeNotifier {
  final SharedPreferences _prefs;
  AppSettings(this._prefs);

  static Future<AppSettings> load() async =>
      AppSettings(await SharedPreferences.getInstance());

  // ---------------- Reader appearance
  PageTheme get pageTheme {
    final name = _prefs.getString('pageThemeName');
    if (name != null) {
      return PageTheme.values
          .firstWhere((t) => t.name == name, orElse: () => PageTheme.day);
    }
    // v1 stored the enum index (old order).
    const v1 = ['day', 'sepia', 'night', 'amoled', 'mint'];
    final i = _prefs.getInt('pageTheme');
    return i == null ? PageTheme.day : PageTheme.values.byName(v1[i.clamp(0, 4)]);
  }

  set pageTheme(PageTheme v) => _setString('pageThemeName', v.name);

  double get fontSize => _prefs.getDouble('fontSize') ?? 19;
  set fontSize(double v) => _setDouble('fontSize', v.clamp(12, 40));

  double get lineHeight => _prefs.getDouble('lineHeight') ?? 1.45;
  set lineHeight(double v) => _setDouble('lineHeight', v.clamp(1.1, 2.4));

  double get margin => _prefs.getDouble('margin') ?? 18;
  set margin(double v) => _setDouble('margin', v.clamp(4, 56));

  String get fontFamily => _prefs.getString('fontFamily') ?? 'serif';
  set fontFamily(String v) => _setString('fontFamily', v);

  bool get justify => _prefs.getBool('justify') ?? true;
  set justify(bool v) => _setBool('justify', v);

  /// First-line indent + tight paragraph spacing (printed-book look).
  bool get bookParagraphs => _prefs.getBool('bookParagraphs') ?? true;
  set bookParagraphs(bool v) => _setBool('bookParagraphs', v);

  /// Keep italic/bold/small caps/centering from the EPUB.
  bool get publisherStyle => _prefs.getBool('publisherStyle') ?? true;
  set publisherStyle(bool v) => _setBool('publisherStyle', v);

  // ---------------- App appearance
  ThemeMode get themeMode =>
      ThemeMode.values[_prefs.getInt('themeMode') ?? ThemeMode.system.index];
  set themeMode(ThemeMode v) => _setInt('themeMode', v.index);

  int get accentIndex =>
      (_prefs.getInt('accent') ?? 0).clamp(0, accentChoices.length - 1);
  set accentIndex(int v) => _setInt('accent', v);
  Color get accent => accentChoices[accentIndex].$2;

  // ---------------- Reading behaviour
  /// Swipe left→right on the page opens the contents drawer.
  /// Media volume turned all the way down pauses reading (like @Voice).
  bool get pauseOnMute => _prefs.getBool('pauseOnMute') ?? true;
  set pauseOnMute(bool v) => _setBool('pauseOnMute', v);

  /// ...and turning it back up resumes, if that's what paused it.
  bool get resumeOnUnmute => _prefs.getBool('resumeOnUnmute') ?? true;
  set resumeOnUnmute(bool v) => _setBool('resumeOnUnmute', v);

  /// Keep reading when another app makes a sound (notification, map
  /// directions, a watch app): never pause on "duck" requests. Phone calls
  /// still pause. Off = old behaviour (pause, resume after).
  bool get keepReadingOverSounds => _prefs.getBool('keepReadingOverSounds') ?? true;
  set keepReadingOverSounds(bool v) => _setBool('keepReadingOverSounds', v);

  /// Press and hold the right third of the page = faster while held.
  bool get holdToSpeedUp => _prefs.getBool('holdToSpeedUp') ?? true;
  set holdToSpeedUp(bool v) => _setBool('holdToSpeedUp', v);

  /// Speed multiplier while holding (×2 = twice your normal speed).
  double get holdSpeedFactor => _prefs.getDouble('holdSpeedFactor') ?? 2.0;
  set holdSpeedFactor(double v) =>
      _setDouble('holdSpeedFactor', (v.clamp(1.25, 4.0) * 4).roundToDouble() / 4);

  /// Old behaviour: a tap in the middle of the page shows the bars.
  /// Default off: swipe right→left shows them instead.
  bool get tapShowsBars => _prefs.getBool('tapShowsBars') ?? false;
  set tapShowsBars(bool v) => _setBool('tapShowsBars', v);

  bool get swipeForContents => _prefs.getBool('swipeToc') ?? true;
  set swipeForContents(bool v) => _setBool('swipeToc', v);

  /// Tap the left / right third of the page to scroll a screen.
  bool get tapZones => _prefs.getBool('tapZones') ?? true;
  set tapZones(bool v) => _setBool('tapZones', v);

  // ---------------- Library
  /// Folders scanned for EPUBs (absolute paths).
  List<String> get importFolders => _prefs.getStringList('importFolders') ?? const [];
  set importFolders(List<String> v) {
    _prefs.setStringList('importFolders', v);
    notifyListeners();
  }

  bool get scanOnStart => _prefs.getBool('scanOnStart') ?? true;
  set scanOnStart(bool v) => _setBool('scanOnStart', v);

  /// Guess series from titles ("Name 13: Subtitle", "Name, Book 2") and
  /// from sub-folder names when the EPUB has no series metadata.
  bool get detectSeries => _prefs.getBool('detectSeries') ?? true;
  set detectSeries(bool v) => _setBool('detectSeries', v);

  /// Shelf view: true = grid, false = list.
  bool get shelfGrid => _prefs.getBool('shelfGrid') ?? true;
  set shelfGrid(bool v) => _setBool('shelfGrid', v);

  // ---------------- Voice
  /// Playback speed multiplier: 0.25x – 4.0x, 1.0 = normal.
  double get speed => _prefs.getDouble('speed') ?? 1.0;
  set speed(double v) =>
      _setDouble('speed', (v.clamp(0.25, 4.0) * 100).roundToDouble() / 100);

  /// Pitch in semitones, -12 … +12.
  double get pitchSemitones => _prefs.getDouble('pitchSt') ?? 0;
  set pitchSemitones(double v) =>
      _setDouble('pitchSt', (v.clamp(-12.0, 12.0) * 2).roundToDouble() / 2);

  double get pitchFactor => math.pow(2, pitchSemitones / 12).toDouble();

  List<double> get speedPresets =>
      (_prefs.getStringList('speedPresets') ?? ['0.8', '1.0', '1.25', '1.5', '2.0'])
          .map(double.parse)
          .toList();

  String? get engine => _prefs.getString('engine');
  set engine(String? v) => v == null ? _remove('engine') : _setString('engine', v);

  /// Voice as "name|locale".
  String? get voice => _prefs.getString('voice');
  set voice(String? v) => v == null ? _remove('voice') : _setString('voice', v);

  /// Downloaded neural voice in use (catalog id, e.g. "kokoro:af_bella").
  /// Null = the phone's own TTS voices.
  String? get neuralVoice => _prefs.getString('neuralVoice');
  set neuralVoice(String? v) =>
      v == null ? _remove('neuralVoice') : _setString('neuralVoice', v);

  /// Kokoro voices are hidden by default: too slow on most phones for now.
  bool get showKokoro => _prefs.getBool('showKokoro') ?? false;
  set showKokoro(bool v) => _setBool('showKokoro', v);

  /// Optional own server that mirrors voice packs (tried before GitHub),
  /// e.g. https://reader.ridwansharif.com/voices — empty = GitHub only.
  String get voiceMirror => _prefs.getString('voiceMirror') ?? '';
  set voiceMirror(String v) => _setString('voiceMirror', v.trim());

  /// Shrink pauses when speeding up (2x speed → half pauses).
  bool get scalePausesWithSpeed => _prefs.getBool('scalePauses') ?? true;
  set scalePausesWithSpeed(bool v) => _setBool('scalePauses', v);

  int pauseMs(PauseKind k) =>
      _prefs.getInt('pause_${k.name}') ?? pausePresets[1].ms[k]!;
  void setPauseMs(PauseKind k, int ms) =>
      _setInt('pause_${k.name}', ms.clamp(0, 5000));

  /// Effective pause after speed scaling.
  Duration effectivePause(PauseKind k) {
    final ms = pauseMs(k);
    final scaled = scalePausesWithSpeed ? ms / speed : ms.toDouble();
    return Duration(milliseconds: scaled.round());
  }

  void applyPausePreset(PausePreset preset) {
    for (final e in preset.ms.entries) {
      _prefs.setInt('pause_${e.key.name}', e.value);
    }
    notifyListeners();
  }

  String? get activePausePreset {
    for (final pr in pausePresets) {
      if (pr.ms.entries.every((e) => pauseMs(e.key) == e.value)) return pr.name;
    }
    return null;
  }

  // ---------------- Time-left estimates
  /// Words per minute at 1.0x, learned from your own listening (starts at a
  /// typical TTS pace). Saved without notifying (no rebuild per update).
  double get wpmBase => _prefs.getDouble('wpm') ?? 165;
  set wpmBase(double v) => _prefs.setDouble('wpm', v.clamp(80, 320));

  /// Cached per-chapter word counts for a book (by uid).
  List<int>? chapterWords(String uid) => _prefs
      .getString('words_v1_$uid')
      ?.split(',')
      .map((e) => int.tryParse(e) ?? 0)
      .toList();
  void setChapterWords(String uid, List<int> v) =>
      _prefs.setString('words_v1_$uid', v.join(','));

  // ---------------- helpers
  void _setInt(String k, int v) {
    _prefs.setInt(k, v);
    notifyListeners();
  }

  void _setDouble(String k, double v) {
    _prefs.setDouble(k, v);
    notifyListeners();
  }

  void _setString(String k, String v) {
    _prefs.setString(k, v);
    notifyListeners();
  }

  void _setBool(String k, bool v) {
    _prefs.setBool(k, v);
    notifyListeners();
  }

  void _remove(String k) {
    _prefs.remove(k);
    notifyListeners();
  }
}
