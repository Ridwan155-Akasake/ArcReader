# ArcReader

> 🟡 **Alpha.** Tested on an emulator and my own phone. Still changing fast.
> Part of the [LifeQuest ecosystem](https://github.com/Ridwan155-Akasake/LifeQuest/blob/main/docs/ecosystem/README.md).

An Android ebook reader built around **listening**. Import EPUBs, then read along while it
reads aloud. It highlights each sentence as it's spoken and keeps playing in the background, with
the screen off. Voices run on-device, with no account, no cloud and no subscription.

<p>
  <img src="docs/screenshots/20261206_135458.jpg" width="200" alt="Shelf">
  <img src="docs/screenshots/20261206_135610.jpg" width="200" alt="Reader">
  <img src="docs/screenshots/20261206_135944.jpg" width="200" alt="Voice settings">
  <img src="docs/screenshots/20261206_142142.jpg" width="200" alt="Reader theme">
</p>

## Features

**Library**
- Cover-grid shelf: Recent, All, Favorites, Authors, Series, with search and sort
- Folder import with automatic series detection
- "Continue" card and a now-playing bar that follows you around the app

**Reader**
- Own EPUB parser: table of contents, internal links with a Back chip, footnotes, scene breaks,
  book CSS (italics, bold, small caps, alignment)
- Bookmarks, 4-colour highlights with notes, swipe-in drawer for Contents / Bookmarks / Highlights
- Themes (Day, Sepia, Mint, Night, Ocean, AMOLED), font, spacing, margins, tap zones, brightness edge
- Time-left estimate learned from your actual listening speed

**Listening**
- Sentence highlight and auto-follow; double-tap any sentence to read from there
- Background playback with lock-screen and headset controls; pauses for calls, resumes after
- Sleep timer (minutes or end of chapter, with fade-out)
- Voice studio: speed 0.25–4×, pitch, pause lengths, presets
- **Offline neural voices:** download Piper and Kokoro voices in-app, run with
  [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx). Includes a custom English phonemizer, so
  no words are skipped silently

## Architecture

```mermaid
flowchart LR
  F[EPUB / folder import] --> P[EPUB parser]
  P --> DB[(drift / SQLite<br/>books · bookmarks · highlights)]
  DB --> R[Reader UI]
  R --> S[Sentence splitter]
  S --> E{TtsEngine}
  E --> E1[System TTS]
  E --> E2[Neural TTS<br/>sherpa-onnx isolate]
  E --> E3[Remote TTS<br/>planned: homelab GPU]
  E --> A[audio_service<br/>lock screen · headset]
```

Every voice source implements one `TtsEngine` interface, so adding a new voice provider (for
example, a self-hosted AI voice server) is one new class.

## Stack

Flutter (Android) · drift/SQLite · flutter_tts · sherpa-onnx (Piper, Kokoro) · audio_service ·
just_audio · Kotlin platform channel (wake lock, media-button session)

## Roadmap

- Reading-progress sync between phone and tablet (homelab API or Syncthing)
- PDF, TXT and web-article import
- Audiobook export (WAV / MP3 / M4B)
- Remote AI voices served from the homelab GPU node

Full roadmap: [`ROADMAP.md`](ROADMAP.md)

## Build

```powershell
cd app
flutter pub get
flutter build apk --release --target-platform android-arm64
```

## Credits

- Voices: Piper and Kokoro models via sherpa-onnx (Apache-2.0). Each Piper voice has its own
  license on its model card.
- Feature inspiration: popular Android TTS readers. ArcReader's code, UI and assets are original.
- App icon: ARCNIR mark on an audiobook illustration (original artist credit to be added).
