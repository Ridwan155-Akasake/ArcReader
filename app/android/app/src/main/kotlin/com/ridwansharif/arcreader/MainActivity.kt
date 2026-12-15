package com.ridwansharif.arcreader

import com.ryanheise.audioservice.AudioServiceActivity

/**
 * AudioServiceActivity shares one Flutter engine with the media service, so
 * reading keeps going when the activity is closed or the screen is off.
 * Native helpers (wake lock, silent track, widget bridge, volume watcher)
 * live in the internal plugin `packages/arc_native`, attached to every engine.
 */
class MainActivity : AudioServiceActivity()
