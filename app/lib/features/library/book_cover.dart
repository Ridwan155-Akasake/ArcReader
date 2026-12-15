import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../core/db/database.dart';

const _palette = [
  (Color(0xFFCECBF6), Color(0xFF26215C)),
  (Color(0xFF9FE1CB), Color(0xFF04342C)),
  (Color(0xFFF5C4B3), Color(0xFF4A1B0C)),
  (Color(0xFFF4C0D1), Color(0xFF4B1528)),
  (Color(0xFFD3D1C7), Color(0xFF2C2C2A)),
  (Color(0xFFB5D4F4), Color(0xFF042C53)),
  (Color(0xFFFAC775), Color(0xFF412402)),
];

/// Cover image, or a generated title card when the EPUB has no cover.
class BookCover extends StatelessWidget {
  final Book book;
  final double radius;
  const BookCover({super.key, required this.book, this.radius = 6});

  @override
  Widget build(BuildContext context) {
    final path = book.coverPath;
    Widget child;
    if (path != null && File(path).existsSync()) {
      child = Image.file(
        File(path),
        fit: BoxFit.cover,
        cacheWidth: 360,
        errorBuilder: (_, _, _) => _generated(context),
      );
    } else {
      child = _generated(context);
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: AspectRatio(aspectRatio: 2 / 3, child: child),
    );
  }

  Widget _generated(BuildContext context) {
    final (bg, fg) = _palette[book.title.hashCode.abs() % _palette.length];
    return Container(
      color: bg,
      padding: const EdgeInsets.all(8),
      alignment: Alignment.bottomLeft,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.end,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(book.title,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  color: fg,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                  height: 1.2)),
          const SizedBox(height: 4),
          Text(book.author,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: fg.withValues(alpha: 0.75), fontSize: 10)),
        ],
      ),
    );
  }
}

/// Small circular progress badge shown on covers.
class ProgressBadge extends StatelessWidget {
  final double progress;
  const ProgressBadge({super.key, required this.progress});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final pct = (progress * 100).round();
    final label = progress <= 0
        ? 'New'
        : progress >= 0.995
            ? 'Done'
            : '$pct%';
    return Text(label,
        style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant));
  }
}
