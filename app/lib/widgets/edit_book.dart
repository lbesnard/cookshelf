import 'package:flutter/material.dart';

import '../api.dart';
import '../models.dart';
import 'dialogs.dart';

/// What the user chose in the edit dialog.
typedef BookEdit = ({String title, String author, List<String> tags});

/// Name and tags of a book. Only an admin can change the name; tags are open
/// to everyone and shared. Saves to the server and returns what is now true,
/// or null when cancelled or when saving failed (a message is shown then).
Future<BookEdit?> editBook(
  BuildContext context,
  Api api, {
  required String bookId,
  required String title,
  required String author,
  required List<String> tags,
}) async {
  List<String> known = const [];
  try {
    final list = await api.call('GET', '/tags') as List;
    known = [for (final t in list) (t as Map)['tag'] as String];
  } catch (_) {
    // Suggestions are a convenience.
  }
  if (!context.mounted) return null;
  final wanted = await showDialog<BookEdit>(
    context: context,
    builder: (_) => _EditBookDialog(
      canRename: api.isAdmin,
      title: title,
      author: author,
      tags: tags,
      known: known,
    ),
  );
  if (wanted == null || !context.mounted) return null;
  try {
    var result = (title: title, author: author, tags: tags);
    if (api.isAdmin &&
        (wanted.title != title || wanted.author != author) &&
        wanted.title.isNotEmpty) {
      final reply = await api.call('PUT', '/books/$bookId/name',
          {'title': wanted.title, 'author': wanted.author}) as Map;
      result = (
        title: reply['title'] as String,
        author: reply['author'] as String,
        tags: result.tags
      );
    }
    if (!sameTags(wanted.tags, tags)) {
      final reply = await api
          .call('PUT', '/books/$bookId/tags', {'tags': wanted.tags}) as Map;
      result = (
        title: result.title,
        author: result.author,
        tags: List<String>.from(reply['tags'] as List)
      );
    }
    return result;
  } catch (e) {
    if (context.mounted) showMessage(context, '$e');
    return null;
  }
}

bool sameTags(List<String> a, List<String> b) =>
    a.length == b.length && a.toSet().containsAll(b);

/// "  Glace  " -> "glace", the way the server stores it.
String cleanTag(String text) =>
    text.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

class _EditBookDialog extends StatefulWidget {
  const _EditBookDialog({
    required this.canRename,
    required this.title,
    required this.author,
    required this.tags,
    required this.known,
  });

  final bool canRename;
  final String title;
  final String author;
  final List<String> tags;
  final List<String> known;

  @override
  State<_EditBookDialog> createState() => _EditBookDialogState();
}

class _EditBookDialogState extends State<_EditBookDialog> {
  late final _title = TextEditingController(text: widget.title);
  late final _author = TextEditingController(text: widget.author);
  final _typed = TextEditingController();
  late final List<String> _tags = [...widget.tags];

  void _add(String text) {
    // "glace, chocolat" adds both.
    for (final part in text.split(',')) {
      final tag = cleanTag(part);
      if (tag.isNotEmpty && !_tags.contains(tag)) _tags.add(tag);
    }
    setState(_typed.clear);
  }

  void _save() {
    _add(_typed.text);
    Navigator.pop(context, (
      title: _title.text.trim(),
      author: _author.text.trim(),
      tags: _tags,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final typed = fold(_typed.text.trim());
    final suggestions = [
      for (final t in widget.known)
        if (!_tags.contains(t) && (typed.isEmpty || fold(t).contains(typed))) t
    ].take(12).toList();
    return AlertDialog(
      title: const Text('Modifier le livre'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _title,
                enabled: widget.canRename,
                decoration: InputDecoration(
                  labelText: 'Titre',
                  helperText: widget.canRename
                      ? null
                      : 'Seul un administrateur peut renommer',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _author,
                enabled: widget.canRename,
                decoration:
                    const InputDecoration(labelText: 'Auteur (facultatif)'),
              ),
              const SizedBox(height: 20),
              Text('Étiquettes', style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 8),
              if (_tags.isNotEmpty)
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final tag in _tags)
                      InputChip(
                        label: Text(tag),
                        onDeleted: () => setState(() => _tags.remove(tag)),
                      ),
                  ],
                ),
              TextField(
                controller: _typed,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(
                  hintText: 'Ajouter : glace, chocolat…',
                ),
                onChanged: (v) {
                  if (v.endsWith(',')) {
                    _add(v);
                  } else {
                    setState(() {});
                  }
                },
                onSubmitted: _add,
              ),
              if (suggestions.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(typed.isEmpty ? 'Déjà utilisées' : 'Suggestions',
                    style: Theme.of(context).textTheme.bodySmall),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final tag in suggestions)
                      ActionChip(
                        label: Text(tag),
                        onPressed: () => _add(tag),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Annuler')),
        FilledButton(onPressed: _save, child: const Text('Enregistrer')),
      ],
    );
  }
}
