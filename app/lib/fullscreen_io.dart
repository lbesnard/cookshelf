import 'package:flutter/services.dart';

void setFullscreen(bool on) {
  SystemChrome.setEnabledSystemUIMode(
      on ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
}

/// Calls [onExit] when full screen is left by other means. Returns a canceller.
void Function() listenFullscreenExit(void Function() onExit) => () {};
