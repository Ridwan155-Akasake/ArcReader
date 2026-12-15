import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../voices/voice_catalog.dart';
import 'phonemizer.dart';
import '../voices/voice_manager.dart';

/// Offline neural voice (Piper / Kokoro via sherpa-onnx).
///
/// Speech is rendered in a background isolate to a WAV file, then played by
/// just_audio. Speed and pitch are applied at playback (Sonic), so they stay
/// independent: faster without chipmunk, deeper without slowing down.
/// [prefetch] renders the next sentence while the current one plays, so
/// there's no gap between sentences.
class NeuralTtsEngine {
  final AudioPlayer _player = AudioPlayer(
    // ArcAudioHandler + audio_session already handle focus/interruptions.
    handleInterruptions: false,
    handleAudioSessionActivation: false,
  );
  _SynthWorker? _worker;
  String? _loadedPack;
  int? _sid;
  Directory? _tmp;
  int _seq = 0;

  final Map<String, Future<String>> _cache = {};
  Completer<void>? _playing;
  double _speed = 1, _pitch = 1, _volume = 1;

  Future<void>? _loading;
  String? _loadingPack;

  /// Loads the voice's model (once per pack) in the synth isolate. Callers
  /// racing here (warm-up + first sentence) share one load.
  Future<void> use(CatalogVoice voice, VoiceFiles files) {
    _sid = voice.sid;
    if (_loadedPack == voice.pack.id && _worker != null) return Future.value();
    final pending = _loading;
    if (pending != null && _loadingPack == voice.pack.id) return pending;
    _loadingPack = voice.pack.id;
    final f = _load(voice, files);
    _loading = f;
    return f.whenComplete(() {
      if (identical(_loading, f)) _loading = null;
    });
  }

  Future<void> _load(CatalogVoice voice, VoiceFiles files) async {
    _cache.clear();
    _worker?.dispose();
    _worker = null;
    _loadedPack = null;
    _worker = await _SynthWorker.spawn({
      'kind': files.kind.name,
      'model': files.model,
      'tokens': files.tokens,
      'lexicon': files.lexicon,
      'voices': files.voices ?? '',
    });
    _loadedPack = voice.pack.id;
  }

  bool get isLoaded => _worker != null;

  Future<Directory> _dir() async {
    if (_tmp != null) return _tmp!;
    final base = await getTemporaryDirectory();
    final d = Directory(p.join(base.path, 'tts'));
    if (d.existsSync()) d.deleteSync(recursive: true);
    await d.create(recursive: true);
    return _tmp = d;
  }

  String _key(String text) => '${_sid ?? 0}|$text';

  Future<String> _render(String text) async {
    final w = _worker;
    if (w == null) throw StateError('No neural voice loaded');
    final out = p.join((await _dir()).path, 'u${_seq++}.wav');
    await w.synth(text, _sid ?? 0, out);
    return out;
  }

  void prefetch(String text) {
    if (_worker == null || text.trim().isEmpty) return;
    _cache.putIfAbsent(_key(text), () => _render(text));
    // Keep only a couple of rendered sentences around.
    while (_cache.length > 3) {
      final first = _cache.keys.first;
      _cache.remove(first)?.then((f) => File(f).delete()).catchError((_) => File(''));
    }
  }

  Future<void> speak(String text) async {
    if (text.trim().isEmpty) return;
    final done = Completer<void>();
    _playing = done;
    String path;
    try {
      path = await (_cache.remove(_key(text)) ?? _render(text));
    } catch (e) {
      debugPrint('neural render failed: $e');
      _playing = null;
      return;
    }
    if (!identical(_playing, done)) {
      unawaited(File(path).delete().catchError((_) => File('')));
      return; // stopped while rendering
    }
    StreamSubscription<PlayerState>? sub;
    try {
      await _player.setFilePath(path);
      await _player.setSpeed(_speed);
      await _player.setPitch(_pitch);
      await _player.setVolume(_volume);
      sub = _player.playerStateStream.listen((s) {
        if (s.processingState == ProcessingState.completed && !done.isCompleted) {
          done.complete();
        }
      });
      unawaited(_player.play());
      await done.future;
    } catch (e) {
      debugPrint('neural playback failed: $e');
    } finally {
      await sub?.cancel();
      if (identical(_playing, done)) _playing = null;
      unawaited(File(path).delete().catchError((_) => File('')));
    }
  }

  Future<void> stop() async {
    final c = _playing;
    _playing = null;
    if (c != null && !c.isCompleted) c.complete();
    await _player.stop();
  }

  Future<void> setSpeed(double v) async {
    _speed = v.clamp(0.25, 4.0);
    if (_player.playing) await _player.setSpeed(_speed);
  }

  Future<void> setPitch(double v) async {
    _pitch = v.clamp(0.5, 2.0);
    if (_player.playing) await _player.setPitch(_pitch);
  }

  Future<void> setVolume(double v) async {
    _volume = v.clamp(0.0, 1.0);
    await _player.setVolume(_volume);
  }

  void unload() {
    _worker?.dispose();
    _worker = null;
    _loadedPack = null;
    _cache.clear();
  }
}

/// Long-lived isolate that owns the sherpa-onnx OfflineTts object (FFI
/// objects can't cross isolates) and renders requests one at a time.
class _SynthWorker {
  final Isolate _isolate;
  final SendPort _send;
  final ReceivePort _recv;
  final Map<int, Completer<void>> _pending = {};
  int _id = 0;

  _SynthWorker._(this._isolate, this._send, this._recv) {
    _recv.listen((msg) {
      if (msg is Map) {
        final c = _pending.remove(msg['id']);
        if (c == null) return;
        if (msg['ok'] == true) {
          c.complete();
        } else {
          c.completeError(msg['error'] ?? 'synthesis failed');
        }
      }
    });
  }

  static Future<_SynthWorker> spawn(Map<String, String> cfg) async {
    final boot = ReceivePort();
    final isolate = await Isolate.spawn(_main, [boot.sendPort, cfg]);
    final recv = ReceivePort();
    final first = await boot.first;
    boot.close();
    if (first is! List || first.first != 'ready') {
      isolate.kill(priority: Isolate.immediate);
      throw 'Voice model failed to load: ${first is List ? first.last : first}';
    }
    final send = first[1] as SendPort;
    send.send(recv.sendPort);
    return _SynthWorker._(isolate, send, recv);
  }

  Future<void> synth(String text, int sid, String outPath) {
    final id = _id++;
    final c = Completer<void>();
    _pending[id] = c;
    _send.send({'id': id, 'text': text, 'sid': sid, 'out': outPath});
    return c.future;
  }

  void dispose() {
    _isolate.kill(priority: Isolate.immediate);
    _recv.close();
    for (final c in _pending.values) {
      if (!c.isCompleted) c.completeError('stopped');
    }
    _pending.clear();
  }

  static void _main(List<dynamic> args) {
    final boot = args[0] as SendPort;
    final cfg = Map<String, String>.from(args[1] as Map);
    sherpa.OfflineTts tts;
    Phonemizer phon;
    try {
      sherpa.initBindings();
      // Our own phonemizer (dictionary + fallbacks) feeds phonemes directly,
      // so unknown words and names are never skipped.
      phon = Phonemizer.fromLexicon(File(cfg['lexicon']!).readAsStringSync());
      final kokoro = cfg['kind'] == 'kokoro';
      final model = sherpa.OfflineTtsModelConfig(
        vits: kokoro
            ? const sherpa.OfflineTtsVitsModelConfig()
            : sherpa.OfflineTtsVitsModelConfig(
                model: cfg['model']!,
                tokens: cfg['tokens']!,
              ),
        kokoro: kokoro
            ? sherpa.OfflineTtsKokoroModelConfig(
                model: cfg['model']!,
                voices: cfg['voices']!,
                tokens: cfg['tokens']!,
              )
            : const sherpa.OfflineTtsKokoroModelConfig(),
        // Phones have 6-8 cores; 4 threads ~halves render time vs 2.
        numThreads: Platform.numberOfProcessors >= 6 ? 4 : 2,
      );
      tts = sherpa.OfflineTts(sherpa.OfflineTtsConfig(model: model));
    } catch (e) {
      boot.send(['error', '$e']);
      return;
    }
    final inbox = ReceivePort();
    boot.send(['ready', inbox.sendPort]);
    SendPort? reply;
    inbox.listen((msg) {
      if (msg is SendPort) {
        reply = msg;
        return;
      }
      if (msg is! Map) return;
      try {
        final sw = Stopwatch()..start();
        final cps = phon.phonemize(msg['text'] as String);
        final audio = cps.isEmpty
            ? sherpa.GeneratedAudio(
                samples: Float32List(tts.sampleRate ~/ 10),
                sampleRate: tts.sampleRate)
            : tts.generateWithConfig(
                text: '',
                config: sherpa.OfflineTtsGenerationConfig(
                  sid: msg['sid'] as int,
                  speed: 1.0,
                  phonemeCodepoints: [cps],
                ),
              );
        final ok = audio.samples.isNotEmpty &&
            sherpa.writeWave(
                filename: msg['out'] as String,
                samples: audio.samples,
                sampleRate: audio.sampleRate);
        final secs = audio.samples.length / (audio.sampleRate == 0 ? 1 : audio.sampleRate);
        // ignore: avoid_print
        print('ArcTTS synth ${sw.elapsedMilliseconds}ms for ${secs.toStringAsFixed(1)}s audio '
            '(rtf ${(sw.elapsedMilliseconds / 1000 / (secs == 0 ? 1 : secs)).toStringAsFixed(2)})');
        reply?.send({'id': msg['id'], 'ok': ok, 'error': ok ? null : 'write failed'});
      } catch (e) {
        reply?.send({'id': msg['id'], 'ok': false, 'error': '$e'});
      }
    });
  }
}
