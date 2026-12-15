import 'package:arcreader/features/tts/phonemizer.dart';
import 'package:flutter_test/flutter_test.dart';

const _lex = '''
# test lexicon
the || ð ə
sword || sˈ oː ɹ d
spear || spˈ ɪ ɹ
manship || mˈ æ n ʃ ɪ p
walk || wˈ ɔː k
make || mˈ e ɪ k
city || sˈ ɪ ɾ i
realizing || ɹˈ iː ə l a ɪ z ɪ ŋ
thirteen || θˈ ɜː t iː n
world || wˈ ɜː l d
hello || h ə lˈ o ʊ
''';

void main() {
  final p = Phonemizer.fromLexicon(_lex);

  test('dictionary words, punctuation attached, spaces between words', () {
    expect(p.toIpa('Hello, world.'), 'həlˈoʊ, wˈɜːld.');
  });

  test('common words missing from the dictionary', () {
    expect(p.word('Her'), 'hˈɜː');
    expect(p.word('or'), 'ɔːɹ');
  });

  test('endings on known stems', () {
    expect(p.word('swords'), 'sˈoːɹdz');
    expect(p.word('walked'), 'wˈɔːkt');
    expect(p.word('making'), 'mˈeɪkɪŋ');
    expect(p.word('cities'), 'sˈɪɾiz');
    expect(p.word("sword's"), 'sˈoːɹdz');
  });

  test('British spelling and compounds', () {
    expect(p.word('realising'), 'ɹˈiːəlaɪzɪŋ');
    expect(p.word('spearmanship'), 'spˈɪɹmˌænʃɪp');
  });

  test('names fall back to letter rules (never silent)', () {
    expect(p.word('Asano'), 'ˈɑːsɑːnoʊ');
    expect(p.word('Zehrfeld'), isNotEmpty);
    expect(p.word('Pallimustus'), startsWith('pˈæl'));
  });

  test('numbers', () {
    expect(p.toIpa('13'), 'θˈɜːtiːn');
  });
}
