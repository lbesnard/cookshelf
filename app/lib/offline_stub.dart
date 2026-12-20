import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import 'api.dart';
import 'models.dart';

class Offline {
  Offline(Api api);

  bool get supported => false;
  Set<String> get bookIds => const {};
  Book? book(String id) => null;
  String? filePath(String bookId, String itemId) => null;
  int? fileSize(String bookId, String itemId) => null;
  int bookSize(String bookId) => 0;
  String? coverPath(String bookId) => null;
  Future<void> ensureCover(String bookId) async {}
  Future<void> recover() async {}

  String get storage => 'internal';
  Future<Object?> externalRoot() async => null;

  Future<void> moveStorage(String target, void Function(String) onStatus) async =>
      throw UnsupportedError('No local files on the web');

  Future<void> download(Book book, void Function(String) onStatus,
          {Set<String>? only}) async =>
      throw UnsupportedError('Offline use needs the Android app');

  Future<void> removeFiles(String bookId, Set<String> itemIds) async {}
  Future<void> remove(String bookId) async {}

  Future<Uint8List> readBytes(String path) async =>
      throw UnsupportedError('No local files on the web');

  ImageProvider fileImage(String path) =>
      throw UnsupportedError('No local files on the web');
}
