/// English text → IPA phoneme codepoints for Piper / Kokoro (sherpa-onnx).
///
/// sherpa-onnx 2.x has no built-in phonemizer, and its dictionary lookup
/// silently skips unknown words. So we phonemize here: dictionary first,
/// then smarter fallbacks so nothing goes silent —
///   1. dictionary (lexicon-en-us.txt, ~168k words)
///   2. small supplement for common words the dictionary lacks (her, or…)
///   3. possessives, plurals and -ed/-ing/-ly/-er… endings on known stems
///   4. British spellings (realising → realizing, colour → color)
///   5. compounds (spearmanship → spear + manship)
///   6. letter-to-sound rules (names: Asano, Zehrfeld, Pallimustus)
/// No GPL code (eSpeak) is involved.
library;

class Phonemizer {
  final Map<String, String> _lex;
  Phonemizer(this._lex);

  /// Parses "word || p h o n e s" lines (comments start with #).
  factory Phonemizer.fromLexicon(String text) {
    final map = <String, String>{};
    for (final line in text.split('\n')) {
      if (line.isEmpty || line.startsWith('#')) continue;
      final i = line.indexOf('||');
      if (i <= 0) continue;
      final word = line.substring(0, i).trim();
      if (word.contains(' ')) continue; // multi-word entries
      map[word] = line.substring(i + 2).trim().replaceAll(' ', '');
    }
    return Phonemizer(map);
  }

  int get size => _lex.length;

  static const _supplement = {
    'her': 'hˈɜː',
    'or': 'ɔːɹ',
    'seem': 'sˈiːm',
    'mage': 'mˈeɪdʒ',
    'mages': 'mˈeɪdʒɪz',
    'mana': 'mˈɑːnə',
    'aura': 'ˈɔːɹə',
    'auras': 'ˈɔːɹəz',
    'orb': 'ˈɔːɹb',
    'orbs': 'ˈɔːɹbz',
    'undead': 'ʌndˈɛd',
    'necrotic': 'nɛkɹˈɑːɾɪk',
    'summoner': 'sˈʌmənɚ',
    'familiars': 'fəmˈɪljɚz',
    'essences': 'ˈɛsənsɪz',
    'magitech': 'mˈædʒɪtɛk',
    'ok': 'ˌoʊkˈeɪ',
  };

  static const _abbrev = {
    'mr': 'mister',
    'mrs': 'missus',
    'ms': 'miz',
    'dr': 'doctor',
    'st': 'saint',
    'vs': 'versus',
    'etc': 'etcetera',
  };

  // ------------------------------------------------------------ public

  /// Phonemes for [text] as one codepoint list (empty if nothing to say).
  List<int> phonemize(String text) => toIpa(text).runes.toList();

  /// IPA string, words separated by spaces, punctuation kept (,.;:!?).
  String toIpa(String text) {
    final out = StringBuffer();
    var needSpace = false;
    for (final m in _token.allMatches(_normalize(text))) {
      final t = m.group(0)!;
      if (_punct.hasMatch(t)) {
        // Attach to the previous word: "wˈɜːld," then a space.
        if (out.isNotEmpty) {
          out.write(t);
          needSpace = true;
        }
        continue;
      }
      final words = RegExp(r'^\d+$').hasMatch(t) ? _numberWords(int.parse(t)) : [t];
      for (final w in words) {
        final p = word(w);
        if (p.isEmpty) continue;
        if (needSpace || out.isNotEmpty) out.write(' ');
        out.write(p);
        needSpace = false;
      }
    }
    return out.toString().trim();
  }

  /// Phonemes for one word.
  String word(String raw) {
    var w = raw.toLowerCase().replaceAll(RegExp(r"^'+|'+$"), '');
    if (w.isEmpty) return '';
    final abbr = _abbrev[w];
    if (abbr != null) w = abbr;
    return _lookup(w) ?? _derived(w) ?? _compound(w) ?? _letters(w);
  }

  // ------------------------------------------------------------ steps

  String? _lookup(String w) => _lex[w] ?? _supplement[w];

  String? _derived(String w) {
    // Possessive.
    if (w.endsWith("'s")) {
      final stem = w.substring(0, w.length - 2);
      final p = _lookup(stem) ?? _derived(stem) ?? _compound(stem) ?? _letters(stem);
      return p + _plural(p);
    }
    // British → American spelling.
    for (final (a, b) in _british) {
      if (w.contains(a)) {
        final p = _lookup(w.replaceAll(a, b));
        if (p != null) return p;
      }
    }
    // Suffixes on a known stem.
    for (final (suf, add) in _suffixes) {
      if (w.length <= suf.length + 2 || !w.endsWith(suf)) continue;
      final stem = w.substring(0, w.length - suf.length);
      for (final s in _stemVariants(stem, suf)) {
        final p = _lookup(s);
        if (p != null) return p + add(p);
      }
    }
    return null;
  }

  Iterable<String> _stemVariants(String stem, String suf) sync* {
    yield stem;
    if (suf == 'ing' || suf == 'ed' || suf == 'er' || suf == 'est') {
      yield '${stem}e'; // making → make
      if (stem.length > 2 && stem[stem.length - 1] == stem[stem.length - 2]) {
        yield stem.substring(0, stem.length - 1); // running → run
      }
    }
    if ((suf == 'es' || suf == 'ed' || suf == 'er' || suf == 'est') &&
        stem.endsWith('i')) {
      yield '${stem.substring(0, stem.length - 1)}y'; // cities → city
    }
    if (suf == 'ly' && stem.endsWith('i')) {
      yield '${stem.substring(0, stem.length - 1)}y'; // happily → happy
    }
  }

  String? _compound(String w) {
    if (w.length < 6) return null;
    // Longest known first part, known remainder (each part ≥ 3 letters).
    for (var i = w.length - 3; i >= 3; i--) {
      final a = _lookup(w.substring(0, i));
      if (a == null) continue;
      final rest = w.substring(i);
      final b = _lookup(rest) ?? _derived(rest);
      if (b != null) return a + b.replaceAll('ˈ', 'ˌ');
    }
    return null;
  }

  // ------------------------------------------------------------ endings

  static const _voiceless = {'p', 't', 'k', 'f', 'θ'};
  static const _sibilant = {'s', 'z', 'ʃ', 'ʒ'};

  static String _last(String p) {
    final s = p.replaceAll(RegExp('[ˈˌː]'), '');
    return s.isEmpty ? '' : s.substring(s.length - 1);
  }

  static String _plural(String p) {
    final l = _last(p);
    if (_sibilant.contains(l) || p.endsWith('tʃ') || p.endsWith('dʒ')) return 'ɪz';
    return _voiceless.contains(l) ? 's' : 'z';
  }

  static String _past(String p) {
    final l = _last(p);
    if (l == 't' || l == 'd') return 'ɪd';
    return (_voiceless.contains(l) || _sibilant.contains(l) && l != 'z' ||
            p.endsWith('tʃ'))
        ? 't'
        : 'd';
  }

  static final List<(String, String Function(String))> _suffixes = [
    ('nesses', (_) => 'nəsɪz'),
    ('ness', (_) => 'nəs'),
    ('lessly', (_) => 'ləsli'),
    ('less', (_) => 'ləs'),
    ('fully', (_) => 'fəli'),
    ('ful', (_) => 'fəl'),
    ('ments', (_) => 'mənts'),
    ('ment', (_) => 'mənt'),
    ('ably', (_) => 'əbli'),
    ('able', (_) => 'əbəl'),
    ('ings', (_) => 'ɪŋz'),
    ('ing', (_) => 'ɪŋ'),
    ('ers', (_) => 'ɚz'),
    ('er', (_) => 'ɚ'),
    ('est', (_) => 'ɪst'),
    ('ly', (_) => 'li'),
    ('ed', _past),
    ('es', _plural),
    ("s'", _plural),
    ('s', _plural),
  ];

  static const _british = <(String, String)>[
    ('isation', 'ization'),
    ('ising', 'izing'),
    ('ised', 'ized'),
    ('ises', 'izes'),
    ('ise', 'ize'),
    ('yse', 'yze'),
    ('our', 'or'),
    ('tre', 'ter'),
    ('lling', 'ling'),
    ('lled', 'led'),
    ('ogue', 'og'),
    ('ence', 'ense'),
  ];

  // ------------------------------------------------------------ rules

  static const _vowels = 'aeiouy';

  /// Letter-to-sound for names and coined words. Continental vowels (a=ɑː,
  /// e=ɛ, i=i, o=oʊ, u=uː) suit most fantasy / Japanese names; short vowels
  /// before consonant clusters. Stress on the first vowel (2nd for long
  /// words ending in a vowel-consonant pattern is not attempted).
  String _letters(String w) {
    final s = w.replaceAll(RegExp(r"[^a-z]"), '');
    if (s.isEmpty) return '';
    final out = StringBuffer();
    var stressed = false;
    var i = 0;

    bool isV(int k) => k >= 0 && k < s.length && _vowels.contains(s[k]) && !(s[k] == 'y' && k == 0);
    bool cluster(int k) =>
        k + 1 < s.length && !isV(k) && !isV(k + 1); // two consonants ahead

    void vowel(String ipa) {
      if (!stressed) {
        out.write('ˈ');
        stressed = true;
      }
      out.write(ipa);
    }

    while (i < s.length) {
      final rest = s.substring(i);
      String? hit;
      var len = 1;
      // Consonant groups.
      for (final (g, ipa) in _consGroups) {
        if (rest.startsWith(g) && (g != 'kn' && g != 'wr' || i == 0)) {
          hit = ipa;
          len = g.length;
          break;
        }
      }
      if (hit != null) {
        out.write(hit);
        i += len;
        continue;
      }
      // Vowel groups.
      for (final (g, ipa) in _vowelGroups) {
        if (rest.startsWith(g)) {
          vowel(ipa);
          i += g.length;
          hit = ipa;
          break;
        }
      }
      if (hit != null) continue;

      final c = s[i];
      final next = i + 1 < s.length ? s[i + 1] : '';
      if (isV(i)) {
        // Silent final e after a consonant (Arabelle, Tienne).
        if (c == 'e' && i == s.length - 1 && s.length > 3 && !isV(i - 1)) {
          i++;
          continue;
        }
        final short = cluster(i + 1);
        vowel(switch (c) {
          'a' => short ? 'æ' : 'ɑː',
          'e' => 'ɛ',
          'i' || 'y' => short ? 'ɪ' : 'i',
          'o' => short ? 'ɑː' : 'oʊ',
          _ => short ? 'ʌ' : 'uː',
        });
        i++;
        continue;
      }
      out.write(switch (c) {
        'c' => 'eiy'.contains(next) && next.isNotEmpty ? 's' : 'k',
        'g' => 'ɡ',
        'j' => 'dʒ',
        'q' => 'k',
        'r' => 'ɹ',
        'x' => 'ks',
        'y' => 'j',
        _ => c,
      });
      // Double consonants are one sound (Pallimustus → l).
      i += (next == c) ? 2 : 1;
    }
    return out.toString();
  }

  static const _consGroups = <(String, String)>[
    ('tch', 'tʃ'),
    ('sch', 'ʃ'),
    ('sh', 'ʃ'),
    ('ch', 'tʃ'),
    ('th', 'θ'),
    ('ph', 'f'),
    ('ck', 'k'),
    ('ng', 'ŋ'),
    ('qu', 'kw'),
    ('wh', 'w'),
    ('kn', 'n'),
    ('wr', 'ɹ'),
    ('gh', 'ɡ'),
    ('dg', 'dʒ'),
  ];

  static const _vowelGroups = <(String, String)>[
    ('eau', 'oʊ'),
    ('ai', 'aɪ'),
    ('ay', 'eɪ'),
    ('ei', 'eɪ'),
    ('ey', 'eɪ'),
    ('ee', 'iː'),
    ('ea', 'iː'),
    ('ie', 'iː'),
    ('oo', 'uː'),
    ('ou', 'aʊ'),
    ('ow', 'oʊ'),
    ('oi', 'ɔɪ'),
    ('oy', 'ɔɪ'),
    ('au', 'ɔː'),
    ('aw', 'ɔː'),
    ('ue', 'uː'),
    ('eu', 'juː'),
  ];

  // ------------------------------------------------------------ text

  static final _token = RegExp(r"[A-Za-z]+(?:'[A-Za-z]+)*'?|\d+|[,.;:!?]");
  static final _punct = RegExp(r'^[,.;:!?]$');

  static String _normalize(String t) => t
      .replaceAll(RegExp('[‘’ʼ]'), "'")
      .replaceAll(RegExp('[“”«»]'), '')
      .replaceAll(RegExp('[—–]'), ', ')
      .replaceAll('…', '.')
      .replaceAll('&', ' and ')
      .replaceAll(RegExp(r'(\d),(\d{3})'), r'$1$2');

  static const _ones = [
    'zero', 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight',
    'nine', 'ten', 'eleven', 'twelve', 'thirteen', 'fourteen', 'fifteen',
    'sixteen', 'seventeen', 'eighteen', 'nineteen',
  ];
  static const _tens = [
    '', '', 'twenty', 'thirty', 'forty', 'fifty', 'sixty', 'seventy',
    'eighty', 'ninety',
  ];

  static List<String> _numberWords(int n) {
    if (n < 20) return [_ones[n]];
    if (n < 100) {
      return [_tens[n ~/ 10], if (n % 10 != 0) _ones[n % 10]];
    }
    // Years read as pairs: 1984 → nineteen eighty-four.
    if (n >= 1100 && n < 2000 && n % 100 != 0) {
      return [..._numberWords(n ~/ 100), ..._numberWords(n % 100)];
    }
    for (final (size, name) in const [
      (1000000000, 'billion'),
      (1000000, 'million'),
      (1000, 'thousand'),
      (100, 'hundred'),
    ]) {
      if (n >= size) {
        return [
          ..._numberWords(n ~/ size),
          name,
          if (n % size != 0) ..._numberWords(n % size),
        ];
      }
    }
    return [n.toString()];
  }
}
