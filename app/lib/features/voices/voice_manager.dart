import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../settings/settings.dart';
import 'voice_catalog.dart';

/// Files of an unpacked voice pack that sherpa-onnx needs.
class VoiceFiles {
  final VoiceKind kind;
  final String model;
  final String tokens;

  /// Shared English pronunciation dictionary (sherpa-onnx 2.x has no
  /// built-in phonemizer, so every English voice uses this).
  final String lexicon;
  final String? voices; // Kokoro voices.bin
  const VoiceFiles(this.kind, this.model, this.tokens, this.lexicon, this.voices);
}

/// Downloads, unpacks and deletes voice packs (app-private storage).
/// Downloads keep going if you leave the Voice store.
class VoiceManager extends ChangeNotifier {
  final AppSettings settings;
  VoiceManager(this.settings);

  late Directory _root;
  final Set<String> _installed = {};

  /// Pack id → 0..1 while downloading; -1 while unpacking.
  final Map<String, double> progress = {};
  final Map<String, String> errors = {};
  final Set<String> _cancel = {};

  static const _marker = '.arcreader-ok';
  static const _lexiconName = 'lexicon-en-us.txt';
  static const _lexiconUrl =
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/lexicon-en-us.txt';

  String get _lexiconPath => p.join(_root.path, _lexiconName);
  bool get _hasLexicon => File(_lexiconPath).existsSync();

  Future<void> init() async {
    final base = await getApplicationSupportDirectory();
    _root = Directory(p.join(base.path, 'voices'));
    await _root.create(recursive: true);
    await for (final e in _root.list()) {
      if (e is Directory && File(p.join(e.path, _marker)).existsSync()) {
        _installed.add(p.basename(e.path));
      }
    }
    // Voices installed before the dictionary existed: fetch it now.
    if (_installed.isNotEmpty && !_hasLexicon) {
      unawaited(_downloadLexicon('lexicon').catchError((Object e) {
        debugPrint('dictionary download failed: $e');
      }));
    }
  }

  bool isInstalled(VoicePack pack) => _installed.contains(pack.id);
  bool isBusy(VoicePack pack) => progress.containsKey(pack.id);

  /// Installed voice in use (or null → phone voices).
  CatalogVoice? get activeVoice {
    final v = catalogVoice(settings.neuralVoice);
    return (v != null && isInstalled(v.pack)) ? v : null;
  }

  int get installedMb => [
        for (final v in allCatalogVoices.map((v) => v.pack).toSet())
          if (isInstalled(v)) v.sizeMb
      ].fold(0, (a, b) => a + b);

  Future<void> download(VoicePack pack) async {
    if (isBusy(pack) || isInstalled(pack)) return;
    errors.remove(pack.id);
    _cancel.remove(pack.id);
    progress[pack.id] = 0;
    notifyListeners();
    final tmp = File(p.join(_root.path, '${pack.id}.tar.bz2.part'));
    try {
      final urls = [
        if (settings.voiceMirror.isNotEmpty)
          '${settings.voiceMirror.replaceAll(RegExp(r'/+$'), '')}/${pack.id}.tar.bz2',
        pack.githubUrl,
      ];
      Object? lastError;
      var ok = false;
      for (final url in urls) {
        try {
          await _fetch(url, tmp, pack);
          ok = true;
          break;
        } catch (e) {
          if (_cancel.contains(pack.id)) rethrow;
          lastError = e;
        }
      }
      if (!ok) throw lastError ?? 'Download failed';

      // Pronunciation dictionary: downloaded once, shared by all voices.
      if (!_hasLexicon) await _downloadLexicon(pack.id);

      progress[pack.id] = -1; // unpacking
      notifyListeners();
      final archivePath = p.join(_root.path, '${pack.id}.tar.bz2');
      await tmp.rename(archivePath);
      final out = _root.path;
      await _extract(archivePath, out);
      await File(archivePath).delete();
      final dir = Directory(p.join(_root.path, pack.id));
      // Not used by sherpa-onnx 2.x (dictionary instead): free the space.
      final espeak = Directory(p.join(dir.path, 'espeak-ng-data'));
      if (espeak.existsSync()) await espeak.delete(recursive: true);
      if (!dir.existsSync() || filesFor(pack, dir: dir) == null) {
        throw 'Unexpected package layout';
      }
      await File(p.join(dir.path, _marker)).writeAsString('ok');
      _installed.add(pack.id);
    } catch (e) {
      if (!_cancel.contains(pack.id)) errors[pack.id] = '$e';
      if (tmp.existsSync()) await tmp.delete();
      final dir = Directory(p.join(_root.path, pack.id));
      if (dir.existsSync() && !_installed.contains(pack.id)) {
        await dir.delete(recursive: true);
      }
    } finally {
      progress.remove(pack.id);
      _cancel.remove(pack.id);
      notifyListeners();
    }
  }

  Future<void> _downloadLexicon(String progressId) async {
    final lexTmp = File('$_lexiconPath.part');
    final urls = [
      if (settings.voiceMirror.isNotEmpty)
        '${settings.voiceMirror.replaceAll(RegExp(r'/+$'), '')}/$_lexiconName',
      _lexiconUrl,
    ];
    Object? err;
    for (final u in urls) {
      try {
        await _fetch(u, lexTmp, const VoicePack('lexicon', VoiceKind.piper, 7),
            progressId: progressId);
        await lexTmp.rename(_lexiconPath);
        notifyListeners();
        return;
      } catch (e) {
        err = e;
      }
    }
    if (lexTmp.existsSync()) await lexTmp.delete();
    throw err ?? 'Dictionary download failed';
  }

  /// Static so the isolate closure captures only the two paths.
  static Future<void> _extract(String archive, String out) =>
      Isolate.run(() => extractFileToDisk(archive, out, throwOnError: true));

  void cancel(VoicePack pack) {
    if (isBusy(pack)) _cancel.add(pack.id);
  }

  Future<void> _fetch(String url, File dest, VoicePack pack,
      {String? progressId}) async {
    final pid = progressId ?? pack.id;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final req = await client.getUrl(Uri.parse(url));
      final res = await req.close();
      if (res.statusCode != 200) throw 'HTTP ${res.statusCode}';
      final total = res.contentLength > 0 ? res.contentLength : pack.sizeMb * 1000000;
      final sink = dest.openWrite();
      var got = 0;
      var lastNotify = DateTime.now();
      try {
        await for (final chunk in res) {
          if (_cancel.contains(pid)) throw 'Cancelled';
          sink.add(chunk);
          got += chunk.length;
          final now = DateTime.now();
          if (now.difference(lastNotify).inMilliseconds > 250) {
            lastNotify = now;
            if (progressId == null) {
              progress[pid] = (got / total).clamp(0.0, 0.99);
            }
            notifyListeners();
          }
        }
      } finally {
        await sink.close();
      }
    } finally {
      client.close(force: true);
    }
  }

  Future<void> delete(VoicePack pack) async {
    final dir = Directory(p.join(_root.path, pack.id));
    if (dir.existsSync()) await dir.delete(recursive: true);
    _installed.remove(pack.id);
    final active = catalogVoice(settings.neuralVoice);
    if (active != null && active.pack.id == pack.id) settings.neuralVoice = null;
    notifyListeners();
  }

  /// Locates model / tokens / espeak data inside an unpacked pack.
  VoiceFiles? filesFor(VoicePack pack, {Directory? dir}) {
    final d = dir ?? Directory(p.join(_root.path, pack.id));
    if (!d.existsSync()) return null;
    final names = d.listSync().map((e) => p.basename(e.path)).toList();
    final model = names.where((n) => n.endsWith('.onnx')).firstOrNull;
    if (model == null || !names.contains('tokens.txt') || !_hasLexicon) {
      return null;
    }
    final voices = pack.kind == VoiceKind.kokoro
        ? (names.contains('voices.bin') ? p.join(d.path, 'voices.bin') : null)
        : null;
    if (pack.kind == VoiceKind.kokoro && voices == null) return null;
    return VoiceFiles(pack.kind, p.join(d.path, model), p.join(d.path, 'tokens.txt'),
        _lexiconPath, voices);
  }
}
