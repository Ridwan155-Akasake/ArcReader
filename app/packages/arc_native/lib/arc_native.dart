/// ArcReader's Android-side helpers (wake lock, silent media-button keeper,
/// home-screen widget bridge, volume watcher). Dart talks to them through
/// the `arcreader/background` and `arcreader/widget` method channels.
/// Being a plugin means Flutter attaches it to every engine automatically,
/// however the app process was started (activity, widget, media service).
library;
