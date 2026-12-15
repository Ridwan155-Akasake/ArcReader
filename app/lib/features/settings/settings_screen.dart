import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import '../library/library_repository.dart';
import '../reader/appearance_sheet.dart';
import '../tts/voice_studio_sheet.dart';
import '../voices/voice_store_screen.dart';
import 'settings.dart';

/// App-wide settings: appearance, reading, library (folder import, series),
/// voice, about.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSettings>();
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          const _Section('Appearance'),
          ListTile(
            title: const Text('App theme'),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: SegmentedButton<ThemeMode>(
                segments: const [
                  ButtonSegment(value: ThemeMode.system, label: Text('System'), icon: Icon(Icons.brightness_auto)),
                  ButtonSegment(value: ThemeMode.light, label: Text('Light'), icon: Icon(Icons.light_mode)),
                  ButtonSegment(value: ThemeMode.dark, label: Text('Dark'), icon: Icon(Icons.dark_mode)),
                ],
                selected: {s.themeMode},
                onSelectionChanged: (v) => s.themeMode = v.first,
              ),
            ),
          ),
          ListTile(
            title: const Text('Accent color'),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Wrap(spacing: 12, runSpacing: 12, children: [
                for (var i = 0; i < accentChoices.length; i++)
                  Tooltip(
                    message: accentChoices[i].$1,
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => s.accentIndex = i,
                      child: Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: accentChoices[i].$2,
                          shape: BoxShape.circle,
                          border: Border.all(
                              color: s.accentIndex == i ? scheme.onSurface : Colors.transparent,
                              width: 3),
                        ),
                        child: s.accentIndex == i
                            ? const Icon(Icons.check, color: Colors.white, size: 20)
                            : null,
                      ),
                    ),
                  ),
              ]),
            ),
          ),
          ListTile(
            title: const Text('Reading page theme'),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Wrap(spacing: 10, runSpacing: 10, children: [
                for (final t in PageTheme.values)
                  PageThemeSwatch(
                      theme: t,
                      selected: s.pageTheme == t,
                      onTap: () => s.pageTheme = t),
              ]),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.text_fields),
            title: const Text('Text & layout'),
            subtitle: const Text('Font, size, spacing, margins, paragraph style'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => showAppearanceSheet(context),
          ),

          const _Section('Reading'),
          SwitchListTile(
            title: const Text('Swipe right for contents'),
            subtitle: const Text('Swipe left → right on the page to open contents, bookmarks and highlights'),
            value: s.swipeForContents,
            onChanged: (v) => s.swipeForContents = v,
          ),
          SwitchListTile(
            title: const Text('Pause when volume is 0'),
            subtitle: const Text('Turn the media volume all the way down to pause reading'),
            value: s.pauseOnMute,
            onChanged: (v) => s.pauseOnMute = v,
          ),
          SwitchListTile(
            title: const Text('Resume when volume comes back'),
            subtitle: const Text('Only if the volume was what paused it'),
            value: s.resumeOnUnmute,
            onChanged: s.pauseOnMute ? (v) => s.resumeOnUnmute = v : null,
          ),
          SwitchListTile(
            title: const Text('Keep reading over other sounds'),
            subtitle: const Text('Notifications, map directions and watch apps don\'t pause reading. Phone calls still do'),
            value: s.keepReadingOverSounds,
            onChanged: (v) => s.keepReadingOverSounds = v,
          ),
          SwitchListTile(
            title: const Text('Hold right side to speed up'),
            subtitle: Text('While reading aloud, press and hold the right third of the page for ×${s.holdSpeedFactor.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '')} speed; let go = normal'),
            value: s.holdToSpeedUp,
            onChanged: (v) => s.holdToSpeedUp = v,
          ),
          if (s.holdToSpeedUp)
            ListTile(
              title: const Text('Hold speed'),
              subtitle: Slider(
                value: s.holdSpeedFactor,
                min: 1.25,
                max: 4,
                divisions: 11,
                label: '×${s.holdSpeedFactor}',
                onChanged: (v) => s.holdSpeedFactor = v,
              ),
              trailing: Text('×${s.holdSpeedFactor}'),
            ),
          SwitchListTile(
            title: const Text('Tap middle to show bars'),
            subtitle: const Text('Off: swipe right → left to show the top and bottom bars'),
            value: s.tapShowsBars,
            onChanged: (v) => s.tapShowsBars = v,
          ),
          SwitchListTile(
            title: const Text('Tap page edges to scroll'),
            subtitle: const Text('Tap the left / right third to move a screen; middle shows the bars'),
            value: s.tapZones,
            onChanged: (v) => s.tapZones = v,
          ),

          const _Section('Library'),
          const _FoldersTile(),
          SwitchListTile(
            title: const Text('Scan folders when the app starts'),
            value: s.scanOnStart,
            onChanged: (v) => s.scanOnStart = v,
          ),
          SwitchListTile(
            title: const Text('Group books into series automatically'),
            subtitle: const Text(
                'Uses the book\'s series info; otherwise titles like "Name 13: …" or "Name, Book 2", or the sub-folder a book is in'),
            value: s.detectSeries,
            onChanged: (v) => s.detectSeries = v,
          ),
          ListTile(
            leading: const Icon(Icons.auto_awesome_motion_outlined),
            title: const Text('Detect series now'),
            subtitle: const Text('Fill in series for books that have none'),
            onTap: () async {
              final messenger = ScaffoldMessenger.of(context);
              final n = await context.read<LibraryRepository>().detectMissingSeries();
              messenger.showSnackBar(SnackBar(
                  content: Text(n == 0 ? 'No new series found' : 'Grouped $n book${n == 1 ? '' : 's'} into series')));
            },
          ),

          const _Section('Voice'),
          ListTile(
            leading: const Icon(Icons.graphic_eq),
            title: const Text('Voice store'),
            subtitle: const Text('Natural offline voices: preview, download, choose'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const VoiceStoreScreen())),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.science_outlined),
            title: const Text('Experimental: Kokoro voices'),
            subtitle: const Text(
                'Most natural voices, but too slow on most phones right now (may stutter).'),
            value: s.showKokoro,
            onChanged: (v) => s.showKokoro = v,
          ),
          ListTile(
            leading: const Icon(Icons.dns_outlined),
            title: const Text('Voice download server (optional)'),
            subtitle: Text(s.voiceMirror.isEmpty
                ? 'Not set: voices download from GitHub'
                : s.voiceMirror),
            onTap: () async {
              final ctl = TextEditingController(text: s.voiceMirror);
              final v = await showDialog<String>(
                context: context,
                builder: (c) => AlertDialog(
                  title: const Text('Voice download server'),
                  content: TextField(
                    controller: ctl,
                    keyboardType: TextInputType.url,
                    decoration: const InputDecoration(
                        hintText: 'https://your-server/voices',
                        helperText: 'Tried first; GitHub is the fallback.'),
                  ),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
                    FilledButton(onPressed: () => Navigator.pop(c, ctl.text), child: const Text('Save')),
                  ],
                ),
              );
              if (v != null) s.voiceMirror = v;
            },
          ),
          ListTile(
            leading: const Icon(Icons.record_voice_over_outlined),
            title: const Text('Voice studio'),
            subtitle: const Text('Engine, voice, speed, pitch, pauses'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => showVoiceStudio(context),
          ),

          const _Section('About'),
          const ListTile(
            leading: Icon(Icons.info_outline),
            title: Text('ArcReader'),
            subtitle: Text('EPUB reader with read-aloud. Test build.'),
          ),
          const ListTile(
            leading: Icon(Icons.image_outlined),
            title: Text('App icon'),
            subtitle: Text(iconCredit),
          ),
        ],
      ),
    );
  }
}

/// Launcher icon attribution. Base art = assets/icon/audiobook.png; its
/// original source/artist is still unknown -> fill in before any public release.
const iconCredit =
    'App icon: ARCNIR mark on an audiobook illustration (original artist credit to be added).';

class _Section extends StatelessWidget {
  final String title;
  const _Section(this.title);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 24, 16, 4),
        child: Text(title.toUpperCase(),
            style: TextStyle(
                fontSize: 12,
                letterSpacing: 1.4,
                fontWeight: FontWeight.w700,
                color: Theme.of(context).colorScheme.primary)),
      );
}

class _FoldersTile extends StatefulWidget {
  const _FoldersTile();

  @override
  State<_FoldersTile> createState() => _FoldersTileState();
}

class _FoldersTileState extends State<_FoldersTile> {
  bool _scanning = false;
  String? _progress;

  Future<bool> _ensureAccess() async {
    // Android 11+: "All files access" to read .epub from shared folders.
    var st = await Permission.manageExternalStorage.status;
    if (st.isGranted) return true;
    st = await Permission.manageExternalStorage.request();
    if (st.isGranted) return true;
    // Android 10 and older use the classic storage permission.
    final legacy = await Permission.storage.request();
    return legacy.isGranted;
  }

  Future<void> _add() async {
    final s = context.read<AppSettings>();
    final messenger = ScaffoldMessenger.of(context);
    if (!await _ensureAccess()) {
      messenger.showSnackBar(const SnackBar(
          content: Text('ArcReader needs "All files access" to read books from a folder.')));
      return;
    }
    // A plain path is fine here: with "All files access" granted the app
    // can read it directly (and rescan it later without SAF).
    // ignore: deprecated_member_use
    final path = await FilePicker.getDirectoryPath(dialogTitle: 'Folder with your EPUBs');
    if (path == null) return;
    if (!s.importFolders.contains(path)) {
      s.importFolders = [...s.importFolders, path];
    }
    await _scan();
  }

  Future<void> _scan() async {
    final s = context.read<AppSettings>();
    final repo = context.read<LibraryRepository>();
    final messenger = ScaffoldMessenger.of(context);
    if (s.importFolders.isEmpty) return;
    if (!await _ensureAccess()) return;
    setState(() => _scanning = true);
    final r = await repo.scanFolders(s.importFolders, onProgress: (d, t) {
      if (mounted) setState(() => _progress = '$d / $t');
    });
    if (!mounted) return;
    setState(() {
      _scanning = false;
      _progress = null;
    });
    messenger.showSnackBar(SnackBar(content: Text(r.summary)));
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSettings>();
    return Column(children: [
      ListTile(
        leading: const Icon(Icons.folder_open),
        title: const Text('Import folders'),
        subtitle: Text(s.importFolders.isEmpty
            ? 'Add a folder and every EPUB in it (and its sub-folders) is imported. New files are picked up on the next scan.'
            : '${s.importFolders.length} folder${s.importFolders.length == 1 ? '' : 's'} watched'),
      ),
      for (final f in s.importFolders)
        ListTile(
          contentPadding: const EdgeInsets.only(left: 56, right: 8),
          dense: true,
          title: Text(f, maxLines: 2, overflow: TextOverflow.ellipsis),
          trailing: IconButton(
            tooltip: 'Stop watching (books stay on the shelf)',
            icon: const Icon(Icons.close),
            onPressed: () => s.importFolders = [...s.importFolders]..remove(f),
          ),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(56, 0, 16, 8),
        child: Row(children: [
          FilledButton.tonalIcon(
            onPressed: _scanning ? null : _add,
            icon: const Icon(Icons.create_new_folder_outlined),
            label: const Text('Add folder'),
          ),
          const SizedBox(width: 8),
          if (s.importFolders.isNotEmpty)
            OutlinedButton.icon(
              onPressed: _scanning ? null : _scan,
              icon: _scanning
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.refresh),
              label: Text(_scanning ? (_progress ?? 'Scanning') : 'Scan now'),
            ),
        ]),
      ),
    ]);
  }
}

/// Mini page preview: background (60), a bar of surface (30), accent (10).
class PageThemeSwatch extends StatelessWidget {
  final PageTheme theme;
  final bool selected;
  final VoidCallback onTap;
  const PageThemeSwatch(
      {super.key, required this.theme, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final t = theme;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        width: 78,
        height: 70,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: t.background,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            width: selected ? 3 : 1,
            color: selected
                ? Theme.of(context).colorScheme.primary
                : Colors.grey.withValues(alpha: 0.5),
          ),
        ),
        child: Column(children: [
          Expanded(
            child: Center(
              child: Text.rich(TextSpan(children: [
                TextSpan(text: 'Aa ', style: TextStyle(color: t.text, fontSize: 16, fontFamily: 'serif')),
                TextSpan(
                    text: 'link',
                    style: TextStyle(
                        color: t.accent,
                        fontSize: 12,
                        decoration: TextDecoration.underline,
                        decorationColor: t.accent)),
              ])),
            ),
          ),
          Container(
            height: 18,
            color: t.surface,
            alignment: Alignment.center,
            child: Text(t.label,
                style: TextStyle(color: t.text, fontSize: 10, fontWeight: FontWeight.w600)),
          ),
        ]),
      ),
    );
  }
}
