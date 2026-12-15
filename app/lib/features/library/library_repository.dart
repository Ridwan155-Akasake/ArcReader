import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/db/database.dart';
import '../../core/epub/epub_book.dart';
import '../../core/formats/convert.dart';
import '../../core/text/series_guess.dart';

class ImportResult {
  final int imported;
  final int duplicates;
  final List<String> failed;
  const ImportResult(this.imported, this.duplicates, this.failed);

  String get summary {
    final parts = [
      if (imported > 0) 'Added $imported',
      if (duplicates > 0) '$duplicates already on shelf',
      if (failed.isNotEmpty) '${failed.length} failed',
    ];
    return parts.isEmpty ? 'No new books found' : parts.join(' · ');
  }
}

class _Meta {
  final Uint8List epub;
  final String title, author, language;
  final String? series;
  final double? seriesIndex;
  final int chapters;
  final Uint8List? cover;
  final String? coverExt;
  _Meta(this.epub, this.title, this.author, this.language, this.series, this.seriesIndex,
      this.chapters, this.cover, this.coverExt);
}

/// Imports books (EPUB; FB2 / MOBI / AZW3 / TXT converted to EPUB) into the app's private library folder and the DB.
class LibraryRepository {
  final AppDatabase db;
  LibraryRepository(this.db);

  /// Set from settings: guess series from titles / sub-folder names.
  bool detectSeries = true;

  Future<Directory> _dir(String name) async {
    final base = await getApplicationDocumentsDirectory();
    final d = Directory(p.join(base.path, name));
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static String newUid() {
    final r = Random.secure();
    final t = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final rand = List.generate(8, (_) => r.nextInt(36).toRadixString(36)).join();
    return '$t$rand';
  }

  /// Imports picked files. Each source gives a display name and a reader
  /// (Android pickers hand out content URIs, not always file paths).
  Future<ImportResult> importSources(
      List<({String name, Future<Uint8List> Function() read})> sources) async {
    var ok = 0, dup = 0;
    final failed = <String>[];
    for (final s in sources) {
      try {
        final added = await importBytes(await s.read(), name: s.name);
        added ? ok++ : dup++;
      } catch (e) {
        failed.add('${s.name}: $e');
      }
    }
    return ImportResult(ok, dup, failed);
  }

  /// Returns false when the same book (title + size) already exists.
  /// [sourcePath] = original file (folder import, for dedupe);
  /// [folderSeries] = sub-folder name, used as series if nothing better.
  Future<bool> importBytes(Uint8List bytes,
      {String? sourcePath, String? folderSeries, String? name}) async =>
      (await _import(bytes,
              sourcePath: sourcePath, folderSeries: folderSeries, name: name))
          .added;

  /// "Open with" from another app: adds the file (any supported format) to
  /// the shelf, or finds it if it's already there. Returns the book id.
  Future<int> importOpened(String path, String name) async {
    final r = await _import(await File(path).readAsBytes(), name: name);
    return r.id;
  }

  /// Runs in an isolate (static: must not capture the repository / DB).
  static _Meta _readMeta(Uint8List original, String? name) {
    final bytes = toEpub(original, name: name);
    final book = EpubBook.parse(bytes);
    return _Meta(
      bytes,
      book.title,
      book.author,
      book.language,
      book.series,
      book.seriesIndex,
      book.chapterCount,
      book.coverBytes(),
      book.coverPath == null ? null : p.posix.extension(book.coverPath!),
    );
  }

  Future<({bool added, int id})> _import(Uint8List original,
      {String? sourcePath, String? folderSeries, String? name}) async {
    final meta = await Isolate.run(() => _readMeta(original, name));

    final bytes = meta.epub;
    final existing = await db.bookByFileSizeAndTitle(bytes.length, meta.title);
    if (existing != null) return (added: false, id: existing.id);

    var series = meta.series;
    var seriesIndex = meta.seriesIndex;
    if (series == null && detectSeries) {
      final g = guessSeries(meta.title);
      if (g != null) {
        series = g.name;
        seriesIndex = g.index;
      } else if (folderSeries != null) {
        series = folderSeries;
      }
    }

    final uid = newUid();
    final books = await _dir('books');
    final dest = File(p.join(books.path, '$uid.epub'));
    await dest.writeAsBytes(bytes, flush: true);

    String? coverPath;
    if (meta.cover != null) {
      final covers = await _dir('covers');
      final ext = (meta.coverExt?.isNotEmpty ?? false) ? meta.coverExt! : '.jpg';
      final cf = File(p.join(covers.path, '$uid$ext'));
      await cf.writeAsBytes(meta.cover!, flush: true);
      coverPath = cf.path;
    }

    final now = DateTime.now();
    final id = await db.addBook(BooksCompanion.insert(
      uid: uid,
      title: meta.title,
      author: meta.author,
      series: Value(series),
      seriesIndex: Value(seriesIndex),
      sourcePath: Value(sourcePath),
      language: Value(meta.language),
      filePath: dest.path,
      coverPath: Value(coverPath),
      fileSize: Value(bytes.length),
      chapterCount: Value(meta.chapters),
      addedAt: now,
      updatedAt: now,
    ));
    return (added: true, id: id);
  }

  /// Scans folders (recursively) for EPUBs not yet on the shelf. A book in
  /// a sub-folder (e.g. Books/Cradle/…) gets that folder name as series when
  /// it has no series info of its own.
  Future<ImportResult> scanFolders(List<String> folders,
      {void Function(int done, int total)? onProgress}) async {
    final files = <(String path, String root)>[];
    for (final root in folders) {
      final dir = Directory(root);
      if (!await dir.exists()) continue;
      try {
        await for (final e in dir.list(recursive: true, followLinks: false)) {
          if (e is File && _scanExt.hasMatch(e.path)) {
            files.add((e.path, root));
          }
        }
      } catch (_) {
        // Unreadable sub-folder: keep what we found.
      }
    }
    var ok = 0, dup = 0, done = 0;
    final failed = <String>[];
    for (final (path, root) in files) {
      onProgress?.call(done++, files.length);
      if (await db.bookBySourcePath(path) != null) {
        dup++;
        continue;
      }
      final parent = p.dirname(path);
      final folderSeries =
          p.equals(parent, root) ? null : p.basename(parent);
      try {
        final added = await importBytes(await File(path).readAsBytes(),
            sourcePath: path, folderSeries: folderSeries, name: p.basename(path));
        added ? ok++ : dup++;
      } catch (e) {
        failed.add('${p.basename(path)}: $e');
      }
    }
    return ImportResult(ok, dup, failed);
  }

  // Folder scan: books only (not every .txt on the phone).
  static final _scanExt = RegExp(r'\.(epub|fb2|mobi|azw3?)$', caseSensitive: false);

  /// Fills in series for books that have none (titles like "Name 13: …").
  Future<int> detectMissingSeries() async {
    var n = 0;
    for (final b in await db.allBooks()) {
      if (b.series != null) continue;
      final g = guessSeries(b.title);
      if (g == null) continue;
      await db.setSeries(b.id, g.name, g.index);
      n++;
    }
    return n;
  }

  Future<void> deleteBook(Book book) async {
    await db.deleteBook(book.id);
    for (final path in [book.filePath, book.coverPath]) {
      if (path == null) continue;
      final f = File(path);
      if (await f.exists()) await f.delete();
    }
  }
}
