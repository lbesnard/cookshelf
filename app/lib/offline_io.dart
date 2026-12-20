import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import 'api.dart';
import 'fetcher.dart';
import 'models.dart';

/// Lessons saved on the device. The index lives in preferences, so it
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
            Lesson.fromJson(pending['lesson'] as Map<String, dynamic>),
            pending['item'] as String,
            path);
      } else if (await _fetcher.isActive(id)) {
        continue;
      }
      await api.prefs.remove('$_pendingPrefix$id');
    }
  }

  /// Downloads waiting for the server to convert a file. Kept on disk, so the
  /// app can offer the file later if it is closed before the server is done.
  static const _awaitingPrefix = 'awaiting.';

  /// Those this run of the app is still waiting for itself.
  final _waiting = <String>{};

  Map<String, Map<String, dynamic>> get _awaiting => {
        for (final key in api.prefs.getKeys())
          if (key.startsWith(_awaitingPrefix))
            key: jsonDecode(api.prefs.getString(key)!) as Map<String, dynamic>,
      };

  String _awaitingKey(String lessonId, String itemId) =>
      '$_awaitingPrefix$lessonId.$itemId';

  static String _query(String? quality) =>
      quality == null ? '' : '?quality=$quality';

  /// Converted files that are ready and that nothing is about to download.
  Future<List<ReadyDownload>> readyDownloads() async {
    final ready = <(String, String?), ReadyDownload>{};
    for (final MapEntry(:key, value: saved) in _awaiting.entries) {
      if (_waiting.contains(key)) continue;
      final lesson = Lesson.fromJson(saved['lesson'] as Map<String, dynamic>);
      final item =
          lesson.items.where((i) => i.id == saved['item']).firstOrNull;
      if (item == null || filePath(lesson.id, item.id) != null) {
        await api.prefs.remove(key);
        continue;
      }
      final quality = saved['quality'] as String?;
      try {
        final status = await api.call(
            'GET', '/items/${item.id}/prepare${_query(quality)}') as Map;
        if (status['state'] == 'failed') await api.prefs.remove(key);
        if (status['state'] != 'ready') continue;
      } catch (_) {
        continue; // No server right now: ask another time.
      }
      ready
          .putIfAbsent(
              (lesson.id, quality), () => ReadyDownload(lesson, quality, []))
          .items
          .add(item);
    }
    return ready.values.toList();
  }

  /// Deletes the converted files from the server's cache.
  Future<void> declineReady(ReadyDownload ready) async {
    for (final item in ready.items) {
      await api.call(
          'DELETE', '/items/${item.id}/prepare${_query(ready.quality)}');
      await api.prefs.remove(_awaitingKey(ready.lesson.id, item.id));
    }
  }

  Future<void> _forgetAwaiting(String lessonId, [Set<String>? itemIds]) async {
    for (final MapEntry(:key, value: saved) in _awaiting.entries) {
      if ((saved['lesson'] as Map)['id'] == lessonId &&
          (itemIds == null || itemIds.contains(saved['item']))) {
        await api.prefs.remove(key);
      }
    }
  }

  Future<void> _cancelPending(String lessonId, [Set<String>? itemIds]) async {
    final ids = [
      for (final MapEntry(key: id, value: pending) in _pending.entries)
        if ((pending['lesson'] as Map)['id'] == lessonId &&
            (itemIds == null || itemIds.contains(pending['item'])))
          id,
    ];
    await _fetcher.cancel(ids);
    for (final id in ids) {
      await api.prefs.remove('$_pendingPrefix$id');
    }
  }

  bool get supported => true;

  Set<String> get lessonIds => api.prefs
      .getKeys()
      .where((k) => k.startsWith(_prefix))
      .map((k) => k.substring(_prefix.length))
      .toSet();

  Map<String, dynamic>? _entry(String id) {
    final raw = api.prefs.getString('$_prefix$id');
    return raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
  }

  Lesson? lesson(String id) {
    final entry = _entry(id);
    return entry == null
        ? null
        : Lesson.fromJson(entry['lesson'] as Map<String, dynamic>);
  }

  String? filePath(String lessonId, String itemId) {
    final path = (_entry(lessonId)?['files'] as Map?)?[itemId] as String?;
    return path != null && File(path).existsSync() ? path : null;
  }

  /// Bytes the file takes on this device, or null if it is not downloaded.
  int? fileSize(String lessonId, String itemId) {
    final path = filePath(lessonId, itemId);
    return path == null ? null : File(path).lengthSync();
  }

  /// Bytes the whole lesson takes on this device.
  int lessonSize(String lessonId) {
    final entry = _entry(lessonId);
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

  /// The saved cover picture, if the lesson is downloaded and had one.
  String? coverPath(String lessonId) {
    final path = _entry(lessonId)?['cover'] as String?;
    return path != null && File(path).existsSync() ? path : null;
  }

  /// Saves the cover of a downloaded lesson (also those downloaded before
  /// covers were kept). Needs the server; quietly does nothing without it.
  Future<void> ensureCover(String lessonId) async {
    final entry = _entry(lessonId);
    if (entry == null || coverPath(lessonId) != null || api.offlineMode) return;
    try {
      final response = await http.Client()
          .get(api.coverUri(lessonId))
          .timeout(const Duration(seconds: 8));
      if (response.statusCode == 200) {
        final folder = await _folder(lessonId);
        await folder.create(recursive: true);
        final file = File('${folder.path}/cover.jpg');
        await file.writeAsBytes(response.bodyBytes);
        // Read again: files may have been added or deleted while we waited.
        final current = _entry(lessonId);
        if (current == null) return;
        current['cover'] = file.path;
        await api.prefs.setString('$_prefix$lessonId', jsonEncode(current));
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

  Future<Directory> _folder(String lessonId) async {
    final root = await _root();
    return Directory('${root.path}/lessons/$lessonId');
  }

  /// Moves every downloaded lesson to [target] ('internal' or 'external')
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
    final source = Directory('${from.path}/lessons');
    final destination = Directory('${to.path}/lessons');
    if (source.path == destination.path) {
      await api.prefs.setString(_storageKey, target);
      return;
    }
    final ids = lessonIds.toList();
    final copied = <String>[];
    try {
      for (var n = 0; n < ids.length; n++) {
        onStatus('Moving lesson ${n + 1}/${ids.length}…');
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
    // Point the saved lessons at their new files.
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

  /// Downloads the files of [lesson] that are not on the device yet, or only
  /// those of them whose id is in [only]. Files already saved are kept.
  ///
  /// Each file is handed to the downloader as soon as the server has it
  /// ready, without waiting for the others: on Android they then carry on
  /// while the app is in the background.
  ///
  /// [quality] ('720', '480' or '360') downloads smaller copies of the
  /// videos, converted by the server. Null keeps the originals.
  Future<void> download(Lesson lesson, void Function(String) onStatus,
      {String? quality, Set<String>? only}) async {
    final folder = await _folder(lesson.id);
    await folder.create(recursive: true);
    await recover();
    final wanted = lesson.items
        .where((i) =>
            i.isDownloadable &&
            (only == null || only.contains(i.id)) &&
            filePath(lesson.id, i.id) == null)
        .toList();
    final percents = <String, int>{};
    var done = 0;
    void report() {
      if (percents.isEmpty) return;
      // By size, or a small PDF next to a long video would count as half.
      var got = 0, total = 0;
      for (final item in wanted) {
        final size = item.size ?? 1;
        got += size * (percents[item.id] ?? 0);
        total += size;
      }
      onStatus('Downloading $done/${wanted.length}… ${got ~/ (total == 0 ? 1 : total)}%');
    }

    Future<void> one(LessonItem item) async {
      var extension = item.path.split('.').last.toLowerCase();
      final smaller = item.kind == 'video' ? quality : null;
      final awaiting = _awaitingKey(lesson.id, item.id);
      if (item.isMedia) {
        _waiting.add(awaiting);
        try {
          final converted = await _convert(item, smaller, onStatus,
              onWait: () => api.prefs.setString(
                  awaiting,
                  jsonEncode({
                    'lesson': lesson.toJson(),
                    'item': item.id,
                    'quality': smaller,
                  })));
          if (converted) extension = 'mp4';
        } on ConversionFailed {
          await api.prefs.remove(awaiting);
          rethrow;
        } finally {
          _waiting.remove(awaiting);
        }
      }
      await api.prefs.remove(awaiting);
      final suffix = smaller == null ? '' : '-$smaller';
      final target = File('${folder.path}/${item.id}$suffix.$extension');
      final id = '${lesson.id}.${item.id}$suffix';
      if (!target.existsSync()) {
        await api.prefs.setString(
            '$_pendingPrefix$id',
            jsonEncode({
              'lesson': lesson.toJson(),
              'item': item.id,
              'path': target.path,
            }));
        percents[item.id] = 0;
        report();
        try {
          await _fetcher.fetch(
              id, api.fileUri(item.id, quality: smaller), target,
              title: '${lesson.title} · ${item.title}', onPercent: (percent) {
            percents[item.id] = percent;
            report();
          });
        } catch (_) {
          await api.prefs.remove('$_pendingPrefix$id');
          rethrow;
        }
      }
      // Recorded file by file, so a failure elsewhere keeps what has arrived.
      await _record(lesson, item.id, target.path);
      await api.prefs.remove('$_pendingPrefix$id');
      percents[item.id] = 100;
      done++;
      report();
    }

    // Lets every file finish or fail before reporting the first failure.
    await Future.wait(wanted.map(one));
    await ensureCover(lesson.id);
  }

  /// Waits until the server has the file ready. Returns whether what it will
  /// send is a converted copy.
  Future<bool> _convert(
      LessonItem item, String? quality, void Function(String) onStatus,
      {required Future<void> Function() onWait}) async {
    var state = 'needed';
    if (quality == null) {
      final info = await api.call('GET', '/items/${item.id}') as Map;
      if (info['mode'] == 'direct') return false;
      state = (info['status'] as Map)['state'] as String;
    }
    final prepare = '/items/${item.id}/prepare${_query(quality)}';
    while (state != 'ready') {
      final status = await api.call('POST', prepare) as Map;
      state = status['state'] as String;
      if (state == 'failed') {
        throw ConversionFailed('Could not convert ${item.title}');
      }
      if (state != 'ready') {
        await onWait();
        onStatus('${item.title} · ${conversionText(status)}');
        await Future<void>.delayed(const Duration(seconds: 5));
      }
    }
    return true;
  }

  Future<void> _record(Lesson lesson, String itemId, String path) async {
    final entry = _entry(lesson.id) ?? <String, dynamic>{};
    entry['lesson'] = lesson.toJson();
    entry['files'] = {...entry['files'] as Map? ?? const {}, itemId: path};
    await api.prefs.setString('$_prefix${lesson.id}', jsonEncode(entry));
  }

  /// Deletes some of a lesson's files from the device. Deleting the last one
  /// removes the lesson from the downloads altogether.
  Future<void> removeFiles(String lessonId, Set<String> itemIds) async {
    await _cancelPending(lessonId, itemIds);
    await _forgetAwaiting(lessonId, itemIds);
    final entry = _entry(lessonId);
    if (entry == null) return;
    final files = Map<String, dynamic>.from(entry['files'] as Map? ?? const {});
    for (final id in itemIds) {
      final path = files[id] as String?;
      if (path != null && File(path).existsSync()) await File(path).delete();
      files.remove(id);
    }
    if (!files.values.any((path) => File(path as String).existsSync())) {
      return remove(lessonId);
    }
    entry['files'] = files;
    await api.prefs.setString('$_prefix$lessonId', jsonEncode(entry));
  }

  Future<void> remove(String lessonId) async {
    await _cancelPending(lessonId);
    await _forgetAwaiting(lessonId);
    final folder = await _folder(lessonId);
    if (folder.existsSync()) await folder.delete(recursive: true);
    await api.prefs.remove('$_prefix$lessonId');
  }

  ImageProvider fileImage(String path) => FileImage(File(path));

  VideoPlayerController fileController(String path) =>
      VideoPlayerController.file(File(path));
}
