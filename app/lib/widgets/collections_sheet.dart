import 'dart:convert';

import 'package:flutter/material.dart';

import '../api.dart';
import '../models.dart';
import 'dialogs.dart';

/// The user's collections, from the server or, failing that, the last copy.
Future<List<Collection>> loadCollections(Api api) async {
  List<dynamic>? data;
  try {
    data = await api.call('GET', '/collections', null,
        const Duration(seconds: 5)) as List;
    await api.prefs.setString('collections', jsonEncode(data));
  } catch (_) {
    final saved = api.prefs.getString('collections');
    if (saved != null) data = jsonDecode(saved) as List;
  }
  return [
    for (final c in data ?? const [])
      Collection.fromJson(c as Map<String, dynamic>),
  ];
}

/// Tick the collections a book belongs to, or start a new one.
/// Calls [onChanged] after each change.
Future<void> showCollectionsSheet(
    BuildContext context, Api api, String bookId, VoidCallback onChanged) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheet) => _CollectionsSheet(api: api, bookId: bookId, onChanged: onChanged),
  );
}

class _CollectionsSheet extends StatefulWidget {
  const _CollectionsSheet(
      {required this.api, required this.bookId, required this.onChanged});

  final Api api;
  final String bookId;
  final VoidCallback onChanged;

  @override
  State<_CollectionsSheet> createState() => _CollectionsSheetState();
}

class _CollectionsSheetState extends State<_CollectionsSheet> {
  List<Collection>? _collections;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final collections = await loadCollections(widget.api);
    if (mounted) setState(() => _collections = collections);
  }

  Future<void> _toggle(Collection c) async {
    final has = c.bookIds.contains(widget.bookId);
    try {
      await widget.api.call(has ? 'DELETE' : 'PUT',
          '/collections/${c.id}/books/${widget.bookId}');
      await _load();
      widget.onChanged();
    } catch (e) {
      if (mounted) showMessage(context, '$e');
    }
  }

  Future<void> _create() async {
    final name = await askName(context,
        title: 'Nouvelle collection', label: 'Nom (Noël, À essayer…)', action: 'Créer');
    if (name == null || name.trim().isEmpty) return;
    try {
      final made = await widget.api
          .call('POST', '/collections', {'name': name.trim()}) as Map;
      await widget.api.call(
          'PUT', '/collections/${made['id']}/books/${widget.bookId}');
      await _load();
      widget.onChanged();
    } catch (e) {
      if (mounted) showMessage(context, '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final collections = _collections;
    return SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(
                title: Text('Collections',
                    style: TextStyle(fontWeight: FontWeight.bold))),
            if (collections == null)
              const Padding(
                  padding: EdgeInsets.all(24),
                  child: CircularProgressIndicator())
            else ...[
              for (final c in collections)
                CheckboxListTile(
                  title: Text(c.name),
                  value: c.bookIds.contains(widget.bookId),
                  onChanged: (_) => _toggle(c),
                ),
              ListTile(
                leading: const Icon(Icons.add),
                title: const Text('Nouvelle collection'),
                onTap: _create,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
