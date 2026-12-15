import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/epub/content.dart';
import '../settings/settings.dart';

class ReaderStyle {
  final PageTheme theme;
  final double fontSize;
  final double lineHeight;
  final double margin;
  final String fontFamily;
  final bool justify;
  final bool bookParagraphs;
  final bool publisherStyle;

  ReaderStyle.from(AppSettings s)
      : theme = s.pageTheme,
        fontSize = s.fontSize,
        lineHeight = s.lineHeight,
        margin = s.margin,
        fontFamily = s.fontFamily,
        justify = s.justify,
        bookParagraphs = s.bookParagraphs,
        publisherStyle = s.publisherStyle;

  TextStyle get body => TextStyle(
        color: theme.text,
        fontSize: fontSize,
        height: lineHeight,
        fontFamily: fontFamily,
      );
}

/// Renders one block. Sentences are separate spans so the one being spoken
/// is highlighted; double-tap a sentence to start reading from it,
/// long-press for highlight / note / bookmark. Links are accent-colored and
/// underlined; note references show as small [n] markers.
class BlockView extends StatefulWidget {
  final Block block;
  final ReaderStyle style;
  final int? highlightedSentence;

  /// User highlights in this block: (startSentence, endSentence, argb).
  final List<(int, int, int)> userHighlights;
  final bool bookmarked;
  final bool flash;

  /// Book-style first-line indent (paragraph follows another paragraph).
  final bool indent;

  /// First heading of a chapter: extra space above, like a printed book.
  final bool chapterStart;
  final void Function(int sentence) onDoubleTapSentence;
  final void Function(int sentence) onLongPressSentence;
  final void Function(String target) onLink;
  final Uint8List? Function(String path) imageLoader;

  const BlockView({
    super.key,
    required this.block,
    required this.style,
    required this.highlightedSentence,
    this.userHighlights = const [],
    this.bookmarked = false,
    this.flash = false,
    this.indent = false,
    this.chapterStart = false,
    required this.onDoubleTapSentence,
    required this.onLongPressSentence,
    required this.onLink,
    required this.imageLoader,
  });

  @override
  State<BlockView> createState() => _BlockViewState();
}

class _BlockViewState extends State<BlockView> {
  final List<GestureRecognizer> _recognizers = [];
  final _textKey = GlobalKey();

  /// Rendered-text offsets of inserted note markers (start, length), used to
  /// map a long-press position back to the block text.
  final List<(int, int)> _inserted = [];

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _disposeRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  Widget build(BuildContext context) {
    final b = widget.block;
    final s = widget.style;
    final pad = EdgeInsets.symmetric(horizontal: s.margin);

    Widget child;
    switch (b.type) {
      case BlockType.sceneBreak:
        child = Padding(
          padding: EdgeInsets.symmetric(vertical: s.fontSize * 0.8),
          child: Center(
            child: Text('⁂',
                style: s.body.copyWith(color: s.theme.accent)),
          ),
        );
      case BlockType.image:
        final bytes = widget.imageLoader(b.imagePath!);
        if (bytes == null) return const SizedBox.shrink();
        child = Padding(
          padding: pad.add(const EdgeInsets.symmetric(vertical: 12)),
          child: GestureDetector(
            onTap: () => _zoom(context, bytes),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.6),
              child: Image.memory(bytes,
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => const SizedBox.shrink()),
            ),
          ),
        );
      case BlockType.heading:
      case BlockType.paragraph:
        final isHeading = b.type == BlockType.heading;
        var base = isHeading
            ? s.body.copyWith(
                fontSize: s.fontSize * (b.level <= 1 ? 1.4 : b.level == 2 ? 1.25 : 1.12),
                fontWeight: FontWeight.w600,
                letterSpacing: 0.8,
                height: 1.3)
            : s.body;
        if (b.isNote) {
          base = base.copyWith(
              fontSize: s.fontSize * 0.85,
              color: s.theme.text.withValues(alpha: 0.85));
        }
        Widget text = GestureDetector(
          onLongPressStart: (d) => _onLongPress(d.localPosition),
          child: Text.rich(
            TextSpan(style: base, children: _spans(b, base)),
            key: _textKey,
            textAlign: _align(b, isHeading, s),
          ),
        );
        if (b.isNote) {
          text = Container(
            padding: const EdgeInsets.only(left: 10),
            decoration: BoxDecoration(
                border: Border(
                    left: BorderSide(color: s.theme.accent, width: 3))),
            child: text,
          );
        }
        child = Padding(
          padding: pad.add(EdgeInsets.only(
              top: isHeading
                  ? s.fontSize * (widget.chapterStart ? 3.5 : 1.2)
                  : 0,
              bottom: isHeading
                  ? s.fontSize * (widget.chapterStart ? 1.6 : 0.8)
                  : s.fontSize * (s.bookParagraphs ? 0.12 : 0.55))),
          child: text,
        );
    }

    if (widget.bookmarked) {
      child = Stack(children: [
        child,
        Positioned(
          right: 2,
          top: 0,
          child: Icon(Icons.bookmark, size: 18, color: s.theme.accent),
        ),
      ]);
    }
    return AnimatedContainer(
      duration: const Duration(milliseconds: 400),
      color: widget.flash
          ? s.theme.accent.withValues(alpha: 0.14)
          : Colors.transparent,
      child: child,
    );
  }

  TextAlign _align(Block b, bool isHeading, ReaderStyle s) {
    final a = s.publisherStyle ? b.align : null;
    if (a == BlockAlign.center) return TextAlign.center;
    if (a == BlockAlign.end) return TextAlign.right;
    if (isHeading && a == null) return TextAlign.center;
    return s.justify ? TextAlign.justify : TextAlign.start;
  }

  int _flagsAt(int i) {
    if (!widget.style.publisherStyle) return 0;
    var f = 0;
    for (final r in widget.block.styles) {
      if (i >= r.start && i < r.end) f |= r.flags;
    }
    return f;
  }

  int? _sentenceAt(int i) {
    final ss = widget.block.sentences;
    for (var k = 0; k < ss.length; k++) {
      if (i >= ss[k].start && i < ss[k].end) return k;
    }
    return null;
  }

  LinkRange? _linkAt(int i) {
    for (final l in widget.block.links) {
      if (i >= l.start && i < l.end) return l;
    }
    return null;
  }

  int? _userColor(int? sentence) {
    if (sentence == null) return null;
    for (final (a, z, c) in widget.userHighlights) {
      if (sentence >= a && sentence <= z) return c;
    }
    return null;
  }

  List<InlineSpan> _spans(Block b, TextStyle base) {
    _disposeRecognizers();
    _inserted.clear();
    final theme = widget.style.theme;
    final text = b.text;

    // Cut points: sentence + link boundaries + note marker offsets.
    final cuts = <int>{0, text.length};
    for (final r in b.sentences) {
      cuts..add(r.start)..add(r.end);
    }
    for (final l in b.links) {
      cuts..add(l.start)..add(l.end);
    }
    for (final n in b.notes) {
      cuts.add(n.offset);
    }
    if (widget.style.publisherStyle) {
      for (final r in b.styles) {
        cuts..add(r.start)..add(r.end);
      }
    }
    final points = cuts.where((c) => c >= 0 && c <= text.length).toList()..sort();

    final out = <InlineSpan>[];
    var rendered = 0;
    var noteIdx = 0;
    final notes = [...b.notes]..sort((x, y) => x.offset.compareTo(y.offset));

    final s = widget.style;
    final centered = s.publisherStyle && b.align != null && b.align != BlockAlign.start;
    if (widget.indent && s.bookParagraphs && !b.isNote && !centered &&
        b.type == BlockType.paragraph) {
      out.add(WidgetSpan(child: SizedBox(width: s.fontSize * 1.4)));
      _inserted.add((0, 1));
      rendered = 1;
    }

    void addNotesAt(int offset) {
      while (noteIdx < notes.length && notes[noteIdx].offset == offset) {
        final n = notes[noteIdx++];
        final label = '[${n.label}]';
        final rec = TapGestureRecognizer()..onTap = () => widget.onLink(n.target);
        _recognizers.add(rec);
        out.add(TextSpan(
          text: label,
          recognizer: rec,
          style: TextStyle(
            fontSize: (base.fontSize ?? 18) * 0.62,
            color: theme.link,
            fontWeight: FontWeight.w700,
            decoration: TextDecoration.underline,
            decorationColor: theme.link,
          ),
        ));
        _inserted.add((rendered, label.length));
        rendered += label.length;
      }
    }

    for (var k = 0; k < points.length; k++) {
      final a = points[k];
      addNotesAt(a);
      if (k == points.length - 1) break;
      final z = points[k + 1];
      if (z <= a) continue;
      final sentence = _sentenceAt(a);
      final link = _linkAt(a);
      Color? bg;
      if (sentence != null && sentence == widget.highlightedSentence) {
        bg = theme.highlight;
      } else {
        final c = _userColor(sentence);
        if (c != null) bg = Color(c).withValues(alpha: theme.isDark ? 0.42 : 0.5);
      }
      GestureRecognizer? rec;
      if (link != null) {
        rec = TapGestureRecognizer()..onTap = () => widget.onLink(link.target);
      } else if (sentence != null) {
        final i = sentence;
        rec = DoubleTapGestureRecognizer()
          ..onDoubleTap = () => widget.onDoubleTapSentence(i);
      }
      if (rec != null) _recognizers.add(rec);
      final f = _flagsAt(a);
      final small = f & StyleRun.smallCaps != 0;
      var piece = text.substring(a, z);
      if (small) piece = piece.toUpperCase();
      out.add(TextSpan(
        text: piece,
        recognizer: rec,
        style: TextStyle(
          fontStyle: f & StyleRun.italic != 0 ? FontStyle.italic : null,
          fontWeight: f & StyleRun.bold != 0 ? FontWeight.w700 : null,
          fontSize: small ? (base.fontSize ?? 18) * 0.82 : null,
          letterSpacing: small ? 0.6 : null,
          backgroundColor: bg,
          color: link != null ? theme.link : null,
          decoration: link != null ? TextDecoration.underline : null,
          decorationColor: link != null ? theme.link : null,
          decorationThickness: link != null ? 1.6 : null,
        ),
      ));
      rendered += z - a;
    }
    return out;
  }

  void _onLongPress(Offset local) {
    final ro = _textKey.currentContext?.findRenderObject();
    if (ro is! RenderParagraph) return;
    var i = ro.getPositionForOffset(local).offset;
    // Map rendered offset → block text offset (skip inserted [n] markers).
    var shift = 0;
    for (final (start, len) in _inserted) {
      if (i >= start + len) {
        shift += len;
      } else if (i >= start) {
        i = start;
      }
    }
    i -= shift;
    final ss = widget.block.sentences;
    if (ss.isEmpty) return;
    var sentence = _sentenceAt(i.clamp(0, widget.block.text.length - 1));
    sentence ??= ss.lastIndexWhere((r) => r.start <= i);
    if (sentence < 0) sentence = 0;
    widget.onLongPressSentence(sentence);
  }

  void _zoom(BuildContext context, Uint8List bytes) {
    showDialog(
      context: context,
      builder: (context) => Dialog.fullscreen(
        backgroundColor: Colors.black,
        child: Stack(children: [
          InteractiveViewer(
            maxScale: 6,
            child: Center(child: Image.memory(bytes)),
          ),
          Positioned(
            top: 8,
            right: 8,
            child: IconButton(
              color: Colors.white,
              icon: const Icon(Icons.close),
              onPressed: () => Navigator.pop(context),
            ),
          ),
        ]),
      ),
    );
  }
}
