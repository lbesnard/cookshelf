import 'package:flutter/material.dart';

import '../api.dart';

/// Fix the scanner's guesses: turn a folder into a book, split it, or hide it.
class FoldersScreen extends StatefulWidget {
  const FoldersScreen({super.key, required this.api, this.path = ''});

  final Api api;
  final String path;

  @override
  State<FoldersScreen> createState() => _FoldersScreenState();
}

class _FoldersScreenState extends State<FoldersScreen> {
  List<Map<String, dynamic>>? _folders;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final data = await widget.api.call(
              'GET', '/folders?path=${Uri.encodeQueryComponent(widget.path)}')
          as List;
      if (mounted) {
        setState(() => _folders = data.cast<Map<String, dynamic>>());
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _setRule(String path, String rule) async {
    try {
      await widget.api.call('PUT', '/folders/rule', {
        'path': path,
        'rule': rule == 'auto' ? null : rule,
      });
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  static const _labels = {
    'book': 'Un seul livre',
    'collection': 'Livres distincts',
    'ignore': 'Masqué',
  };

  @override
  Widget build(BuildContext context) {
    final folders = _folders;
    return Scaffold(
      appBar: AppBar(
          title: Text(widget.path.isEmpty ? 'Organiser les dossiers' : widget.path)),
      body: _error != null
          ? Center(child: Text(_error!))
          : folders == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  children: [
                    for (final folder in folders)
                      ListTile(
                        leading: Icon(folder['is_book'] == true
                            ? Icons.school
                            : Icons.folder_outlined),
                        title: Text(folder['name'] as String),
                        subtitle: folder['rule'] == null
                            ? null
                            : Text(_labels[folder['rule']] ?? ''),
                        onTap: () async {
                          await Navigator.of(context)
                              .push(MaterialPageRoute<void>(
                            builder: (_) => FoldersScreen(
                                api: widget.api,
                                path: folder['path'] as String),
                          ));
                          await _load();
                        },
                        trailing: PopupMenuButton<String>(
                          onSelected: (rule) =>
                              _setRule(folder['path'] as String, rule),
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                                value: 'book',
                                child: Text('En faire un seul livre')),
                            PopupMenuItem(
                                value: 'collection',
                                child: Text('Séparer en livres distincts')),
                            PopupMenuItem(value: 'ignore', child: Text('Masquer')),
                            PopupMenuItem(
                                value: 'auto', child: Text('Automatique')),
                          ],
                        ),
                      ),
                  ],
                ),
    );
  }
}
