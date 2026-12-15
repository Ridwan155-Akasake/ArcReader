import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../settings/settings.dart';
import 'voice_catalog.dart';
import 'voice_manager.dart';

/// English neural voices: preview instantly (streams a sample, nothing is
/// downloaded), download the ones you like, then pick one to read with.
class VoiceStoreScreen extends StatefulWidget {
  const VoiceStoreScreen({super.key});

  @override
  State<VoiceStoreScreen> createState() => _VoiceStoreScreenState();
}

class _VoiceStoreScreenState extends State<VoiceStoreScreen> {
  final _preview = AudioPlayer();
  String? _previewing;
  String _accent = 'All';
  String _gender = 'All';

  @override
  void initState() {
    super.initState();
    _preview.playerStateStream.listen((s) {
      if (s.processingState == ProcessingState.completed && mounted) {
        setState(() => _previewing = null);
      }
    });
  }

  @override
  void dispose() {
    _preview.dispose();
    super.dispose();
  }

  Future<void> _togglePreview(CatalogVoice v) async {
    if (_previewing == v.id) {
      await _preview.stop();
      setState(() => _previewing = null);
      return;
    }
    setState(() => _previewing = v.id);
    try {
      await _preview.setUrl(v.previewUrl);
      await _preview.play();
    } catch (e) {
      if (!mounted) return;
      setState(() => _previewing = null);
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Couldn't play the sample (offline?)")));
    }
  }

  bool _shown(CatalogVoice v) =>
      (_accent == 'All' || v.accent == _accent) &&
      (_gender == 'All' || v.gender == _gender);

  @override
  Widget build(BuildContext context) {
    final vm = context.watch<VoiceManager>();
    final s = context.watch<AppSettings>();
    final scheme = Theme.of(context).colorScheme;
    final active = vm.activeVoice;
    final kokoro = kokoroVoices.where(_shown).toList();
    final piper = piperVoices.where(_shown).toList();

    return Scaffold(
      appBar: AppBar(title: const Text('Voice store')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          Card(
            margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Icon(Icons.graphic_eq, color: scheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                        active == null
                            ? 'Reading with: phone voice'
                            : 'Reading with: ${active.name} (${active.engineLabel})',
                        style: Theme.of(context).textTheme.titleSmall),
                  ),
                  if (active != null)
                    TextButton(
                      onPressed: () => s.neuralVoice = null,
                      child: const Text('Use phone voice'),
                    ),
                ]),
                const SizedBox(height: 6),
                Text(
                  'Tap ▶ to hear a sample (streams, nothing is saved). Download a '
                  'voice to read with it offline. Speed, pitch and pauses from '
                  'Voice studio work with every voice. '
                  '${vm.installedMb > 0 ? 'Using ${vm.installedMb} MB.' : ''}',
                  style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
                ),
              ]),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: Wrap(spacing: 8, runSpacing: 4, children: [
              for (final a in ['All', 'US', 'UK'])
                ChoiceChip(
                    label: Text(a == 'All' ? 'All accents' : a),
                    selected: _accent == a,
                    onSelected: (_) => setState(() => _accent = a)),
              for (final g in ['All', 'F', 'M'])
                ChoiceChip(
                    label: Text(switch (g) { 'F' => 'Female', 'M' => 'Male', _ => 'Any voice' }),
                    selected: _gender == g,
                    onSelected: (_) => setState(() => _gender = g)),
            ]),
          ),

          // ---------------- Kokoro: one download, all voices (experimental)
          if (s.showKokoro || vm.isInstalled(kokoroPack)) ...[
          _SectionHeader(
            title: 'Kokoro',
            subtitle:
                'Experimental. Most natural, but slow on most phones. One '
                '${kokoroPack.sizeMb} MB download gives all ${kokoroVoices.length} voices.',
            trailing: _PackButton(pack: kokoroPack),
          ),
          for (final v in kokoro)
            _VoiceTile(
              voice: v,
              previewing: _previewing == v.id,
              onPreview: () => _togglePreview(v),
              showPackButton: false,
            ),
          ],

          // ---------------- Piper: one download per voice
          const _SectionHeader(
            title: 'Piper',
            subtitle: 'Light and fast, works on any phone. About 21–35 MB per voice.',
          ),
          for (final v in piper)
            _VoiceTile(
              voice: v,
              previewing: _previewing == v.id,
              onPreview: () => _togglePreview(v),
              showPackButton: true,
            ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  final String subtitle;
  final Widget? trailing;
  const _SectionHeader({required this.title, required this.subtitle, this.trailing});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 22, 12, 6),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title.toUpperCase(),
                style: TextStyle(
                    fontSize: 13,
                    letterSpacing: 1.4,
                    fontWeight: FontWeight.w800,
                    color: scheme.primary)),
            const SizedBox(height: 2),
            Text(subtitle, style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
          ]),
        ),
        ?trailing,
      ]),
    );
  }
}

/// Download / progress / delete for one pack.
class _PackButton extends StatelessWidget {
  final VoicePack pack;
  const _PackButton({required this.pack});

  @override
  Widget build(BuildContext context) {
    final vm = context.watch<VoiceManager>();
    final p = vm.progress[pack.id];
    if (p != null) {
      return Row(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(
          width: 26,
          height: 26,
          child: CircularProgressIndicator(
              strokeWidth: 3, value: p < 0 ? null : p),
        ),
        const SizedBox(width: 6),
        Text(p < 0 ? 'Unpacking' : '${(p * 100).round()}%',
            style: const TextStyle(fontSize: 12)),
        if (p >= 0)
          IconButton(
            tooltip: 'Cancel',
            icon: const Icon(Icons.close, size: 18),
            onPressed: () => vm.cancel(pack),
          ),
      ]);
    }
    if (vm.isInstalled(pack)) {
      return IconButton(
        tooltip: 'Delete download (${pack.sizeMb} MB)',
        icon: const Icon(Icons.delete_outline),
        onPressed: () async {
          final ok = await showDialog<bool>(
            context: context,
            builder: (c) => AlertDialog(
              title: const Text('Delete voice?'),
              content: Text('Frees ${pack.sizeMb} MB. You can download it again any time.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
              ],
            ),
          );
          if (ok == true) await vm.delete(pack);
        },
      );
    }
    final err = vm.errors[pack.id];
    return FilledButton.tonalIcon(
      onPressed: () => vm.download(pack),
      icon: Icon(err != null ? Icons.refresh : Icons.download, size: 18),
      label: Text(err != null ? 'Retry' : '${pack.sizeMb} MB'),
    );
  }
}

class _VoiceTile extends StatelessWidget {
  final CatalogVoice voice;
  final bool previewing;
  final VoidCallback onPreview;
  final bool showPackButton;
  const _VoiceTile({
    required this.voice,
    required this.previewing,
    required this.onPreview,
    required this.showPackButton,
  });

  @override
  Widget build(BuildContext context) {
    final vm = context.watch<VoiceManager>();
    final s = context.read<AppSettings>();
    final scheme = Theme.of(context).colorScheme;
    final installed = vm.isInstalled(voice.pack);
    final inUse = s.neuralVoice == voice.id && installed;
    final err = vm.errors[voice.pack.id];

    return ListTile(
      contentPadding: const EdgeInsets.only(left: 8, right: 8),
      leading: IconButton.filledTonal(
        tooltip: previewing ? 'Stop sample' : 'Play sample',
        icon: Icon(previewing ? Icons.stop : Icons.play_arrow),
        onPressed: onPreview,
      ),
      title: Row(children: [
        Flexible(child: Text(voice.name, overflow: TextOverflow.ellipsis)),
        if (inUse) ...[
          const SizedBox(width: 6),
          Icon(Icons.check_circle, size: 18, color: scheme.primary),
        ],
      ]),
      subtitle: Text(
        err != null
            ? 'Download failed: $err'
            : [voice.accent, voice.genderLabel, voice.quality].join(' · '),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: err != null ? TextStyle(color: scheme.error) : null,
      ),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (installed && !inUse)
          FilledButton(
            onPressed: () => s.neuralVoice = voice.id,
            child: const Text('Use'),
          ),
        if (inUse)
          Text('In use',
              style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w700)),
        if (showPackButton) ...[
          const SizedBox(width: 4),
          _PackButton(pack: voice.pack),
        ],
      ]),
    );
  }
}
