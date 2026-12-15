import 'dart:convert';
import 'dart:typed_data';

import 'package:arcreader/core/epub/content.dart';
import 'package:arcreader/core/epub/epub_book.dart';
import 'package:arcreader/core/formats/convert.dart';
import 'package:flutter_test/flutter_test.dart';

List<Block> _blocks(EpubBook b, int ch) => b.chapterBlocks(ch);

const _fb2 = '''<?xml version="1.0" encoding="utf-8"?>
<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:l="http://www.w3.org/1999/xlink">
<description><title-info>
  <author><first-name>Ada</first-name><last-name>Writer</last-name></author>
  <book-title>Test Tale</book-title><lang>en</lang>
  <sequence name="Tales" number="2"/>
  <coverpage><image l:href="#cover.png"/></coverpage>
</title-info></description>
<body>
  <section><title><p>Part One</p></title>
    <section><title><p>Chapter 1</p></title>
      <p>First <emphasis>line</emphasis> here.<a l:href="#n1" type="note">[1]</a></p>
      <subtitle>* * *</subtitle>
      <p>After the break.</p>
    </section>
    <section><title><p>Chapter 2</p></title><p>Second chapter text.</p></section>
  </section>
</body>
<body name="notes"><section id="n1"><title><p>1</p></title><p>A footnote.</p></section></body>
<binary id="cover.png" content-type="image/png">iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==</binary>
</FictionBook>''';

/// Minimal MOBI: PDB header, record 0 (PalmDOC + MOBI + EXTH), text records
/// with a 1-byte trailing entry, PalmDOC-compressed.
Uint8List _mobi(String html, {int encryption = 0}) {
  // PalmDOC "compression" with literals only (bytes 0x09..0x7F pass through;
  // others escaped with a 1..8 literal-run prefix).
  final raw = utf8.encode(html);
  Uint8List palm(List<int> d) {
    final o = <int>[];
    for (final c in d) {
      if (c == 0 || (c >= 0x09 && c <= 0x7F)) {
        o.add(c);
      } else {
        o..add(1)..add(c);
      }
    }
    return Uint8List.fromList(o);
  }

  final recs = <Uint8List>[];
  for (var i = 0; i < raw.length; i += 4096) {
    final chunk = raw.sublist(i, i + 4096 > raw.length ? raw.length : i + 4096);
    // trailing entry (flag bit 1): 2 junk bytes + size byte 0x83 (=3 incl.)
    recs.add(Uint8List.fromList([...palm(chunk), 0x41, 0x42, 0x83]));
  }

  final exth = BytesBuilder();
  void rec(int type, List<int> data) {
    final h = ByteData(8)..setUint32(0, type)..setUint32(4, data.length + 8);
    exth..add(h.buffer.asUint8List())..add(data);
  }

  rec(100, utf8.encode('Kim Author'));
  rec(503, utf8.encode('Mobi Book'));
  final exthBody = exth.takeBytes();
  final exthHead = ByteData(12)
    ..setUint32(0, 0x45585448) // EXTH
    ..setUint32(4, exthBody.length + 12)
    ..setUint32(8, 2);

  const headerLen = 0xE8;
  final r0 = ByteData(16 + headerLen);
  r0
    ..setUint16(0, 2) // PalmDOC compression
    ..setUint32(4, raw.length)
    ..setUint16(8, recs.length)
    ..setUint16(10, 4096)
    ..setUint16(12, encryption)
    ..setUint32(16, 0x4D4F4249) // MOBI
    ..setUint32(20, headerLen)
    ..setUint32(28, 65001)
    ..setUint32(36, 6)
    ..setUint32(108, 0xFFFFFFFF) // no images
    ..setUint32(128, 0x40) // EXTH present
    ..setUint16(16 + 0xE2, 2); // extra data flags: one trailing entry
  final record0 = Uint8List.fromList([
    ...r0.buffer.asUint8List(),
    ...exthHead.buffer.asUint8List(),
    ...exthBody,
  ]);
  final all = [record0, ...recs];

  final headerSize = 78 + all.length * 8 + 2;
  final pdb = ByteData(headerSize);
  final name = ascii.encode('Mobi_Book');
  for (var i = 0; i < name.length; i++) {
    pdb.setUint8(i, name[i]);
  }
  final type = ascii.encode('BOOKMOBI');
  for (var i = 0; i < 8; i++) {
    pdb.setUint8(60 + i, type[i]);
  }
  pdb.setUint16(76, all.length);
  var off = headerSize;
  for (var i = 0; i < all.length; i++) {
    pdb.setUint32(78 + i * 8, off);
    off += all[i].length;
  }
  return Uint8List.fromList([
    ...pdb.buffer.asUint8List(),
    for (final r in all) ...r,
  ]);
}

void main() {
  test('detects formats', () {
    expect(detectFormat(Uint8List.fromList(utf8.encode(_fb2))), BookFormat.fb2);
    expect(detectFormat(_mobi('<p>x</p>')), BookFormat.mobi);
    expect(detectFormat(Uint8List.fromList(utf8.encode('hello')), name: 'a.txt'),
        BookFormat.txt);
    expect(detectFormat(Uint8List.fromList([0, 1, 2, 0, 5])), BookFormat.unknown);
  });

  test('FB2 → EPUB: metadata, chapters, notes, scene break, cover', () {
    final book = EpubBook.parse(toEpub(Uint8List.fromList(utf8.encode(_fb2))));
    expect(book.title, 'Test Tale');
    expect(book.author, 'Ada Writer');
    expect(book.series, 'Tales');
    expect(book.seriesIndex, 2);
    expect(book.coverBytes(), isNotNull);
    // Part One, Chapter 1, Chapter 2 (notes are link-only).
    expect(book.chapterCount, 3);
    expect(book.toc.map((t) => t.title), ['Part One', 'Chapter 1', 'Chapter 2']);
    final ch1 = _blocks(book, 1);
    expect(ch1.first.type, BlockType.heading);
    final first = ch1.firstWhere((b) => b.text.startsWith('First'));
    expect(first.text, 'First line here.');
    expect(first.notes, hasLength(1));
    expect(ch1.any((b) => b.type == BlockType.sceneBreak), isTrue);
  });

  test('FB2 in windows-1251', () {
    final xml = _fb2
        .replaceFirst('encoding="utf-8"', 'encoding="windows-1251"')
        .replaceFirst('Test Tale', 'Тест');
    final bytes = <int>[];
    for (final r in xml.runes) {
      bytes.add(r < 0x80 ? r : (r >= 0x410 && r <= 0x44F ? r - 0x410 + 0xC0 : 0x3F));
    }
    final book = EpubBook.parse(toEpub(Uint8List.fromList(bytes)));
    expect(book.title, 'Тест');
  });

  test('MOBI → EPUB: header, EXTH, PalmDOC, trailing bytes, page breaks', () {
    final html = '<html><head><title>x</title></head><body>'
        '<h2>One</h2><p>Hello café world.</p><mbp:pagebreak/>'
        '<h2>Two</h2><p>${'Second part. ' * 600}</p></body></html>';
    final book = EpubBook.parse(toEpub(_mobi(html)));
    expect(book.title, 'Mobi Book');
    expect(book.author, 'Kim Author');
    expect(book.chapterCount, 2);
    expect(book.toc.map((t) => t.title), ['One', 'Two']);
    final p = _blocks(book, 0).firstWhere((b) => b.type == BlockType.paragraph);
    expect(p.text, 'Hello café world.');
    final p2 = _blocks(book, 1).firstWhere((b) => b.type == BlockType.paragraph);
    expect(p2.text.startsWith('Second part.'), isTrue);
    expect(p2.text.contains('AB'), isFalse); // trailing junk stripped
  });

  test('MOBI with DRM is refused', () {
    expect(() => toEpub(_mobi('<p>x</p>', encryption: 2)),
        throwsA(isA<BookFormatException>()));
  });

  test('TXT → EPUB: chapters from headings', () {
    const txt = 'Chapter 1\n\nIt was a dark night.\nStill dark.\n\n'
        'Second para.\n\nChapter 2\n\nMorning came.\n';
    final book = EpubBook.parse(
        toEpub(Uint8List.fromList(utf8.encode(txt)), name: 'My_Story.txt'));
    expect(book.title, 'My Story');
    expect(book.chapterCount, 2);
    final paras = _blocks(book, 0).where((b) => b.type == BlockType.paragraph);
    expect(paras.first.text, 'It was a dark night. Still dark.');
  });
}
