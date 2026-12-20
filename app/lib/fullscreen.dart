// The browser has a real full screen API; on Android we hide the system bars.
export 'fullscreen_io.dart' if (dart.library.js_interop) 'fullscreen_web.dart';
