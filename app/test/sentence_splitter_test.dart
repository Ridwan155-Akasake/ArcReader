import 'package:arcreader/core/text/sentence_splitter.dart';
import 'package:flutter_test/flutter_test.dart';

List<String> sentences(String t) =>
    splitSentences(t).map((r) => r.of(t)).toList();

void main() {
  test('splits simple sentences', () {
    expect(sentences('Hello there. How are you? Fine!'),
        ['Hello there.', 'How are you?', 'Fine!']);
  });

  test('keeps abbreviations and initials together', () {
    expect(sentences('Mr. Smith met Dr. Jones at 5 p.m. today. J. R. R. Tolkien wrote it.'),
        ['Mr. Smith met Dr. Jones at 5 p.m. today.', 'J. R. R. Tolkien wrote it.']);
  });

  test('closing quotes stay with their sentence', () {
    expect(sentences('“We leave at dawn,” he said. “Are you sure?” She nodded.'),
        ['“We leave at dawn,” he said.', '“Are you sure?”', 'She nodded.']);
  });

  test('decimals and ellipses', () {
    expect(sentences('Pi is 3.14 roughly. Wait... What?'),
        ['Pi is 3.14 roughly.', 'Wait...', 'What?']);
  });

  test('no split before lowercase continuation', () {
    expect(sentences('He said wait... and then left.'),
        ['He said wait... and then left.']);
  });

  test('trailing text without punctuation', () {
    expect(sentences('First one. second part no stop'),
        ['First one. second part no stop']);
    expect(sentences('Done. Then more'), ['Done.', 'Then more']);
  });

  test('ranges exclude surrounding whitespace', () {
    const t = '  One.   Two.  ';
    expect(splitSentences(t), const [TextSpanRange(2, 6), TextSpanRange(9, 13)]);
  });

  test('clauses split at commas for comma pauses', () {
    const t = 'When the fog lifted, the boats left, and the bells rang.';
    final s = splitSentences(t).single;
    expect(splitClauses(t, s).map((r) => r.of(t)).toList(), [
      'When the fog lifted,',
      'the boats left,',
      'and the bells rang.',
    ]);
  });

  test('numbers with commas are not split', () {
    const t = 'It cost 1,000 dollars.';
    final s = splitSentences(t).single;
    expect(splitClauses(t, s).length, 1);
  });
}
