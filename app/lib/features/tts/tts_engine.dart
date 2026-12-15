import 'dart:async';

import 'package:flutter_tts/flutter_tts.dart';

class TtsVoice {
  final String name;
  final String locale;
  const TtsVoice(this.name, this.locale);

  String get key => '$name|$locale';

  static TtsVoice? fromKey(String? key) {
    if (key == null) return null;
    final i = key.lastIndexOf('|');
    if (i < 0) return null;
    return TtsVoice(key.substring(0, i), key.substring(i + 1));
  }

  /// Human-ish label: Google names voices like "en-us-x-iol-local".
  String get label {
    final local = name.endsWith('-local') ? ' (offline)' : '';
    final net = name.endsWith('-network') ? ' (online)' : '';
    return '$locale · $name$local$net'
        .replaceAll('-local', '')
        .replaceAll('-network', '');
  }
}

/// Every voice source (system TTS now; sherpa-onnx neural and the homelab
/// AI server later) implements this, so playback never cares which one runs.
abstract class TtsEngine {
  Future<void> init();
  Future<void> speak(String text);
  Future<void> stop();
  Future<void> setSpeed(double multiplier);
  Future<void> setPitch(double factor);
  Future<void> setVolume(double volume);
  Future<void> setLanguage(String languageTag);
  Future<List<String>> engines();
  Future<String?> defaultEngine();
  Future<void> setEngine(String engine);
  Future<List<TtsVoice>> voices();
  Future<void> setVoice(TtsVoice voice);

  /// Hint: this text is spoken next. Engines that render audio ahead
  /// (neural voices) start on it now so there's no gap. No-op otherwise.
  void prefetch(String text);

  /// Load heavy resources (neural model) ahead of the first sentence.
  Future<void> warmUp();
}

/// Android system TTS (Google, Samsung, RHVoice, eSpeak…) via flutter_tts,
/// "direct mode": the engine plays audio itself.
class SystemTtsEngine implements TtsEngine {
  final FlutterTts _tts = FlutterTts();
  bool _ready = false;

  @override
  Future<void> init() async {
    if (_ready) return;
    await _tts.awaitSpeakCompletion(true);
    _ready = true;
  }

  @override
  Future<void> speak(String text) async {
    await init();
    await _tts.speak(text);
  }

  @override
  Future<void> stop() => _tts.stop();

  /// flutter_tts on Android multiplies the rate by 2 before handing it to
  /// TextToSpeech.setSpeechRate (so 0.5 = normal). We expose a plain
  /// multiplier where 1.0 = normal.
  @override
  Future<void> setSpeed(double multiplier) =>
      _tts.setSpeechRate(multiplier * androidRateForNormal);

  /// Value passed to flutter_tts that means "normal speed" on Android.
  static const double androidRateForNormal = 0.5;

  @override
  Future<void> setPitch(double factor) => _tts.setPitch(factor.clamp(0.5, 2.0));

  @override
  Future<void> setVolume(double volume) => _tts.setVolume(volume.clamp(0.0, 1.0));

  @override
  Future<void> setLanguage(String languageTag) async {
    try {
      await _tts.setLanguage(languageTag);
    } catch (_) {}
  }

  @override
  Future<List<String>> engines() async {
    final list = await _tts.getEngines;
    return (list as List?)?.map((e) => e.toString()).toList() ?? const [];
  }

  @override
  Future<String?> defaultEngine() async {
    final e = await _tts.getDefaultEngine;
    return e?.toString();
  }

  @override
  Future<void> setEngine(String engine) => _tts.setEngine(engine);

  @override
  Future<List<TtsVoice>> voices() async {
    final list = await _tts.getVoices;
    if (list is! List) return const [];
    final out = <TtsVoice>[];
    for (final v in list) {
      if (v is Map) {
        final name = v['name']?.toString();
        final locale = v['locale']?.toString();
        if (name != null && locale != null) out.add(TtsVoice(name, locale));
      }
    }
    out.sort((a, b) => a.key.compareTo(b.key));
    return out;
  }

  @override
  Future<void> setVoice(TtsVoice voice) =>
      _tts.setVoice({'name': voice.name, 'locale': voice.locale});

  @override
  void prefetch(String text) {}

  @override
  Future<void> warmUp() async {}
}
