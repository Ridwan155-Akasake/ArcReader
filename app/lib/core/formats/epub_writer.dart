import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// Builds a minimal EPUB 2 (OPF + NCX + XHTML chapters) in memory. Other
/// formats (FB2, MOBI/AZW3, TXT) are converted to this on import, so the
/// reader only ever deals with EPUB.
class EpubWriter {
  String title;
  String author;
  String language;
  String? series;
  double? seriesIndex;

  /// (title, depth, body HTML) — body is inner HTML of `<body>`.
  final chapters = <({String title, int depth, String body, bool linear})>[];

  /// file name (no folder) → bytes. Chapter HTML refers to them by name.
  final images = <String, Uint8List>{};
  String? coverImage;

  EpubWriter({this.title = 'Untitled', this.author = 'Unknown', this.language = 'en'});

  /// [linear] false = link-only (e.g. a notes page): not read aloud in order.
  void addChapter(String title, String body, {int depth = 0, bool linear = true}) =>
      chapters.add((title: title, depth: depth, body: body, linear: linear));

  static String esc(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');

  static String mediaType(String name) {
    final n = name.toLowerCase();
    if (n.endsWith('.png')) return 'image/png';
    if (n.endsWith('.gif')) return 'image/gif';
    if (n.endsWith('.svg')) return 'image/svg+xml';
    if (n.endsWith('.webp')) return 'image/webp';
    return 'image/jpeg';
  }

  /// Guesses an image extension from its magic bytes.
  static String imageExt(Uint8List b) {
    if (b.length > 4 && b[0] == 0x89 && b[1] == 0x50) return '.png';
    if (b.length > 4 && b[0] == 0x47 && b[1] == 0x49) return '.gif';
    if (b.length > 12 && b[8] == 0x57 && b[9] == 0x45) return '.webp';
    return '.jpg';
  }

  Uint8List build() {
    if (chapters.isEmpty) addChapter(title, '<p></p>');
    final a = Archive();
    // mimetype first, stored (EPUB rule; our parser doesn't care).
    a.addFile(ArchiveFile.noCompress('mimetype', 20, ascii.encode('application/epub+zip')));
    a.addFile(ArchiveFile.string('META-INF/container.xml', '''<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>'''));

    final manifest = StringBuffer();
    final spine = StringBuffer();
    for (var i = 0; i < chapters.length; i++) {
      final c = chapters[i];
      final name = 'ch${i + 1}.xhtml';
      a.addFile(ArchiveFile.string(name, '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>${esc(c.title)}</title></head>
<body>
${c.body}
</body>
</html>'''));
      manifest.writeln('<item id="ch${i + 1}" href="$name" media-type="application/xhtml+xml"/>');
      spine.writeln('<itemref idref="ch${i + 1}"${c.linear ? '' : ' linear="no"'}/>');
    }
    var n = 0;
    for (final e in images.entries) {
      a.addFile(ArchiveFile.bytes(e.key, e.value));
      final id = e.key == coverImage ? 'cover-image' : 'img${++n}';
      manifest.writeln('<item id="$id" href="${esc(e.key)}" media-type="${mediaType(e.key)}"/>');
    }
    manifest.writeln('<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>');

    final meta = StringBuffer()
      ..writeln('<dc:title>${esc(title)}</dc:title>')
      ..writeln('<dc:creator>${esc(author)}</dc:creator>')
      ..writeln('<dc:language>${esc(language)}</dc:language>');
    if (coverImage != null && images.containsKey(coverImage)) {
      meta.writeln('<meta name="cover" content="cover-image"/>');
    }
    if (series != null) {
      meta.writeln('<meta name="calibre:series" content="${esc(series!)}"/>');
      if (seriesIndex != null) {
        meta.writeln('<meta name="calibre:series_index" content="$seriesIndex"/>');
      }
    }
    a.addFile(ArchiveFile.string('content.opf', '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
$meta</metadata>
<manifest>
$manifest</manifest>
<spine toc="ncx">
$spine</spine>
</package>'''));

    // NCX: flat list with depth via nesting.
    final nav = StringBuffer();
    final open = <int>[];
    for (var i = 0; i < chapters.length; i++) {
      if (!chapters[i].linear) continue;
      final d = chapters[i].depth.clamp(0, open.length);
      while (open.length > d) {
        nav.writeln('</navPoint>');
        open.removeLast();
      }
      nav.writeln('<navPoint id="np${i + 1}" playOrder="${i + 1}">'
          '<navLabel><text>${esc(chapters[i].title)}</text></navLabel>'
          '<content src="ch${i + 1}.xhtml"/>');
      open.add(i);
    }
    for (var i = 0; i < open.length; i++) {
      nav.writeln('</navPoint>');
    }
    a.addFile(ArchiveFile.string('toc.ncx', '''<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
<head></head>
<docTitle><text>${esc(title)}</text></docTitle>
<navMap>
$nav</navMap>
</ncx>'''));
    return ZipEncoder().encodeBytes(a);
  }
}
