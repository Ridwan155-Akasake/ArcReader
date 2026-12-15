import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Files opened from other apps ("Open with ArcReader" in a file manager).
/// Native side (arc_native plugin) copies the content:// file to cache and
/// hands over {path, name}.
class OpenWith {
  static const _ch = MethodChannel('arcreader/open');

  /// Calls [onFile] for the file the app was launched with and for every
  /// file opened while it runs.
  static Future<void> listen(
      Future<void> Function(String path, String name) onFile) async {
    String? lastPath;
    DateTime? lastAt;
    Future<void> handle(Object? args) async {
      if (args is! Map) return;
      final path = args['path'] as String?;
      if (path == null) return;
      // Cold start can deliver the same file twice (push + takeOpen).
      final now = DateTime.now();
      if (path == lastPath && lastAt != null && now.difference(lastAt!) < const Duration(seconds: 5)) {
        return;
      }
      lastPath = path;
      lastAt = now;
      await onFile(path, (args['name'] as String?) ?? path.split('/').last);
    }

    _ch.setMethodCallHandler((call) async {
      if (call.method == 'open') await handle(call.arguments);
    });
    try {
      await handle(await _ch.invokeMethod<Object?>('takeOpen'));
    } catch (e) {
      debugPrint('open-with: $e');
    }
  }
}
