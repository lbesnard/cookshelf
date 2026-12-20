import 'package:flutter/material.dart';

import '../api.dart';
import '../bookmark_sync.dart';
import '../favourite_pages.dart';
import '../models.dart';

/// Asks for a short name. Returns null if cancelled.
Future<String?> askName(BuildContext context,
    {required String title,
    String initial = '',
    String? hint,
    String action = 'Save',
    TextInputType? keyboard}) {
  final name = TextEditingController(text: initial)
    ..selection = TextSelection(baseOffset: 0, extentOffset: initial.length);
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: name,
        autofocus: true,
        keyboardType: keyboard,
        decoration: InputDecoration(hintText: hint),
        onSubmitted: (v) => Navigator.pop(context, v),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton(
            onPressed: () => Navigator.pop(context, name.text),
            child: Text(action)),
      ],
    ),
  );
}

/// The user's bookmarks in one PDF. A bookmark's `start` is its page number.
class PageBookmarks {
  PageBookmarks(
      this.api, this.lessonId, this.lessonTitle, this.itemId, this.onChanged)
      : store = BookmarkStore(api),
        hearts = FavouritePages(api) {
    all = store.read(itemId);
  }

  final Api api;
  final String lessonId;
  final String lessonTitle;
  final String itemId;
  final VoidCallback onChanged;
  final BookmarkStore store;
  final FavouritePages hearts;
  List<Chapter> all = [];

  bool has(int page) => all.any((b) => b.start.round() == page);

  /// Shows what is on the device at once, then catches up with the server.
  Future<void> load() async {
    all = await store.refresh(itemId);
    onChanged();
  }

  /// Saved on the device first, so it works offline; sent in the background.
  Future<void> _change(Future<List<Chapter>> Function() change) async {
    all = await change();
    onChanged();
    if (await store.flush()) await load();
  }

  /// Asks for an optional name, then bookmarks [page].
  Future<void> add(BuildContext context, int page) async {
    final name = await askName(context,
        title: 'Bookmark page $page', hint: 'Name (optional)');
    if (name == null) return;
    await _change(() => store.add(
        itemId, page, name.trim().isEmpty ? 'Page $page' : name.trim()));
  }

  void show(BuildContext context, int page, ValueChanged<int> onGo) {
    showModalBottomSheet<void>(
      context: context,
      builder: (sheet) => StatefulBuilder(
        builder: (sheet, redraw) => ListView(
        children: [
          ListTile(
            leading: const Icon(Icons.add),
            title: Text('Bookmark page $page (B)'),
            onTap: () {
              Navigator.pop(sheet);
              add(context, page);
            },
          ),
          for (final mark in all)
            ListTile(
              leading: Text('p. ${mark.start.round()}'),
              title: Text(mark.title),
              onTap: () {
                Navigator.pop(sheet);
                onGo(mark.start.round());
              },
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: hearts.has(itemId, mark.start.round())
                        ? 'Remove from favourite pages'
                        : 'Favourite page: open it from the home screen',
                    icon: hearts.has(itemId, mark.start.round())
                        ? const Icon(Icons.favorite, color: Colors.redAccent)
                        : const Icon(Icons.favorite_border),
                    onPressed: () async {
                      await hearts.toggle(FavouritePage(
                          lessonId: lessonId,
                          lessonTitle: lessonTitle,
                          itemId: itemId,
                          page: mark.start.round(),
                          title: mark.title));
                      redraw(() {});
                    },
                  ),
                  IconButton(
                    tooltip: 'Rename bookmark',
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: () async {
                      Navigator.pop(sheet);
                      final name = await askName(context,
                          title: 'Rename bookmark', initial: mark.title);
                      if (name == null ||
                          name.trim().isEmpty ||
                          !context.mounted) {
                        return;
                      }
                      await hearts.rename(itemId, mark.start.round(), name.trim());
                      await _change(() =>
                          store.rename(itemId, mark.bookmarkId!, name.trim()));
                    },
                  ),
                  IconButton(
                    tooltip: 'Delete bookmark',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () {
                      Navigator.pop(sheet);
                      hearts.remove(itemId, mark.start.round());
                      _change(() => store.remove(itemId, mark.bookmarkId!));
                    },
                  ),
                ],
              ),
            ),
        ],
      ),
      ),
    );
  }
}
