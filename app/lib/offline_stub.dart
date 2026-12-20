import 'package:flutter/widgets.dart';
import 'package:video_player/video_player.dart';

import 'api.dart';
import 'models.dart';

class Offline {
  Offline(Api api);

  bool get supported => false;
  Set<String> get lessonIds => const {};
  Lesson? lesson(String id) => null;
  String? filePath(String lessonId, String itemId) => null;
  int? fileSize(String lessonId, String itemId) => null;
  int lessonSize(String lessonId) => 0;
  String? coverPath(String lessonId) => null;
  Future<void> ensureCover(String lessonId) async {}
  Future<void> recover() async {}
  Future<List<ReadyDownload>> readyDownloads() async => const [];
  Future<void> declineReady(ReadyDownload ready) async {}

  String get storage => 'internal';
  Future<Object?> externalRoot() async => null;

  Future<void> moveStorage(String target, void Function(String) onStatus) async =>
      throw UnsupportedError('No local files on the web');

  Future<void> download(Lesson lesson, void Function(String) onStatus,
          {String? quality, Set<String>? only}) async =>
      throw UnsupportedError('Offline use needs the Android app');

  Future<void> removeFiles(String lessonId, Set<String> itemIds) async {}
  Future<void> remove(String lessonId) async {}

  ImageProvider fileImage(String path) =>
      throw UnsupportedError('No local files on the web');

  VideoPlayerController fileController(String path) =>
      throw UnsupportedError('No local files on the web');
}
