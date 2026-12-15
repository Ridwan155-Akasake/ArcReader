import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/db/database.dart';
import '../../core/formats/convert.dart';
import '../reader/reader_screen.dart';
import '../reader/reader_controller.dart';
import '../settings/settings.dart';
import '../settings/settings_screen.dart';
import '../tts/now_playing.dart';
import '../tts/voice_studio_sheet.dart';
import 'book_cover.dart';
import 'library_repository.dart';
import 'open_with.dart';

enum ShelfSort { recent, title, author, progress, added }

extension on ShelfSort {
  String get label => switch (this) {
        ShelfSort.recent => 'Recently read',
        ShelfSort.title => 'Title',
        ShelfSort.author => 'Author',
        ShelfSort.progress => 'Progress',
        ShelfSort.added => 'Date added',
      };
}

/// Moon+-style shelf: cover grid, category tabs, continue-listening card.
class ShelfScreen extends StatefulWidget {
  const ShelfScreen({super.key});

  @override
  State<ShelfScreen> createState() => _ShelfScreenState();
}

class _ShelfScreenState extends State<ShelfScreen> {
  ShelfSort _sort = ShelfSort.recent;
  String _query = '';
  bool _searching = false;
  bool _importing = false;

  static const _tabs = ['Recent', 'All', 'Favorites', 'Authors', 'Series'];

  @override
  void initState() {
    super.initState();
    // "Open with ArcReader" from a file manager: add to shelf + open.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(OpenWith.listen(_openExternal));
    });
  }

  Future<void> _openExternal(String path, String name) async {
    if (!mounted) return;
    final repo = context.read<LibraryRepository>();
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    setState(() => _importing = true);
    try {
      final id = await repo.importOpened(path, name);
      if (!mounted) return;
      setState(() => _importing = false);
      nav.popUntil((r) => r.isFirst);
      await _openId(id);
    } catch (e) {
      if (!mounted) return;
      setState(() => _importing = false);
      messenger.showSnackBar(SnackBar(content: Text("Couldn't open $name: $e")));
    }
  }

  @override
  Widget build(BuildContext context) {
    final db = context.read<AppDatabase>();
    final settings = context.watch<AppSettings>();

    return DefaultTabController(
      length: _tabs.length,
      child: Scaffold(
        appBar: AppBar(
          title: _searching
              ? TextField(
                  autofocus: true,
                  decoration: const InputDecoration(
                      hintText: 'Search title, author, series',
                      border: InputBorder.none),
                  onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
                )
              : const Text('Shelf'),
          actions: [
            IconButton(
              tooltip: _searching ? 'Close search' : 'Search',
              icon: Icon(_searching ? Icons.close : Icons.search),
              onPressed: () => setState(() {
                _searching = !_searching;
                if (!_searching) _query = '';
              }),
            ),
            IconButton(
              tooltip: settings.shelfGrid ? 'List view' : 'Grid view',
              icon: Icon(settings.shelfGrid ? Icons.view_list : Icons.grid_view),
              onPressed: () => settings.shelfGrid = !settings.shelfGrid,
            ),
            PopupMenuButton<String>(
              tooltip: 'Filter',
              icon: Icon(_status == 'all' ? Icons.filter_list : Icons.filter_list_alt,
                  color: _status == 'all' ? null : Theme.of(context).colorScheme.primary),
              initialValue: _status,
              onSelected: (v) => setState(() => _status = v),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'all', child: Text('All books')),
                PopupMenuItem(value: 'reading', child: Text('Reading')),
                PopupMenuItem(value: 'new', child: Text('Not started')),
                PopupMenuItem(value: 'done', child: Text('Finished')),
              ],
            ),
            PopupMenuButton<ShelfSort>(
              tooltip: 'Sort',
              icon: const Icon(Icons.sort),
              initialValue: _sort,
              onSelected: (s) => setState(() => _sort = s),
              itemBuilder: (_) => [
                for (final s in ShelfSort.values)
                  PopupMenuItem(value: s, child: Text(s.label)),
              ],
            ),
            IconButton(
              tooltip: 'Settings',
              icon: const Icon(Icons.settings_outlined),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => const SettingsScreen())),
            ),
            IconButton(
              tooltip: 'Voice studio',
              icon: const Icon(Icons.record_voice_over_outlined),
              // Preview would talk over a book reading in the background.
              onPressed: () => showVoiceStudio(context,
                  beforePreview: context.read<NowPlaying>().current?.pause),
            ),
          ],
          bottom: TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [for (final t in _tabs) Tab(text: t)],
          ),
        ),
        bottomNavigationBar: _NowPlayingBar(onOpen: _openId),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: _importing ? null : _import,
          icon: _importing
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.add),
          label: const Text('Add book'),
        ),
        body: StreamBuilder<List<Book>>(
          stream: db.watchAllBooks(),
          builder: (context, snap) {
            if (!snap.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final all = _filter(snap.data!);
            if (snap.data!.isEmpty) return _EmptyShelf(onImport: _import);
            return TabBarView(children: [
              _flat(_sorted(all.where((b) => b.lastOpenedAt != null).toList(),
                  ShelfSort.recent), withContinue: true, all: all),
              _flat(_sorted(all, _sort)),
              _flat(_sorted(all.where((b) => b.favorite).toList(), _sort),
                  emptyText: 'Long-press a book to add it to favorites.'),
              _grouped(all, (b) => b.author),
              _grouped(all.where((b) => b.series != null).toList(),
                  (b) => b.series!,
                  seriesOrder: true,
                  emptyText: 'No series info found in your EPUBs yet.'),
            ]);
          },
        ),
      ),
    );
  }

  /// Read-status filter: all / reading / new (not started) / done.
  String _status = 'all';

  /// Collapsed group headers (Authors / Series tabs).
  final Set<String> _collapsed = {};

  bool _statusOk(Book b) => switch (_status) {
        'reading' => b.progress > 0 && b.progress < 0.99,
        'new' => b.progress <= 0,
        'done' => b.progress >= 0.99,
        _ => true,
      };

  List<Book> _filter(List<Book> books) {
    books = books.where(_statusOk).toList();
    if (_query.isEmpty) return books;
    return books
        .where((b) =>
            b.title.toLowerCase().contains(_query) ||
            b.author.toLowerCase().contains(_query) ||
            (b.series?.toLowerCase().contains(_query) ?? false))
        .toList();
  }

  List<Book> _sorted(List<Book> books, ShelfSort sort) {
    final list = [...books];
    int byDate(DateTime? a, DateTime? b) =>
        (b ?? DateTime(0)).compareTo(a ?? DateTime(0));
    switch (sort) {
      case ShelfSort.recent:
        list.sort((a, b) => byDate(a.lastOpenedAt ?? a.addedAt,
            b.lastOpenedAt ?? b.addedAt));
      case ShelfSort.title:
        list.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
      case ShelfSort.author:
        list.sort((a, b) => a.author.toLowerCase().compareTo(b.author.toLowerCase()));
      case ShelfSort.progress:
        list.sort((a, b) => b.progress.compareTo(a.progress));
      case ShelfSort.added:
        list.sort((a, b) => byDate(a.addedAt, b.addedAt));
    }
    return list;
  }

  Widget _flat(List<Book> books,
      {bool withContinue = false, List<Book>? all, String? emptyText}) {
    final settings = context.watch<AppSettings>();
    Book? current;
    if (withContinue) {
      current = books.where((b) => b.progress < 0.995).firstOrNull;
      if (books.isEmpty && all != null) {
        // Nothing opened yet: show newest additions instead.
        books = _sorted(all, ShelfSort.added);
      }
    }
    if (books.isEmpty) {
      return Center(
          child: Padding(
              padding: const EdgeInsets.all(32),
              child: Text(emptyText ?? 'Nothing here.',
                  textAlign: TextAlign.center)));
    }
    return CustomScrollView(slivers: [
      if (current != null)
        SliverToBoxAdapter(
            child: _ContinueCard(
                book: current,
                onOpen: _open,
                onPlay: (b) => _openId(b.id, autoplay: true))),
      settings.shelfGrid ? _gridSliver(books) : _listSliver(books),
      const SliverToBoxAdapter(child: SizedBox(height: 96)),
    ]);
  }

  Widget _grouped(List<Book> books, String Function(Book) key,
      {bool seriesOrder = false, String? emptyText}) {
    if (books.isEmpty) {
      return Center(child: Text(emptyText ?? 'Nothing here.'));
    }
    final groups = <String, List<Book>>{};
    for (final b in books) {
      groups.putIfAbsent(key(b), () => []).add(b);
    }
    final names = groups.keys.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return CustomScrollView(slivers: [
      SliverToBoxAdapter(
        child: Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            icon: Icon(_collapsed.containsAll(names) ? Icons.unfold_more : Icons.unfold_less, size: 18),
            label: Text(_collapsed.containsAll(names) ? 'Expand all' : 'Collapse all'),
            onPressed: () => setState(() => _collapsed.containsAll(names)
                ? _collapsed.removeAll(names)
                : _collapsed.addAll(names)),
          ),
        ),
      ),
      for (final name in names) ...[
        SliverToBoxAdapter(
          child: InkWell(
            onTap: () => setState(() =>
                _collapsed.contains(name) ? _collapsed.remove(name) : _collapsed.add(name)),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 12, 8),
              child: Row(children: [
                Expanded(
                  child: Text('$name  ·  ${groups[name]!.length}',
                      style: Theme.of(context).textTheme.titleSmall),
                ),
                Icon(_collapsed.contains(name) ? Icons.expand_more : Icons.expand_less),
              ]),
            ),
          ),
        ),
        if (!_collapsed.contains(name))
        _gridSliver(seriesOrder
            ? (groups[name]!
              ..sort((a, b) =>
                  (a.seriesIndex ?? 0).compareTo(b.seriesIndex ?? 0)))
            : _sorted(groups[name]!, ShelfSort.title)),
      ],
      const SliverToBoxAdapter(child: SizedBox(height: 96)),
    ]);
  }

  Widget _gridSliver(List<Book> books) => SliverPadding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
        sliver: SliverGrid(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 130,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            childAspectRatio: 0.52,
          ),
          delegate: SliverChildBuilderDelegate(
            (context, i) => _GridTile(
                book: books[i], onOpen: _open, onMenu: _bookMenu),
            childCount: books.length,
          ),
        ),
      );

  Widget _listSliver(List<Book> books) => SliverList.builder(
        itemCount: books.length,
        itemBuilder: (context, i) {
          final b = books[i];
          return ListTile(
            leading: SizedBox(width: 40, child: BookCover(book: b, radius: 4)),
            title: Text(b.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
                [b.author, if (b.series != null) b.series!].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis),
            trailing: ProgressBadge(progress: b.progress),
            onTap: () => _open(b),
            onLongPress: () => _bookMenu(b),
          );
        },
      );

  Future<void> _open(Book book) => _openId(book.id);

  Future<void> _openId(int bookId, {bool autoplay = false}) async {
    await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => ReaderScreen(bookId: bookId, autoplay: autoplay)));
  }

  Future<void> _import() async {
    final repo = context.read<LibraryRepository>();
    final messenger = ScaffoldMessenger.of(context);
    List<PlatformFile> picked;
    try {
      picked = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: importExtensions,
      );
    } catch (_) {
      // Some file managers reject the extension filter; fall back to any file.
      picked = await FilePicker.pickFiles(type: FileType.any);
    }
    if (picked.isEmpty || !mounted) return;

    setState(() => _importing = true);
    final result = await repo.importSources([
      for (final f in picked) (name: f.name, read: f.readAsBytes),
    ]);
    if (!mounted) return;
    setState(() => _importing = false);

    final parts = [
      if (result.imported > 0) 'Added ${result.imported}',
      if (result.duplicates > 0) '${result.duplicates} already on shelf',
      if (result.failed.isNotEmpty) '${result.failed.length} failed',
    ];
    messenger.showSnackBar(SnackBar(
      content: Text(parts.join(' · ')),
      action: result.failed.isEmpty
          ? null
          : SnackBarAction(
              label: 'Details',
              onPressed: () => showDialog(
                context: context,
                builder: (_) => AlertDialog(
                  title: const Text("Couldn't import"),
                  content: Text(result.failed.join('\n\n')),
                ),
              ),
            ),
    ));
  }

  /// Fix a wrong (or missing) series from the folder scan by hand.
  Future<void> _editSeries(Book book) async {
    final db = context.read<AppDatabase>();
    final names = (await db.allBooks())
        .map((b) => b.series)
        .whereType<String>()
        .where((n) => n.trim().isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    if (!mounted) return;
    var name = book.series ?? '';
    final num = TextEditingController(
        text: book.seriesIndex == null
            ? ''
            : book.seriesIndex!.toStringAsFixed(book.seriesIndex! % 1 == 0 ? 0 : 1));
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Edit series'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Autocomplete<String>(
            initialValue: TextEditingValue(text: name),
            optionsBuilder: (v) => names.where(
                (n) => n.toLowerCase().contains(v.text.toLowerCase())),
            onSelected: (v) => name = v,
            fieldViewBuilder: (context, ctrl, focus, onSubmit) => TextField(
              controller: ctrl,
              focusNode: focus,
              decoration: const InputDecoration(
                  labelText: 'Series (empty = none)',
                  hintText: 'Pick one or type a new name'),
              onChanged: (v) => name = v,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: num,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Book number (e.g. 3 or 2.5)'),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Save')),
        ],
      ),
    );
    if (result != true) return;
    final n = name.trim();
    await db.setSeries(book.id, n.isEmpty ? null : n,
        n.isEmpty ? null : double.tryParse(num.text.trim()));
  }

  Future<void> _bookMenu(Book book) async {
    final db = context.read<AppDatabase>();
    final repo = context.read<LibraryRepository>();
    final np = context.read<NowPlaying>();
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            title: Text(book.title, maxLines: 2),
            subtitle: Text([
              book.author,
              if (book.series != null)
                '${book.series} #${book.seriesIndex?.toStringAsFixed(book.seriesIndex! % 1 == 0 ? 0 : 1) ?? '?'}',
              '${book.chapterCount} sections',
              '${(book.fileSize / 1024 / 1024).toStringAsFixed(1)} MB',
            ].join(' · ')),
          ),
          const Divider(),
          ListTile(
            leading: Icon(book.favorite ? Icons.star : Icons.star_border),
            title: Text(book.favorite ? 'Remove from favorites' : 'Add to favorites'),
            onTap: () => Navigator.pop(context, 'fav'),
          ),
          ListTile(
            leading: const Icon(Icons.collections_bookmark_outlined),
            title: const Text('Edit series'),
            onTap: () => Navigator.pop(context, 'series'),
          ),
          ListTile(
            leading: const Icon(Icons.delete_outline),
            title: const Text('Delete from shelf'),
            onTap: () => Navigator.pop(context, 'delete'),
          ),
        ]),
      ),
    );
    if (!mounted) return;
    if (action == 'fav') {
      await db.setFavorite(book.id, !book.favorite);
    } else if (action == 'series') {
      await _editSeries(book);
    } else if (action == 'delete') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Delete book?'),
          content: Text(
              '"${book.title}" and its reading position will be removed from this phone. Your original file is not touched.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Delete')),
          ],
        ),
      );
      if (ok == true) {
        if (np.current?.book.id == book.id) np.close();
        await repo.deleteBook(book);
      }
    }
  }
}

class _GridTile extends StatelessWidget {
  final Book book;
  final void Function(Book) onOpen;
  final void Function(Book) onMenu;
  const _GridTile({required this.book, required this.onOpen, required this.onMenu});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => onOpen(book),
      onLongPress: () => onMenu(book),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Stack(children: [
            BookCover(book: book),
            if (book.favorite)
              const Positioned(
                  top: 4,
                  right: 4,
                  child: Icon(Icons.star, size: 16, color: Colors.amber)),
            if (book.progress > 0 && book.progress < 0.995)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: LinearProgressIndicator(value: book.progress, minHeight: 3),
              ),
          ]),
          const SizedBox(height: 6),
          Text(book.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall),
          ProgressBadge(progress: book.progress),
        ],
      ),
    );
  }
}

class _ContinueCard extends StatelessWidget {
  final Book book;
  final void Function(Book) onOpen;
  final void Function(Book) onPlay;
  const _ContinueCard(
      {required this.book, required this.onOpen, required this.onPlay});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 16),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => onOpen(book),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(children: [
            SizedBox(width: 44, child: BookCover(book: book, radius: 4)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Continue reading',
                      style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
                  Text(book.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall),
                  const SizedBox(height: 6),
                  LinearProgressIndicator(value: book.progress, minHeight: 3),
                ],
              ),
            ),
            const SizedBox(width: 4),
            // Play = open the book and start reading aloud right away.
            IconButton(
              tooltip: 'Read aloud',
              iconSize: 40,
              icon: Icon(Icons.play_circle_fill, color: scheme.primary),
              onPressed: () => onPlay(book),
            ),
          ]),
        ),
      ),
    );
  }
}

class _EmptyShelf extends StatelessWidget {
  final VoidCallback onImport;
  const _EmptyShelf({required this.onImport});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.auto_stories_outlined,
              size: 64, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: 16),
          Text('Start your shelf', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          const Text(
              'Tap Add book to bring in EPUB, FB2, MOBI or TXT books from your phone. They stay on this device.',
              textAlign: TextAlign.center),
        ]),
      ),
    );
  }
}

/// Shown on the shelf while a book keeps reading after the reader closed.
/// Tap = back to the book at the spoken sentence; ✕ = stop and close it.
class _NowPlayingBar extends StatelessWidget {
  final void Function(int bookId) onOpen;
  const _NowPlayingBar({required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final np = context.watch<NowPlaying>();
    final c = np.current;
    if (c == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => _bar(context, np, c),
    );
  }

  Widget _bar(BuildContext context, NowPlaying np, ReaderController c) {
    final scheme = Theme.of(context).colorScheme;
    final chapter = c.chapterTitle;
    return Material(
      color: scheme.surfaceContainerHigh,
      elevation: 6,
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          LinearProgressIndicator(value: c.progress, minHeight: 2),
          InkWell(
            onTap: () => onOpen(c.book.id),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
              child: Row(children: [
                SizedBox(width: 36, child: BookCover(book: c.book, radius: 3)),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(c.book.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleSmall),
                      Text(
                          [
                            c.playing ? 'Reading aloud' : 'Paused',
                            if (chapter.isNotEmpty) chapter,
                          ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12, color: scheme.onSurfaceVariant)),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Previous sentence',
                  icon: const Icon(Icons.fast_rewind),
                  onPressed: c.previousSentence,
                ),
                IconButton.filledTonal(
                  tooltip: c.playing ? 'Pause' : 'Read aloud',
                  icon: Icon(c.playing ? Icons.pause : Icons.play_arrow),
                  onPressed: c.togglePlay,
                ),
                IconButton(
                  tooltip: 'Next sentence',
                  icon: const Icon(Icons.fast_forward),
                  onPressed: c.nextSentence,
                ),
                IconButton(
                  tooltip: 'Stop and close',
                  icon: const Icon(Icons.close),
                  onPressed: np.close,
                ),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}
