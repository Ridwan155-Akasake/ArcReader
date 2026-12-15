/// English neural voices offered in the Voice store.
///
/// Models are sherpa-onnx's ready-to-run packages (GitHub release
/// "tts-models", no account needed). Previews stream the official sample
/// clips, so trying a voice downloads nothing. Before a public release,
/// re-check each Piper voice's model-card license (some datasets are
/// non-commercial); Kokoro weights are Apache-2.0.
library;

enum VoiceKind { piper, kokoro }

/// One download (a .tar.bz2 that unpacks to a folder of the same name).
class VoicePack {
  final String id;
  final VoiceKind kind;
  final int sizeMb;
  const VoicePack(this.id, this.kind, this.sizeMb);

  String get githubUrl =>
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/$id.tar.bz2';
}

class CatalogVoice {
  final String id;
  final String name;

  /// 'US' or 'UK'.
  final String accent;

  /// 'F', 'M' or '' (mixed / unsure).
  final String gender;
  final String quality;
  final VoicePack pack;

  /// Speaker id inside the model (Kokoro has 11 voices in one model).
  final int sid;
  final String previewUrl;
  const CatalogVoice({
    required this.id,
    required this.name,
    required this.accent,
    required this.gender,
    required this.quality,
    required this.pack,
    this.sid = 0,
    required this.previewUrl,
  });

  String get engineLabel => pack.kind == VoiceKind.kokoro ? 'Kokoro' : 'Piper';
  String get genderLabel => switch (gender) { 'F' => 'Female', 'M' => 'Male', _ => 'Mixed' };
}

const kokoroPack = VoicePack('kokoro-int8-en-v0_19', VoiceKind.kokoro, 103);

const _kokoroNames = <(String, String, String, String)>[
  // (speaker name, display, accent, gender) — sid = index
  ('af', 'Kokoro', 'US', 'F'),
  ('af_bella', 'Bella', 'US', 'F'),
  ('af_nicole', 'Nicole', 'US', 'F'),
  ('af_sarah', 'Sarah', 'US', 'F'),
  ('af_sky', 'Sky', 'US', 'F'),
  ('am_adam', 'Adam', 'US', 'M'),
  ('am_michael', 'Michael', 'US', 'M'),
  ('bf_emma', 'Emma', 'UK', 'F'),
  ('bf_isabella', 'Isabella', 'UK', 'F'),
  ('bm_george', 'George', 'UK', 'M'),
  ('bm_lewis', 'Lewis', 'UK', 'M'),
];

final kokoroVoices = <CatalogVoice>[
  for (var i = 0; i < _kokoroNames.length; i++)
    CatalogVoice(
      id: 'kokoro:${_kokoroNames[i].$1}',
      name: _kokoroNames[i].$2,
      accent: _kokoroNames[i].$3,
      gender: _kokoroNames[i].$4,
      quality: 'natural',
      pack: kokoroPack,
      sid: i,
      previewUrl:
          'https://k2-fsa.github.io/sherpa/_static/kokoro-en-v0_19/sid/$i-${_kokoroNames[i].$1}.wav',
    ),
];

// (locale-name-quality, display, gender, int8 size MB)
const _piper = <(String, String, String, int)>[
  ('en_US-amy-medium', 'Amy', 'F', 21),
  ('en_US-lessac-medium', 'Lessac', 'F', 21),
  ('en_US-lessac-high', 'Lessac (high)', 'F', 35),
  ('en_US-ryan-medium', 'Ryan', 'M', 21),
  ('en_US-ryan-high', 'Ryan (high)', 'M', 34),
  ('en_US-ljspeech-high', 'Linda (LJ)', 'F', 34),
  ('en_US-hfc_female-medium', 'HFC Female', 'F', 21),
  ('en_US-hfc_male-medium', 'HFC Male', 'M', 21),
  ('en_US-joe-medium', 'Joe', 'M', 21),
  ('en_US-john-medium', 'John', 'M', 21),
  ('en_US-kristin-medium', 'Kristin', 'F', 21),
  ('en_US-norman-medium', 'Norman', 'M', 21),
  ('en_US-bryce-medium', 'Bryce', 'M', 21),
  ('en_US-sam-medium', 'Sam', '', 21),
  ('en_US-kusal-medium', 'Kusal', 'M', 21),
  ('en_US-libritts_r-medium', 'LibriTTS', '', 23),
  ('en_US-danny-low', 'Danny', 'M', 21),
  ('en_US-kathleen-low', 'Kathleen', 'F', 21),
  ('en_US-reza_ibrahim-medium', 'Reza', 'M', 21),
  ('en_GB-alan-medium', 'Alan', 'M', 21),
  ('en_GB-alba-medium', 'Alba', 'F', 21),
  ('en_GB-aru-medium', 'Aru', '', 23),
  ('en_GB-cori-high', 'Cori (high)', 'F', 35),
  ('en_GB-jenny_dioco-medium', 'Jenny', 'F', 21),
  ('en_GB-northern_english_male-medium', 'Northern Male', 'M', 21),
  ('en_GB-semaine-medium', 'Semaine', '', 23),
  ('en_GB-vctk-medium', 'VCTK', '', 23),
];

final piperVoices = <CatalogVoice>[
  for (final (key, name, gender, mb) in _piper)
    () {
      final parts = key.split('-'); // en_US, amy, medium
      final loc = parts[0];
      final speaker = parts.sublist(1, parts.length - 1).join('-');
      final quality = parts.last;
      return CatalogVoice(
        id: 'piper:$key',
        name: name,
        accent: loc == 'en_GB' ? 'UK' : 'US',
        gender: gender,
        quality: quality,
        pack: VoicePack('vits-piper-$key-int8', VoiceKind.piper, mb),
        previewUrl:
            'https://rhasspy.github.io/piper-samples/samples/en/$loc/$speaker/$quality/speaker_0.mp3',
      );
    }(),
];

List<CatalogVoice> get allCatalogVoices => [...kokoroVoices, ...piperVoices];

CatalogVoice? catalogVoice(String? id) {
  if (id == null) return null;
  for (final v in allCatalogVoices) {
    if (v.id == id) return v;
  }
  return null;
}
