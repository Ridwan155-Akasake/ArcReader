import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';

import '../../core/db/database.dart';
import '../../core/epub/content.dart';
import '../../core/epub/epub_book.dart';
import '../../core/text/sentence_splitter.dart';
import '../settings/settings.dart';
import '../tts/tts_engine.dart';

/// Owns one open book: chapter loading, reading position, and the
/// sentence-by-sentence speech loop with configurable pauses.
class ReaderController extends ChangeNotifier {
  final AppDatabase db;
  final AppSettings settings;
  final TtsEngine tts;
  final Book book;

  ReaderController({
    required this.db,
    required this.settings,
    required this.tts,
    required this.book,
  }) {
    settings.addListener(_onSettingsChanged);
  }

  EpubBook? epub;
  Object? loadError;
  bool get isLoaded => epub != null;

  final Map<int, List<Block>> _chapterCache = {};
  List<Block> blocks = const [];

  ReadingPosition position = ReadingPosition.start;

  /// Where the saved block sits on screen (its top edge as a fraction of
  /// the viewport; negative = scrolled past its start). Restores the exact
  /// line, not just the paragraph.
  double offset = 0;
  bool playing = false;

  /// Bumped on every jump (link, bookmark, back) so the view scrolls even
  /// within the same chapter.
  int jumpSeq = 0;

  /// Block briefly tinted after a jump so you can see where you landed.
  int? flashBlock;
  Timer? _flashTimer;

  /// Positions to return to after following links ("Back").
  final List<(ReadingPosition, double)> _back = [];
  bool get canGoBack => _back.isNotEmpty;

  List<Bookmark> bookmarks = const [];
  List<Highlight> highlights = const [];
  StreamSubscription<List<Bookmark>>? _bmSub;
  StreamSubscription<List<Highlight>>? _hlSub;

  /// Show the sentence highlight (on while/after listening or after a
  /// double-tap; off once the user scrolls elsewhere).
  bool highlightActive = false;

  /// Incremented on every seek/stop so stale speech loops exit.
  int _gen = 0;
  Timer? _saveTimer;
  Timer? _voiceTimer;
  bool _disposed = false;

  int get chapterCount => epub?.chapterCount ?? book.chapterCount;
  String get chapterTitle => epub?.chapterTitle(position.chapter) ?? '';

  /// True while showing a non-linear doc (endnotes) reached by a link.
  bool get inNotes => position.chapter >= chapterCount;

  // ------------------------------------------------------------ time left

  /// Words per linear chapter (counted once in the background, cached).
  List<int>? chapterWords;
  List<int> _blockWords = const [];

  static int wordsIn(String t) => RegExp(r'\S+').allMatches(t).length;

  // Isolate entry points are static so their closures capture only the
  // path (an instance closure would drag the DB connection along and fail).
  static Future<EpubBook> _parseInBackground(String path) =>
      Isolate.run(() => EpubBook.parse(File(path).readAsBytesSync()));

  static Future<List<int>> _countWordsInBackground(String path) =>
      Isolate.run(() {
        final e = EpubBook.parse(File(path).readAsBytesSync());
        return [
          for (var i = 0; i < e.chapterCount; i++)
            e.chapterBlocks(i).where((b) => b.isSpeakable).fold<int>(
                0, (a, b) => a + RegExp(r'\S+').allMatches(b.text).length)
        ];
      });

  Future<void> _loadWordCounts() async {
    final cached = settings.chapterWords(book.uid);
    if (cached != null && cached.length == chapterCount) {
      chapterWords = cached;
      _notify();
      return;
    }
    try {
      final counts = await _countWordsInBackground(book.filePath);
      settings.setChapterWords(book.uid, counts);
      chapterWords = counts;
      _notify();
    } catch (e) {
      debugPrint('word count failed: $e');
    }
  }

  void _countBlockWords() {
    _blockWords = [for (final b in blocks) b.isSpeakable ? wordsIn(b.text) : 0];
  }

  /// Words left in the current chapter from the current sentence.
  int get _chapterWordsLeft {
    if (_blockWords.length != blocks.length) _countBlockWords();
    var n = 0;
    for (var i = position.block; i < blocks.length; i++) {
      n += _blockWords[i];
    }
    final b = _blockAt(position.block);
    if (b != null && b.isSpeakable && position.sentence > 0 &&
        position.sentence < b.sentences.length) {
      n -= wordsIn(b.text.substring(0, b.sentences[position.sentence].start));
    }
    return n < 0 ? 0 : n;
  }

  double get _wpm => settings.wpmBase * settings.speed;

  Duration get chapterTimeLeft => inNotes
      ? Duration.zero
      : Duration(seconds: (_chapterWordsLeft / _wpm * 60).round());

  /// Null until the background word count is ready.
  Duration? get bookTimeLeft {
    final w = chapterWords;
    if (w == null || inNotes) return null;
    var n = _chapterWordsLeft;
    for (var i = position.chapter + 1; i < w.length; i++) {
      n += w[i];
    }
    return Duration(seconds: (n / _wpm * 60).round());
  }

  // Learning your real pace while listening.
  DateTime? _listenStart;
  int _wordsSpoken = 0;

  void _learnPace() {
    final start = _listenStart;
    _listenStart = null;
    if (start == null) return;
    final mins = DateTime.now().difference(start).inSeconds / 60;
    if (mins < 1 || _wordsSpoken < 100) return;
    final measured = _wordsSpoken / mins / settings.speed;
    settings.wpmBase = settings.wpmBase * 0.7 + measured * 0.3;
  }

  double get progress {
    if (chapterCount == 0) return 0;
    if (inNotes) return 1;
    final w = chapterWords;
    if (w != null && w.length == chapterCount) {
      final total = w.fold<int>(0, (a, b) => a + b);
      if (total > 0) {
        var before = 0;
        for (var i = 0; i < position.chapter; i++) {
          before += w[i];
        }
        final done = (w[position.chapter] - _chapterWordsLeft)
            .clamp(0, w[position.chapter]);
        return ((before + done) / total).clamp(0.0, 1.0);
      }
    }
    final inChapter =
        blocks.isEmpty ? 0.0 : position.block / blocks.length.clamp(1, 1 << 30);
    return ((position.chapter + inChapter) / chapterCount).clamp(0.0, 1.0);
  }

  /// Completes when [load] finishes (set by whoever starts the load).
  Future<void> ready = Future.value();

  /// The sentence at the reading position (widget / notification text).
  String get currentSentence {
    final b = _blockAt(position.block);
    if (b == null || b.sentences.isEmpty) return '';
    final i = position.sentence.clamp(0, b.sentences.length - 1);
    return b.sentences[i].of(b.text).trim();
  }

  Future<void> load() async {
    try {
      epub = await _parseInBackground(book.filePath);
      final start = ReadingPosition(
        book.posChapter.clamp(0, epub!.docCount - 1),
        book.posBlock,
        book.posSentence,
      );
      await _showChapter(start.chapter);
      position = start.copyWith(
          block: start.block.clamp(0, blocks.isEmpty ? 0 : blocks.length - 1));
      offset = book.posOffset.clamp(-50.0, 1.0);
      // Show the sentence you were listening to.
      if (start.sentence > 0) highlightActive = true;
      _bmSub = db.watchBookmarks(book.id).listen((v) {
        bookmarks = v;
        _notify();
      });
      _hlSub = db.watchHighlights(book.id).listen((v) {
        highlights = v;
        _notify();
      });
      await db.markOpened(book.id);
      unawaited(_loadWordCounts());
      // Load the neural voice model now so ▶ starts quickly.
      unawaited(tts.warmUp());
      await _applyVoice();
    } catch (e) {
      loadError = e;
    }
    _notify();
  }

  Future<List<Block>> blocksFor(int chapter) async {
    final cached = _chapterCache[chapter];
    if (cached != null) return cached;
    final e = epub!;
    final parsed = e.chapterBlocks(chapter);
    _chapterCache[chapter] = parsed;
    // Keep memory bounded.
    if (_chapterCache.length > 6) {
      final far = _chapterCache.keys
          .where((k) => (k - chapter).abs() > 2)
          .toList();
      for (final k in far) {
        _chapterCache.remove(k);
      }
    }
    return parsed;
  }

  /// 0..1 through the current chapter (by words).
  double get chapterProgress {
    if (_blockWords.length != blocks.length) _countBlockWords();
    final total = _blockWords.fold<int>(0, (a, b) => a + b);
    if (total == 0) return 0;
    return (1 - _chapterWordsLeft / total).clamp(0.0, 1.0);
  }

  Future<void> _showChapter(int chapter) async {
    blocks = await blocksFor(chapter);
    _countBlockWords();
    position = ReadingPosition(chapter, 0, 0);
    if (!playing) highlightActive = false;
  }

  Uint8List? imageBytes(String path) => epub?.fileBytes(path);

  // ------------------------------------------------------------ navigation

  Future<void> goToChapter(int chapter) async {
    if (!isLoaded) return;
    final c = chapter.clamp(0, chapterCount - 1);
    final wasPlaying = playing;
    await _halt();
    await _showChapter(c);
    offset = 0;
    _scheduleSave();
    _notify();
    if (wasPlaying) play();
  }

  Future<void> nextChapter() => goToChapter(position.chapter + 1);
  Future<void> previousChapter() => goToChapter(position.chapter - 1);

  /// Called by the UI after the user scrolls (not playing): top visible
  /// block and where its top edge sits on screen.
  void setVisibleBlock(int block, double alignment) {
    if (playing) return;
    final sameBlock = block == position.block;
    if (sameBlock && (alignment - offset).abs() < 0.005) return;
    offset = alignment;
    if (!sameBlock) position = position.copyWith(block: block, sentence: 0);
    _scheduleSave();
    if (sameBlock) return;
    if (highlightActive) {
      highlightActive = false;
      _notify();
    }
    // Otherwise no notify: avoids rebuild loops while scrolling.
  }

  /// Tap on a sentence: jump there (and keep speaking if already playing).
  Future<void> seekTo(int block, int sentence) async {
    final wasPlaying = playing;
    await _halt();
    position = position.copyWith(block: block, sentence: sentence);
    highlightActive = true;
    _scheduleSave();
    _notify();
    if (wasPlaying) play();
  }

  Future<void> nextSentence() async {
    final b = _blockAt(position.block);
    if (b != null && position.sentence + 1 < b.sentences.length) {
      return seekTo(position.block, position.sentence + 1);
    }
    for (var i = position.block + 1; i < blocks.length; i++) {
      if (blocks[i].isSpeakable) return seekTo(i, 0);
    }
    if (position.chapter + 1 < chapterCount) return nextChapter();
  }

  Future<void> previousSentence() async {
    if (position.sentence > 0) {
      return seekTo(position.block, position.sentence - 1);
    }
    for (var i = position.block - 1; i >= 0; i--) {
      if (blocks[i].isSpeakable) {
        return seekTo(i, blocks[i].sentences.length - 1);
      }
    }
  }

  /// Jump to a block (link, bookmark, highlight, back). Keeps reading if
  /// it was reading. [remember] lets "Back" return here.
  Future<void> jumpTo(int chapter, int block,
      {int sentence = 0, bool remember = true, double align = 0.08}) async {
    if (!isLoaded) return;
    if (remember) {
      _back.add((position, offset));
      if (_back.length > 30) _back.removeAt(0);
    }
    final wasPlaying = playing;
    await _halt();
    if (chapter != position.chapter) await _showChapter(chapter);
    final b = block.clamp(0, blocks.isEmpty ? 0 : blocks.length - 1);
    position = ReadingPosition(chapter, b, sentence);
    offset = align;
    highlightActive = sentence > 0;
    flashBlock = b;
    _flashTimer?.cancel();
    _flashTimer = Timer(const Duration(milliseconds: 1800), () {
      flashBlock = null;
      _notify();
    });
    jumpSeq++;
    _scheduleSave();
    _notify();
    if (wasPlaying && chapter < chapterCount) play();
  }

  /// Follows an in-book link ("ch2.xhtml#sec3"). False if the target isn't
  /// in this book (external links are opened by the UI).
  Future<bool> followLink(String target) async {
    final r = epub?.resolveLink(target);
    if (r == null) return false;
    var block = 0;
    final frag = r.fragment;
    if (frag != null) {
      final bl = await blocksFor(r.chapter);
      final i = bl.indexWhere((b) => b.anchors.contains(frag));
      if (i >= 0) block = i;
    }
    await jumpTo(r.chapter, block);
    return true;
  }

  Future<void> goBack() async {
    if (_back.isEmpty) return;
    final (pos, off) = _back.removeLast();
    await jumpTo(pos.chapter, pos.block,
        sentence: pos.sentence, remember: false, align: off);
  }

  // ------------------------------------------------------------ bookmarks

  String _excerpt(int block, [int? sentence]) {
    final b = _blockAt(block);
    if (b == null) return '';
    var t = (sentence != null && sentence < b.sentences.length)
        ? b.sentences[sentence].of(b.text)
        : b.text;
    if (b.type == BlockType.image) t = b.text.isEmpty ? 'Image' : b.text;
    return t.length > 160 ? '${t.substring(0, 157)}…' : t;
  }

  Bookmark? bookmarkAt(int chapter, int block) {
    for (final m in bookmarks) {
      if (m.chapter == chapter && m.block == block) return m;
    }
    return null;
  }

  Bookmark? get currentBookmark => bookmarkAt(position.chapter, position.block);

  /// Bookmark the current spot (top of screen / sentence being read), or
  /// remove it if it's already bookmarked.
  Future<void> toggleBookmark() async {
    final existing = currentBookmark;
    if (existing != null) return db.deleteBookmark(existing.id);
    await addBookmark(position.block, position.sentence);
  }

  Future<void> addBookmark(int block, int sentence) async {
    if (bookmarkAt(position.chapter, block) != null) return;
    await db.addBookmark(BookmarksCompanion.insert(
      bookId: book.id,
      chapter: position.chapter,
      block: block,
      sentence: Value(sentence),
      chapterTitle: chapterTitle,
      excerpt: _excerpt(block, sentence),
      createdAt: DateTime.now(),
    ));
  }

  Future<void> deleteBookmark(int id) => db.deleteBookmark(id);

  // ------------------------------------------------------------ highlights

  List<Highlight> highlightsFor(int chapter, int block) => [
        for (final h in highlights)
          if (h.chapter == chapter && h.block == block) h
      ];

  Highlight? highlightAt(int block, int sentence) {
    for (final h in highlightsFor(position.chapter, block)) {
      if (sentence >= h.startSentence && sentence <= h.endSentence) return h;
    }
    return null;
  }

  Future<int?> addHighlight(int block, int start, int end, int color) async {
    final b = _blockAt(block);
    if (b == null || b.sentences.isEmpty) return null;
    final s = start.clamp(0, b.sentences.length - 1);
    final e = end.clamp(s, b.sentences.length - 1);
    // Replace overlapping highlights in this block.
    for (final h in highlightsFor(position.chapter, block)) {
      if (h.startSentence <= e && h.endSentence >= s) {
        await db.deleteHighlight(h.id);
      }
    }
    final text = b.text.substring(b.sentences[s].start, b.sentences[e].end);
    return db.addHighlight(HighlightsCompanion.insert(
      bookId: book.id,
      chapter: position.chapter,
      block: block,
      startSentence: s,
      endSentence: e,
      color: color,
      chapterTitle: chapterTitle,
      excerpt: text.length > 600 ? '${text.substring(0, 597)}…' : text,
      createdAt: DateTime.now(),
    ));
  }

  Future<void> setHighlightColor(int id, int color) =>
      db.updateHighlight(id, color: color);
  Future<void> setHighlightNote(int id, String note) =>
      db.updateHighlight(id, note: note);
  Future<void> deleteHighlight(int id) => db.deleteHighlight(id);

  /// Highlights + notes as Markdown (for copy / share).
  String highlightsMarkdown() {
    final b = StringBuffer('# ${book.title}\n\n_${book.author}_\n');
    String? chapter;
    for (final h in highlights) {
      if (h.chapterTitle != chapter) {
        chapter = h.chapterTitle;
        b.write('\n## $chapter\n\n');
      }
      b.write('> ${h.excerpt}\n');
      if (h.note.trim().isNotEmpty) b.write('\n${h.note.trim()}\n');
      b.write('\n');
    }
    return b.toString();
  }

  Block? _blockAt(int i) => (i >= 0 && i < blocks.length) ? blocks[i] : null;

  // ------------------------------------------------------------ playback

  Future<void> togglePlay() => playing ? pause() : play();

  Future<void> play() async {
    if (!isLoaded || playing) return;
    playing = true;
    highlightActive = true;
    offset = 0.15; // follow-mode alignment: restore puts the sentence near the top
    final gen = ++_gen;
    _listenStart = DateTime.now();
    _wordsSpoken = 0;
    _notify();
    await _applyVoice();
    unawaited(_speechLoop(gen));
  }

  Future<void> pause() async {
    await _halt();
    _notify();
  }

  Future<void> _halt() async {
    if (boosted) {
      boosted = false;
      unawaited(tts.setSpeed(settings.speed));
    }
    _gen++;
    final was = playing;
    playing = false;
    if (was) _learnPace();
    if (was) await tts.stop();
  }

  Future<void> _sleep(Duration d, int gen) async {
    if (d <= Duration.zero) return;
    // Sleep in slices so a seek/pause interrupts long pauses quickly.
    var left = d;
    const slice = Duration(milliseconds: 50);
    while (left > Duration.zero && gen == _gen) {
      final step = left < slice ? left : slice;
      await Future<void>.delayed(step);
      left -= step;
    }
  }

  // ------------------------------------------------------------ sleep timer

  DateTime? sleepAt;
  bool sleepAtChapterEnd = false;
  static const _fadeWindow = Duration(seconds: 60);

  void setSleepTimer(Duration? d) {
    sleepAt = d == null ? null : DateTime.now().add(d);
    sleepAtChapterEnd = false;
    tts.setVolume(1);
    _notify();
  }

  void setSleepAtChapterEnd() {
    sleepAt = null;
    sleepAtChapterEnd = true;
    _notify();
  }

  void cancelSleep() => setSleepTimer(null);

  Duration? get sleepRemaining {
    final s = sleepAt;
    if (s == null) return null;
    final r = s.difference(DateTime.now());
    return r.isNegative ? Duration.zero : r;
  }

  /// Returns true when playback should stop now. Fades volume in the last
  /// minute so you don't get woken by a sudden stop.
  Future<bool> _checkSleep() async {
    final r = sleepRemaining;
    if (r == null) return false;
    if (r == Duration.zero) {
      sleepAt = null;
      await tts.setVolume(1);
      return true;
    }
    if (r < _fadeWindow) {
      await tts.setVolume(0.15 + 0.85 * (r.inMilliseconds / _fadeWindow.inMilliseconds));
    }
    return false;
  }

  Future<void> _speechLoop(int gen) async {
    while (gen == _gen && playing && !_disposed) {
      if (await _checkSleep()) {
        playing = false;
        _gen++;
        _notify();
        return;
      }
      // End of chapter → chapter pause → next chapter.
      if (position.block >= blocks.length) {
        if (position.chapter + 1 >= chapterCount || sleepAtChapterEnd) {
          playing = false;
          sleepAtChapterEnd = false;
          if (position.chapter + 1 < chapterCount) {
            await _showChapter(position.chapter + 1);
            _scheduleSave();
          }
          _notify();
          return;
        }
        await _sleep(settings.effectivePause(PauseKind.chapter), gen);
        if (gen != _gen) return;
        await _showChapter(position.chapter + 1);
        _scheduleSave();
        _notify();
        continue;
      }

      final block = blocks[position.block];
      if (!block.isSpeakable) {
        if (block.type == BlockType.sceneBreak) {
          await _sleep(settings.effectivePause(PauseKind.sceneBreak), gen);
          if (gen != _gen) return;
        }
        position = ReadingPosition(position.chapter, position.block + 1, 0);
        continue;
      }
      if (position.sentence >= block.sentences.length) {
        position = ReadingPosition(position.chapter, position.block + 1, 0);
        continue;
      }

      _notify();
      _scheduleSave();

      final range = block.sentences[position.sentence];
      final commaPause = settings.effectivePause(PauseKind.comma);
      final parts = _utterances(block, position.sentence);
      for (var i = 0; i < parts.length; i++) {
        // Neural voices render the next piece while this one plays.
        final next = i + 1 < parts.length ? parts[i + 1] : _nextUtterance();
        if (next != null) tts.prefetch(next);
        await tts.speak(parts[i]);
        if (gen != _gen) return;
        if (i < parts.length - 1) await _sleep(commaPause, gen);
        if (gen != _gen) return;
      }

      if (!boosted) _wordsSpoken += wordsIn(range.of(block.text));
      final lastInBlock = position.sentence == block.sentences.length - 1;
      final kind = !lastInBlock
          ? PauseKind.sentence
          : (block.type == BlockType.heading
              ? PauseKind.heading
              : PauseKind.paragraph);
      await _sleep(settings.effectivePause(kind), gen);
      if (gen != _gen) return;

      position = lastInBlock
          ? ReadingPosition(position.chapter, position.block + 1, 0)
          : position.copyWith(sentence: position.sentence + 1);
    }
  }

  /// What gets passed to tts.speak for one sentence (clauses when a comma
  /// pause is set).
  List<String> _utterances(Block block, int sentence) {
    final range = block.sentences[sentence];
    if (settings.effectivePause(PauseKind.comma) > Duration.zero) {
      return [for (final c in splitClauses(block.text, range)) c.of(block.text)];
    }
    return [range.of(block.text)];
  }

  /// First utterance of the sentence after the current one (same chapter).
  String? _nextUtterance() {
    final b = _blockAt(position.block);
    if (b != null && b.isSpeakable && position.sentence + 1 < b.sentences.length) {
      return _utterances(b, position.sentence + 1).first;
    }
    for (var i = position.block + 1; i < blocks.length; i++) {
      if (blocks[i].isSpeakable) return _utterances(blocks[i], 0).first;
    }
    return null;
  }

  // ------------------------------------------------------------ hold boost

  /// Temporary speed-up while the user holds the page (like 2× on video
  /// apps). Neural voices change at once (player speed); the phone's TTS
  /// engine from the next sentence.
  bool boosted = false;

  double get _effectiveSpeed =>
      settings.speed * (boosted ? settings.holdSpeedFactor : 1.0);

  Future<void> setBoost(bool on) async {
    if (on == boosted) return;
    boosted = on;
    _notify();
    try {
      await tts.setSpeed(_effectiveSpeed.clamp(0.25, 4.0));
    } catch (e) {
      debugPrint('boost: $e');
    }
  }

  // ------------------------------------------------------------ voice

  void _onSettingsChanged() {
    _voiceTimer?.cancel();
    _voiceTimer = Timer(const Duration(milliseconds: 250), _applyVoice);
    _notify(); // theme / font changes repaint the page
  }

  String? _appliedEngine;

  Future<void> _applyVoice() async {
    try {
      final engine = settings.engine;
      if (engine != null && engine != _appliedEngine) {
        await tts.setEngine(engine);
        _appliedEngine = engine;
      }
      final voice = TtsVoice.fromKey(settings.voice);
      if (voice != null) {
        await tts.setVoice(voice);
      } else {
        await tts.setLanguage(book.language);
      }
      await tts.setSpeed(_effectiveSpeed.clamp(0.25, 4.0));
      await tts.setPitch(settings.pitchFactor);
    } catch (e) {
      debugPrint('applyVoice failed: $e');
    }
  }

  // ------------------------------------------------------------ persistence

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 2), savePosition);
  }

  Future<void> savePosition() async {
    _saveTimer?.cancel();
    await db.savePosition(book.id, position.chapter, position.block,
        position.sentence, progress, offset);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    settings.removeListener(_onSettingsChanged);
    _gen++;
    if (playing) tts.stop();
    playing = false;
    _voiceTimer?.cancel();
    _flashTimer?.cancel();
    _bmSub?.cancel();
    _hlSub?.cancel();
    savePosition();
    super.dispose();
  }
}
