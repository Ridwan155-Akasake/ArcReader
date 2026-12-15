import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../settings/settings.dart';
import 'tts_engine.dart';
import '../voices/voice_manager.dart';
import '../voices/voice_store_screen.dart';

/// Opens the Voice studio: speed, pitch, pauses, engine and voice.
/// [beforePreview] lets the reader pause the book so the preview sample
/// doesn't fight with the speech loop.
Future<void> showVoiceStudio(BuildContext context,
    {String? language, Future<void> Function()? beforePreview}) {
  return showModalBottomSheet(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: context.read<AppSettings>()),
        Provider.value(value: context.read<TtsEngine>()),
      ],
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.75,
        maxChildSize: 0.95,
        builder: (context, scroll) => _VoiceStudio(
            scroll: scroll, language: language, beforePreview: beforePreview),
      ),
    ),
  );
}

class _VoiceStudio extends StatefulWidget {
  final ScrollController scroll;
  final String? language;
  final Future<void> Function()? beforePreview;
  const _VoiceStudio({required this.scroll, this.language, this.beforePreview});

  @override
  State<_VoiceStudio> createState() => _VoiceStudioState();
}

class _VoiceStudioState extends State<_VoiceStudio> {
  List<String> _engines = const [];
  String? _defaultEngine;
  List<TtsVoice> _voices = const [];
  bool _allLanguages = false;
  bool _offlineOnly = true;
  bool _loadingVoices = true;

  @override
  void initState() {
    super.initState();
    _loadEngines();
  }

  Future<void> _loadEngines() async {
    final tts = context.read<TtsEngine>();
    try {
      final engines = await tts.engines();
      final def = await tts.defaultEngine();
      if (mounted) {
        setState(() {
          _engines = engines;
          _defaultEngine = def;
        });
      }
    } catch (_) {}
    await _loadVoices();
  }

  Future<void> _loadVoices() async {
    setState(() => _loadingVoices = true);
    final tts = context.read<TtsEngine>();
    final s = context.read<AppSettings>();
    try {
      final engine = s.engine;
      if (engine != null) await tts.setEngine(engine);
      final v = await tts.voices();
      if (mounted) setState(() => _voices = v);
    } catch (_) {
      if (mounted) setState(() => _voices = const []);
    }
    if (mounted) setState(() => _loadingVoices = false);
  }

  Future<void> _preview() async {
    final tts = context.read<TtsEngine>();
    final s = context.read<AppSettings>();
    await widget.beforePreview?.call();
    await tts.stop();
    final voice = TtsVoice.fromKey(s.voice);
    if (voice != null) await tts.setVoice(voice);
    await tts.setSpeed(s.speed);
    await tts.setPitch(s.pitchFactor);
    final st = s.pitchSemitones;
    final pitch = st == 0
        ? 'normal pitch'
        : '${st.abs().toStringAsFixed(st % 1 == 0 ? 0 : 1)} semitones ${st > 0 ? 'higher' : 'lower'}';
    unawaited(tts.speak(
        'This is how I sound at ${s.speed.toStringAsFixed(2)} times speed, with $pitch.'));
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSettings>();
    final scheme = Theme.of(context).colorScheme;
    final lang = (widget.language ?? 'en').toLowerCase().split(RegExp('[-_]')).first;
    final shown = _voices
        .where((v) =>
            _allLanguages || v.locale.toLowerCase().startsWith(lang))
        .where((v) => !_offlineOnly || !v.name.endsWith('-network'))
        .toList();

    return ListView(
      controller: widget.scroll,
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
      children: [
        Row(children: [
          Icon(Icons.graphic_eq, color: scheme.primary),
          const SizedBox(width: 8),
          Expanded(
              child: Text('Voice studio',
                  style: Theme.of(context).textTheme.titleLarge)),
          FilledButton.tonalIcon(
            onPressed: _preview,
            icon: const Icon(Icons.play_arrow),
            label: const Text('Preview'),
          ),
        ]),
        const SizedBox(height: 16),

        // ---------------- Speed
        _sectionLabel(context, 'Speed', 'Pitch stays the same'),
        _FineControl(
          valueText: '${s.speed.toStringAsFixed(2)}x',
          value: s.speed,
          min: 0.25,
          max: 4.0,
          step: 0.05,
          fineStep: 0.01,
          onChanged: (v) => s.speed = v,
          onReset: () => s.speed = 1.0,
          onEdit: () => _editNumber(context, 'Speed (0.25 – 4.0)', s.speed,
              (v) => s.speed = v),
        ),
        Wrap(spacing: 8, children: [
          for (final p in s.speedPresets)
            ChoiceChip(
              label: Text('${p}x'),
              selected: (s.speed - p).abs() < 0.001,
              onSelected: (_) => s.speed = p,
            ),
        ]),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text('Tap ± for 0.05 · hold ± for 0.01 steps · tap the number to type · double-tap to reset',
              style: Theme.of(context).textTheme.bodySmall),
        ),
        const Divider(height: 32),

        // ---------------- Pitch
        _sectionLabel(context, 'Pitch', 'Speed stays the same'),
        _FineControl(
          valueText:
              '${s.pitchSemitones > 0 ? '+' : ''}${s.pitchSemitones.toStringAsFixed(s.pitchSemitones % 1 == 0 ? 0 : 1)} st',
          value: s.pitchSemitones,
          min: -12,
          max: 12,
          step: 1,
          fineStep: 0.5,
          onChanged: (v) => s.pitchSemitones = v,
          onReset: () => s.pitchSemitones = 0,
          onEdit: () => _editNumber(context, 'Pitch in semitones (−12 – +12)',
              s.pitchSemitones, (v) => s.pitchSemitones = v),
        ),
        Text('×${s.pitchFactor.toStringAsFixed(2)} · 12 semitones = one octave',
            style: Theme.of(context).textTheme.bodySmall),
        const Divider(height: 32),

        // ---------------- Pauses
        _sectionLabel(context, 'Pauses', 'Extra silence added between parts'),
        Wrap(spacing: 8, children: [
          for (final pr in pausePresets)
            ChoiceChip(
              label: Text(pr.name),
              selected: s.activePausePreset == pr.name,
              onSelected: (_) => s.applyPausePreset(pr),
            ),
        ]),
        const SizedBox(height: 4),
        for (final k in PauseKind.values)
          Row(children: [
            SizedBox(width: 110, child: Text(k.label)),
            Expanded(
              child: Slider(
                value: s.pauseMs(k).toDouble().clamp(0, 5000),
                min: 0,
                max: k == PauseKind.chapter ? 5000 : 3000,
                divisions: k == PauseKind.chapter ? 100 : 60,
                onChanged: (v) => s.setPauseMs(k, v.round()),
              ),
            ),
            SizedBox(
                width: 64,
                child: Text('${s.pauseMs(k)} ms', textAlign: TextAlign.end)),
          ]),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Scale pauses with speed'),
          subtitle: const Text('At 2x speed, pauses are half as long'),
          value: s.scalePausesWithSpeed,
          onChanged: (v) => s.scalePausesWithSpeed = v,
        ),
        const Divider(height: 32),

        // ---------------- Neural voice (Voice store)
        _NeuralVoiceCard(onChanged: () => setState(() {})),
        const SizedBox(height: 16),
        // ---------------- Engine + voice
        _sectionLabel(context, 'Engine', 'Every TTS app installed on this phone'),
        if (_engines.isEmpty)
          const Text('No TTS engines found. Install Google Speech Services or another TTS app.')
        else
          DropdownButtonFormField<String>(
            key: ValueKey('engine-${s.engine ?? _defaultEngine}'),
            initialValue: s.engine ?? _defaultEngine,
            isExpanded: true,
            items: [
              for (final e in _engines)
                DropdownMenuItem(value: e, child: Text(_engineName(e))),
            ],
            onChanged: (e) {
              s.engine = e;
              s.voice = null;
              _loadVoices();
            },
          ),
        const SizedBox(height: 16),
        _sectionLabel(context, 'Voice', null),
        Wrap(spacing: 8, children: [
          FilterChip(
            label: const Text('Offline only'),
            selected: _offlineOnly,
            onSelected: (v) => setState(() => _offlineOnly = v),
          ),
          FilterChip(
            label: const Text('All languages'),
            selected: _allLanguages,
            onSelected: (v) => setState(() => _allLanguages = v),
          ),
        ]),
        if (_loadingVoices)
          const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()))
        else if (shown.isEmpty)
          Text(_voices.isEmpty
              ? 'This engine did not report any voices.'
              : 'No voices for "$lang". Turn on All languages.')
        else
          RadioGroup<String>(
            groupValue: s.voice ?? '',
            onChanged: (val) {
              s.voice = (val == null || val.isEmpty) ? null : val;
              // Picking a phone voice switches away from a neural voice.
              s.neuralVoice = null;
              if (s.voice != null) _preview();
            },
            child: Column(children: [
              const RadioListTile<String>(
                contentPadding: EdgeInsets.zero,
                value: '',
                title: Text('Automatic (match book language)'),
              ),
              for (final v in shown)
                RadioListTile<String>(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: v.key,
                  title:
                      Text(v.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
            ]),
          ),
        const SizedBox(height: 8),
        Text('Coming next: effects and voice profiles.',
            style: Theme.of(context).textTheme.bodySmall),
      ],
    );
  }

  String _engineName(String pkg) => switch (pkg) {
        'com.google.android.tts' => 'Google Speech Services',
        'com.samsung.SMT' => 'Samsung TTS',
        'com.github.olga_yakovleva.rhvoice.android' => 'RHVoice',
        'com.reecedunn.espeak' || 'com.googlecode.eyesfree.espeak' => 'eSpeak',
        _ => pkg,
      };

  Widget _sectionLabel(BuildContext context, String title, String? sub) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          if (sub != null) ...[
            const SizedBox(width: 8),
            Flexible(
                child: Text(sub,
                    style: Theme.of(context).textTheme.bodySmall,
                    overflow: TextOverflow.ellipsis)),
          ],
        ]),
      );

  Future<void> _editNumber(BuildContext context, String title, double current,
      ValueChanged<double> onSet) async {
    final ctrl = TextEditingController(text: current.toString());
    final v = await showDialog<double>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType:
              const TextInputType.numberWithOptions(decimal: true, signed: true),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () =>
                  Navigator.pop(context, double.tryParse(ctrl.text.trim())),
              child: const Text('Set')),
        ],
      ),
    );
    if (v != null) onSet(v);
  }
}

/// − value + with a slider. Tap ± = [step]; hold ± = repeat [fineStep].
class _FineControl extends StatefulWidget {
  final String valueText;
  final double value, min, max, step, fineStep;
  final ValueChanged<double> onChanged;
  final VoidCallback onReset;
  final VoidCallback onEdit;

  const _FineControl({
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    required this.step,
    required this.fineStep,
    required this.onChanged,
    required this.onReset,
    required this.onEdit,
  });

  @override
  State<_FineControl> createState() => _FineControlState();
}

class _FineControlState extends State<_FineControl> {
  Timer? _repeat;
  late double _current = widget.value;

  @override
  void didUpdateWidget(covariant _FineControl old) {
    super.didUpdateWidget(old);
    _current = widget.value;
  }

  @override
  void dispose() {
    _repeat?.cancel();
    super.dispose();
  }

  void _bump(double delta) {
    _current = (_current + delta).clamp(widget.min, widget.max);
    widget.onChanged(_current);
  }

  Widget _button(IconData icon, int dir) => GestureDetector(
        onLongPressStart: (_) {
          _repeat?.cancel();
          _bump(dir * widget.fineStep);
          _repeat = Timer.periodic(const Duration(milliseconds: 110),
              (_) => _bump(dir * widget.fineStep));
        },
        onLongPressEnd: (_) => _repeat?.cancel(),
        onLongPressCancel: () => _repeat?.cancel(),
        child: IconButton.outlined(
          icon: Icon(icon),
          onPressed: () => _bump(dir * widget.step),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Row(children: [
      _button(Icons.remove, -1),
      GestureDetector(
        onTap: widget.onEdit,
        onDoubleTap: widget.onReset,
        child: SizedBox(
          width: 86,
          child: Text(widget.valueText,
              textAlign: TextAlign.center,
              style: Theme.of(context)
                  .textTheme
                  .headlineSmall
                  ?.copyWith(fontWeight: FontWeight.w500)),
        ),
      ),
      _button(Icons.add, 1),
      Expanded(
        child: Slider(
          value: widget.value.clamp(widget.min, widget.max),
          min: widget.min,
          max: widget.max,
          divisions: ((widget.max - widget.min) / widget.fineStep).round(),
          onChanged: widget.onChanged,
        ),
      ),
    ]);
  }
}

/// Shows the neural voice in use and opens the Voice store.
class _NeuralVoiceCard extends StatelessWidget {
  final VoidCallback onChanged;
  const _NeuralVoiceCard({required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final vm = context.watch<VoiceManager>();
    final s = context.watch<AppSettings>();
    final scheme = Theme.of(context).colorScheme;
    final v = vm.activeVoice;
    return Card(
      margin: EdgeInsets.zero,
      color: scheme.primary.withValues(alpha: 0.10),
      child: ListTile(
        leading: Icon(Icons.graphic_eq, color: scheme.primary),
        title: Text(v == null
            ? 'Natural offline voices'
            : 'Neural voice: ${v.name} · ${v.engineLabel}'),
        subtitle: Text(v == null
            ? 'More natural offline voices. Preview free, download what you like.'
            : '${v.accent} · ${v.genderLabel}. Phone voices below are not used.'),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (v != null)
            IconButton(
              tooltip: 'Use phone voice instead',
              icon: const Icon(Icons.close),
              onPressed: () {
                s.neuralVoice = null;
                onChanged();
              },
            ),
          const Icon(Icons.chevron_right),
        ]),
        onTap: () async {
          await Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => const VoiceStoreScreen()));
          onChanged();
        },
      ),
    );
  }
}
