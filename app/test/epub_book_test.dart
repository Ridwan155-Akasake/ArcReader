import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:arcreader/core/epub/content.dart';
import 'package:arcreader/core/epub/epub_book.dart';
import 'package:flutter_test/flutter_test.dart';

List<int> buildEpub({bool epub3 = true, bool series = true}) {
  final a = Archive();
  void add(String name, String text) {
    final bytes = utf8.encode(text);
    a.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  add('mimetype', 'application/epub+zip');
  add('META-INF/container.xml', '''<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>''');
  add('OEBPS/content.opf', '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>The Long Voyage</dc:title>
    <dc:creator>A. Writer</dc:creator>
    <dc:language>en-GB</dc:language>
    ${series ? '<meta name="calibre:series" content="Sea Tales"/><meta name="calibre:series_index" content="2"/>' : ''}
    <meta name="cover" content="cov"/>
  </metadata>
  <manifest>
    ${epub3 ? '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>' : ''}
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="cov" href="images/cover.jpg" media-type="image/jpeg"/>
    <item id="c1" href="text/ch%201.xhtml" media-type="application/xhtml+xml"/>
    <item id="c2" href="text/ch2.xhtml" media-type="application/xhtml+xml"/>
    <item id="notes" href="text/notes.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="c1"/>
    <itemref idref="c2"/>
    <itemref idref="notes" linear="no"/>
  </spine>
</package>''');
  add('OEBPS/images/cover.jpg', 'fakejpeg');
  add('OEBPS/nav.xhtml', '''<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body>
<nav epub:type="toc"><ol>
  <li><a href="text/ch%201.xhtml">Chapter One</a>
    <ol><li><a href="text/ch%201.xhtml#s2">Part B</a></li></ol></li>
  <li><a href="text/ch2.xhtml">Chapter Two</a></li>
</ol></nav></body></html>''');
  add('OEBPS/toc.ncx', '''<?xml version="1.0"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/"><navMap>
  <navPoint id="n1"><navLabel><text>NCX One</text></navLabel><content src="text/ch%201.xhtml"/></navPoint>
  <navPoint id="n2"><navLabel><text>NCX Two</text></navLabel><content src="text/ch2.xhtml"/></navPoint>
</navMap></ncx>''');
  add('OEBPS/text/ch 1.xhtml', '''<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>x</title><style>p{}</style></head><body>
<h1>Chapter One</h1>
<p>The fog rolled in.<a epub:type="noteref" href="notes.xhtml#n1">1</a> The bells rang twice.</p>
<p>“We leave at first light,” said the captain.<sup><a href="notes.xhtml#n2">2</a></sup></p>
<p>* * *</p>
<div>Loose text in a div.</div>
<p><img src="../images/cover.jpg" alt="ship"/></p>
<hr/>
<aside epub:type="footnote"><p>Should not be read.</p></aside>
<blockquote><p>Quoted para one.</p><p>Quoted para two.</p></blockquote>
</body></html>''');
  add('OEBPS/text/ch2.xhtml', '<html><body><h2>Chapter Two</h2><p>End.</p></body></html>');
  add('OEBPS/text/notes.xhtml', '<html><body><p>Note 1.</p></body></html>');
  return ZipEncoder().encode(a);
}

void main() {
  test('reads metadata, series, cover, spine', () {
    final book = EpubBook.parse(buildEpub());
    expect(book.title, 'The Long Voyage');
    expect(book.author, 'A. Writer');
    expect(book.language, 'en-GB');
    expect(book.series, 'Sea Tales');
    expect(book.seriesIndex, 2);
    expect(book.coverPath, 'OEBPS/images/cover.jpg');
    expect(book.coverBytes(), isNotNull);
    // linear="no" notes page skipped; URL-encoded href decoded.
    expect(book.spine, ['OEBPS/text/ch 1.xhtml', 'OEBPS/text/ch2.xhtml']);
  });

  test('EPUB3 nav TOC with nesting', () {
    final book = EpubBook.parse(buildEpub());
    expect(book.toc.map((t) => '${t.depth}:${t.title}:${t.spineIndex}').toList(),
        ['0:Chapter One:0', '1:Part B:0', '0:Chapter Two:1']);
    expect(book.chapterTitle(1), 'Chapter Two');
  });

  test('falls back to NCX TOC for EPUB2', () {
    final book = EpubBook.parse(buildEpub(epub3: false, series: false));
    expect(book.toc.map((t) => t.title).toList(), ['NCX One', 'NCX Two']);
    expect(book.series, isNull);
  });

  test('chapter blocks: headings, notes stripped, scene breaks, images', () {
    final book = EpubBook.parse(buildEpub());
    final blocks = book.chapterBlocks(0);
    final summary = blocks
        .where((b) => !b.isNote)
        .map((b) => switch (b.type) {
              BlockType.heading => 'H${b.level}:${b.text}',
              BlockType.paragraph => 'P:${b.text}',
              BlockType.image => 'IMG:${b.imagePath}',
              BlockType.sceneBreak => '---',
            })
        .toList();
    expect(summary, [
      'H1:Chapter One',
      'P:The fog rolled in. The bells rang twice.',
      'P:“We leave at first light,” said the captain.',
      '---',
      'P:Loose text in a div.',
      'IMG:OEBPS/images/cover.jpg',
      '---',
      'P:Quoted para one.',
      'P:Quoted para two.',
    ]);
    expect(blocks[1].sentences.length, 2);
    // Note refs become markers (not spoken), resolved to archive paths.
    expect(blocks[1].notes.single.target, 'OEBPS/text/notes.xhtml#n1');
    expect(blocks[1].notes.single.offset, 'The fog rolled in.'.length);
    expect(blocks[2].notes.single.label, '2');
    // Footnote body kept as a note block, skipped by read-aloud.
    final note = blocks.where((b) => b.isNote).single;
    expect(note.text, 'Should not be read.');
    expect(note.isSpeakable, isFalse);
  });

  test('links, anchors and non-linear docs', () {
    final book = EpubBook.parse(buildEpub());
    expect(book.spine.length, 2);
    expect(book.extraDocs, ['OEBPS/text/notes.xhtml']);
    expect(book.resolveLink('OEBPS/text/notes.xhtml#n1'),
        (chapter: 2, fragment: 'n1'));
    final blocks = parseXhtmlBlocks(
        '<html><body><p id="top">See <a href="ch2.xhtml#s3">chapter two</a> now.</p>'
        '<p>Back to <a href="#top">top</a>.</p></body></html>',
        'OEBPS/text',
        docPath: 'OEBPS/text/ch1.xhtml');
    expect(blocks[0].anchors, ['top']);
    final l = blocks[0].links.single;
    expect(blocks[0].text.substring(l.start, l.end), 'chapter two');
    expect(l.target, 'OEBPS/text/ch2.xhtml#s3');
    expect(blocks[1].links.single.target, 'OEBPS/text/ch1.xhtml#top');
  });

  test('rejects non-epub bytes', () {
    expect(() => EpubBook.parse([1, 2, 3]), throwsA(isA<EpubFormatException>()));
  });
}
