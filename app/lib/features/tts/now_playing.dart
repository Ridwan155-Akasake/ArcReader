import 'package:flutter/foundation.dart';

import '../../core/db/database.dart';
import '../reader/reader_controller.dart';
import '../settings/settings.dart';
import 'playback_service.dart';
import 'tts_engine.dart';

/// App-level owner of the open book's [ReaderController], so reading aloud
/// keeps going after the reader screen closes (shelf, other screens).
///
/// - Opening the book that's already loaded reuses it (same spot, still
///   speaking).
/// - Opening a different book saves and closes the previous one.
/// - Closing the reader while paused releases the book; while speaking it
///   stays here and the shelf shows a now-playing bar.
class NowPlaying extends ChangeNotifier {
  final AppDatabase db;
  final AppSettings settings;
  final TtsEngine tts;
  final ArcAudioHandler audio;

  NowPlaying({
    required this.db,
    required this.settings,
    required this.tts,
    required this.audio,
  });

  ReaderController? _current;
  ReaderController? get current => _current;

  ReaderController open(Book book) {
    final cur = _current;
    if (cur != null && cur.book.id == book.id) return cur;
    _release();
    final c = ReaderController(db: db, settings: settings, tts: tts, book: book);
    c.ready = c.load();
    _current = c;
    audio.attach(c);
    notifyListeners();
    return c;
  }

  /// The reader screen for [c] went away. Keep the book only if it's
  /// still being read aloud (or only paused for a call / notification
  /// sound and about to resume).
  void readerClosed(ReaderController c) {
    if (!identical(c, _current) || c.playing || audio.willResume) return;
    close();
  }

  /// Stop, save the position and drop the book (now-playing bar ✕, or the
  /// book was deleted).
  void close() {
    if (_current == null) return;
    _release();
    notifyListeners();
  }

  void _release() {
    final c = _current;
    if (c == null) return;
    _current = null;
    audio.detach(c);
    c.dispose(); // stops speech + saves position
  }
}
