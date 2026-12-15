import 'package:arcreader/core/text/series_guess.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('guesses series from common title shapes', () {
    expect(guessSeries('He Who Fights with Monsters 13: A LitRPG Adventure'),
        (name: 'He Who Fights with Monsters', index: 13.0));
    expect(guessSeries('Mother of Learning, Book 2'),
        (name: 'Mother of Learning', index: 2.0));
    expect(guessSeries('The Wandering Inn: Volume 3'),
        (name: 'The Wandering Inn', index: 3.0));
    expect(guessSeries('Soulsmith (Cradle Book 4)'), (name: 'Cradle', index: 4.0));
    expect(guessSeries('Dungeon Crawler Carl #5'),
        (name: 'Dungeon Crawler Carl', index: 5.0));
    expect(guessSeries('Harbor Tales 3: A Foggy Adventure'),
        (name: 'Harbor Tales', index: 3.0));
  });

  test('leaves plain titles alone', () {
    expect(guessSeries('Fahrenheit 451'), isNull);
    expect(guessSeries('1984'), isNull);
    expect(guessSeries('The Harbor Bells'), isNull);
  });
}
