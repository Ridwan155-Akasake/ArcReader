import '../text/sentence_splitter.dart';

enum BlockType { heading, paragraph, image, sceneBreak }

/// A link inside a block's text: [start, end) covers the link text.
class LinkRange {
  final int start;
  final int end;

  /// Raw href resolved against the document: an archive path with optional
  /// "#fragment", or an absolute URL (http/https/mailto).
  final String target;
  const LinkRange(this.start, this.end, this.target);

  bool get isExternal => target.contains('://') || target.startsWith('mailto:');
}

/// Inline formatting from the book (italic / bold / small caps).
class StyleRun {
  static const italic = 1, bold = 2, smallCaps = 4;
  final int start;
  final int end;
  final int flags;
  const StyleRun(this.start, this.end, this.flags);
}

enum BlockAlign { start, center, end }

/// Footnote / endnote reference shown as a small superscript marker at
/// [offset] in the text. Not part of [Block.text], so TTS never reads it.
class NoteMarker {
  final int offset;
  final String label;
  final String target;
  const NoteMarker(this.offset, this.label, this.target);
}

/// One readable unit of a chapter: a heading, paragraph, image or scene break.
class Block {
  final BlockType type;
  final String text;

  /// Heading level 1-6 (0 for non-headings).
  final int level;

  /// Archive path of the image for [BlockType.image].
  final String? imagePath;

  /// Sentence ranges inside [text]. Empty for images / scene breaks.
  final List<TextSpanRange> sentences;

  final List<LinkRange> links;
  final List<NoteMarker> notes;
  final List<StyleRun> styles;

  /// Alignment from the book's CSS (null = reader default).
  final BlockAlign? align;

  /// Element ids that point at this block (link targets).
  final List<String> anchors;

  /// Footnote / endnote body: shown (smaller) so links can jump to it, but
  /// skipped by read-aloud.
  final bool isNote;

  Block._(this.type, this.text, this.level, this.imagePath, this.sentences,
      {this.links = const [],
      this.notes = const [],
      this.styles = const [],
      this.align,
      this.anchors = const [],
      this.isNote = false});

  factory Block.heading(String text, int level,
          {List<LinkRange> links = const [],
          List<NoteMarker> notes = const [],
          List<StyleRun> styles = const [],
          BlockAlign? align,
          List<String> anchors = const []}) =>
      Block._(BlockType.heading, text, level, null, splitSentences(text),
          links: links, notes: notes, styles: styles, align: align, anchors: anchors);

  factory Block.paragraph(String text,
          {List<LinkRange> links = const [],
          List<NoteMarker> notes = const [],
          List<StyleRun> styles = const [],
          BlockAlign? align,
          List<String> anchors = const [],
          bool isNote = false}) =>
      Block._(BlockType.paragraph, text, 0, null, splitSentences(text),
          links: links,
          notes: notes,
          styles: styles,
          align: align,
          anchors: anchors,
          isNote: isNote);

  factory Block.image(String path,
          {String alt = '', List<String> anchors = const []}) =>
      Block._(BlockType.image, alt, 0, path, const [], anchors: anchors);

  factory Block.sceneBreak({List<String> anchors = const []}) =>
      Block._(BlockType.sceneBreak, '', 0, null, const [], anchors: anchors);

  /// Read aloud? Notes and non-text blocks are skipped.
  bool get isSpeakable => sentences.isNotEmpty && !isNote;

  @override
  String toString() => 'Block($type, "${text.length > 40 ? '${text.substring(0, 40)}…' : text}")';
}

class TocEntry {
  final String title;
  final int spineIndex;
  final int depth;
  const TocEntry(this.title, this.spineIndex, this.depth);
}

/// Position inside a book: chapter (spine item), block, sentence.
class ReadingPosition {
  final int chapter;
  final int block;
  final int sentence;
  const ReadingPosition(this.chapter, this.block, this.sentence);

  static const start = ReadingPosition(0, 0, 0);

  ReadingPosition copyWith({int? chapter, int? block, int? sentence}) =>
      ReadingPosition(
          chapter ?? this.chapter, block ?? this.block, sentence ?? this.sentence);

  @override
  bool operator ==(Object other) =>
      other is ReadingPosition &&
      other.chapter == chapter &&
      other.block == block &&
      other.sentence == sentence;

  @override
  int get hashCode => Object.hash(chapter, block, sentence);

  @override
  String toString() => 'Pos($chapter:$block:$sentence)';
}
