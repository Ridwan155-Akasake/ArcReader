/// Splits paragraph text into sentences (and sentences into clauses) with
/// character offsets, so the reader can highlight exactly what is spoken.
library;

class TextSpanRange {
  final int start;
  final int end;
  const TextSpanRange(this.start, this.end);

  String of(String text) => text.substring(start, end);

  @override
  String toString() => 'TextSpanRange($start, $end)';

  @override
  bool operator ==(Object other) =>
      other is TextSpanRange && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);
}

const _abbreviations = {
  'mr', 'mrs', 'ms', 'dr', 'prof', 'sr', 'jr', 'st', 'mt', 'vs', 'etc',
  'e.g', 'i.e', 'no', 'vol', 'ch', 'fig', 'p', 'pp', 'gen', 'col', 'capt',
  'lt', 'sgt', 'rev', 'hon', 'inc', 'ltd', 'co', 'jan', 'feb', 'mar', 'apr',
  'jun', 'jul', 'aug', 'sep', 'sept', 'oct', 'nov', 'dec', 'approx', 'dept',
};

const _closers = '"\'”’»)]';
const _enders = '.!?…';

bool _isSpace(String c) => c.trim().isEmpty;

/// Returns sentence ranges in [text]. Leading/trailing whitespace is excluded
/// from every range. Never returns an empty list for non-blank text.
List<TextSpanRange> splitSentences(String text) {
  final result = <TextSpanRange>[];
  final n = text.length;
  var start = 0;
  var i = 0;

  while (i < n) {
    final c = text[i];
    if (_enders.contains(c)) {
      // Consume runs like "?!" or "..." and trailing closing quotes/brackets.
      var j = i + 1;
      while (j < n && _enders.contains(text[j])) {
        j++;
      }
      while (j < n && _closers.contains(text[j])) {
        j++;
      }
      final atEnd = j >= n;
      final followedBySpace = !atEnd && _isSpace(text[j]);
      if ((atEnd || followedBySpace) && !_isAbbreviation(text, i, c)) {
        // Next non-space char should look like a sentence start.
        var k = j;
        while (k < n && _isSpace(text[k])) {
          k++;
        }
        if (k >= n || _looksLikeSentenceStart(text[k])) {
          _add(result, text, start, j);
          start = k;
          i = k;
          continue;
        }
      }
      i = j;
      continue;
    }
    i++;
  }
  _add(result, text, start, n);
  return result;
}

/// Splits one sentence range into clause ranges at , ; : — (used for comma
/// pauses in "direct" TTS mode).
List<TextSpanRange> splitClauses(String text, TextSpanRange sentence) {
  final out = <TextSpanRange>[];
  var start = sentence.start;
  for (var i = sentence.start; i < sentence.end - 1; i++) {
    final c = text[i];
    if ((c == ',' || c == ';' || c == ':' || c == '—') &&
        _isSpace(text[i + 1])) {
      // Ignore numbers like 1,000 (no space after anyway) and very short bits.
      if (i + 1 - start >= 4) {
        _add(out, text, start, i + 1);
        start = i + 1;
      }
    }
  }
  _add(out, text, start, sentence.end);
  return out.isEmpty ? [sentence] : out;
}

bool _looksLikeSentenceStart(String c) {
  if (_closers.contains(c) || c == '“' || c == '‘' || c == '«') return true;
  if (c == '(' || c == '[' || c == '—' || c == '-') return true;
  final code = c.codeUnitAt(0);
  final isDigit = code >= 48 && code <= 57;
  // Upper-case letter, digit, or a script without case (CJK, Bengali, etc.).
  return isDigit || c != c.toLowerCase() || c == c.toUpperCase();
}

bool _isAbbreviation(String text, int dotIndex, String ender) {
  if (ender != '.') return false;
  // Decimal number like 3.14 — handled because next char is not space.
  var s = dotIndex - 1;
  while (s >= 0 && !_isSpace(text[s]) && !'("“‘['.contains(text[s])) {
    s--;
  }
  final word = text.substring(s + 1, dotIndex).toLowerCase();
  if (word.isEmpty) return false;
  if (_abbreviations.contains(word)) return true;
  // Single letters / initials: "J. R. R. Tolkien", "U.S."
  if (word.length == 1 && RegExp(r'[a-z]').hasMatch(word)) return true;
  if (RegExp(r'^([a-z]\.)+[a-z]$').hasMatch(word)) return true;
  return false;
}

void _add(List<TextSpanRange> out, String text, int start, int end) {
  var s = start;
  var e = end;
  while (s < e && _isSpace(text[s])) {
    s++;
  }
  while (e > s && _isSpace(text[e - 1])) {
    e--;
  }
  if (e > s) out.add(TextSpanRange(s, e));
}
