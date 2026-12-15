import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import 'epub_writer.dart';

/// Book file formats ArcReader can import. Everything that isn't EPUB is
/// converted to EPUB on import ([toEpub]), so the reader only knows EPUB.
enum BookFormat { epub, fb2, fb2zip, mobi, txt, unknown }

class BookFormatException implements Exception {
  final String message;
  BookFormatException(this.message);
  @override
  String toString() => message;
}

/// File extensions the importers / folder scan accept.
const importExtensions = ['epub', 'fb2', 'mobi', 'azw3', 'azw', 'txt'];

BookFormat detectFormat(Uint8List b, {String? name}) {
  final n = (name ?? '').toLowerCase();
  if (b.length > 4 && b[0] == 0x50 && b[1] == 0x4B) {
    if (n.endsWith('.fb2.zip')) return BookFormat.fb2zip;
    try {
      final a = ZipDecoder().decodeBytes(b);
      if (a.findFile('META-INF/container.xml') != null) return BookFormat.epub;
      if (a.files.any((f) => f.name.toLowerCase().endsWith('.fb2'))) {
        return BookFormat.fb2zip;
      }
    } catch (_) {}
    return BookFormat.epub; // let the EPUB parser explain what's wrong
  }
  if (b.length > 78 && latin1.decode(b.sublist(60, 68)) == 'BOOKMOBI') {
    return BookFormat.mobi;
  }
  final head = latin1.decode(b.sublist(0, b.length < 2000 ? b.length : 2000));
  if (head.contains('<FictionBook')) return BookFormat.fb2;
  if (n.endsWith('.txt') || _looksLikeText(b)) return BookFormat.txt;
  return BookFormat.unknown;
}

bool _looksLikeText(Uint8List b) {
  final end = b.length < 4096 ? b.length : 4096;
  if (end == 0) return false;
  if (b.length >= 2 && ((b[0] == 0xFF && b[1] == 0xFE) || (b[0] == 0xFE && b[1] == 0xFF))) {
    return true; // UTF-16 BOM
  }
  for (var i = 0; i < end; i++) {
    if (b[i] == 0) return false;
  }
  return true;
}

/// Returns EPUB bytes for any supported format ([bytes] itself for EPUB).
Uint8List toEpub(Uint8List bytes, {String? name}) {
  switch (detectFormat(bytes, name: name)) {
    case BookFormat.epub:
      return bytes;
    case BookFormat.fb2:
      return Fb2Converter(bytes).convert();
    case BookFormat.fb2zip:
      final a = ZipDecoder().decodeBytes(bytes);
      final f = a.files.firstWhere((f) => f.name.toLowerCase().endsWith('.fb2'),
          orElse: () => throw BookFormatException('No .fb2 file inside the zip'));
      return Fb2Converter(Uint8List.fromList(f.content)).convert();
    case BookFormat.mobi:
      return MobiConverter(bytes).convert();
    case BookFormat.txt:
      return TxtConverter(bytes, name: name).convert();
    case BookFormat.unknown:
      throw BookFormatException(
          'Unsupported file type (EPUB, FB2, MOBI/AZW3 or TXT only)');
  }
}

// ---------------------------------------------------------------- text codecs

const _cp1251High = [
  0x0402, 0x0403, 0x201A, 0x0453, 0x201E, 0x2026, 0x2020, 0x2021, 0x20AC, 0x2030, 0x0409, 0x2039, 0x040A, 0x040C, 0x040B, 0x040F, //
  0x0452, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0xFFFD, 0x2122, 0x0459, 0x203A, 0x045A, 0x045C, 0x045B, 0x045F, //
  0x00A0, 0x040E, 0x045E, 0x0408, 0x00A4, 0x0490, 0x00A6, 0x00A7, 0x0401, 0x00A9, 0x0404, 0x00AB, 0x00AC, 0x00AD, 0x00AE, 0x0407, //
  0x00B0, 0x00B1, 0x0406, 0x0456, 0x0491, 0x00B5, 0x00B6, 0x00B7, 0x0451, 0x2116, 0x0454, 0x00BB, 0x0458, 0x0405, 0x0455, 0x0457,
];

const _cp1252High = [
  0x20AC, 0xFFFD, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0xFFFD, 0x017D, 0xFFFD, //
  0xFFFD, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0xFFFD, 0x017E, 0x0178,
];

String decodeCp1251(List<int> b) => String.fromCharCodes(b.map((c) =>
    c < 0x80 ? c : (c >= 0xC0 ? 0x0410 + (c - 0xC0) : _cp1251High[c - 0x80])));

String decodeCp1252(List<int> b) => String.fromCharCodes(
    b.map((c) => (c >= 0x80 && c < 0xA0) ? _cp1252High[c - 0x80] : c));

/// Decodes text by BOM / declared encoding, defaulting to UTF-8 (falls back
/// to Windows-1252 when the bytes aren't valid UTF-8).
String decodeText(Uint8List b, {String? declared}) {
  if (b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) {
    return utf8.decode(b.sublist(3), allowMalformed: true);
  }
  if (b.length >= 2 && (b[0] == 0xFF && b[1] == 0xFE || b[0] == 0xFE && b[1] == 0xFF)) {
    final le = b[0] == 0xFF;
    final units = <int>[];
    for (var i = 2; i + 1 < b.length; i += 2) {
      units.add(le ? b[i] | (b[i + 1] << 8) : (b[i] << 8) | b[i + 1]);
    }
    return String.fromCharCodes(units);
  }
  final d = (declared ?? '').toLowerCase();
  if (d.contains('1251')) return decodeCp1251(b);
  if (d.contains('1252') || d.contains('8859-1') || d.contains('latin')) {
    return decodeCp1252(b);
  }
  try {
    return utf8.decode(b);
  } on FormatException {
    return decodeCp1252(b);
  }
}

String _esc(String s) => EpubWriter.esc(s);

// ---------------------------------------------------------------- FB2

/// FictionBook 2 (XML). Top-level sections → chapters (nested sections with
/// titles become their own chapters, deeper in the contents); the notes
/// body → a link-only notes page whose entries are footnotes.
class Fb2Converter {
  final Uint8List bytes;
  Fb2Converter(this.bytes);

  final _w = EpubWriter();
  final _imageNames = <String, String>{}; // binary id → file name
  final _idChapter = <String, int>{}; // element id → chapter index
  int _chapter = 0;

  static String _local(XmlElement e) => e.name.local;

  static String? _href(XmlElement e) {
    for (final a in e.attributes) {
      if (a.name.local == 'href') return a.value;
    }
    return null;
  }

  static Iterable<XmlElement> _kids(XmlElement e, [String? name]) =>
      e.childElements.where((c) => name == null || _local(c) == name);

  static XmlElement? _kid(XmlElement e, String name) => _kids(e, name).firstOrNull;

  static String _text(XmlElement? e) =>
      e == null ? '' : e.innerText.replaceAll(RegExp(r'\s+'), ' ').trim();

  Uint8List convert() {
    final head = latin1.decode(bytes.sublist(0, bytes.length < 200 ? bytes.length : 200));
    final enc = RegExp(r'''encoding=["']([^"']+)''').firstMatch(head)?.group(1);
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(decodeText(bytes, declared: enc));
    } catch (e) {
      throw BookFormatException('Not a valid FB2 file: $e');
    }
    final root = doc.rootElement;

    // Images first so <image> can refer to them.
    for (final bin in _kids(root, 'binary')) {
      final id = bin.getAttribute('id');
      if (id == null) continue;
      try {
        final data = base64.decode(bin.innerText.replaceAll(RegExp(r'\s'), ''));
        var name = id.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
        if (!RegExp(r'\.(jpe?g|png|gif|webp)$', caseSensitive: false).hasMatch(name)) {
          name += EpubWriter.imageExt(data);
        }
        _imageNames[id] = name;
        _w.images[name] = data;
      } catch (_) {}
    }

    final info = _kid(_kid(root, 'description') ?? root, 'title-info');
    if (info != null) {
      final t = _text(_kid(info, 'book-title'));
      if (t.isNotEmpty) _w.title = t;
      final authors = [
        for (final a in _kids(info, 'author'))
          [
            _text(_kid(a, 'first-name')),
            _text(_kid(a, 'middle-name')),
            _text(_kid(a, 'last-name')),
          ].where((s) => s.isNotEmpty).join(' ').ifEmpty(_text(_kid(a, 'nickname')))
      ].where((s) => s.isNotEmpty);
      if (authors.isNotEmpty) _w.author = authors.join(', ');
      final lang = _text(_kid(info, 'lang'));
      if (lang.isNotEmpty) _w.language = lang;
      final seq = _kid(info, 'sequence');
      final seqName = seq?.getAttribute('name')?.trim();
      if (seqName != null && seqName.isNotEmpty) {
        _w.series = seqName;
        _w.seriesIndex = double.tryParse(seq?.getAttribute('number') ?? '');
      }
      final cover = _kid(info, 'coverpage');
      final img = cover == null ? null : _kid(cover, 'image');
      final href = img == null ? null : _href(img);
      if (href != null) _w.coverImage = _imageNames[href.replaceFirst('#', '')];
    }

    final bodies = _kids(root, 'body').toList();
    if (bodies.isEmpty) throw BookFormatException('FB2 has no <body>');
    bool isNotes(XmlElement b) {
      final n = (b.getAttribute('name') ?? '').toLowerCase();
      return n == 'notes' || n == 'comments' || n == 'footnotes';
    }

    for (final body in bodies.where((b) => !isNotes(b))) {
      final sections = _kids(body, 'section').toList();
      if (sections.isEmpty) {
        _chapter = _w.chapters.length;
        _emit(_w.title, 0, _render(body, 1));
      } else {
        for (final s in sections) {
          _section(s, 0);
        }
      }
    }
    for (final body in bodies.where(isNotes)) {
      final out = StringBuffer();
      final notesIndex = _w.chapters.length;
      for (final s in body.descendantElements.where((e) => _local(e) == 'section')) {
        final id = s.getAttribute('id');
        if (id == null) continue;
        _idChapter[id] = notesIndex;
        final label = _text(_kid(s, 'title'));
        final paras = [
          for (final p in s.childElements.where((e) => _local(e) != 'title' && _local(e) != 'section'))
            _inline(p)
        ].where((t) => t.trim().isNotEmpty).toList();
        out.writeln('<aside epub:type="footnote" id="${_esc(id)}">'
            '<p>${label.isEmpty ? '' : '${_esc(label)} '}${paras.join(' ')}</p></aside>');
      }
      if (out.isNotEmpty) {
        _w.addChapter('Notes', out.toString(), linear: false);
      }
    }

    // Resolve internal links now that every id has a chapter.
    for (var i = 0; i < _w.chapters.length; i++) {
      final c = _w.chapters[i];
      final body = c.body.replaceAllMapped(RegExp('\u0001([^\u0001]*)\u0001'), (m) {
        final id = m.group(1)!;
        final ch = _idChapter[id];
        return ch == null ? '#${_esc(id)}' : 'ch${ch + 1}.xhtml#${_esc(id)}';
      });
      _w.chapters[i] = (title: c.title, depth: c.depth, body: body, linear: c.linear);
    }
    return _w.build();
  }

  void _emit(String title, int depth, String body) {
    _w.addChapter(title.isEmpty ? 'Chapter ${_w.chapters.length + 1}' : title, body, depth: depth);
  }

  void _section(XmlElement s, int depth) {
    final subs = _kids(s, 'section').toList();
    final title = _text(_kid(s, 'title'));
    _chapter = _w.chapters.length;
    if (subs.isEmpty || subs.every((c) => _kid(c, 'title') == null)) {
      _emit(title, depth, _render(s, 2));
      return;
    }
    // A part: its own title/epigraph, then each titled sub-section.
    final own = StringBuffer();
    for (final c in s.childElements) {
      if (_local(c) == 'section') continue;
      own.write(_block(c, 2));
    }
    _emit(title, depth, own.toString());
    for (final c in subs) {
      _section(c, depth + 1);
    }
  }

  String _render(XmlElement e, int level) {
    final out = StringBuffer();
    final id = e.getAttribute('id');
    if (id != null) {
      _idChapter[id] = _chapter;
      out.write('<a id="${_esc(id)}"></a>');
    }
    for (final c in e.childElements) {
      out.write(_block(c, level));
    }
    return out.toString();
  }

  String _idAttr(XmlElement e) {
    final id = e.getAttribute('id');
    if (id == null) return '';
    _idChapter[id] = _chapter;
    return ' id="${_esc(id)}"';
  }

  String _block(XmlElement e, int level) {
    switch (_local(e)) {
      case 'title':
        final h = level.clamp(1, 6);
        return [
          for (final p in _kids(e, 'p')) '<h$h${_idAttr(e)}>${_inline(p)}</h$h>'
        ].join('\n');
      case 'subtitle':
        final t = _text(e);
        if (RegExp(r'^[\s*•·~#\-–—_=+o0]*$').hasMatch(t)) return '<hr/>';
        return '<p style="text-align:center"${_idAttr(e)}><b>${_inline(e)}</b></p>';
      case 'p':
        return '<p${_idAttr(e)}>${_inline(e)}</p>\n';
      case 'v':
        return '<p${_idAttr(e)}>${_inline(e)}</p>\n';
      case 'text-author':
        return '<p style="text-align:end"><i>${_inline(e)}</i></p>\n';
      case 'empty-line':
        return '';
      case 'image':
        return _img(e);
      case 'epigraph' || 'cite' || 'annotation':
        return '<blockquote${_idAttr(e)}>${_render(e, level + 1)}</blockquote>\n';
      case 'poem' || 'stanza':
        return '<div${_idAttr(e)}>${_render(e, level + 1)}</div>\n';
      case 'section':
        return '<div${_idAttr(e)}>${_render(e, level + 1)}</div>\n';
      case 'table':
        return [
          for (final tr in e.descendantElements.where((x) => _local(x) == 'tr'))
            '<p>${tr.childElements.map(_inline).join(' | ')}</p>'
        ].join('\n');
      default:
        final t = _inline(e);
        return t.trim().isEmpty ? '' : '<p>$t</p>\n';
    }
  }

  String _img(XmlElement e) {
    final href = _href(e)?.replaceFirst('#', '');
    final name = href == null ? null : _imageNames[href];
    if (name == null) return '';
    return '<p><img src="${_esc(name)}" alt=""/></p>\n';
  }

  String _inline(XmlElement e) {
    final out = StringBuffer();
    for (final n in e.children) {
      if (n is XmlText || n is XmlCDATA) {
        out.write(_esc(n.value ?? ''));
      } else if (n is XmlElement) {
        final inner = _inline(n);
        switch (_local(n)) {
          case 'emphasis':
            out.write('<i>$inner</i>');
          case 'strong':
            out.write('<b>$inner</b>');
          case 'strikethrough':
            out.write('<s>$inner</s>');
          case 'sub' || 'sup':
            out.write('<${_local(n)}>$inner</${_local(n)}>');
          case 'code':
            out.write('<code>$inner</code>');
          case 'image':
            out.write(_img(n).trim().replaceAll(RegExp('</?p>'), ''));
          case 'a':
            final href = _href(n) ?? '';
            if (href.startsWith('#')) {
              final note = n.getAttribute('type') == 'note';
              out.write('<a${note ? ' epub:type="noteref"' : ''} href="\u0001${href.substring(1)}\u0001">$inner</a>');
            } else if (href.isNotEmpty) {
              out.write('<a href="${_esc(href)}">$inner</a>');
            } else {
              out.write(inner);
            }
          default:
            out.write(inner);
        }
      }
    }
    return out.toString();
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}

// ---------------------------------------------------------------- MOBI / AZW3

/// Kindle MOBI (Mobipocket) and AZW3 (KF8), DRM-free only. Text records are
/// PalmDOC-decompressed; the HTML is split into chapters at page breaks
/// (MOBI) or file boundaries (KF8), images from the image records.
class MobiConverter {
  final Uint8List b;
  MobiConverter(this.b);

  late final ByteData _bd = ByteData.sublistView(b);
  late final int _records = _bd.getUint16(76);

  int _u16(int o) => _bd.getUint16(o);
  int _u32(int o) => _bd.getUint32(o);

  (int, int) _record(int i) {
    final start = _u32(78 + i * 8);
    final end = i + 1 < _records ? _u32(78 + (i + 1) * 8) : b.length;
    return (start, end);
  }

  Uint8List _rec(int i) {
    final (s, e) = _record(i);
    return Uint8List.sublistView(b, s, e.clamp(s, b.length));
  }

  Uint8List convert() {
    if (_records < 2) throw BookFormatException('Empty MOBI file');
    final r0 = _record(0).$1;
    final compression = _u16(r0);
    final textLength = _u32(r0 + 4);
    final textRecords = _u16(r0 + 8);
    final encryption = _u16(r0 + 12);
    if (encryption != 0) {
      throw BookFormatException('This Kindle book is DRM-protected and can\'t be opened');
    }
    if (compression == 17480) {
      throw BookFormatException('Unsupported Kindle compression (HUFF/CDIC)');
    }
    if (latin1.decode(b.sublist(r0 + 16, r0 + 20)) != 'MOBI') {
      throw BookFormatException('Not a Mobipocket book');
    }
    final headerLen = _u32(r0 + 20);
    final encoding = _u32(r0 + 28);
    final version = _u32(r0 + 36);
    final firstImage = _u32(r0 + 108);
    final exthFlags = _u32(r0 + 128);
    final extraFlags = headerLen >= 0xE4 ? _u16(r0 + 16 + 0xE2) : 0;

    // EXTH metadata.
    final exth = <int, List<Uint8List>>{};
    if (exthFlags & 0x40 != 0) {
      final o = r0 + 16 + headerLen;
      if (o + 12 < b.length && latin1.decode(b.sublist(o, o + 4)) == 'EXTH') {
        final count = _u32(o + 8);
        var p = o + 12;
        for (var i = 0; i < count && p + 8 <= b.length; i++) {
          final type = _u32(p), len = _u32(p + 4);
          if (len < 8 || p + len > b.length) break;
          (exth[type] ??= []).add(Uint8List.sublistView(b, p + 8, p + len));
          p += len;
        }
      }
    }
    String dec(List<int> x) =>
        encoding == 65001 ? utf8.decode(x, allowMalformed: true) : decodeCp1252(x);
    String? ex(int t) => exth[t]?.map(dec).join(', ').trim();
    int? exInt(int t) {
      final v = exth[t]?.first;
      return (v == null || v.length < 4) ? null : ByteData.sublistView(v).getUint32(0);
    }

    // Combined MOBI6+KF8 file: read the MOBI6 part (simpler markup).
    final kf8 = version >= 8 && (exInt(121) == null || exInt(121) == 0xFFFFFFFF);

    // Text.
    final out = BytesBuilder(copy: false);
    for (var i = 1; i <= textRecords && i < _records; i++) {
      var rec = _rec(i);
      rec = Uint8List.sublistView(rec, 0, rec.length - _trailing(rec, extraFlags));
      out.add(compression == 2 ? _palmDoc(rec) : rec);
    }
    var raw = out.takeBytes();
    if (textLength > 0 && textLength < raw.length) raw = Uint8List.sublistView(raw, 0, textLength);
    var html = dec(raw);

    final w = EpubWriter();
    final nameOff = _u32(r0 + 84), nameLen = _u32(r0 + 88);
    final fullName = (nameOff > 0 && r0 + nameOff + nameLen <= b.length)
        ? dec(b.sublist(r0 + nameOff, r0 + nameOff + nameLen)).trim()
        : '';
    w.title = (ex(503) ?? '').isNotEmpty
        ? ex(503)!
        : fullName.isNotEmpty
            ? fullName
            : latin1.decode(b.sublist(0, 32)).replaceAll('\u0000', '').replaceAll('_', ' ').trim();
    if ((ex(100) ?? '').isNotEmpty) w.author = ex(100)!;
    final lang = ex(524);
    if (lang != null && lang.isNotEmpty) w.language = lang;

    // Images: 1-based index relative to the first image record.
    String? image(int index) {
      final rec = firstImage + index - 1;
      if (index < 1 || firstImage == 0xFFFFFFFF || rec >= _records) return null;
      final name = 'img$index';
      final existing = w.images.keys.where((k) => k.startsWith('$name.')).firstOrNull;
      if (existing != null) return existing;
      final data = _rec(rec);
      final isImg = data.length > 4 &&
          ((data[0] == 0xFF && data[1] == 0xD8) ||
              (data[0] == 0x89 && data[1] == 0x50) ||
              (data[0] == 0x47 && data[1] == 0x49));
      if (!isImg) return null;
      final file = '$name${EpubWriter.imageExt(data)}';
      w.images[file] = Uint8List.fromList(data);
      return file;
    }

    final coverOff = exInt(201);
    if (coverOff != null && coverOff != 0xFFFFFFFF) w.coverImage = image(coverOff + 1);

    // Clean up the markup.
    html = html.replaceAll(RegExp(r'<head[\s>].*?</head>', caseSensitive: false, dotAll: true), '');
    html = html.replaceAllMapped(
        RegExp(r'<img\b[^>]*?\brecindex="?(\d+)"?[^>]*>', caseSensitive: false), (m) {
      final f = image(int.parse(m.group(1)!));
      return f == null ? '' : '<img src="$f" alt=""/>';
    });
    html = html.replaceAllMapped(
        RegExp(r'''<img\b[^>]*?src=["']kindle:embed:([0-9A-Va-v]+)[^"']*["'][^>]*>''', caseSensitive: false), (m) {
      final f = image(int.parse(m.group(1)!, radix: 32));
      return f == null ? '' : '<img src="$f" alt=""/>';
    });
    html = html.replaceAll(RegExp(r'''\s(href|src)=["']kindle:[^"']*["']''', caseSensitive: false), '');
    html = html.replaceAll(RegExp(r'\sfilepos=["]?\d+["]?', caseSensitive: false), '');

    // Chapters.
    var parts = kf8
        ? html.split(RegExp(r'<html\b[^>]*>', caseSensitive: false))
        : html.split(RegExp(r'<mbp:pagebreak[^>]*>', caseSensitive: false));
    html = '';
    parts = parts
        .map((p) => p
            .replaceAll(RegExp(r'</?(html|body|mbp:[a-z]+)\b[^>]*>', caseSensitive: false), '')
            .replaceAll(RegExp(r'<\?xml[^>]*>|<!DOCTYPE[^>]*>', caseSensitive: false), '')
            .trim())
        .where((p) => p.contains('<img') || _plain(p).isNotEmpty)
        .toList();
    if (parts.length <= 1 && parts.isNotEmpty && parts.first.length > 60000) {
      // No page breaks: split before big headings instead.
      parts = parts.first
          .split(RegExp(r'(?=<h[12]\b)', caseSensitive: false))
          .where((p) => p.contains('<img') || _plain(p).isNotEmpty)
          .toList();
    }
    for (var i = 0; i < parts.length; i++) {
      final h = RegExp(r'<h[1-3]\b[^>]*>(.*?)</h[1-3]>', caseSensitive: false, dotAll: true)
          .firstMatch(parts[i]);
      var title = h == null ? '' : _plain(h.group(1)!);
      if (title.isEmpty || title.length > 80) {
        title = i == 0 && !parts[i].contains('<h') ? 'Start' : 'Section ${i + 1}';
      }
      w.addChapter(title, parts[i]);
    }
    return w.build();
  }

  static String _plain(String html) => html
      .replaceAll(RegExp(r'<[^>]*>'), ' ')
      .replaceAll(RegExp(r'&nbsp;|&#160;'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  /// Bytes of trailing entries at the end of a text record (MOBI extra data).
  static int _trailing(Uint8List d, int flags) {
    var num = 0;
    final size = d.length;
    var f = flags >> 1;
    while (f != 0) {
      if (f & 1 != 0) {
        // Backward-encoded variable-length size.
        var pos = size - num;
        var bit = 0, result = 0;
        while (pos > 0) {
          final v = d[pos - 1];
          result |= (v & 0x7F) << bit;
          bit += 7;
          pos--;
          if (v & 0x80 != 0 || bit >= 28) break;
        }
        num += result;
      }
      f >>= 1;
    }
    if (flags & 1 != 0 && size - num - 1 >= 0) num += (d[size - num - 1] & 3) + 1;
    return num.clamp(0, size);
  }

  /// PalmDOC (LZ77 variant) decompression.
  static Uint8List _palmDoc(Uint8List d) {
    final o = <int>[];
    var i = 0;
    while (i < d.length) {
      final c = d[i++];
      if (c == 0 || (c >= 0x09 && c <= 0x7F)) {
        o.add(c);
      } else if (c >= 0x01 && c <= 0x08) {
        for (var k = 0; k < c && i < d.length; k++) {
          o.add(d[i++]);
        }
      } else if (c >= 0xC0) {
        o
          ..add(0x20)
          ..add(c ^ 0x80);
      } else {
        if (i >= d.length) break;
        final v = (c << 8) | d[i++];
        final dist = (v >> 3) & 0x7FF;
        final len = (v & 7) + 3;
        if (dist == 0 || dist > o.length) continue;
        final start = o.length - dist;
        for (var k = 0; k < len; k++) {
          o.add(o[start + k]);
        }
      }
    }
    return Uint8List.fromList(o);
  }
}

// ---------------------------------------------------------------- TXT

/// Plain text. Blank lines separate paragraphs (or every line is one when
/// there are no blank lines). Chapters at lines like "Chapter 3" /
/// "Prologue"; otherwise ~4000-word parts.
class TxtConverter {
  final Uint8List bytes;
  final String? name;
  TxtConverter(this.bytes, {this.name});

  static final _chapterRe = RegExp(
      r'^\s*(chapter|prologue|epilogue|part|book|interlude)\b.{0,70}$',
      caseSensitive: false);

  Uint8List convert() {
    final text = decodeText(bytes).replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final lines = text.split('\n');
    final blankSeparated = RegExp(r'\n[ \t]*\n').allMatches(text).length >= 3;
    final paras = <String>[];
    final buf = <String>[];
    void flush() {
      final p = buf.join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();
      if (p.isNotEmpty) paras.add(p);
      buf.clear();
    }

    for (final l in lines) {
      if (l.trim().isEmpty) {
        flush();
      } else if (!blankSeparated || _chapterRe.hasMatch(l)) {
        flush();
        buf.add(l);
        flush();
      } else {
        buf.add(l);
      }
    }
    flush();

    final w = EpubWriter();
    var base = (name ?? 'Text').split(RegExp(r'[\\/]')).last;
    base = base.replaceFirst(RegExp(r'\.txt$', caseSensitive: false), '');
    w.title = base.replaceAll('_', ' ').trim().ifEmpty('Text');

    final hasChapters = paras.where(_chapterRe.hasMatch).length >= 2;
    var title = hasChapters ? 'Start' : 'Part 1';
    var body = StringBuffer();
    var words = 0;
    void emit() {
      if (body.isEmpty) return;
      w.addChapter(title, body.toString());
      body = StringBuffer();
      words = 0;
    }

    for (final p in paras) {
      if (hasChapters && _chapterRe.hasMatch(p)) {
        emit();
        title = p.trim();
        body.writeln('<h2>${_esc(title)}</h2>');
        continue;
      }
      if (!hasChapters && words > 4000) {
        emit();
        title = 'Part ${w.chapters.length + 1}';
      }
      body.writeln('<p>${_esc(p)}</p>');
      words += ' '.allMatches(p).length + 1;
    }
    emit();
    return w.build();
  }
}
