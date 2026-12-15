/// "<1 min", "12 min", "4 h 05 m".
String formatLeft(Duration d) {
  final m = d.inMinutes;
  if (m < 1) return '<1 min';
  if (m < 60) return '$m min';
  return '${m ~/ 60} h ${(m % 60).toString().padLeft(2, '0')} m';
}
