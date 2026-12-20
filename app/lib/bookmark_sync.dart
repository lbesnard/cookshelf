import 'dart:convert';

import 'api.dart';
import 'models.dart';

/// PDF bookmarks kept on the device, so they show and can be changed with no
/// server. Changes made offline are queued and sent when the server is back.
///
/// A bookmark made offline has a negative temporary id until the server gives
/// it a real one.
class BookmarkStore {
  BookmarkStore(this.api);

  final Api api;

  static bool _flushing = false;

  String _key(String itemId) => 'bookmarks_$itemId';
  static const _queueKey = 'bookmark_queue';

  List<Chapter> read(String itemId) {
    final raw = api.prefs.getString(_key(itemId));
    if (raw == null) return [];
    return [
      for (final b in jsonDecode(raw) as List)
        Chapter.fromJson(b as Map<String, dynamic>),
    ];
  }

  Future<void> _write(String itemId, List<Chapter> marks) =>
      api.prefs.setString(
          _key(itemId),
          jsonEncode([
            for (final b in marks)
              {'id': b.bookmarkId, 'start': b.start, 'title': b.title},
          ]));

  List<Map<String, dynamic>> _queue() {
    final raw = api.prefs.getString(_queueKey);
    if (raw == null) return [];
    return [
      for (final op in jsonDecode(raw) as List) op as Map<String, dynamic>,
    ];
  }

  Future<void> _saveQueue(List<Map<String, dynamic>> queue) => queue.isEmpty
      ? api.prefs.remove(_queueKey)
      : api.prefs.setString(_queueKey, jsonEncode(queue));

  bool hasPending(String itemId) => _queue().any((op) => op['item'] == itemId);

  int _tempId() {
    final next = (api.prefs.getInt('bookmark_temp') ?? 0) - 1;
    api.prefs.setInt('bookmark_temp', next);
    return next;
  }

  Future<List<Chapter>> add(String itemId, int page, String title) async {
    final id = _tempId();
    final marks = [
      ...read(itemId),
      Chapter(start: page.toDouble(), title: title, bookmarkId: id),
    ]..sort((a, b) => a.start.compareTo(b.start));
    await _write(itemId, marks);
    await _saveQueue([
      ..._queue(),
      {'op': 'add', 'item': itemId, 'id': id, 'start': page, 'title': title},
    ]);
    return marks;
  }

  Future<List<Chapter>> rename(String itemId, int id, String title) async {
    final marks = [
      for (final b in read(itemId))
        b.bookmarkId == id
            ? Chapter(start: b.start, title: title, bookmarkId: id)
            : b,
    ];
    await _write(itemId, marks);
    await _saveQueue([
      ..._queue(),
      {'op': 'rename', 'item': itemId, 'id': id, 'title': title},
    ]);
    return marks;
  }

  Future<List<Chapter>> remove(String itemId, int id) async {
    final marks = read(itemId).where((b) => b.bookmarkId != id).toList();
    await _write(itemId, marks);
    await _saveQueue([
      ..._queue(),
      {'op': 'delete', 'item': itemId, 'id': id},
    ]);
    return marks;
  }

  /// Sends the queued changes. Stops quietly if the server can't be reached.
  /// Returns true when nothing is left waiting.
  Future<bool> flush() async {
    if (_flushing) return false;
    _flushing = true;
    try {
      var queue = _queue();
      while (queue.isNotEmpty) {
        final op = queue.first;
        final id = op['id'] as int;
        try {
          if (op['op'] == 'add') {
            final made = await api.call(
                'POST',
                '/items/${op['item']}/bookmarks',
                {'start': op['start'], 'title': op['title']},
                _quick) as Map;
            await _replaceId(op['item'] as String, id, made['id'] as int);
          } else if (id > 0 && op['op'] == 'rename') {
            await api.call(
                'PUT', '/bookmarks/$id', {'title': op['title']}, _quick);
          } else if (id > 0) {
            await api.call('DELETE', '/bookmarks/$id', null, _quick);
          }
        } on ApiException catch (e) {
          // 401: not signed in, try later. Other errors won't fix themselves.
          if (e.status == 401 || e.status == 0) return false;
        } catch (_) {
          return false;
        }
        queue = _queue()..removeAt(0);
        await _saveQueue(queue);
      }
      return true;
    } finally {
      _flushing = false;
    }
  }

  static const _quick = Duration(seconds: 8);

  /// Swaps a temporary id for the server's in the list and the queue.
  Future<void> _replaceId(String itemId, int temp, int real) async {
    await _write(itemId, [
      for (final b in read(itemId))
        b.bookmarkId == temp
            ? Chapter(start: b.start, title: b.title, bookmarkId: real)
            : b,
    ]);
    final queue = _queue();
    for (final op in queue) {
      if (op['id'] == temp) op['id'] = real;
    }
    await _saveQueue(queue);
  }

  /// Fetches the server's bookmarks for one PDF and keeps them. Anything
  /// still waiting to be sent wins, so the list never flickers back.
  Future<List<Chapter>> refresh(String itemId) async {
    await flush();
    if (hasPending(itemId)) return read(itemId);
    try {
      final info = await api.call('GET', '/items/$itemId', null, _quick) as Map;
      final marks = [
        for (final b in info['bookmarks'] as List)
          Chapter.fromJson(b as Map<String, dynamic>),
      ];
      await _write(itemId, marks);
      return marks;
    } catch (_) {
      return read(itemId);
    }
  }

  /// In the background: send what's waiting, then refresh the PDFs of the
  /// downloaded lessons so their bookmarks are there offline.
  Future<void> syncDownloaded(Iterable<Lesson> lessons) async {
    if (!await flush()) return;
    for (final lesson in lessons) {
      for (final item in lesson.items.where((i) => i.kind == 'pdf')) {
        await refresh(item.id);
      }
    }
  }
}
