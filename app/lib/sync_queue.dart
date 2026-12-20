import 'dart:convert';

import 'api.dart';
import 'models.dart';

/// Small changes made on the device (where you got to, hearts, video↔page
/// links) that must reach the server later. A newer change to the same thing
/// replaces the older one, so only the last state is sent.
class SyncQueue {
  SyncQueue(this.api);

  final Api api;

  static const _prefKey = 'sync_queue';
  static bool _flushing = false;

  List<Map<String, dynamic>> _read() {
    final raw = api.prefs.getString(_prefKey);
    if (raw == null) return [];
    return [
      for (final op in jsonDecode(raw) as List) op as Map<String, dynamic>,
    ];
  }

  Future<void> _write(List<Map<String, dynamic>> queue) => queue.isEmpty
      ? api.prefs.remove(_prefKey)
      : api.prefs.setString(_prefKey, jsonEncode(queue));

  /// The waiting change for [key], if any.
  Map<String, dynamic>? pending(String key) {
    for (final op in _read()) {
      if (op['key'] == key) return op;
    }
    return null;
  }

  /// Keeps the change, then tries to send everything in the background.
  Future<void> put(String key, String method, String path,
      [Object? body]) async {
    final queue = _read()..removeWhere((op) => op['key'] == key);
    queue.add({'key': key, 'method': method, 'path': path, 'body': body});
    await _write(queue);
    flush().ignore();
  }

  /// Sends what is waiting, oldest first. Stops quietly when the server can't
  /// be reached. Returns true when nothing is left.
  Future<bool> flush() async {
    if (_flushing) return false;
    _flushing = true;
    try {
      while (true) {
        final queue = _read();
        if (queue.isEmpty) return true;
        final op = queue.first;
        try {
          await api.call(op['method'] as String, op['path'] as String,
              op['body'], const Duration(seconds: 8));
        } on ApiException catch (e) {
          // 0: offline mode. 401: signed out. Both mean "try again later".
          if (e.status == 0 || e.status == 401) return false;
          // Other errors (a lesson that is gone) will not fix themselves.
        } catch (_) {
          return false;
        }
        // If it changed while sending, the newer change stays queued.
        final now = _read();
        final at = now.indexWhere((o) =>
            o['key'] == op['key'] &&
            jsonEncode(o['body']) == jsonEncode(op['body']));
        if (at >= 0) now.removeAt(at);
        await _write(now);
      }
    } finally {
      _flushing = false;
    }
  }

  static String favouriteKey(String lessonId) => 'fav:$lessonId';
  static String linkKey(String lessonId, String mediaId) =>
      'link:$lessonId:$mediaId';

  /// Puts changes that haven't reached the server yet on top of a lesson, so
  /// what you did offline shows even though the saved copy is older.
  void applyTo(Lesson lesson) {
    final queue = _read();
    final byKey = {for (final op in queue) op['key'] as String: op};
    final heart = byKey[favouriteKey(lesson.id)];
    if (heart != null) lesson.favourite = heart['method'] == 'PUT';
    for (final item in lesson.items) {
      final progress = byKey['progress:${item.id}'];
      final position = (progress?['body'] as Map?)?['position'] as num?;
      if (position != null) item.progress = position.toDouble();
      final link = byKey[linkKey(lesson.id, item.id)];
      if (link == null) continue;
      final body = link['body'] as Map?;
      if (link['method'] == 'DELETE' || body == null) {
        lesson.links.remove(item.id);
      } else {
        lesson.links[item.id] = PageLink(
            mediaId: item.id,
            documentId: body['document_id'] as String,
            page: body['page'] as int);
      }
    }
  }

  /// Same for the library list: hearts changed offline.
  void applyToSummaries(Iterable<LessonSummary> lessons) {
    final queue = {for (final op in _read()) op['key'] as String: op};
    for (final lesson in lessons) {
      final heart = queue[favouriteKey(lesson.id)];
      if (heart != null) lesson.favourite = heart['method'] == 'PUT';
    }
  }
}
