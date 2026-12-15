# ArcReader — Roadmap

Own TTS reader app, inspired by the *functionality* of @Voice Aloud Reader (Hyperionics). Original name, UI, code and assets — the APK in this folder is a reference for behaviour only, never decompiled or copied.

## Stack (decided 2026-12-06)

| Concern | Choice | Why |
|---|---|---|
| Framework | **Flutter** (Android first) | Already installed; iOS/Windows possible later |
| System voices | `flutter_tts` | Lists Android engines + voices, speed/pitch, word-progress callbacks, synthesize-to-file |
| Offline neural voices | `sherpa_onnx` + Piper / Kokoro models | Free, on-device, downloadable voice packs |
| Background + lock screen | `audio_service` + `just_audio` | Media notification, headset buttons, keeps playing screen-off |
| Local library DB | `drift` (SQLite) | Typed queries, migrations |
| EPUB | `epubx` | Chapters + TOC |
| PDF text | `pdfrx` (pdfium, MIT) | Text extraction, no commercial-license strings |
| Web articles | Mozilla Readability.js in headless `flutter_inappwebview` | Same extractor Firefox Reader View uses |
| Share-to-app | `receive_sharing_intent` | Share URLs/text/files from any app |
| File import | `file_picker` | |

## Architecture

```mermaid
flowchart LR
  subgraph Import
    A[Share sheet / URL] --> X[Extractors]
    B[File picker: TXT EPUB PDF] --> X
  end
  X --> L[(Library DB<br/>drift/SQLite)]
  L --> S[Segmenter<br/>sentences + dialog tags]
  S --> P[Pronunciation rules]
  P --> E{TtsEngine interface}
  E --> E1[SystemTts<br/>flutter_tts]
  E --> E2[NeuralTts<br/>sherpa-onnx]
  E --> E3[RemoteTts<br/>OpenAI-compatible server]
  E --> Q[PlaybackController<br/>audio_service]
  Q --> UI[Reader UI<br/>sentence highlight]
  Q --> N[Lock screen / headset]
  Q --> R[Exporter<br/>WAV/MP3/M4B]
```

Key idea: every voice source implements one `TtsEngine` interface (`speak(segment, voice)`, `synthesizeToFile`, `listVoices`). Playback, highlighting, dialog voices and export never care which engine is underneath, so cloud/AI voices later = one new class.

## UI direction — Moon+ Reader-style (decided 2026-12-06)

Look and feel modeled on Moon+ Reader's *layout patterns* (a full ebook reader UI), with Voice Aloud Reader's TTS power underneath. Own icons, theme names, artwork — no copied assets.

**Library ("Shelf")**
- Cover grid (default) / list / shelf-style views; cover size slider.
- Tabs: Recent · Favorites · Authors · Tags · Folders · Collections · Online (OPDS catalogs).
- Auto-extract covers (EPUB/PDF first page); generated cover for TXT/web (title on colored card).
- Search, sort (recent, title, author, progress), long-press multi-select.
- Progress ring + "listening" badge on each cover.

**Reader screen**
- Full-screen text, tap center → **reader bar** (top: back, title, TOC, search, bookmark; bottom: progress slider, chapter, theme, font, TTS).
- Configurable **tap zones** (left/right/top/bottom/center → next, prev, menu, TTS play, bookmark…).
- Gestures: left-edge swipe = brightness, right-edge = font size or TTS speed, pinch = font size.
- Modes: paged with flip animations (slide / curl / fade / none) **or** continuous scroll; auto-scroll (by pixel/line/page, live speed).
- Status line: time, battery, chapter, page x/y, % — toggle each.
- Volume keys turn pages (optional).

**Themes & typography**
- Day / Night / Sepia / AMOLED + user-made themes (text color, background color or image).
- Fonts incl. user .ttf/.otf, OpenDyslexic; size, line spacing, margins, justify, hyphenation, paragraph indent, bold.
- Eye care: blue-light tint, dim below system minimum.

**TTS inside the reader (our edge over Moon+)**
- Mini player floats over the text while speaking: play/pause, ±sentence, speed, voice, sleep timer.
- Sentence highlight + auto page-turn following speech; swipe up/down while speaking = prev/next sentence.
- Expand to full "Now Listening" screen (cover, chapter list, voice settings).

**Annotations & navigation**
- Highlights (colors), notes, bookmarks; export to Markdown/JSON.
- TOC drawer, in-book search, dictionary/translate on long-press.

**Sync** — own ArcReader server on the homelab (see "Server side").

Flutter pieces: custom `TextPainter` paginator, `screen_brightness`, `battery_plus`, page-turn animations hand-built (`page_flip` package as reference), `wakelock_plus`.

## Voice Studio — speed, pitch, and voices with flair (decided 2026-12-06)

### One audio pipeline for every engine
Every engine renders sentences to audio (PCM / file), one or two sentences ahead, and everything plays through **one player**. That gives identical speed/pitch/effects for every voice, gapless playback, and export for free.

```mermaid
flowchart LR
  T[Sentence queue] --> E1[System TTS<br/>synthesizeToFile]
  T --> E2[Piper / Kokoro<br/>sherpa-onnx]
  T --> E3[AI server<br/>later]
  E1 --> B[Audio buffer<br/>1-2 sentences ahead]
  E2 --> B
  E3 --> B
  B --> D[DSP chain<br/>speed + pitch, EQ, reverb, loudness]
  D --> P[just_audio player<br/>+ audio_service]
  D --> X[Export WAV/MP3/M4B]
```

Trade-off: system engines lose word-by-word highlight in this mode (sentence highlight stays). Keep a "direct mode" toggle that uses `flutter_tts.speak()` for word highlight with system voices.

### Speed and pitch (user is particular about this)
- **Independent** speed and pitch: change speed without chipmunk voice, change pitch without changing speed (Sonic time-stretch via ExoPlayer `PlaybackParameters` / just_audio `setSpeed` + `setPitch`).
- Range: speed **0.25x–4.0x**, pitch **0.5–2.0** (shown in semitones too, −12 to +12).
- Fine steps: **0.05x** default, long-press ± = 0.01x; tap value to type exact number; double-tap = reset to 1.0.
- Preset chips: 0.8 · 1.0 · 1.25 · 1.5 · 2.0 (editable).
- Scope: global → per voice → per book → per dialog/narration (pitch offset for dialog voice).
- Live preview while dragging (speaks a sample sentence, no restart of the book).
- **Pause control** (original app: not documented — gap to beat). Pipeline inserts exact silence, so it works with every engine:
  - Separate sliders (ms): comma/semicolon · sentence end (. ! ?) · paragraph · heading · scene break (`***`, `<hr>`) · chapter · narration↔dialog switch.
  - Trim engine's own leading/trailing silence first so the slider is the real gap.
  - Option: scale pauses with speed (2x speed → half pauses) or keep fixed.
  - Presets: Tight · Natural · Relaxed · Study (long pauses), saved in voice profiles.
- Smart extras: auto-slow for long/complex sentences, "speed ramp" (start slower, ease up over first minutes).
- Gestures: right-edge swipe while speaking = speed; headset long-press = speed up.

### Going beyond the Google voice list
1. **More system engines** — app lists every installed Android TTS engine, not just Google: Samsung TTS, RHVoice (free), eSpeak NG (huge language list, robotic), Acapela/Cerence (paid), Sherpa-onnx TTS engine app. Engine picker + per-engine voice list with previews.
2. **Built-in neural voices (offline, free)** — Piper (100+ voices, ~40 languages) and Kokoro (natural, ~50 voices, several languages) via sherpa-onnx. Voice store screen: filter by language/gender/quality/size, preview before download.
3. **Flair**
   - **Voice effects (DSP)**: warmth/bass/treble EQ, room/hall reverb, loudness boost, "radio", "intimate/close-mic" presets. EQ + loudness via just_audio Android effects; reverb via a small DSP step.
   - **Voice blending (experiment)**: Kokoro voices are style vectors → mix two voices (e.g. 60% A + 40% B) into a custom voice. Needs custom work on the voices file; prototype in P2b.
   - **Voice profiles**: named presets = engine + voice + speed + pitch + effects + blend ("Cozy bedtime", "Fast study", "Deep narrator"). One tap switch, assignable per book.
   - **Narrator + dialog cast**: narrator profile + dialog profile (rule-based quotes, no AI).
4. **Later with AI server (P5)**: expressive/emotional voices, voice cloning from a sample, per-character voices via AI speaker detection.

## Server side — homelab, HQ-style (decided 2026-12-06)

Same pattern as the HQ app: **Next.js + Prisma**, Docker Compose stack on the Kali homelab, **own postgres:18**, backups, exposed through the existing `cloudflared-ridwansharif` tunnel (e.g. `reader.ridwansharif.com`). The phone app stays **offline-first** — it reads and speaks with no server; the server syncs and stores.

```mermaid
flowchart LR
  subgraph Phone
    A[ArcReader app<br/>local SQLite = works offline]
  end
  subgraph Kali homelab - Docker Compose
    API[arcreader-server<br/>Next.js API + web library]
    DB[(postgres:18)]
    F[/book files volume/]
    API --> DB
    API --> F
  end
  GPU[AI voice node<br/>later: GPU PC / other box]
  A <-->|sync over Cloudflare tunnel| API
  API -.->|P5: proxy TTS| GPU
```

Server jobs:
- **Sync**: reading position, bookmarks, highlights/notes, collections/tags, voice profiles, pronunciation dictionary, settings. Last-write-wins per record with timestamps.
- **Library storage**: upload EPUBs from phone or web page, download to other devices; cover thumbnails.
- **OPDS feed** so the app (or any reader) can browse the homelab library.
- **Web page**: browse library, upload books, see stats (minutes listened, books finished).
- Later: **AI voice proxy** to a GPU machine (the Kali box CPU is too weak for neural TTS); optional Calibre import.
- Auth: single-user API token first (like HQ solo use), multi-user later if ever shared.

Open: own postgres:18 container (HQ style) vs tenant on the homelab Postgres 18 platform — decide at S1.

## Phases

### P0 — Setup
- `flutter create`, git init, folder structure (`lib/features/{library,reader,player,voices,import}`), lints.

### EPUB is the primary format (user, 2026-12-06)
- **Own renderer**: `epubx` unpacks → XHTML parsed with `html` package → Flutter text spans + images → `TextPainter` paginator. Full control over pagination, themes, sentence highlight and TTS sync (a WebView renderer would fight all of that).
- Publisher CSS mostly ignored by default (user theme wins); "publisher formatting" toggle for tables/poetry/special layouts.
- Metadata → shelf: title, author, **series + index** (Calibre `calibre:series`), cover, language (auto-picks voice language).
- TOC from EPUB3 nav / EPUB2 NCX → TOC drawer; progress per chapter + whole book.
- TTS-aware parsing: footnotes/endnotes as popups and skippable in speech, skip image captions/page-list markers optional, read headings with a pause, drop caps & small-caps handled.
- Images inline (tap to zoom), skipped by TTS.
- Later: EPUB3 **media overlays** (pre-recorded read-along audio), Calibre content server via OPDS (homelab), write reading position back into Calibre-compatible metadata.
- Test set: a few public-domain EPUBs (Standard Ebooks / Project Gutenberg) with footnotes, images, poetry, nested TOC.

### P1 — MVP: core reader + local library
- Shelf screen (Moon+-style): cover grid/list, Recent/Favorites/Authors/**Series**/Tags tabs, progress ring, sort/search.
- Import: **EPUB first** (file picker, folder scan, share sheet), then TXT. PDF + web URL + paste moved to P1b.
- Reader: paged + scroll modes, reader bar on center tap, tap zones, brightness swipe, Day/Night/Sepia themes, font/size/spacing/margins, TOC drawer.
- **Sentence highlight** synced to speech, auto page-turn, tap sentence to jump, floating mini player.
- Player: play/pause, prev/next sentence, speed, pitch, voice + engine picker.
- Background playback, lock-screen + headset controls.
- Resume exact position per document.
- Sleep timer: minutes, end of chapter, fade-out (weak in the original).

### S1 — Homelab server (after P1 works on the phone)
- `server/` folder: Next.js + Prisma + postgres:18 compose, API token auth.
- Sync endpoints + book upload/download + OPDS; app gets "Connect to server" setting.
- Deploy to Kali (guide-first), tunnel hostname, backups.

### P2 — Voice Studio + offline neural voices
- Unified audio pipeline (render-ahead buffer → DSP → just_audio), direct-mode toggle.
- Full speed/pitch control spec (see Voice Studio).
- All installed engines listed; sherpa-onnx engine; voice store (download/delete Piper + Kokoro, filter, preview).
- Voice profiles + effects (EQ, reverb, loudness).
- P2b experiment: Kokoro voice blending.

### P3 — Voice power features (no AI needed)
- **Dialog voice**: regex finds quoted speech → dialog voice; rest → narrator voice.
- Per-book voice profile (engine, voice, speed, dialog voice).
- **Visual pronunciation dictionary**: simple "word → say as" list, regex mode for power users, import/export JSON (original is regex-only).
- Text cleanup rules: skip URLs, citations [1], page numbers, headers.

### P4 — Listening workflow
- Reading list / queue with autoplay to next item.
- Bookmarks + highlights, reading history, stats (time listened).
- **Export to audio**: WAV/MP3 + chaptered **M4B audiobook** (gap in the original).

### P5 — AI voices (when AI server is up)
- `RemoteTts` engine for OpenAI-compatible `/v1/audio/speech` (Kokoro-FastAPI, openedai-speech, etc.) on homelab.
- Optional AI speaker attribution → per-character voices.
- Optional cloud voices with own API key (off by default — no recurring cost).

### P6 — Extras
- On-device OCR (camera/photos → text) via ML Kit.
- Sync via WebDAV/Syncthing to homelab (instead of Dropbox lock-in).
- Translation / bilingual reading, dictionary lookup.
- Android Auto, home-screen widget, dyslexia font + themes.

## Feature reference
Full feature breakdown of the original app (from hyperionics.com, 2026-12-06): formats, TTS, playback, text processing, export, free vs premium ($20 one-time), and its weak spots. Summary in `CLAUDE.md` → "Gaps to beat".
