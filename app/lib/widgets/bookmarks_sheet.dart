import 'package:flutter/material.dart';

import '../bookmark_sync.dart';

/// Asks for the name and note of a bookmark. Null if cancelled.
Future<({String title, String note})?> askBookmark(BuildContext context,
    {required String title, String note = '', required String heading}) async {
  final name = TextEditingController(text: title);
  final comment = TextEditingController(text: note);
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(heading),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: name,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Nom de la recette'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: comment,
            maxLines: 3,
            decoration: const InputDecoration(
                labelText: 'Note (facultatif)', hintText: 'moins de sucre…'),
          ),
        ],
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Annuler')),
        FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Enregistrer')),
      ],
    ),
  );
  if (ok != true || name.text.trim().isEmpty) return null;
  return (title: name.text.trim(), note: comment.text.trim());
}

/// The bookmarks of one file. Pops with the page to go to, if one is tapped.
Future<void> showBookmarksSheet(BuildContext context, BookmarkStore store,
    String itemId, int currentPage, ValueChanged<int> onGo,
    VoidCallback onChanged) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheet) => StatefulBuilder(builder: (sheet, redraw) {
      final marks = store.read(itemId);
      return SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.bookmark_add_outlined),
                title: Text('Ajouter un marque-page page $currentPage'),
                onTap: () async {
                  final made = await askBookmark(sheet,
                      title: 'Page $currentPage', heading: 'Nouveau marque-page');
                  if (made == null) return;
                  await store.add(itemId, currentPage, made.title, made.note);
                  onChanged();
                  redraw(() {});
                },
              ),
              if (marks.isEmpty)
                const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('Aucun marque-page dans ce livre.')),
              for (final m in marks)
                ListTile(
                  leading: const Icon(Icons.bookmark, color: Colors.redAccent),
                  title: Text(m.title),
                  subtitle: Text(m.note.isEmpty
                      ? 'page ${m.page}'
                      : 'page ${m.page} · ${m.note}'),
                  onTap: () {
                    Navigator.pop(sheet);
                    onGo(m.page);
                  },
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Modifier',
                        icon: const Icon(Icons.edit_outlined),
                        onPressed: () async {
                          final changed = await askBookmark(sheet,
                              title: m.title,
                              note: m.note,
                              heading: 'Modifier le marque-page');
                          if (changed == null || m.id == null) return;
                          await store.edit(
                              itemId, m.id!, changed.title, changed.note);
                          onChanged();
                          redraw(() {});
                        },
                      ),
                      IconButton(
                        tooltip: 'Supprimer',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () async {
                          if (m.id == null) return;
                          await store.remove(itemId, m.id!);
                          onChanged();
                          redraw(() {});
                        },
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      );
    }),
  );
}
