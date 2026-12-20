import 'dart:convert';

import 'api.dart';
import 'models.dart';

/// Bookmarks (named pages) kept on the device, with the changes made offline
/// queued until the server can be reached.
///
/// A bookmark made offline gets a negative temporary id; the server's id
/// replaces it when the change is sent.
class BookmarkStore {
  BookmarkStore(this.api);

  final Api api;

  static bool _flushing = false;

  String _key(String itemId) => 'bookmarks_$itemId';
  static const _queueKey = 'bookmark_queue';
  static const _allKey = 'all_bookmarks';
  static const _quick = Duration(seconds: 8);

  List<PageMark> read(String itemId) {
    final raw = api.prefs.getString(_key(itemId));
    if (raw == null) return [];
    return [
      for (final b in jsonDecode(raw) as List)
        PageMark.fromJson(b as Map<String, dynamic>),
    ];
  }

  Future<void> _write(String itemId, List<PageMark> marks) =>
      api.prefs.setString(_key(itemId),
          jsonEncode([for (final b in marks) b.toJson()]));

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

  List<PageMark> _sorted(List<PageMark> marks) =>
      marks..sort((a, b) => a.page.compareTo(b.page));

  /// The bookmark on [page], if there is one.
  PageMark? on(String itemId, int page) =>
      read(itemId).where((m) => m.page == page).firstOrNull;

  Future<List<PageMark>> add(String itemId, int page, String title,
      [String note = '']) async {
    final id = _tempId();
    final marks = _sorted([
      ...read(itemId),
      PageMark(page: page, title: title, note: note, id: id, itemId: itemId),
    ]);
    await _write(itemId, marks);
    await _saveQueue([
      ..._queue(),
      {
        'op': 'add',
        'item': itemId,
        'id': id,
        'page': page,
        'title': title,
        'note': note,
      },
    ]);
    return marks;
  }

  Future<List<PageMark>> edit(
      String itemId, int id, String title, String note) async {
    final marks = [
      for (final b in read(itemId))
        b.id == id ? b.copyWith(title: title, note: note) : b,
    ];
    await _write(itemId, marks);
    await _saveQueue([
      ..._queue(),
      {'op': 'edit', 'item': itemId, 'id': id, 'title': title, 'note': note},
    ]);
    return marks;
  }

  Future<List<PageMark>> remove(String itemId, int id) async {
    final marks = read(itemId).where((b) => b.id != id).toList();
    await _write(itemId, marks);
    await _saveQueue([
      ..._queue(),
      {'op': 'delete', 'item': itemId, 'id': id},
    ]);
    return marks;
  }

  /// Sends the queued changes. False if the server could not be reached.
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
                {'page': op['page'], 'title': op['title'], 'note': op['note']},
                _quick) as Map;
            await _replaceId(op['item'] as String, id, made['id'] as int);
          } else if (id > 0 && op['op'] == 'edit') {
            await api.call('PUT', '/bookmarks/$id',
                {'title': op['title'], 'note': op['note']}, _quick);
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

  Future<void> _replaceId(String itemId, int temp, int real) async {
    await _write(itemId, [
      for (final b in read(itemId)) b.id == temp ? b.copyWith(id: real) : b,
    ]);
    final queue = _queue();
    for (final op in queue) {
      if (op['id'] == temp) op['id'] = real;
    }
    await _saveQueue(queue);
  }

  /// Fresh bookmarks of a file from the server, kept on the device. Falls
  /// back to what is saved when there is no server.
  Future<List<PageMark>> refresh(String itemId) async {
    await flush();
    if (hasPending(itemId)) return read(itemId);
    try {
      final info = await api.call('GET', '/items/$itemId', null, _quick) as Map;
      final marks = [
        for (final b in info['bookmarks'] as List)
          PageMark.fromJson({...(b as Map<String, dynamic>), 'item_id': itemId}),
      ];
      await _write(itemId, marks);
      return marks;
    } catch (_) {
      return read(itemId);
    }
  }

  /// Every bookmark of the user, newest first, for the "Mes recettes" list.
  /// The last list that arrived is kept for offline use.
  Future<({List<PageMark> marks, bool offline})> everything() async {
    await flush();
    try {
      final data = await api.call('GET', '/bookmarks', null, _quick) as List;
      await api.prefs.setString(_allKey, jsonEncode(data));
      return (marks: _parse(data), offline: false);
    } catch (_) {
      final saved = api.prefs.getString(_allKey);
      return (
        marks: saved == null ? <PageMark>[] : _parse(jsonDecode(saved) as List),
        offline: true,
      );
    }
  }

  List<PageMark> _parse(List<dynamic> data) => [
        for (final b in data) PageMark.fromJson(b as Map<String, dynamic>),
      ];

  /// Keeps the bookmarks of downloaded books up to date on the device.
  Future<void> syncDownloaded(Iterable<Book> books) async {
    if (!await flush()) return;
    for (final book in books) {
      for (final item in book.documents) {
        await refresh(item.id);
      }
    }
  }
}
