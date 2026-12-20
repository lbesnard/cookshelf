// Offline downloads need a file system, so the web build gets a stub.
export 'offline_stub.dart' if (dart.library.io) 'offline_io.dart';
