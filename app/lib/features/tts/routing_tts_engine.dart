import '../settings/settings.dart';
import '../voices/voice_manager.dart';
import 'neural_tts_engine.dart';
import 'tts_engine.dart';

/// The app's single TtsEngine: speaks with the downloaded neural voice when
/// one is selected (Voice store), otherwise with the phone's TTS. Engine and
/// voice lists always come from the phone TTS (Voice studio pickers).
class RoutingTtsEngine implements TtsEngine {
  final SystemTtsEngine system;
  final NeuralTtsEngine neural;
  final VoiceManager voiceManager;
  final AppSettings settings;

  RoutingTtsEngine({
    required this.system,
    required this.neural,
    required this.voiceManager,
    required this.settings,
  });

  /// Ensures the selected neural voice is loaded; false → use system TTS.
  Future<bool> _neuralReady() async {
    final v = voiceManager.activeVoice;
    if (v == null) return false;
    final files = voiceManager.filesFor(v.pack);
    if (files == null) return false;
    try {
      await neural.use(v, files);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> init() => system.init();

  @override
  Future<void> warmUp() async {
    await _neuralReady();
  }

  @override
  Future<void> speak(String text) async {
    if (await _neuralReady()) return neural.speak(text);
    return system.speak(text);
  }

  @override
  void prefetch(String text) {
    if (voiceManager.activeVoice != null && neural.isLoaded) neural.prefetch(text);
  }

  @override
  Future<void> stop() async {
    await neural.stop();
    await system.stop();
  }

  @override
  Future<void> setSpeed(double m) async {
    await neural.setSpeed(m);
    await system.setSpeed(m);
  }

  @override
  Future<void> setPitch(double f) async {
    await neural.setPitch(f);
    await system.setPitch(f);
  }

  @override
  Future<void> setVolume(double v) async {
    await neural.setVolume(v);
    await system.setVolume(v);
  }

  @override
  Future<void> setLanguage(String languageTag) => system.setLanguage(languageTag);
  @override
  Future<List<String>> engines() => system.engines();
  @override
  Future<String?> defaultEngine() => system.defaultEngine();
  @override
  Future<void> setEngine(String engine) => system.setEngine(engine);
  @override
  Future<List<TtsVoice>> voices() => system.voices();
  @override
  Future<void> setVoice(TtsVoice voice) => system.setVoice(voice);
}
