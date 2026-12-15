import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import 'content.dart';

class EpubFormatException implements Exception {
  final String message;
  EpubFormatException(this.message);
  @override
  String toString() => 'EpubFormatException: $message';
}

/// Minimal, dependency-light EPUB 2/3 reader built for TTS reading:
/// metadata (incl. Calibre / EPUB3 series), spine, TOC, cover, and
/// chapter text split into [Block]s.
class EpubBook {
  final String title;
  final String author;
  final String language;
  final String? series;
  final double? seriesIndex;
  /// Linear reading order (what read-aloud and chapter navigation walk).
  final List<String> spine;

  /// Non-linear spine items (endnotes, pop-up notes…). Not read in order,
  /// but links can jump into them; their chapter index = spine.length + i.
  final List<String> extraDocs;
  final List<TocEntry> toc;
  final String? coverPath;
  final Archive _archive;

  EpubBook._({
    required this.title,
    required this.author,
    required this.language,
    required this.series,
    required this.seriesIndex,
    required this.spine,
    required this.extraDocs,
    required this.toc,
    required this.coverPath,
    required this._archive,
  });

  int get chapterCount => spine.length;

  /// Every document a position can point at: spine, then non-linear docs.
  List<String> get docs => [...spine, ...extraDocs];
  int get docCount => spine.length + extraDocs.length;

  /// Resolves a link target ("OEBPS/ch2.xhtml#sec3") to a document index
  /// and fragment. Null if the document isn't part of the book.
  ({int chapter, String? fragment})? resolveLink(String target) {
    final hash = target.indexOf('#');
    final path = hash < 0 ? target : target.substring(0, hash);
    final frag = hash < 0 ? null : target.substring(hash + 1);
    final i = docs.indexOf(path);
    if (i < 0) return null;
    return (chapter: i, fragment: (frag == null || frag.isEmpty) ? null : frag);
  }

  static EpubBook parse(List<int> bytes) {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (e) {
      throw EpubFormatException('Not a valid EPUB (zip) file: $e');
    }

    final container = _readText(archive, 'META-INF/container.xml');
    if (container == null) {
      throw EpubFormatException('Missing META-INF/container.xml');
    }
    final rootfile = _elements(XmlDocument.parse(container), 'rootfile')
        .map((e) => e.getAttribute('full-path'))
        .whereType<String>()
        .firstOrNull;
    if (rootfile == null) throw EpubFormatException('No rootfile in container');

    final opfText = _readText(archive, rootfile);
    if (opfText == null) throw EpubFormatException('Missing OPF: $rootfile');
    final opf = XmlDocument.parse(opfText);
    final opfDir = p.posix.dirname(rootfile);

    String? dc(String name) {
      final e = _elements(opf, name).firstOrNull;
      final t = e?.innerText.trim();
      return (t == null || t.isEmpty) ? null : t;
    }

    // Manifest.
    final manifest = <String, _Item>{};
    for (final e in _elements(opf, 'item')) {
      final id = e.getAttribute('id');
      final href = e.getAttribute('href');
      if (id == null || href == null) continue;
      manifest[id] = _Item(
        id: id,
        path: _resolve(opfDir, href),
        mediaType: e.getAttribute('media-type') ?? '',
        properties: (e.getAttribute('properties') ?? '').split(' '),
      );
    }

    // Spine.
    final spineEl = _elements(opf, 'spine').firstOrNull;
    final spine = <String>[];
    final extra = <String>[];
    if (spineEl != null) {
      for (final ref in _elements(spineEl, 'itemref')) {
        final item = manifest[ref.getAttribute('idref')];
        if (item == null) continue;
        if (ref.getAttribute('linear') == 'no' && spine.isNotEmpty) {
          // Non-linear items (e.g. endnote pages) are skipped for listening
          // but kept as link targets.
          extra.add(item.path);
          continue;
        }
        spine.add(item.path);
      }
    }
    if (spine.isEmpty) throw EpubFormatException('EPUB has no readable spine');

    // Metas (EPUB2 name/content and EPUB3 property/refines).
    String? metaName(String name) => _elements(opf, 'meta')
        .where((m) => m.getAttribute('name') == name)
        .map((m) => m.getAttribute('content'))
        .whereType<String>()
        .firstOrNull;

    String? series = metaName('calibre:series');
    double? seriesIndex = double.tryParse(metaName('calibre:series_index') ?? '');
    if (series == null) {
      final coll = _elements(opf, 'meta')
          .where((m) => m.getAttribute('property') == 'belongs-to-collection')
          .firstOrNull;
      if (coll != null) {
        series = coll.innerText.trim();
        final id = coll.getAttribute('id');
        if (id != null) {
          final pos = _elements(opf, 'meta')
              .where((m) =>
                  m.getAttribute('refines') == '#$id' &&
                  m.getAttribute('property') == 'group-position')
              .firstOrNull;
          seriesIndex = double.tryParse(pos?.innerText.trim() ?? '');
        }
      }
    }

    // Cover.
    String? coverPath = manifest.values
        .where((i) => i.properties.contains('cover-image'))
        .map((i) => i.path)
        .firstOrNull;
    coverPath ??= manifest[metaName('cover')]?.path;
    coverPath ??= manifest.values
        .where((i) =>
            i.mediaType.startsWith('image/') &&
            i.id.toLowerCase().contains('cover'))
        .map((i) => i.path)
        .firstOrNull;
    if (coverPath != null && archive.findFile(coverPath) == null) {
      coverPath = null;
    }

    // TOC: EPUB3 nav first, then NCX.
    var toc = <TocEntry>[];
    final navItem =
        manifest.values.where((i) => i.properties.contains('nav')).firstOrNull;
    if (navItem != null) {
      toc = _parseNav(archive, navItem.path, spine);
    }
    if (toc.isEmpty) {
      final ncxId = spineEl?.getAttribute('toc');
      final ncx = manifest[ncxId] ??
          manifest.values
              .where((i) => i.mediaType == 'application/x-dtbncx+xml')
              .firstOrNull;
      if (ncx != null) toc = _parseNcx(archive, ncx.path, spine);
    }

    final rawSeries = series?.trim();
    return EpubBook._(
      title: dc('title') ?? 'Untitled',
      author: dc('creator') ?? 'Unknown author',
      language: dc('language') ?? 'en',
      series: (rawSeries == null || rawSeries.isEmpty) ? null : rawSeries,
      seriesIndex: seriesIndex,
      spine: spine,
      extraDocs: extra,
      toc: toc,
      coverPath: coverPath,
      archive: archive,
    );
  }

  final Map<String, String?> _textCache = {};

  Uint8List? fileBytes(String path) {
    final f = _archive.findFile(path);
    if (f == null) return null;
    return f.content;
  }

  Uint8List? coverBytes() => coverPath == null ? null : fileBytes(coverPath!);

  /// Title for a chapter from the TOC, falling back to "Section n".
  String chapterTitle(int index) {
    if (index >= spine.length) return 'Notes';
    for (final t in toc) {
      if (t.spineIndex == index) return t.title;
    }
    // Nearest previous TOC entry.
    TocEntry? prev;
    for (final t in toc) {
      if (t.spineIndex <= index) prev = t;
    }
    return prev?.title ?? 'Section ${index + 1}';
  }

  /// Parses chapter [index] into readable blocks.
  List<Block> chapterBlocks(int index) {
    if (index < 0 || index >= docCount) return const [];
    final path = docs[index];
    final text = _readText(_archive, path);
    if (text == null) return const [];
    return parseXhtmlBlocks(text, p.posix.dirname(path),
        docPath: path,
        readText: (f) => _textCache.putIfAbsent(f, () => _readText(_archive, f)));
  }
}

class _Item {
  final String id;
  final String path;
  final String mediaType;
  final List<String> properties;
  _Item(
      {required this.id,
      required this.path,
      required this.mediaType,
      required this.properties});
}

Iterable<XmlElement> _elements(XmlNode root, String local) =>
    root.descendants.whereType<XmlElement>().where((e) => e.name.local == local);

String? _readText(Archive archive, String path) {
  final f = archive.findFile(path);
  if (f == null) return null;
  return utf8.decode(f.content, allowMalformed: true);
}

String _resolve(String baseDir, String href) {
  var h = href.split('#').first;
  try {
    h = Uri.decodeComponent(h);
  } catch (_) {}
  final joined = baseDir.isEmpty || baseDir == '.' ? h : p.posix.join(baseDir, h);
  return p.posix.normalize(joined);
}

int _spineIndexOf(List<String> spine, String path) => spine.indexOf(path);

List<TocEntry> _parseNav(Archive archive, String navPath, List<String> spine) {
  final text = _readText(archive, navPath);
  if (text == null) return const [];
  final doc = html_parser.parse(text);
  final navs = doc.getElementsByTagName('nav');
  final nav = navs
          .where((n) => (n.attributes['epub:type'] ?? '').contains('toc'))
          .firstOrNull ??
      navs.firstOrNull;
  if (nav == null) return const [];
  final dir = p.posix.dirname(navPath);
  final out = <TocEntry>[];

  void walkList(dom.Element ol, int depth) {
    for (final li in ol.children.where((c) => c.localName == 'li')) {
      final a = li.children
          .where((c) => c.localName == 'a' || c.localName == 'span')
          .firstOrNull;
      if (a != null) {
        final href = a.attributes['href'];
        final title = _collapse(a.text);
        if (href != null && title.isNotEmpty) {
          final idx = _spineIndexOf(spine, _resolve(dir, href));
          if (idx >= 0) out.add(TocEntry(title, idx, depth));
        }
      }
      for (final sub in li.children.where((c) => c.localName == 'ol')) {
        walkList(sub, depth + 1);
      }
    }
  }

  for (final ol in nav.children.where((c) => c.localName == 'ol')) {
    walkList(ol, 0);
  }
  return out;
}

List<TocEntry> _parseNcx(Archive archive, String ncxPath, List<String> spine) {
  final text = _readText(archive, ncxPath);
  if (text == null) return const [];
  final doc = XmlDocument.parse(text);
  final dir = p.posix.dirname(ncxPath);
  final out = <TocEntry>[];

  void walk(XmlElement parent, int depth) {
    for (final np in parent.childElements.where((e) => e.name.local == 'navPoint')) {
      final label = _elements(np, 'text').firstOrNull?.innerText ?? '';
      final src = np.childElements
          .where((e) => e.name.local == 'content')
          .firstOrNull
          ?.getAttribute('src');
      if (src != null && label.trim().isNotEmpty) {
        final idx = _spineIndexOf(spine, _resolve(dir, src));
        if (idx >= 0) out.add(TocEntry(_collapse(label), idx, depth));
      }
      walk(np, depth + 1);
    }
  }

  final navMap = _elements(doc, 'navMap').firstOrNull;
  if (navMap != null) walk(navMap, 0);
  return out;
}

// ---------------------------------------------------------------------------
// XHTML → blocks

const _blockTags = {
  'p', 'div', 'section', 'article', 'blockquote', 'li', 'ul', 'ol', 'dl',
  'dt', 'dd', 'pre', 'figure', 'figcaption', 'table', 'tr', 'td', 'th',
  'tbody', 'thead', 'tfoot', 'header', 'footer', 'main', 'caption',
  'address', 'body', 'center', 'hgroup', 'details', 'summary',
};
const _headingTags = {'h1', 'h2', 'h3', 'h4', 'h5', 'h6'};
const _skipTags = {'script', 'style', 'head', 'title', 'nav', 'noscript', 'rt', 'rp'};

final _sceneBreakRe = RegExp(r'^[\s*•·⁂~#\-–—_=+o0◇◆✦❖§]+$');

String _collapse(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

String _epubType(dom.Element e) =>
    '${e.attributes['epub:type'] ?? ''} ${e.attributes['role'] ?? ''}';

/// Footnote / endnote bodies (kept as note blocks, not read aloud).
bool _isNoteBody(dom.Element e) {
  if (e.localName == 'aside') return true;
  final t = _epubType(e);
  return t.contains('footnote') ||
      t.contains('endnote') ||
      t.contains('rearnote');
}

bool _isNoteRef(dom.Element e) =>
    _epubType(e).contains('noteref') || _isNoteSup(e);

bool _isPageBreak(dom.Element e) => _epubType(e).contains('pagebreak');

/// Collects inline text with collapsed whitespace while tracking link
/// ranges, note markers and anchor ids by character offset.
class _Inline {
  final _sb = StringBuffer();
  bool _space = true;
  final links = <LinkRange>[];
  final notes = <NoteMarker>[];
  final styles = <StyleRun>[];

  /// Current inline flags (italic/bold/small caps) for added text.
  int flags = 0;

  int get length => _sb.length;
  bool get isBlank => _sb.isEmpty;

  void add(String t) {
    var n = t.replaceAll(RegExp(r'\s+'), ' ');
    if (n.isEmpty) return;
    if (_space && n.startsWith(' ')) n = n.substring(1);
    if (n.isEmpty) return;
    final start = _sb.length;
    _sb.write(n);
    _space = n.endsWith(' ');
    if (flags != 0) {
      final last = styles.isEmpty ? null : styles.last;
      if (last != null && last.flags == flags && last.end == start) {
        styles[styles.length - 1] = StyleRun(last.start, _sb.length, flags);
      } else {
        styles.add(StyleRun(start, _sb.length, flags));
      }
    }
  }

  ({
    String text,
    List<LinkRange> links,
    List<NoteMarker> notes,
    List<StyleRun> styles
  }) take() {
    var text = _sb.toString();
    if (text.endsWith(' ')) text = text.substring(0, text.length - 1);
    final len = text.length;
    final l = [
      for (final r in links)
        if (r.start < len && r.start < r.end)
          LinkRange(r.start, r.end > len ? len : r.end, r.target)
    ];
    final nt = [
      for (final m in notes) NoteMarker(m.offset > len ? len : m.offset, m.label, m.target)
    ];
    final st = [
      for (final r in styles)
        if (r.start < len) StyleRun(r.start, r.end > len ? len : r.end, r.flags)
    ];
    _sb.clear();
    _space = true;
    links.clear();
    notes.clear();
    styles.clear();
    return (text: text, links: l, notes: nt, styles: st);
  }
}

/// Parses an XHTML chapter document into blocks. Exposed for tests.
/// [docPath] (archive path of this document) resolves "#id" links.
List<Block> parseXhtmlBlocks(String xhtml, String baseDir,
    {String? docPath, String? Function(String path)? readText}) {
  final doc = html_parser.parse(xhtml);
  final body = doc.body;
  if (body == null) return const [];

  // Book CSS: linked stylesheets + <style> blocks (simple selectors only).
  final css = _CssRules();
  if (readText != null) {
    for (final l in doc.querySelectorAll('link')) {
      final href = l.attributes['href'];
      final rel = l.attributes['rel'] ?? '';
      if (href == null || !rel.contains('stylesheet')) continue;
      final t = readText(_resolve(baseDir, href));
      if (t != null) css.add(t);
    }
  }
  for (final st in doc.querySelectorAll('style')) {
    css.add(st.text);
  }
  BlockAlign? blockAlign;
  final out = <Block>[];
  final cur = _Inline();
  var pendingAnchors = <String>[];
  var inNote = 0;
  int? headingLevel;

  List<String> takeAnchors() {
    final a = pendingAnchors;
    pendingAnchors = [];
    return a;
  }

  String resolveHref(String href) {
    final h = href.trim();
    if (h.contains('://') || h.startsWith('mailto:')) return h;
    if (h.startsWith('#')) return '${docPath ?? ''}$h';
    final hash = h.indexOf('#');
    final path = _resolve(baseDir, hash < 0 ? h : h.substring(0, hash));
    return hash < 0 ? path : '$path${h.substring(hash)}';
  }

  void flush() {
    if (cur.isBlank) return;
    final r = cur.take();
    if (r.text.isEmpty) return;
    if (headingLevel != null && inNote == 0) {
      out.add(Block.heading(r.text, headingLevel!,
          links: r.links,
          notes: r.notes,
          styles: r.styles,
          align: blockAlign,
          anchors: takeAnchors()));
    } else if (inNote == 0 && r.text.length <= 20 && _sceneBreakRe.hasMatch(r.text)) {
      out.add(Block.sceneBreak(anchors: takeAnchors()));
    } else {
      out.add(Block.paragraph(r.text,
          links: r.links,
          notes: r.notes,
          styles: r.styles,
          align: blockAlign,
          anchors: takeAnchors(),
          isNote: inNote > 0));
    }
  }

  void addImage(dom.Element e) {
    // SVG covers use <image xlink:href>; the parser keys namespaced
    // attributes by an AttributeName object, so match on the printed name.
    String? src = e.attributes['src'];
    if (src == null) {
      for (final a in e.attributes.entries) {
        final k = a.key.toString();
        if (k == 'href' || k.endsWith(':href') || k.endsWith(' href')) {
          src = a.value;
          break;
        }
      }
    }
    if (src == null || src.startsWith('data:')) return;
    flush();
    out.add(Block.image(_resolve(baseDir, src),
        alt: e.attributes['alt'] ?? '', anchors: takeAnchors()));
  }

  late final void Function(dom.Element node, String tag) walkElementBody;

  void walk(dom.Node node) {
    if (node is dom.Text) {
      cur.add(node.text);
      return;
    }
    if (node is! dom.Element) return;
    final tag = node.localName ?? '';
    if (_skipTags.contains(tag)) return;

    final style = css.styleOf(node);
    if (style.hidden) return;
    final prevFlags = cur.flags;
    final prevAlign = blockAlign;
    cur.flags = (cur.flags | style.flags) & ~style.clearFlags;

    void restore() {
      cur.flags = prevFlags;
      blockAlign = prevAlign;
    }

    final id = node.id;
    final isBlockish = _blockTags.contains(tag) ||
        _headingTags.contains(tag) ||
        tag == 'aside' ||
        tag == 'hr';
    if (isBlockish) flush();
    if (isBlockish && style.align != null) blockAlign = style.align;
    if (id.isNotEmpty) pendingAnchors.add(id);

    try {
      walkElementBody(node, tag);
    } finally {
      if (isBlockish) flush();
      restore();
    }
  }

  walkElementBody = (dom.Element node, String tag) {
    if (_isPageBreak(node)) return;

    if (_isNoteRef(node)) {
      final a = node.localName == 'a' ? node : node.querySelector('a');
      final href = a?.attributes['href'];
      if (href != null) {
        final label = node.text.trim().replaceAll(RegExp(r'^\[|\]$'), '');
        cur.notes.add(NoteMarker(
            cur.length, label.isEmpty ? '*' : label, resolveHref(href)));
      }
      return;
    }

    if (_isNoteBody(node)) {
      inNote++;
      node.nodes.forEach(walk);
      flush();
      inNote--;
      return;
    }

    if (_headingTags.contains(tag)) {
      final prev = headingLevel;
      headingLevel = int.parse(tag.substring(1));
      node.nodes.forEach(walk);
      flush();
      headingLevel = prev;
      return;
    }
    if (tag == 'hr') {
      if (inNote == 0) out.add(Block.sceneBreak(anchors: takeAnchors()));
      return;
    }
    if (tag == 'img' || tag == 'image') {
      addImage(node);
      return;
    }
    if (tag == 'br') {
      cur.add(' ');
      return;
    }
    if (tag == 'a') {
      final href = node.attributes['href'];
      final start = cur.length;
      node.nodes.forEach(walk);
      if (href != null && href.trim().isNotEmpty) {
        // A leading space collapsed into the link start belongs before it.
        final end = cur.length;
        if (end > start) cur.links.add(LinkRange(start, end, resolveHref(href)));
      }
      return;
    }
    if (_blockTags.contains(tag)) {
      node.nodes.forEach(walk);
      flush();
      return;
    }
    // Inline element (span, em, svg wrapper, …).
    node.nodes.forEach(walk);
  };

  body.nodes.forEach(walk);
  flush();
  // Ids at the very end (e.g. an empty anchor) point at the last block.
  if (pendingAnchors.isNotEmpty && out.isNotEmpty) {
    final last = out.removeLast();
    out.add(_withAnchors(last, [...last.anchors, ...pendingAnchors]));
  }
  return out;
}

Block _withAnchors(Block b, List<String> anchors) => switch (b.type) {
      BlockType.heading => Block.heading(b.text, b.level,
          links: b.links,
          notes: b.notes,
          styles: b.styles,
          align: b.align,
          anchors: anchors),
      BlockType.paragraph => Block.paragraph(b.text,
          links: b.links,
          notes: b.notes,
          styles: b.styles,
          align: b.align,
          anchors: anchors,
          isNote: b.isNote),
      BlockType.image => Block.image(b.imagePath!, alt: b.text, anchors: anchors),
      BlockType.sceneBreak => Block.sceneBreak(anchors: anchors),
    };

/// `<sup><a href="#fn1">1</a></sup>` style note references.
bool _isNoteSup(dom.Element e) {
  if (e.localName != 'sup') return false;
  final kids = e.children;
  if (kids.length == 1 && kids.first.localName == 'a') {
    return RegExp(r'^\[?\d{1,3}\]?$|^[*†‡]$').hasMatch(kids.first.text.trim());
  }
  return RegExp(r'^\[?\d{1,3}\]?$').hasMatch(e.text.trim()) &&
      e.querySelector('a') != null;
}

class _Style {
  final int flags;
  final int clearFlags;
  final BlockAlign? align;
  final bool hidden;
  const _Style(this.flags, this.clearFlags, this.align, this.hidden);
}

/// Tiny CSS reader for the bits that matter for reading: italic, bold,
/// small caps, text-align, display:none. Simple selectors only
/// (tag, .class, tag.class); later rules win.
class _CssRules {
  final _rules = <String, Map<String, String>>{};

  void add(String text) {
    final noComments = text.replaceAll(RegExp(r'/\*.*?\*/', dotAll: true), '');
    for (final m in RegExp(r'([^{}@]+)\{([^{}]*)\}').allMatches(noComments)) {
      final props = _props(m.group(2)!);
      if (props.isEmpty) continue;
      for (var sel in m.group(1)!.split(',')) {
        sel = sel.trim().toLowerCase();
        // Only the last compound of a descendant selector ("div p.x" → "p.x").
        if (sel.contains(' ') || sel.contains('>')) {
          sel = sel.split(RegExp(r'[\s>+~]+')).last;
        }
        if (!RegExp(r'^[a-z0-9]*(\.[\w-]+)*$').hasMatch(sel) || sel.isEmpty) {
          continue;
        }
        (_rules[sel] ??= {}).addAll(props);
      }
    }
  }

  static Map<String, String> _props(String body) {
    final out = <String, String>{};
    for (final decl in body.split(';')) {
      final i = decl.indexOf(':');
      if (i <= 0) continue;
      out[decl.substring(0, i).trim().toLowerCase()] =
          decl.substring(i + 1).replaceAll('!important', '').trim().toLowerCase();
    }
    return out;
  }

  _Style styleOf(dom.Element e) {
    final tag = e.localName ?? '';
    final props = <String, String>{};
    void merge(String key) {
      final r = _rules[key];
      if (r != null) props.addAll(r);
    }

    merge(tag);
    for (final c in e.classes) {
      merge('.${c.toLowerCase()}');
      merge('$tag.${c.toLowerCase()}');
    }
    final inline = e.attributes['style'];
    if (inline != null) props.addAll(_props(inline));

    var flags = 0, clear = 0;
    if (const {'em', 'i', 'cite', 'dfn', 'var'}.contains(tag)) flags |= StyleRun.italic;
    if (const {'b', 'strong'}.contains(tag)) flags |= StyleRun.bold;
    final fs = props['font-style'];
    if (fs != null) {
      if (fs.contains('italic') || fs.contains('oblique')) {
        flags |= StyleRun.italic;
      } else if (fs == 'normal') {
        clear |= StyleRun.italic;
      }
    }
    final fw = props['font-weight'];
    if (fw != null) {
      final n = int.tryParse(fw);
      if (fw == 'bold' || fw == 'bolder' || (n != null && n >= 600)) {
        flags |= StyleRun.bold;
      } else if (fw == 'normal' || (n != null && n < 600)) {
        clear |= StyleRun.bold;
      }
    }
    final fv = props['font-variant'] ?? props['font-variant-caps'];
    if (fv != null && fv.contains('small-caps')) flags |= StyleRun.smallCaps;

    BlockAlign? align;
    final ta = props['text-align'] ?? e.attributes['align']?.toLowerCase();
    if (ta != null) {
      if (ta.contains('center')) {
        align = BlockAlign.center;
      } else if (ta.contains('right') || ta == 'end') {
        align = BlockAlign.end;
      } else if (ta.contains('left') || ta == 'start' || ta.contains('justify')) {
        align = BlockAlign.start;
      }
    }
    final hidden = props['display'] == 'none';
    return _Style(flags, clear, align, hidden);
  }
}
