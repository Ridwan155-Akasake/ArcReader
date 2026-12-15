/// Guesses a series name + number from a book title when the EPUB has no
/// series metadata. Handles the common store-title shapes:
///   "He Who Fights with Monsters 13: A LitRPG Adventure" → (He Who Fights with Monsters, 13)
///   "Mother of Learning, Book 2"                         → (Mother of Learning, 2)
///   "The Wandering Inn: Volume 3"                        → (The Wandering Inn, 3)
///   "Some Title (Cradle Book 4)"                         → (Cradle, 4)
///   "Dungeon Crawler Carl #5"                            → (Dungeon Crawler Carl, 5)
/// Plain titles with a number but no subtitle ("Fahrenheit 451") are left
/// alone.
({String name, double? index})? guessSeries(String title) {
  final t = title.trim();
  const kw = r'(?:book|bk\.?|vol\.?|volume|part|no\.?|number|#)';
  const n = r'(\d{1,3}(?:\.\d+)?)';

  // "Title (Series Book 3)" / "Title [Series #3]"
  var m = RegExp(r'[(\[]\s*(.+?)[\s,]+' + kw + r'\s*' + n + r'\s*[)\]]',
          caseSensitive: false)
      .firstMatch(t);
  if (m != null) return _ok(m.group(1)!, m.group(2)!);

  // "Series, Book 3: Subtitle" / "Series Vol. 2" / "Series #5"
  m = RegExp(r'^(.+?)[\s,:\-–—]+' + kw + r'\s*' + n + r'(?!\d)',
          caseSensitive: false)
      .firstMatch(t);
  if (m != null) return _ok(m.group(1)!, m.group(2)!);

  // "Series 13: Subtitle" / "Series 13 - Subtitle"
  m = RegExp(r'^(.+?)\s+' + n + r'\s*[:\-–—]\s*\S').firstMatch(t);
  if (m != null) return _ok(m.group(1)!, m.group(2)!);

  return null;
}

({String name, double? index})? _ok(String rawName, String rawIndex) {
  final name = rawName.trim().replaceAll(RegExp(r'[\s,:\-–—]+$'), '');
  final index = double.tryParse(rawIndex);
  if (name.length < 2 || RegExp(r'^\d+$').hasMatch(name)) return null;
  if (index == null || index > 300) return null;
  return (name: name, index: index);
}
