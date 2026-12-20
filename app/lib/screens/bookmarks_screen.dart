import 'package:flutter/material.dart';

import '../api.dart';
import '../bookmark_sync.dart';
import '../models.dart';
import '../widgets/bookmarks_sheet.dart';

/// "Mes recettes": every bookmarked page of every book. Pops with the
/// bookmark tapped.
class BookmarksScreen extends StatefulWidget {
  const BookmarksScreen({super.key, required this.api});

  final Api api;

  @override
  State<BookmarksScreen> createState() => _BookmarksScreenState();
}

class _BookmarksScreenState extends State<BookmarksScreen> {
  late final BookmarkStore _store = BookmarkStore(widget.api);
  List<PageMark>? _marks;
  bool _offline = false;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final result = await _store.everything();
    if (!mounted) return;
    setState(() {
      _marks = result.marks;
      _offline = result.offline;
    });
  }

  Future<void> _edit(PageMark m) async {
    final changed = await askBookmark(context,
        title: m.title, note: m.note, heading: 'Modifier le marque-page');
    if (changed == null || m.id == null) return;
    await _store.edit(m.itemId, m.id!, changed.title, changed.note);
    await _load();
  }

  Future<void> _delete(PageMark m) async {
    if (m.id == null) return;
    await _store.remove(m.itemId, m.id!);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final marks = _marks;
    final words = _query.toLowerCase().split(RegExp(r'\s+'))
      ..removeWhere((w) => w.isEmpty);
    final shown = [
      for (final m in marks ?? const <PageMark>[])
        if (words.every(
            '${m.title} ${m.note} ${m.bookTitle} ${m.bookAuthor}'.toLowerCase().contains))
          m,
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('Mes recettes')),
      body: marks == null
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                if (_offline)
                  const MaterialBanner(
                      content: Text('Hors ligne : dernière liste connue.'),
                      actions: [SizedBox.shrink()]),
                if (marks.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    child: TextField(
                      decoration: const InputDecoration(
                          prefixIcon: Icon(Icons.search),
                          hintText: 'Filtrer mes recettes…',
                          border: OutlineInputBorder(),
                          isDense: true),
                      onChanged: (v) => setState(() => _query = v),
                    ),
                  ),
                Expanded(
                  child: marks.isEmpty
                      ? const Center(
                          child: Padding(
                          padding: EdgeInsets.all(24),
                          child: Text(
                              'Aucun marque-page. Dans un livre, touchez l’icône de marque-page pour garder une recette.',
                              textAlign: TextAlign.center),
                        ))
                      : ListView(
                          children: [
                            for (final m in shown)
                              ListTile(
                                leading: const Icon(Icons.bookmark,
                                    color: Colors.redAccent),
                                title: Text(m.title),
                                subtitle: Text([
                                  m.bookTitle,
                                  'p. ${m.page}',
                                  if (m.note.isNotEmpty) m.note,
                                ].join(' · ')),
                                onTap: () => Navigator.pop(context, m),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                        tooltip: 'Modifier',
                                        icon: const Icon(Icons.edit_outlined),
                                        onPressed: () => _edit(m)),
                                    IconButton(
                                        tooltip: 'Supprimer',
                                        icon: const Icon(Icons.delete_outline),
                                        onPressed: () => _delete(m)),
                                  ],
                                ),
                              ),
                          ],
                        ),
                ),
              ],
            ),
    );
  }
}
