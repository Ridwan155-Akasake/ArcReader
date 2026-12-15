import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../reader/reader_controller.dart';
import '../settings/settings.dart';

/// Bridges the open book's [ReaderController] to Android's media system:
/// foreground service (keeps reading with the screen off), notification +
/// lock-screen controls, headset / Bluetooth / watch buttons, audio focus
/// (pause for calls, resume after) and a CPU wake lock while speaking.
///
/// One instance for the app; the reader attaches its controller on open and
/// detaches on close.
class ArcAudioHandler extends BaseAudioHandler {
  ArcAudioHandler._();

  /// Set by main: volume-0 pause preferences.
  AppSettings? settings;

  static Future<ArcAudioHandler> init() async {
    final handler = await AudioService.init(
      builder: ArcAudioHandler._,
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.ridwansharif.arcreader.readaloud',
        androidNotificationChannelName: 'Read aloud',
        androidNotificationChannelDescription:
            'Playback controls while ArcReader reads to you',
        androidNotificationIcon: 'drawable/ic_stat_arcreader',
        // Paused → notification can be swiped away and the service can stop.
        androidStopForegroundOnPause: true,
      ),
    );
    await handler._initSession();
    _bgChannel.setMethodCallHandler((call) async {
      if (call.method == 'volume') await handler._onVolume(call.arguments as int);
    });
    return handler;
  }

  /// Native side (MainActivity.kt): CPU wake lock + silent keep-alive track
  /// that makes this app the media-button target while the TTS engine talks.
  static const _bgChannel = MethodChannel('arcreader/background');

  ReaderController? _c;
  AudioSession? _session;
  bool _wasPlaying = false;
  int _chapter = -1;
  String? _title;

  /// True while we paused because another app took audio focus (a call,
  /// navigation prompt) and should resume when it gives focus back.
  bool _resumeAfterInterruption = false;
  bool _pausingForInterruption = false;

  /// Paused only for a moment (call, notification sound) and will resume
  /// by itself; treat like still reading.
  bool get willResume => _resumeAfterInterruption;

  /// Paused because the media volume went to 0.
  bool _pausedByVolume = false;

  Future<void> _onVolume(int volume) async {
    final c = _c;
    final s = settings;
    if (c == null || s == null || !s.pauseOnMute) return;
    if (volume == 0) {
      if (c.playing) {
        await c.pause();
        _pausedByVolume = true; // after pause(): play/pause hooks reset it
      }
    } else if (_pausedByVolume) {
      _pausedByVolume = false;
      if (s.resumeOnUnmute) await c.play();
    }
  }

  Future<void> _initSession() async {
    try {
      final s = await AudioSession.instance;
      await s.configure(const AudioSessionConfiguration.speech());
      s.interruptionEventStream.listen(_onInterruption);
      s.becomingNoisyEventStream.listen((_) => _c?.pause()); // headphones out
      _session = s;
    } catch (e) {
      debugPrint('audio session init failed: $e');
    }
  }

  // ------------------------------------------------------------ attach

  void attach(ReaderController c) {
    if (identical(_c, c)) return;
    _c?.removeListener(_sync);
    _c = c;
    _wasPlaying = false;
    _pausedByVolume = false;
    _chapter = -1;
    _title = null;
    c.addListener(_sync);
    _sync();
  }

  void detach(ReaderController c) {
    if (!identical(_c, c)) return;
    c.removeListener(_sync);
    _c = null;
    _resumeAfterInterruption = false;
    _setWake(false);
    unawaited(_session?.setActive(false));
    // idle + not playing → audio_service removes the notification and
    // stops the foreground service.
    playbackState.add(PlaybackState(
      processingState: AudioProcessingState.idle,
      playing: false,
    ));
  }

  // ------------------------------------------------------------ state sync

  void _sync() {
    final c = _c;
    if (c == null) return;

    final title = c.chapterTitle.isNotEmpty ? c.chapterTitle : c.book.title;
    if (title != _title) {
      _title = title;
      final cover = c.book.coverPath;
      mediaItem.add(MediaItem(
        id: 'book-${c.book.id}',
        title: title,
        album: c.book.title,
        artist: c.book.author,
        artUri: cover == null ? null : Uri.file(cover),
      ));
    }

    final playing = c.playing;
    if (playing != _wasPlaying) {
      _wasPlaying = playing;
      _onPlayingChanged(playing);
    }
    if (playing && c.position.chapter != _chapter) {
      _setWake(true); // refresh the wake lock's safety timeout
    }
    _chapter = c.position.chapter;
  }

  Future<void> _onPlayingChanged(bool playing) async {
    _publishState(playing);
    _setWake(playing);
    if (playing) {
      _resumeAfterInterruption = false;
      _pausedByVolume = false;
      // Keep reading over other sounds: let Android duck us instead of
      // asking us to pause.
      final ok = await _session?.setActive(true,
              androidWillPauseWhenDucked: !(settings?.keepReadingOverSounds ?? true)) ??
          true;
      if (!ok) {
        // Focus refused (e.g. during a phone call).
        await _c?.pause();
      }
    } else if (!_pausingForInterruption) {
      // User pause / end / sleep timer: give focus back so music apps can
      // play. Interruption pauses keep it so we get told when to resume.
      unawaited(_session?.setActive(false));
    }
  }

  void _publishState(bool playing) {
    playbackState.add(PlaybackState(
      controls: [
        MediaControl.skipToPrevious,
        playing ? MediaControl.pause : MediaControl.play,
        MediaControl.skipToNext,
        MediaControl.stop,
      ],
      systemActions: const {
        MediaAction.play,
        MediaAction.pause,
        MediaAction.playPause,
        MediaAction.skipToNext,
        MediaAction.skipToPrevious,
        MediaAction.stop,
      },
      androidCompactActionIndices: const [0, 1, 2],
      processingState: AudioProcessingState.ready,
      playing: playing,
    ));
  }

  void _setWake(bool on) {
    _bgChannel
        .invokeMethod<void>(on ? 'start' : 'stop')
        .catchError((Object e) => debugPrint('background: $e'));
  }

  Future<void> _onInterruption(AudioInterruptionEvent e) async {
    final c = _c;
    if (c == null) return;
    final keep = settings?.keepReadingOverSounds ?? true;
    if (e.begin) {
      if (!c.playing) return;
      // Notification sounds, nav prompts, watch / companion apps ask to
      // "duck". Pausing for those used to loop: our pause/resume updates the
      // media notification → a watch bridge app (WristLink) reacts with a
      // sound → duck → pause again…
      if (keep && e.type == AudioInterruptionType.duck) return;
      if (keep && e.type == AudioInterruptionType.pause && !await _inCall()) {
        // Short exclusive focus from a non-call app (some nav / assistant
        // prompts): keep going too. Only calls pause.
        return;
      }
      // pause/duck = temporary (call, nav prompt): resume after.
      // unknown = another media app took over for good: stay paused.
      _resumeAfterInterruption = e.type != AudioInterruptionType.unknown;
      _pausingForInterruption = _resumeAfterInterruption;
      await c.pause();
      _pausingForInterruption = false;
      if (!_resumeAfterInterruption) unawaited(_session?.setActive(false));
    } else if (_resumeAfterInterruption) {
      _resumeAfterInterruption = false;
      await c.play();
    }
  }

  /// Ringing, in a call or a VoIP call (audio mode isn't normal).
  Future<bool> _inCall() async {
    try {
      return await _bgChannel.invokeMethod<bool>('inCall') ?? true;
    } catch (_) {
      return true; // unknown: behave like before (pause)
    }
  }

  // ------------------------------------------------------------ controls

  @override
  Future<void> play() async => _c?.play();

  @override
  Future<void> pause() async => _c?.pause();

  @override
  Future<void> stop() async {
    await _c?.pause();
    await _c?.savePosition();
    playbackState.add(playbackState.value.copyWith(
      processingState: AudioProcessingState.idle,
      playing: false,
    ));
    _wasPlaying = false;
    _setWake(false);
  }

  @override
  Future<void> skipToNext() async => _c?.nextSentence();

  @override
  Future<void> skipToPrevious() async => _c?.previousSentence();

  @override
  Future<void> fastForward() async => _c?.nextChapter();

  @override
  Future<void> rewind() async => _c?.previousChapter();

  @override
  Future<void> onTaskRemoved() => stop();
}
