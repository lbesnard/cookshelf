import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'api.dart';
import 'fetcher.dart';
import 'models.dart';

/// Books saved on the device. The index lives in preferences, so it
/// survives app updates just like the files do.
class Offline {
  Offline(this.api, {Fetcher? fetcher}) : _fetcher = fetcher ?? Fetcher();

  final Api api;
  final Fetcher _fetcher;
  static const _prefix = 'offline.';

  /// Files handed to the downloader and not yet recorded as saved.
  static const _pendingPrefix = 'pending.';

  Map<String, Map<String, dynamic>> get _pending => {
        for (final key in api.prefs.getKeys())
          if (key.startsWith(_pendingPrefix))
            key.substring(_pendingPrefix.length):
                jsonDecode(api.prefs.getString(key)!) as Map<String, dynamic>,
      };

  /// Records files that finished downloading while the app was closed.
  Future<void> recover() async {
    for (final MapEntry(key: id, value: pending) in _pending.entries) {
      final path = pending['path'] as String;
      if (File(path).existsSync()) {
        await _record(
            Book.fromJson(pending['book'] as Map<String, dynamic>),
            pending['item'] as String,
            path);
      } else if (await _fetcher.isActive(id)) {
        continue;
      }
      await api.prefs.remove('$_pendingPrefix$id');
    }
  }

  Future<void> _cancelPending(String bookId, [Set<String>? itemIds]) async {
    final ids = [
      for (final MapEntry(key: id, value: pending) in _pending.entries)
        if ((pending['book'] as Map)['id'] == bookId &&
            (itemIds == null || itemIds.contains(pending['item'])))
          id,
    ];
    await _fetcher.cancel(ids);
    for (final id in ids) {
      await api.prefs.remove('$_pendingPrefix$id');
    }
  }

  bool get supported => true;

  Set<String> get bookIds => api.prefs
      .getKeys()
      .where((k) => k.startsWith(_prefix))
      .map((k) => k.substring(_prefix.length))
      .toSet();

  Map<String, dynamic>? _entry(String id) {
    final raw = api.prefs.getString('$_prefix$id');
    return raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
  }

  Book? book(String id) {
    final entry = _entry(id);
    return entry == null
        ? null
        : Book.fromJson(entry['book'] as Map<String, dynamic>);
  }

  String? filePath(String bookId, String itemId) {
    final path = (_entry(bookId)?['files'] as Map?)?[itemId] as String?;
    return path != null && File(path).existsSync() ? path : null;
  }

  /// Bytes the file takes on this device, or null if it is not downloaded.
  int? fileSize(String bookId, String itemId) {
    final path = filePath(bookId, itemId);
    return path == null ? null : File(path).lengthSync();
  }

  /// Bytes the whole book takes on this device.
  int bookSize(String bookId) {
    final entry = _entry(bookId);
    if (entry == null) return 0;
    final paths = [
      ...(entry['files'] as Map? ?? const {}).values,
      if (entry['cover'] != null) entry['cover'],
    ];
    var total = 0;
    for (final path in paths) {
      final file = File(path as String);
      if (file.existsSync()) total += file.lengthSync();
    }
    return total;
  }

  /// The saved cover picture, if the book is downloaded and had one.
  String? coverPath(String bookId) {
    final path = _entry(bookId)?['cover'] as String?;
    return path != null && File(path).existsSync() ? path : null;
  }

  /// Saves the cover of a downloaded book (also those downloaded before
  /// covers were kept). Needs the server; quietly does nothing without it.
  Future<void> ensureCover(String bookId) async {
    final entry = _entry(bookId);
    if (entry == null || coverPath(bookId) != null || api.offlineMode) return;
    try {
      final response = await http.Client()
          .get(api.coverUri(bookId))
          .timeout(const Duration(seconds: 8));
      if (response.statusCode == 200) {
        final folder = await _folder(bookId);
        await folder.create(recursive: true);
        final file = File('${folder.path}/cover.jpg');
        await file.writeAsBytes(response.bodyBytes);
        // Read again: files may have been added or deleted while we waited.
        final current = _entry(bookId);
        if (current == null) return;
        current['cover'] = file.path;
        await api.prefs.setString('$_prefix$bookId', jsonEncode(current));
      }
    } catch (_) {
      // Offline, or still being rendered: next time.
    }
  }

  static const _storageKey = 'offline_storage';

  /// Whether downloads go to the 'internal' storage (the default) or to
  /// 'external' storage, such as an SD card.
  String get storage =>
      api.prefs.getString(_storageKey) == 'external' ? 'external' : 'internal';

  Future<Directory> _internalRoot() => getApplicationDocumentsDirectory();

  /// App folder on external storage. Prefers a removable card to the
  /// device's shared storage. Null when the device has neither.
  Future<Directory?> externalRoot() async {
    try {
      final dirs = await getExternalStorageDirectories();
      if (dirs == null || dirs.isEmpty) return null;
      return dirs.length > 1 ? dirs.last : dirs.first;
    } catch (_) {
      return null;
    }
  }

  Future<Directory> _root() async {
    if (storage == 'external') {
      final external = await externalRoot();
      if (external != null) return external;
    }
    return _internalRoot();
  }

  Future<Directory> _folder(String bookId) async {
    final root = await _root();
    return Directory('${root.path}/books/$bookId');
  }

  /// Moves every downloaded book to [target] ('internal' or 'external')
  /// and makes it the place for new downloads. Nothing is deleted from the
  /// old place until the copy is complete, so a failure loses nothing.
  Future<void> moveStorage(String target, void Function(String) onStatus) async {
    if (target == storage) return;
    await recover();
    if (_pending.isNotEmpty) {
      throw StateError('Wait for the downloads to finish first');
    }
    final from = await _root();
    final to = target == 'external' ? await externalRoot() : await _internalRoot();
    if (to == null) throw StateError('No external storage found');
    final source = Directory('${from.path}/books');
    final destination = Directory('${to.path}/books');
    if (source.path == destination.path) {
      await api.prefs.setString(_storageKey, target);
      return;
    }
    final ids = bookIds.toList();
    final copied = <String>[];
    try {
      for (var n = 0; n < ids.length; n++) {
        onStatus('Moving book ${n + 1}/${ids.length}…');
        final old = Directory('${source.path}/${ids[n]}');
        if (!old.existsSync()) continue;
        await _copyFolder(old, Directory('${destination.path}/${ids[n]}'));
        copied.add(ids[n]);
      }
    } catch (_) {
      // Put things back as they were.
      for (final id in copied) {
        final partial = Directory('${destination.path}/$id');
        if (partial.existsSync()) await partial.delete(recursive: true);
      }
      rethrow;
    }
    // Point the saved books at their new files.
    for (final id in ids) {
      final entry = _entry(id);
      if (entry == null) continue;
      String? moved(String? path) => path != null &&
              path.startsWith('${source.path}/')
          ? '${destination.path}${path.substring(source.path.length)}'
          : path;
      final files = entry['files'] as Map?;
      if (files != null) {
        entry['files'] = {
          for (final e in files.entries) e.key: moved(e.value as String?),
        };
      }
      if (entry['cover'] != null) entry['cover'] = moved(entry['cover'] as String?);
      await api.prefs.setString('$_prefix$id', jsonEncode(entry));
    }
    await api.prefs.setString(_storageKey, target);
    onStatus('Cleaning up…');
    for (final id in copied) {
      final old = Directory('${source.path}/$id');
      if (old.existsSync()) await old.delete(recursive: true);
    }
  }

  Future<void> _copyFolder(Directory from, Directory to) async {
    await to.create(recursive: true);
    await for (final entity in from.list(followLinks: false)) {
      final name = entity.path.substring(from.path.length + 1);
      if (entity is File) {
        final partial = File('${to.path}/$name.moving');
        await entity.copy(partial.path);
        await partial.rename('${to.path}/$name');
      } else if (entity is Directory) {
        await _copyFolder(entity, Directory('${to.path}/$name'));
      }
    }
  }

  /// Downloads the files of [book] that are not on the device yet, or only
  /// those of them whose id is in [only]. Files already saved are kept.
  ///
  /// Each file is handed to the downloader at once, without waiting for the
  /// others: on Android they then carry on while the app is in the background.
  Future<void> download(Book book, void Function(String) onStatus,
      {Set<String>? only}) async {
    final folder = await _folder(book.id);
    await folder.create(recursive: true);
    await recover();
    final wanted = book.items
        .where((i) =>
            i.isDownloadable &&
            (only == null || only.contains(i.id)) &&
            filePath(book.id, i.id) == null)
        .toList();
    final percents = <String, int>{};
    var done = 0;
    void report() {
      if (percents.isEmpty) return;
      // By size, or a small file next to a large one would count as half.
      var got = 0, total = 0;
      for (final item in wanted) {
        final size = item.size ?? 1;
        got += size * (percents[item.id] ?? 0);
        total += size;
      }
      onStatus(
          'Téléchargement $done/${wanted.length}… ${got ~/ (total == 0 ? 1 : total)} %');
    }

    Future<void> one(BookItem item) async {
      final target = File('${folder.path}/${item.id}.${item.extension}');
      final id = '${book.id}.${item.id}';
      if (!target.existsSync()) {
        await api.prefs.setString(
            '$_pendingPrefix$id',
            jsonEncode({
              'book': book.toJson(),
              'item': item.id,
              'path': target.path,
            }));
        percents[item.id] = 0;
        report();
        try {
          await _fetcher.fetch(id, api.fileUri(item.id), target,
              title: '${book.title} · ${item.title}', onPercent: (percent) {
            percents[item.id] = percent;
            report();
          });
        } catch (_) {
          await api.prefs.remove('$_pendingPrefix$id');
          rethrow;
        }
      }
      // Recorded file by file, so a failure elsewhere keeps what has arrived.
      await _record(book, item.id, target.path);
      await api.prefs.remove('$_pendingPrefix$id');
      percents[item.id] = 100;
      done++;
      report();
    }

    // Lets every file finish or fail before reporting the first failure.
    await Future.wait(wanted.map(one));
    await ensureCover(book.id);
  }

  Future<void> _record(Book book, String itemId, String path) async {
    final entry = _entry(book.id) ?? <String, dynamic>{};
    entry['book'] = book.toJson();
    entry['files'] = {...entry['files'] as Map? ?? const {}, itemId: path};
    await api.prefs.setString('$_prefix${book.id}', jsonEncode(entry));
  }

  /// Deletes some of a book's files from the device. Deleting the last one
  /// removes the book from the downloads altogether.
  Future<void> removeFiles(String bookId, Set<String> itemIds) async {
    await _cancelPending(bookId, itemIds);
    final entry = _entry(bookId);
    if (entry == null) return;
    final files = Map<String, dynamic>.from(entry['files'] as Map? ?? const {});
    for (final id in itemIds) {
      final path = files[id] as String?;
      if (path != null && File(path).existsSync()) await File(path).delete();
      files.remove(id);
    }
    if (!files.values.any((path) => File(path as String).existsSync())) {
      return remove(bookId);
    }
    entry['files'] = files;
    await api.prefs.setString('$_prefix$bookId', jsonEncode(entry));
  }

  Future<void> remove(String bookId) async {
    await _cancelPending(bookId);
    final folder = await _folder(bookId);
    if (folder.existsSync()) await folder.delete(recursive: true);
    await api.prefs.remove('$_prefix$bookId');
  }

  ImageProvider fileImage(String path) => FileImage(File(path));

  Future<Uint8List> readBytes(String path) => File(path).readAsBytes();
}
