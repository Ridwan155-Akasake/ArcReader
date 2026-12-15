import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/db/database.dart';
import '../../core/epub/content.dart';
import '../../core/text/format.dart';
import '../settings/settings.dart';
import '../tts/now_playing.dart';
import '../tts/voice_studio_sheet.dart';
import 'appearance_sheet.dart';
import 'block_view.dart';
import 'reader_controller.dart';

class ReaderScreen extends StatefulWidget {
  final int bookId;

  /// Start reading aloud as soon as the book is loaded (Continue card ▶).
  final bool autoplay;
  const ReaderScreen({super.key, required this.bookId, this.autoplay = false});

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen> {
  ReaderController? _controller;
  bool _missing = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final db = context.read<AppDatabase>();
    final nowPlaying = context.read<NowPlaying>();
    // Same book already reading in the background → reuse it.
    final cur = nowPlaying.current;
    final book =
        cur != null && cur.book.id == widget.bookId ? cur.book : await db.bookById(widget.bookId);
    if (!mounted) return;
    setState(() {
      if (book == null) {
        _missing = true;
      } else {
        // The controller lives in NowPlaying, not this screen, so reading
        // aloud continues after the reader closes.
        _controller = nowPlaying.open(book);
      }
    });
    final c = _controller;
    if (widget.autoplay && c != null && !c.playing) {
      // Wait for the book to finish loading, then read aloud.
      void start() {
        if (!c.isLoaded) return;
        c.removeListener(start);
        if (mounted && !c.playing) c.play();
      }
      if (c.isLoaded) {
        c.play();
      } else {
        c.addListener(start);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_missing) {
      return const Scaffold(body: Center(child: Text('Book not found')));
    }
    final c = _controller;
    if (c == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return ChangeNotifierProvider.value(value: c, child: const _ReaderView());
  }
}

class _ReaderView extends StatefulWidget {
  const _ReaderView();

  @override
  State<_ReaderView> createState() => _ReaderViewState();
}

class _ReaderViewState extends State<_ReaderView> with WidgetsBindingObserver {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  ItemScrollController _itemScroll = ItemScrollController();
  ScrollOffsetController _offsetScroll = ScrollOffsetController();
  ItemPositionsListener _positions = ItemPositionsListener.create();

  bool _barsVisible = false;
  int _shownChapter = -1;
  int _seenJump = -1;
  ReadingPosition? _lastFollowed;
  double? _brightness;
  String? _brightnessToast;
  Timer? _toastTimer;

  late final NowPlaying _nowPlaying;
  late final ReaderController _controller;

  // Hold the right third of the page = temporary speed-up.
  Timer? _holdTimer;
  Offset? _holdStart;
  bool _holding = false;
  DateTime? _holdEndedAt;

  void _onPointerDown(PointerDownEvent e) {
    final s = context.read<AppSettings>();
    final w = MediaQuery.of(context).size.width;
    if (!s.holdToSpeedUp || !_controller.playing || e.position.dx < w * 2 / 3) {
      return;
    }
    _holdStart = e.position;
    _holdTimer?.cancel();
    _holdTimer = Timer(const Duration(milliseconds: 350), () {
      if (!mounted || !_controller.playing || _holdStart == null) return;
      setState(() => _holding = true);
      HapticFeedback.selectionClick();
      _controller.setBoost(true);
    });
  }

  void _onPointerMove(PointerMoveEvent e) {
    final start = _holdStart;
    if (_holding || start == null) return;
    if ((e.position - start).distance > 18) _endHold(); // scrolling, not holding
  }

  void _endHold([Object? _]) {
    _holdTimer?.cancel();
    _holdStart = null;
    if (!_holding) return;
    _holdEndedAt = DateTime.now();
    setState(() => _holding = false);
    _controller.setBoost(false);
  }

  /// The tap / long-press that ends a hold must not also page or open menus.
  bool get _holdJustEnded =>
      _holding ||
      (_holdEndedAt != null &&
          DateTime.now().difference(_holdEndedAt!) < const Duration(milliseconds: 300));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _positions.itemPositions.addListener(_onScroll);
    _setImmersive(true);
    _nowPlaying = context.read<NowPlaying>();
    _controller = context.read<ReaderController>();
    _seenJump = _controller.jumpSeq;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Phone may kill a backgrounded app without dispose: save now.
    if (state != AppLifecycleState.resumed) _controller.savePosition();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _holdTimer?.cancel();
    if (_holding) _controller.setBoost(false);
    // After the tree is unlocked: NowPlaying notifies the shelf. Keeps the
    // book loaded if it's still reading aloud, else releases it.
    final c = _controller;
    final np = _nowPlaying;
    scheduleMicrotask(() => np.readerClosed(c));
    _positions.itemPositions.removeListener(_onScroll);
    _toastTimer?.cancel();
    _setImmersive(false);
    ScreenBrightness.instance.resetApplicationScreenBrightness().catchError((_) {});
    super.dispose();
  }

  void _setImmersive(bool on) {
    SystemChrome.setEnabledSystemUIMode(
        on ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
  }

  void _toggleBars() {
    setState(() => _barsVisible = !_barsVisible);
    _setImmersive(!_barsVisible);
  }

  void _openContents() => _scaffoldKey.currentState?.openDrawer();

  /// True only while the user is moving the page (drag or tap-zone page
  /// turn). Programmatic or layout-driven scroll updates must not move the
  /// reading position, or pausing would jump back to the top of the screen.
  bool _userScrolling = false;

  bool _onScrollNotification(ScrollNotification n) {
    if (n is ScrollStartNotification && n.dragDetails != null) {
      _userScrolling = true;
    } else if (n is ScrollEndNotification) {
      if (_userScrolling) _onScroll();
      _userScrolling = false;
    }
    return false;
  }

  /// Saves the top visible block and exactly where it sits on screen.
  void _onScroll() {
    if (!_userScrolling) return;
    final c = context.read<ReaderController>();
    final visible = _positions.itemPositions.value
        .where((p) => p.itemTrailingEdge > 0.02 && p.index < c.blocks.length)
        .toList();
    if (visible.isEmpty) return;
    final top = visible.reduce((a, b) => a.index < b.index ? a : b);
    c.setVisibleBlock(top.index, top.itemLeadingEdge);
  }

  /// Keep the spoken sentence on screen (auto page-turn while listening).
  void _follow(ReaderController c) {
    if (!c.playing || c.position == _lastFollowed) return;
    _lastFollowed = c.position;
    final idx = c.position.block;
    final visible = _positions.itemPositions.value
        .where((p) => p.itemLeadingEdge >= 0 && p.itemTrailingEdge <= 0.92)
        .map((p) => p.index)
        .toSet();
    if (!visible.contains(idx) && _itemScroll.isAttached) {
      _itemScroll.scrollTo(
          index: idx,
          alignment: 0.15,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOut);
    }
  }

  Future<void> _page(int dir) async {
    final box = context.findRenderObject() as RenderBox?;
    final h = box?.size.height ?? MediaQuery.of(context).size.height;
    _userScrolling = true;
    await _offsetScroll.animateScroll(
        offset: dir * h * 0.85,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut);
    _onScroll();
    _userScrolling = false;
  }

  void _onTapUp(TapUpDetails d) {
    if (_holdJustEnded) return;
    final settings = context.read<AppSettings>();
    final w = MediaQuery.of(context).size.width;
    final x = d.globalPosition.dx;
    if (settings.tapZones && x < w / 3) {
      _page(-1);
    } else if (settings.tapZones && x > w * 2 / 3) {
      _page(1);
    } else if (_barsVisible || settings.tapShowsBars) {
      // Bars open by swiping right→left; a middle tap only hides them
      // (unless the old "tap shows bars" setting is on).
      _toggleBars();
    }
  }

  void _onHorizontalDragEnd(DragEndDetails d) {
    final v = d.primaryVelocity ?? 0;
    if (v < -250) {
      if (!_barsVisible) _toggleBars(); // right→left: show top + bottom bars
      return;
    }
    if (!context.read<AppSettings>().swipeForContents) return;
    if (v > 250) _openContents();
  }

  Future<void> _onBrightnessDrag(DragUpdateDetails d) async {
    final h = MediaQuery.of(context).size.height;
    try {
      _brightness ??= await ScreenBrightness.instance.application;
    } catch (_) {
      _brightness = 0.5;
    }
    final v = (_brightness! - d.delta.dy / (h * 0.7)).clamp(0.02, 1.0);
    _brightness = v;
    try {
      await ScreenBrightness.instance.setApplicationScreenBrightness(v);
    } catch (_) {}
    _toastTimer?.cancel();
    setState(() => _brightnessToast = 'Brightness ${(v * 100).round()}%');
    _toastTimer = Timer(const Duration(milliseconds: 900),
        () => mounted ? setState(() => _brightnessToast = null) : null);
  }

  Future<void> _onLink(String target) async {
    final c = context.read<ReaderController>();
    final messenger = ScaffoldMessenger.of(context);
    if (target.contains('://') || target.startsWith('mailto:')) {
      final uri = Uri.tryParse(target);
      if (uri == null ||
          !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        messenger.showSnackBar(SnackBar(content: Text("Can't open $target")));
      }
      return;
    }
    if (!await c.followLink(target)) {
      messenger.showSnackBar(
          const SnackBar(content: Text('Link target not found in this book')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.watch<ReaderController>();
    final settings = context.watch<AppSettings>();
    final style = ReaderStyle.from(settings);
    final theme = settings.pageTheme;

    if (c.loadError != null) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(
            child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text("Couldn't open this book.\n\n${c.loadError}"))),
      );
    }
    if (!c.isLoaded) {
      return Scaffold(
          backgroundColor: theme.background,
          body: const Center(child: CircularProgressIndicator()));
    }

    // New chapter → fresh list positioned at the saved block + line.
    if (_shownChapter != c.position.chapter) {
      _shownChapter = c.position.chapter;
      _itemScroll = ItemScrollController();
      _offsetScroll = ScrollOffsetController();
      _positions.itemPositions.removeListener(_onScroll);
      _positions = ItemPositionsListener.create();
      _positions.itemPositions.addListener(_onScroll);
      _lastFollowed = null;
      _seenJump = c.jumpSeq;
    } else if (_seenJump != c.jumpSeq) {
      // Jump inside the same chapter (link, bookmark, back).
      _seenJump = c.jumpSeq;
      final idx = c.position.block;
      final align = c.offset;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _itemScroll.isAttached) {
          _itemScroll.jumpTo(index: idx, alignment: align);
        }
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _follow(c);
    });

    final overlayStyle =
        theme.isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark;

    // Bars + sheets use the page palette: surface = 30%, accent = 10%.
    final readerTheme = ThemeData(useMaterial3: true, colorScheme: theme.scheme);

    final list = ScrollablePositionedList.builder(
      key: ValueKey('chapter-${c.position.chapter}'),
      itemScrollController: _itemScroll,
      scrollOffsetController: _offsetScroll,
      itemPositionsListener: _positions,
      initialScrollIndex:
          c.position.block.clamp(0, c.blocks.isEmpty ? 0 : c.blocks.length),
      initialAlignment: c.offset,
      padding: const EdgeInsets.only(top: 16, bottom: 32),
      itemCount: c.blocks.length + 1,
      itemBuilder: (context, i) {
        if (i == c.blocks.length) {
          return _ChapterFooter(controller: c, style: style);
        }
        final prev = i > 0 ? c.blocks[i - 1] : null;
        return BlockView(
          block: c.blocks[i],
          style: style,
          // Book-style indent: a paragraph that follows another paragraph,
          // except link-only lines (contents pages, lists of links).
          indent: prev != null &&
              prev.type == BlockType.paragraph &&
              (prev.align == null || prev.align == BlockAlign.start) &&
              !_isLinkLine(c.blocks[i]),
          chapterStart: c.blocks[i].type == BlockType.heading &&
              !c.blocks.take(i).any((x) => x.type != BlockType.image),
          highlightedSentence: c.highlightActive && c.position.block == i
              ? c.position.sentence
              : null,
          userHighlights: [
            for (final h in c.highlightsFor(c.position.chapter, i))
              (h.startSentence, h.endSentence, h.color)
          ],
          bookmarked: c.bookmarkAt(c.position.chapter, i) != null,
          flash: c.flashBlock == i,
          // Double-tap: jump to that sentence and start reading from it.
          onDoubleTapSentence: (s) async {
            await c.seekTo(i, s);
            if (!c.playing) await c.play();
          },
          onLongPressSentence: (s) {
            if (_holdJustEnded) return;
            showSentenceSheet(context, c, i, s);
          },
          onLink: _onLink,
          imageLoader: c.imageBytes,
        );
      },
    );

    return Theme(
      data: readerTheme,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: overlayStyle,
        child: PopScope(
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) c.savePosition();
          },
          child: Scaffold(
            key: _scaffoldKey,
            backgroundColor: theme.background,
            drawer: ReaderDrawer(controller: c),
            // Bars sit above / below the text (never on top of it).
            body: Column(children: [
              if (_barsVisible) _TopBar(controller: c, onToc: _openContents),
              Expanded(
                child: Stack(children: [
                  Positioned.fill(
                    child: Listener(
                      onPointerDown: _onPointerDown,
                      onPointerMove: _onPointerMove,
                      onPointerUp: _endHold,
                      onPointerCancel: _endHold,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapUp: _onTapUp,
                        onHorizontalDragEnd: _onHorizontalDragEnd,
                        child: SafeArea(
                          top: !_barsVisible,
                          bottom: false,
                          child: NotificationListener<ScrollNotification>(
                            onNotification: _onScrollNotification,
                            child: list,
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (_holding)
                    Positioned(
                      top: 16,
                      left: 0,
                      right: 0,
                      child: IgnorePointer(
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                            decoration: BoxDecoration(
                                color: Colors.black87,
                                borderRadius: BorderRadius.circular(20)),
                            child: Text(
                                '×${context.read<AppSettings>().holdSpeedFactor}  »',
                                style: const TextStyle(
                                    color: Colors.white, fontWeight: FontWeight.w600)),
                          ),
                        ),
                      ),
                    ),
                  // Left edge: brightness swipe.
                  Positioned(
                    left: 0,
                    top: 60,
                    bottom: 60,
                    width: 26,
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onVerticalDragUpdate: _onBrightnessDrag,
                    ),
                  ),
                  if (_brightnessToast != null)
                    Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 10),
                        decoration: BoxDecoration(
                            color: Colors.black87,
                            borderRadius: BorderRadius.circular(10)),
                        child: Text(_brightnessToast!,
                            style: const TextStyle(color: Colors.white)),
                      ),
                    ),
                  if (c.canGoBack)
                    Positioned(
                      left: 12,
                      bottom: 12,
                      child: FilledButton.icon(
                        onPressed: c.goBack,
                        icon: const Icon(Icons.undo, size: 18),
                        label: const Text('Back'),
                      ),
                    ),
                ]),
              ),
              if (_barsVisible || c.playing)
                _MiniPlayer(controller: c, safeBottom: false),
              if (_barsVisible)
                _BottomBar(controller: c, onToc: _openContents)
              else
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
                    child: _StatusLine(controller: c, theme: theme),
                  ),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

bool _isLinkLine(Block b) {
  final linked = b.links.fold<int>(0, (a, l) => a + (l.end - l.start));
  return b.text.isNotEmpty && linked >= b.text.length * 0.6;
}

/// "1 h 05 m" / "12 min" / "<1 min".
/// Footer while reading: book + chapter progress bars and time left.
class _StatusLine extends StatelessWidget {
  final ReaderController controller;
  final PageTheme theme;
  const _StatusLine({required this.controller, required this.theme});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final dim = theme.text.withValues(alpha: 0.6);
    final st = TextStyle(fontSize: 11.5, color: dim, fontStyle: FontStyle.italic);
    final strong = st.copyWith(color: theme.text.withValues(alpha: 0.85));
    final book = c.bookTimeLeft;
    final now = TimeOfDay.now().format(context);
    final chapterNo = c.inNotes
        ? 'Notes'
        : 'Ch ${c.position.chapter + 1} of ${c.chapterCount}';
    return Column(mainAxisSize: MainAxisSize.min, children: [
      _thinBar(c.progress, theme.accent),
      const SizedBox(height: 2),
      _thinBar(c.chapterProgress, theme.accent.withValues(alpha: 0.55)),
      const SizedBox(height: 4),
      Row(children: [
        Text(now, style: st),
        const SizedBox(width: 10),
        Expanded(
          child: Text.rich(
            TextSpan(children: [
              TextSpan(text: '$chapterNo · ', style: st),
              TextSpan(text: formatLeft(c.chapterTimeLeft), style: strong),
              TextSpan(text: ' left', style: st),
            ]),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        Text.rich(TextSpan(children: [
          TextSpan(
              text: book == null ? '…' : formatLeft(book), style: strong),
          TextSpan(text: ' in book · ', style: st),
          TextSpan(
              text: '${(c.progress * 100).toStringAsFixed(0)}%', style: strong),
        ])),
      ]),
    ]);
  }

  Widget _thinBar(double v, Color color) => ClipRRect(
        borderRadius: BorderRadius.circular(2),
        child: LinearProgressIndicator(
          value: v,
          minHeight: 2.5,
          color: color,
          backgroundColor: theme.text.withValues(alpha: 0.12),
        ),
      );
}

class _TopBar extends StatelessWidget {
  final ReaderController controller;
  final VoidCallback onToc;
  const _TopBar({required this.controller, required this.onToc});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final marked = controller.currentBookmark != null;
    return Material(
      color: scheme.surfaceContainer,
      elevation: 2,
      child: SafeArea(
        bottom: false,
        child: Row(children: [
          const BackButton(),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(controller.book.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall),
                Text(controller.chapterTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: scheme.primary)),
              ],
            ),
          ),
          IconButton(
            tooltip: marked ? 'Remove bookmark' : 'Bookmark this spot',
            icon: Icon(marked ? Icons.bookmark : Icons.bookmark_add_outlined,
                color: marked ? scheme.primary : null),
            onPressed: controller.toggleBookmark,
          ),
          IconButton(
              tooltip: 'Contents', icon: const Icon(Icons.toc), onPressed: onToc),
        ]),
      ),
    );
  }
}

class _BottomBar extends StatelessWidget {
  final ReaderController controller;
  final VoidCallback onToc;
  const _BottomBar({required this.controller, required this.onToc});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainer,
      elevation: 2,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              IconButton(
                  tooltip: 'Previous chapter',
                  icon: const Icon(Icons.skip_previous),
                  onPressed: c.position.chapter > 0 ? c.previousChapter : null),
              Expanded(
                child: c.chapterCount > 1
                    ? Slider(
                        value: c.position.chapter
                            .clamp(0, c.chapterCount - 1)
                            .toDouble(),
                        min: 0,
                        max: (c.chapterCount - 1).toDouble(),
                        divisions: c.chapterCount - 1,
                        label: c.chapterTitle,
                        onChanged: (_) {},
                        onChangeEnd: (v) => c.goToChapter(v.round()),
                      )
                    : const SizedBox.shrink(),
              ),
              IconButton(
                  tooltip: 'Next chapter',
                  icon: const Icon(Icons.skip_next),
                  onPressed: c.position.chapter < c.chapterCount - 1
                      ? c.nextChapter
                      : null),
            ]),
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                [
                  '${(c.progress * 100).toStringAsFixed(1)}% of book',
                  '${formatLeft(c.chapterTimeLeft)} left in chapter',
                  if (c.bookTimeLeft != null)
                    '${formatLeft(c.bookTimeLeft!)} left in book',
                ].join('  ·  '),
                style: TextStyle(
                    fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ),
            Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
              _barButton(context, Icons.toc, 'Contents', onToc),
              _barButton(context, Icons.palette_outlined, 'Theme',
                  () => showAppearanceSheet(context)),
              _barButton(context, Icons.record_voice_over_outlined, 'Voice',
                  () => showVoiceStudio(context,
                    language: c.book.language, beforePreview: c.pause)),
              _barButton(context, Icons.bedtime_outlined, 'Sleep',
                  () => _showSleepSheet(context, c)),
            ]),
          ]),
        ),
      ),
    );
  }

  Widget _barButton(
          BuildContext context, IconData icon, String label, VoidCallback onTap) =>
      InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 22),
            const SizedBox(height: 2),
            Text(label, style: const TextStyle(fontSize: 11)),
          ]),
        ),
      );
}

Future<void> _showSleepSheet(BuildContext context, ReaderController c) {
  return showModalBottomSheet(
    context: context,
    showDragHandle: true,
    builder: (context) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const ListTile(
          title: Text('Sleep timer'),
          subtitle: Text('Volume fades out over the last minute.'),
        ),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final m in [5, 10, 15, 20, 30, 45, 60, 90])
            ActionChip(
              label: Text('$m min'),
              onPressed: () {
                c.setSleepTimer(Duration(minutes: m));
                Navigator.pop(context);
              },
            ),
          ActionChip(
            label: const Text('End of chapter'),
            onPressed: () {
              c.setSleepAtChapterEnd();
              Navigator.pop(context);
            },
          ),
        ]),
        if (c.sleepAt != null || c.sleepAtChapterEnd)
          TextButton(
            onPressed: () {
              c.cancelSleep();
              Navigator.pop(context);
            },
            child: const Text('Turn off timer'),
          ),
        const SizedBox(height: 12),
      ]),
    ),
  );
}

class _MiniPlayer extends StatelessWidget {
  final ReaderController controller;

  /// Only pad for the system nav bar when nothing sits below the player.
  final bool safeBottom;
  const _MiniPlayer({required this.controller, required this.safeBottom});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final settings = context.watch<AppSettings>();
    final scheme = Theme.of(context).colorScheme;
    final sleep = c.sleepRemaining;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
      child: Material(
        color: scheme.surfaceContainerHigh,
        elevation: 3,
        borderRadius: BorderRadius.circular(16),
        child: SafeArea(
          top: false,
          bottom: safeBottom,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(children: [
              TextButton(
                onPressed: () =>
                    showVoiceStudio(context,
                    language: c.book.language, beforePreview: c.pause),
                child: Text('${settings.speed.toStringAsFixed(2)}x'),
              ),
              IconButton(
                  tooltip: 'Previous sentence',
                  icon: const Icon(Icons.fast_rewind),
                  onPressed: c.previousSentence),
              IconButton.filled(
                tooltip: c.playing ? 'Pause' : 'Read aloud',
                iconSize: 30,
                icon: Icon(c.playing ? Icons.pause : Icons.play_arrow),
                onPressed: c.togglePlay,
              ),
              IconButton(
                  tooltip: 'Next sentence',
                  icon: const Icon(Icons.fast_forward),
                  onPressed: c.nextSentence),
              const Spacer(),
              if (sleep != null || c.sleepAtChapterEnd)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Text(
                      c.sleepAtChapterEnd
                          ? 'ch. end'
                          : '${sleep!.inMinutes}:${(sleep.inSeconds % 60).toString().padLeft(2, '0')}',
                      style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
                ),
              IconButton(
                tooltip: 'Voice studio',
                icon: const Icon(Icons.tune),
                onPressed: () =>
                    showVoiceStudio(context,
                    language: c.book.language, beforePreview: c.pause),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _ChapterFooter extends StatelessWidget {
  final ReaderController controller;
  final ReaderStyle style;
  const _ChapterFooter({required this.controller, required this.style});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final hasNext = c.position.chapter < c.chapterCount - 1;
    if (c.inNotes) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 40),
        child: Center(
          child: c.canGoBack
              ? FilledButton.icon(
                  onPressed: c.goBack,
                  icon: const Icon(Icons.undo),
                  label: const Text('Back to where you were'))
              : const SizedBox.shrink(),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40),
      child: Center(
        child: hasNext
            ? OutlinedButton.icon(
                onPressed: c.nextChapter,
                icon: const Icon(Icons.arrow_downward),
                label: Text('Next: ${c.epub!.chapterTitle(c.position.chapter + 1)}',
                    overflow: TextOverflow.ellipsis),
              )
            : Text('The end',
                style: style.body.copyWith(fontStyle: FontStyle.italic)),
      ),
    );
  }
}

/// Contents · Bookmarks · Highlights. Opens on the current chapter.
class ReaderDrawer extends StatelessWidget {
  final ReaderController controller;
  const ReaderDrawer({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final scheme = Theme.of(context).colorScheme;
    return Drawer(
      backgroundColor: scheme.surfaceContainer,
      width: MediaQuery.of(context).size.width * 0.86,
      child: SafeArea(
        child: ListenableBuilder(
          listenable: c,
          builder: (context, _) => DefaultTabController(
            length: 3,
            child: Column(children: [
              ListTile(
                title: Text(c.book.title,
                    maxLines: 2, style: Theme.of(context).textTheme.titleMedium),
                subtitle: Text(c.book.author),
              ),
              TabBar(
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  tabs: [
                const Tab(text: 'Contents'),
                Tab(text: 'Bookmarks (${c.bookmarks.length})'),
                Tab(text: 'Highlights (${c.highlights.length})'),
              ]),
              Expanded(
                child: TabBarView(children: [
                  _ContentsTab(controller: c),
                  _BookmarksTab(controller: c),
                  _HighlightsTab(controller: c),
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _ContentsTab extends StatelessWidget {
  final ReaderController controller;
  const _ContentsTab({required this.controller});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final scheme = Theme.of(context).colorScheme;
    final toc = c.epub!.toc;
    final entries = toc.isNotEmpty
        ? toc
        : [
            for (var i = 0; i < c.chapterCount; i++)
              TocEntry('Section ${i + 1}', i, 0)
          ];
    // Current = last entry at or before the current chapter.
    var current = 0;
    for (var i = 0; i < entries.length; i++) {
      if (entries[i].spineIndex <= c.position.chapter) current = i;
    }
    return ScrollablePositionedList.builder(
      initialScrollIndex: (current - 3).clamp(0, entries.length - 1),
      itemCount: entries.length,
      itemBuilder: (context, i) {
        final e = entries[i];
        final isCurrent = i == current;
        return Material(
          color: isCurrent ? scheme.primary.withValues(alpha: 0.16) : Colors.transparent,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.only(left: 16.0 + e.depth * 16, right: 16),
            leading: isCurrent
                ? Icon(Icons.play_arrow, color: scheme.primary, size: 20)
                : null,
            minLeadingWidth: 0,
            title: Text(e.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 15,
                    fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w400,
                    color: isCurrent ? scheme.primary : null)),
            onTap: () {
              Navigator.pop(context);
              c.goToChapter(e.spineIndex);
            },
          ),
        );
      },
    );
  }
}

class _BookmarksTab extends StatelessWidget {
  final ReaderController controller;
  const _BookmarksTab({required this.controller});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final scheme = Theme.of(context).colorScheme;
    if (c.bookmarks.isEmpty) {
      return const _EmptyTab(
          icon: Icons.bookmark_border,
          text: 'Tap the bookmark icon in the top bar, or long-press a '
              'sentence → Bookmark.');
    }
    return ListView.separated(
      itemCount: c.bookmarks.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final m = c.bookmarks[i];
        return ListTile(
          leading: Icon(Icons.bookmark, color: scheme.primary),
          title: Text(m.excerpt, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text(m.chapterTitle,
              maxLines: 1, style: TextStyle(color: scheme.primary)),
          trailing: IconButton(
            tooltip: 'Delete bookmark',
            icon: const Icon(Icons.delete_outline),
            onPressed: () => c.deleteBookmark(m.id),
          ),
          onTap: () {
            Navigator.pop(context);
            c.jumpTo(m.chapter, m.block, sentence: m.sentence);
          },
        );
      },
    );
  }
}

class _HighlightsTab extends StatelessWidget {
  final ReaderController controller;
  const _HighlightsTab({required this.controller});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final scheme = Theme.of(context).colorScheme;
    if (c.highlights.isEmpty) {
      return const _EmptyTab(
          icon: Icons.border_color_outlined,
          text: 'Long-press any sentence to highlight it or add a note.');
    }
    return Column(children: [
      Align(
        alignment: Alignment.centerRight,
        child: TextButton.icon(
          icon: const Icon(Icons.copy_all, size: 18),
          label: const Text('Copy all as Markdown'),
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: c.highlightsMarkdown()));
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                  content: Text('Highlights copied to clipboard')));
            }
          },
        ),
      ),
      Expanded(
        child: ListView.separated(
          itemCount: c.highlights.length,
          separatorBuilder: (_, _) => const Divider(height: 1),
          itemBuilder: (context, i) {
            final h = c.highlights[i];
            return ListTile(
              leading: Container(
                width: 6,
                height: 40,
                decoration: BoxDecoration(
                    color: Color(h.color),
                    borderRadius: BorderRadius.circular(3)),
              ),
              title: Text(h.excerpt, maxLines: 3, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                  h.note.trim().isNotEmpty ? '✎ ${h.note.trim()}' : h.chapterTitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: scheme.primary)),
              trailing: PopupMenuButton<String>(
                onSelected: (v) async {
                  if (v == 'note') {
                    final note = await askNote(context, h.note);
                    if (note != null) await c.setHighlightNote(h.id, note);
                  } else if (v == 'delete') {
                    await c.deleteHighlight(h.id);
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'note', child: Text('Edit note')),
                  PopupMenuItem(value: 'delete', child: Text('Delete')),
                ],
              ),
              onTap: () {
                Navigator.pop(context);
                c.jumpTo(h.chapter, h.block, sentence: h.startSentence);
              },
            );
          },
        ),
      ),
    ]);
  }
}

class _EmptyTab extends StatelessWidget {
  final IconData icon;
  final String text;
  const _EmptyTab({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 40, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 12),
            Text(text, textAlign: TextAlign.center),
          ]),
        ),
      );
}

Future<String?> askNote(BuildContext context, String initial) {
  final ctl = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Note'),
      content: TextField(
        controller: ctl,
        autofocus: true,
        maxLines: 5,
        minLines: 2,
        decoration: const InputDecoration(hintText: 'Your note'),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton(
            onPressed: () => Navigator.pop(context, ctl.text),
            child: const Text('Save')),
      ],
    ),
  );
}

/// Long-press on a sentence: highlight (4 colors, sentence or paragraph),
/// note, bookmark, read from here, copy.
Future<void> showSentenceSheet(
    BuildContext context, ReaderController c, int block, int sentence) {
  final b = c.blocks[block];
  if (b.sentences.isEmpty) return Future.value();
  var whole = false;
  return showModalBottomSheet(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => StatefulBuilder(builder: (context, setS) {
      final scheme = Theme.of(context).colorScheme;
      final existing = c.highlightAt(block, sentence);
      final text = whole ? b.text : b.sentences[sentence].of(b.text);
      final start = whole ? 0 : sentence;
      final end = whole ? b.sentences.length - 1 : sentence;
      final marked = c.bookmarkAt(c.position.chapter, block) != null;

      Future<int?> ensureHighlight() async {
        final h = c.highlightAt(block, sentence);
        if (h != null) return h.id;
        return c.addHighlight(block, start, end, highlightColors.first);
      }

      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('“$text”',
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontStyle: FontStyle.italic)),
              const SizedBox(height: 12),
              Row(children: [
                Text('Highlight', style: Theme.of(context).textTheme.labelLarge),
                const Spacer(),
                FilterChip(
                  label: const Text('Whole paragraph'),
                  selected: whole,
                  onSelected: (v) => setS(() => whole = v),
                ),
              ]),
              const SizedBox(height: 8),
              Row(children: [
                for (final color in highlightColors)
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () async {
                        Navigator.pop(context);
                        if (existing != null && !whole) {
                          await c.setHighlightColor(existing.id, color);
                        } else {
                          await c.addHighlight(block, start, end, color);
                        }
                      },
                      child: Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: Color(color),
                          shape: BoxShape.circle,
                          border: Border.all(
                              color: existing?.color == color
                                  ? scheme.onSurface
                                  : Colors.transparent,
                              width: 3),
                        ),
                      ),
                    ),
                  ),
                const Spacer(),
                if (existing != null)
                  TextButton.icon(
                    icon: const Icon(Icons.format_color_reset),
                    label: const Text('Remove'),
                    onPressed: () {
                      Navigator.pop(context);
                      c.deleteHighlight(existing.id);
                    },
                  ),
              ]),
              const Divider(height: 24),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.edit_note),
                title: Text(existing?.note.isNotEmpty == true ? 'Edit note' : 'Add note'),
                onTap: () async {
                  Navigator.pop(context);
                  final note = await askNote(context, existing?.note ?? '');
                  if (note == null) return;
                  final id = await ensureHighlight();
                  if (id != null) await c.setHighlightNote(id, note);
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(marked ? Icons.bookmark_remove : Icons.bookmark_add_outlined),
                title: Text(marked ? 'Remove bookmark' : 'Bookmark'),
                onTap: () {
                  Navigator.pop(context);
                  final m = c.bookmarkAt(c.position.chapter, block);
                  if (m != null) {
                    c.deleteBookmark(m.id);
                  } else {
                    c.addBookmark(block, sentence);
                  }
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.play_arrow),
                title: const Text('Read aloud from here'),
                onTap: () async {
                  Navigator.pop(context);
                  await c.seekTo(block, sentence);
                  await c.play();
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.copy),
                title: const Text('Copy'),
                onTap: () async {
                  Navigator.pop(context);
                  await Clipboard.setData(ClipboardData(text: text));
                },
              ),
            ],
          ),
        ),
      );
    }),
  );
}
