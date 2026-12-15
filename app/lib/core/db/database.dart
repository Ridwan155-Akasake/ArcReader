import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

part 'database.g.dart';

/// Local library. The phone works fully offline; the homelab server (S1)
/// will sync these rows later, so every book has a stable [uid].
class Books extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get uid => text().unique()();
  TextColumn get title => text()();
  TextColumn get author => text()();
  TextColumn get series => text().nullable()();
  RealColumn get seriesIndex => real().nullable()();
  TextColumn get language => text().withDefault(const Constant('en'))();
  TextColumn get filePath => text()();
  TextColumn get coverPath => text().nullable()();
  IntColumn get fileSize => integer().withDefault(const Constant(0))();
  IntColumn get chapterCount => integer().withDefault(const Constant(1))();
  BoolColumn get favorite => boolean().withDefault(const Constant(false))();
  TextColumn get tags => text().withDefault(const Constant(''))();

  // Reading position.
  IntColumn get posChapter => integer().withDefault(const Constant(0))();
  IntColumn get posBlock => integer().withDefault(const Constant(0))();
  IntColumn get posSentence => integer().withDefault(const Constant(0))();
  RealColumn get progress => real().withDefault(const Constant(0))();

  /// Scroll alignment of the saved block (its top edge as a fraction of the
  /// screen, e.g. -0.3 = scrolled 30% past its start) → exact line restore.
  RealColumn get posOffset => real().withDefault(const Constant(0))();

  /// Original file path for books imported from a watched folder (dedupe).
  TextColumn get sourcePath => text().nullable()();

  DateTimeColumn get addedAt => dateTime()();
  DateTimeColumn get lastOpenedAt => dateTime().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
}

class Bookmarks extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get bookId => integer()();
  IntColumn get chapter => integer()();
  IntColumn get block => integer()();
  IntColumn get sentence => integer().withDefault(const Constant(0))();
  TextColumn get chapterTitle => text()();
  TextColumn get excerpt => text()();
  TextColumn get note => text().withDefault(const Constant(''))();
  DateTimeColumn get createdAt => dateTime()();
}

/// Sentence-range highlight inside one block.
class Highlights extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get bookId => integer()();
  IntColumn get chapter => integer()();
  IntColumn get block => integer()();
  IntColumn get startSentence => integer()();
  IntColumn get endSentence => integer()();
  IntColumn get color => integer()();
  TextColumn get chapterTitle => text()();
  TextColumn get excerpt => text()();
  TextColumn get note => text().withDefault(const Constant(''))();
  DateTimeColumn get createdAt => dateTime()();
}

@DriftDatabase(tables: [Books, Bookmarks, Highlights])
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor])
      : super(executor ?? driftDatabase(name: 'arcreader'));

  @override
  int get schemaVersion => 2;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onUpgrade: (m, from, to) async {
          if (from < 2) {
            await m.addColumn(books, books.posOffset);
            await m.addColumn(books, books.sourcePath);
            await m.createTable(bookmarks);
            await m.createTable(highlights);
          }
        },
      );

  Stream<List<Book>> watchAllBooks() => select(books).watch();

  Future<Book?> bookById(int id) =>
      (select(books)..where((b) => b.id.equals(id))).getSingleOrNull();

  Future<int> addBook(BooksCompanion entry) => into(books).insert(entry);

  Future<void> savePosition(int id, int chapter, int block, int sentence,
      double progress, double offset) {
    final now = DateTime.now();
    return (update(books)..where((b) => b.id.equals(id))).write(BooksCompanion(
      posChapter: Value(chapter),
      posBlock: Value(block),
      posSentence: Value(sentence),
      posOffset: Value(offset),
      progress: Value(progress),
      lastOpenedAt: Value(now),
      updatedAt: Value(now),
    ));
  }

  Future<void> markOpened(int id) {
    final now = DateTime.now();
    return (update(books)..where((b) => b.id.equals(id))).write(
        BooksCompanion(lastOpenedAt: Value(now), updatedAt: Value(now)));
  }

  Future<void> setFavorite(int id, bool value) =>
      (update(books)..where((b) => b.id.equals(id))).write(BooksCompanion(
          favorite: Value(value), updatedAt: Value(DateTime.now())));

  Future<void> deleteBook(int id) => transaction(() async {
        await (delete(bookmarks)..where((b) => b.bookId.equals(id))).go();
        await (delete(highlights)..where((b) => b.bookId.equals(id))).go();
        await (delete(books)..where((b) => b.id.equals(id))).go();
      });

  Future<void> setSeries(int id, String? series, double? index) =>
      (update(books)..where((b) => b.id.equals(id))).write(BooksCompanion(
          series: Value(series),
          seriesIndex: Value(index),
          updatedAt: Value(DateTime.now())));

  Future<List<Book>> allBooks() => select(books).get();

  Future<Book?> bookBySourcePath(String path) =>
      (select(books)..where((b) => b.sourcePath.equals(path)))
          .getSingleOrNull();

  // ---------------- bookmarks
  Stream<List<Bookmark>> watchBookmarks(int bookId) => (select(bookmarks)
        ..where((b) => b.bookId.equals(bookId))
        ..orderBy([
          (b) => OrderingTerm(expression: b.chapter),
          (b) => OrderingTerm(expression: b.block),
        ]))
      .watch();

  Future<int> addBookmark(BookmarksCompanion e) => into(bookmarks).insert(e);
  Future<void> deleteBookmark(int id) =>
      (delete(bookmarks)..where((b) => b.id.equals(id))).go();

  // ---------------- highlights
  Stream<List<Highlight>> watchHighlights(int bookId) => (select(highlights)
        ..where((h) => h.bookId.equals(bookId))
        ..orderBy([
          (h) => OrderingTerm(expression: h.chapter),
          (h) => OrderingTerm(expression: h.block),
          (h) => OrderingTerm(expression: h.startSentence),
        ]))
      .watch();

  Future<int> addHighlight(HighlightsCompanion e) => into(highlights).insert(e);
  Future<void> updateHighlight(int id, {int? color, String? note}) =>
      (update(highlights)..where((h) => h.id.equals(id))).write(
          HighlightsCompanion(
              color: color == null ? const Value.absent() : Value(color),
              note: note == null ? const Value.absent() : Value(note)));
  Future<void> deleteHighlight(int id) =>
      (delete(highlights)..where((h) => h.id.equals(id))).go();

  Future<Book?> bookByFileSizeAndTitle(int size, String title) =>
      (select(books)
            ..where((b) => b.fileSize.equals(size) & b.title.equals(title)))
          .getSingleOrNull();
}
