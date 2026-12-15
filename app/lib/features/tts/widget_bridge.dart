import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;

import '../../core/db/database.dart';
import '../../core/text/format.dart';
import '../reader/reader_controller.dart';
import 'now_playing.dart';

/// Keeps the home-screen player widget (android ArcWidget.kt) in sync with
/// what's being read, and runs its buttons.
///
/// With no book loaded the widget shows the last opened book; ▶ then opens
/// it in the background and starts reading (works even when the app was
/// closed: the widget boots the app without a screen).
class WidgetBridge {
  static const _ch = MethodChannel('arcreader/widget');

  final NowPlaying nowPlaying;
  final AppDatabase db;
  WidgetBridge({required this.nowPlaying, required this.db});

  ReaderController? _watched;
  Map<String, Object?>? _last;
  Book? _lastBook;
  StreamSubscription<List<Book>>? _booksSub;
  Timer? _refreshTimer;

  Future<void> start() async {
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'command') await _run(call.arguments as String);
    });
    nowPlaying.addListener(_onNowPlaying);
    _lastBook = await _lastOpened();
    _onNowPlaying();
    // The "last book" card used to refresh only when a book closed, so it
    // could show old progress (35% while the book was at 70%). Now: every
    // saved position (books table change) updates it…
    _booksSub = db.select(db.books).watch().listen((books) {
      final b = _newest(books);
      if (b == null) return;
      final changed = _lastBook == null ||
          b.id != _lastBook!.id ||
          b.progress != _lastBook!.progress ||
          b.posChapter != _lastBook!.posChapter;
      _lastBook = b;
      if (changed && _watched == null) _push();
    });
    // …app start / resume re-sends the state even if unchanged (the widget
    // may have drawn stale prefs while the app was dead)…
    AppLifecycleListener(onResume: refresh);
    // …and a slow periodic re-send while the process lives.
    _refreshTimer = Timer.periodic(const Duration(minutes: 5), (_) => refresh());
    // Cold start from a widget button.
    final pending = await _ch.invokeMethod<String>('takePending').catchError((Object _) => null);
    if (pending != null) await _run(pending);
  }

  Future<Book?> _lastOpened() async => _newest(await db.allBooks());

  static Book? _newest(List<Book> all) {
    final books = all.where((b) => b.lastOpenedAt != null).toList();
    if (books.isEmpty) return null;
    books.sort((a, b) => b.lastOpenedAt!.compareTo(a.lastOpenedAt!));
    return books.first;
  }

  /// Re-reads the last book and re-sends the widget state unconditionally.
  Future<void> refresh() async {
    if (_watched == null) _lastBook = await _lastOpened();
    _last = null;
    _push();
  }

  void dispose() {
    _booksSub?.cancel();
    _refreshTimer?.cancel();
  }

  void _onNowPlaying() {
    final c = nowPlaying.current;
    if (!identical(c, _watched)) {
      _watched?.removeListener(_push);
      _watched = c;
      c?.addListener(_push);
      if (c == null) {
        // Book closed: refresh the "last book" card (its saved progress).
        unawaited(_lastOpened().then((b) {
          _lastBook = b;
          _push();
        }));
      }
    }
    _push();
  }

  void _push() {
    final c = _watched;
    final Map<String, Object?> state;
    if (c != null) {
      final sentence = c.isLoaded ? c.currentSentence : '';
      final bookLeft = c.bookTimeLeft;
      final pct = '${(c.progress * 100).toStringAsFixed(0)}%';
      state = {
        'hasBook': true,
        'playing': c.playing,
        'title': c.book.title,
        'line': c.playing && sentence.isNotEmpty
            ? '“$sentence”'
            : (c.chapterTitle.isNotEmpty ? c.chapterTitle : 'Paused'),
        'cover': c.book.coverPath,
        'progress': (c.progress * 1000).round(),
        // Big card
        'chapter': c.isLoaded
            ? [
                if (!c.inNotes) 'Ch ${c.position.chapter + 1} of ${c.chapterCount}',
                if (c.chapterTitle.isNotEmpty) c.chapterTitle,
              ].join(' · ')
            : '',
        'chProgress': c.isLoaded ? (c.chapterProgress * 1000).round() : 0,
        'chLeft': c.isLoaded ? '${formatLeft(c.chapterTimeLeft)} left in chapter' : '',
        'bookLeft': bookLeft == null ? pct : '${formatLeft(bookLeft)} left in book · $pct',
        'sentence': sentence.isEmpty ? '' : '“$sentence”',
      };
    } else {
      final b = _lastBook;
      state = {
        'hasBook': false,
        'playing': false,
        'title': b?.title ?? 'ArcReader',
        'line': b == null ? 'Add a book to start' : 'Tap ▶ to keep reading',
        'cover': b?.coverPath,
        'progress': ((b?.progress ?? 0) * 1000).round(),
        'chapter': b == null || b.chapterCount == 0
            ? ''
            : 'Ch ${b.posChapter + 1} of ${b.chapterCount}',
        'chProgress': 0,
        'chLeft': '',
        'bookLeft': b == null ? '' : _lastBookLeft(b),
        'sentence': '',
      };
    }
    if (mapEquals(state, _last)) return;
    _last = state;
    _ch.invokeMethod<void>('update', state).catchError((Object e) {
      debugPrint('widget update: $e');
    });
  }

  /// Estimate from the cached word counts (no book parsing needed).
  String _lastBookLeft(Book b) {
    final pct = '${(b.progress * 100).toStringAsFixed(0)}%';
    final words = nowPlaying.settings.chapterWords(b.uid);
    if (words == null || words.isEmpty) return '$pct read';
    final total = words.fold<int>(0, (a, w) => a + w);
    final s = nowPlaying.settings;
    final left = total * (1 - b.progress) / (s.wpmBase * s.speed);
    return '${formatLeft(Duration(seconds: (left * 60).round()))} left in book · $pct';
  }

  Future<void> _run(String cmd) async {
    var c = nowPlaying.current;
    switch (cmd) {
      case 'playpause':
        if (c == null) {
          final b = _lastBook ?? await _lastOpened();
          if (b == null) return;
          c = nowPlaying.open(b);
          await c.ready;
          await c.play();
        } else {
          await c.togglePlay();
        }
      case 'next':
        await c?.nextSentence();
      case 'prev':
        await c?.previousSentence();
      case 'nextch':
        await c?.nextChapter();
      case 'prevch':
        await c?.previousChapter();
      case 'stop':
        if (c == null) return;
        await c.pause();
        nowPlaying.close(); // saves position, notification goes away
    }
  }
}
