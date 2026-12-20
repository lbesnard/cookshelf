import 'dart:js_interop';

import 'package:web/web.dart' as web;

void setFullscreen(bool on) {
  // iPhone Safari has no page full screen: the app still hides its own bars.
  try {
    if (on) {
      web.document.documentElement?.requestFullscreen().toDart.ignore();
    } else if (web.document.fullscreenElement != null) {
      web.document.exitFullscreen().toDart.ignore();
    }
  } catch (_) {}
}

/// Calls [onExit] when full screen is left with Esc. Returns a canceller.
void Function() listenFullscreenExit(void Function() onExit) {
  final listener = ((web.Event _) {
    if (web.document.fullscreenElement == null) onExit();
  }).toJS;
  web.document.addEventListener('fullscreenchange', listener);
  return () => web.document.removeEventListener('fullscreenchange', listener);
}
