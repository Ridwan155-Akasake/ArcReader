import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../settings/settings.dart';
import '../settings/settings_screen.dart';

const _fonts = {
  'serif': 'Serif',
  'sans-serif': 'Sans',
  'sans-serif-condensed': 'Condensed',
  'monospace': 'Mono',
};

Future<void> showAppearanceSheet(BuildContext context) {
  return showModalBottomSheet(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => ChangeNotifierProvider.value(
      value: context.read<AppSettings>(),
      child: const _AppearanceSheet(),
    ),
  );
}

class _AppearanceSheet extends StatelessWidget {
  const _AppearanceSheet();

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSettings>();
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Theme', style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 8),
            SizedBox(
              height: 74,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  for (final t in PageTheme.values)
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: PageThemeSwatch(
                          theme: t,
                          selected: s.pageTheme == t,
                          onTap: () => s.pageTheme = t),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Text('Font', style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 6),
            Wrap(spacing: 8, children: [
              for (final f in _fonts.entries)
                ChoiceChip(
                  label: Text(f.value, style: TextStyle(fontFamily: f.key)),
                  selected: s.fontFamily == f.key,
                  onSelected: (_) => s.fontFamily = f.key,
                ),
            ]),
            _slider(context, 'Size', s.fontSize, 12, 40, 28,
                s.fontSize.round().toString(), (v) => s.fontSize = v),
            _slider(context, 'Line spacing', s.lineHeight, 1.1, 2.4, 13,
                s.lineHeight.toStringAsFixed(1), (v) => s.lineHeight = v),
            _slider(context, 'Margins', s.margin, 4, 56, 13,
                s.margin.round().toString(), (v) => s.margin = v),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Justify text'),
              value: s.justify,
              onChanged: (v) => s.justify = v,
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Book-style paragraphs'),
              subtitle: const Text('First-line indent, no gap between paragraphs'),
              value: s.bookParagraphs,
              onChanged: (v) => s.bookParagraphs = v,
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text("Keep the book's formatting"),
              subtitle: const Text('Italic, bold, centered titles, small caps'),
              value: s.publisherStyle,
              onChanged: (v) => s.publisherStyle = v,
            ),
            Text('Tip: swipe up/down along the left edge to change brightness.',
                style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      ),
    );
  }

  Widget _slider(BuildContext context, String label, double value, double min,
      double max, int divisions, String shown, ValueChanged<double> onChanged) {
    return Row(children: [
      SizedBox(width: 96, child: Text(label)),
      Expanded(
        child: Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          divisions: divisions,
          onChanged: onChanged,
        ),
      ),
      SizedBox(width: 36, child: Text(shown, textAlign: TextAlign.end)),
    ]);
  }
}
