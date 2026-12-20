import 'package:flutter/material.dart';

import '../file_tree.dart';
import '../models.dart';

/// Pick files and folders of a book, to download or to delete them.
/// Pops with the ids of the chosen files, or null if the user goes back.
///
/// Downloading shows every file, with a tick on those already on the device.
/// Deleting shows only the files on the device.
class FilesScreen extends StatefulWidget {
  const FilesScreen({
    super.key,
    required this.book,
    required this.deleting,
    required this.sizeOnDevice,
  });

  final Book book;
  final bool deleting;

  /// Bytes a file takes on the device, or null if it is not downloaded.
  final int? Function(String itemId) sizeOnDevice;

  @override
  State<FilesScreen> createState() => _FilesScreenState();
}

class _FilesScreenState extends State<FilesScreen> {
  late final Map<String, int?> _onDevice = {
    for (final item in widget.book.items)
      if (item.isDownloadable) item.id: widget.sizeOnDevice(item.id),
  };
  late final FileFolder _root = fileTree(widget.book.items.where(
      (i) => i.isDownloadable && (!widget.deleting || _onDevice[i.id] != null)));
  final _selected = <String>{};
  final _closed = <FileFolder>{};

  bool _selectable(BookItem item) =>
      widget.deleting || _onDevice[item.id] == null;

  int? _size(BookItem item) => _onDevice[item.id] ?? item.size;

  String _total(Iterable<BookItem> items) {
    final sizes = items.map(_size).whereType<int>();
    return sizes.isEmpty ? '' : formatBytes(sizes.fold(0, (a, b) => a + b));
  }

  void _toggle(Iterable<BookItem> items) {
    final ids = items.where(_selectable).map((i) => i.id).toSet();
    setState(() {
      _selected.containsAll(ids)
          ? _selected.removeAll(ids)
          : _selected.addAll(ids);
    });
  }

  /// true: all selected, false: none, null: some.
  bool? _state(Iterable<BookItem> items) {
    final ids = items.where(_selectable).map((i) => i.id).toList();
    final chosen = ids.where(_selected.contains).length;
    if (chosen == 0) return false;
    return chosen == ids.length ? true : null;
  }

  static IconData _icon(BookItem item) => switch (item.kind) {
        'video' => Icons.movie_outlined,
        'audio' => Icons.audiotrack,
        'image' => Icons.image_outlined,
        _ => Icons.description_outlined,
      };

  Widget _done() => Icon(Icons.check_circle,
      color: Colors.green, semanticLabel: 'Téléchargé');

  // Loose files first: that is usually where the PDF is.
  List<Widget> _rows(FileFolder folder, int depth) => [
        for (final item in folder.files) _fileRow(item, depth),
        for (final child in folder.folders) ...[
          _folderRow(child, depth),
          if (!_closed.contains(child)) ..._rows(child, depth + 1),
        ],
      ];

  Widget _folderRow(FileFolder folder, int depth) {
    final files = folder.all.toList();
    final open = !_closed.contains(folder);
    final here = files.where((i) => _onDevice[i.id] != null).length;
    final selectable = files.any(_selectable);
    return ListTile(
      contentPadding: EdgeInsets.only(left: 4 + depth * 20, right: 16),
      leading: selectable
          ? Checkbox(
              tristate: true,
              value: _state(files),
              onChanged: (_) => _toggle(files),
            )
          : SizedBox(width: 48, child: _done()),
      title: Text(folder.name.replaceAll('_', ' ')),
      subtitle: Text([
        _total(files),
        if (!widget.deleting && here > 0)
          here == files.length ? 'téléchargé' : '$here sur ${files.length} téléchargés',
      ].where((t) => t.isNotEmpty).join(' · ')),
      trailing: Icon(open ? Icons.expand_less : Icons.expand_more),
      onTap: () => setState(() {
        if (!_closed.remove(folder)) _closed.add(folder);
      }),
    );
  }

  Widget _fileRow(BookItem item, int depth) {
    final selectable = _selectable(item);
    return ListTile(
      contentPadding: EdgeInsets.only(left: 4 + depth * 20, right: 16),
      leading: selectable
          ? Checkbox(
              value: _selected.contains(item.id),
              onChanged: (_) => _toggle([item]),
            )
          : SizedBox(width: 48, child: _done()),
      title: Text(item.title),
      subtitle: Text([
        item.format,
        _total([item]),
        if (!selectable) 'téléchargé',
      ].where((t) => t.isNotEmpty).join(' · ')),
      trailing: Icon(_icon(item)),
      onTap: selectable ? () => _toggle([item]) : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final all = _root.all.toList();
    final chosen = all.where((i) => _selected.contains(i.id)).toList();
    final size = _total(chosen);
    final verb = widget.deleting ? 'Supprimer' : 'Télécharger';
    return Scaffold(
      appBar: AppBar(
        title:
            Text(widget.deleting ? 'Supprimer de cet appareil' : 'Choisir les fichiers'),
        actions: [
          if (all.any(_selectable))
            TextButton(
              onPressed: () => _toggle(all),
              child: Text(_state(all) == true ? 'Tout désélectionner' : 'Tout sélectionner'),
            ),
        ],
      ),
      body: ListView(
        children: [
          ListTile(
            title: Text(widget.book.title,
                style: Theme.of(context).textTheme.titleMedium),
            subtitle: widget.deleting
                ? Text('${_total(all)} sur cet appareil. '
                    'Rien n’est supprimé de votre serveur.')
                : null,
          ),
          ..._rows(_root, 0),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: FilledButton.icon(
            onPressed: chosen.isEmpty
                ? null
                : () => Navigator.pop(context, {for (final i in chosen) i.id}),
            icon: Icon(
                widget.deleting ? Icons.delete_outline : Icons.download_outlined),
            label: Text(chosen.isEmpty
                ? 'Choisissez des fichiers'
                : '$verb ${chosen.length} fichier${chosen.length == 1 ? '' : 's'}'
                    '${size.isEmpty ? '' : ' · $size'}'),
          ),
        ),
      ),
    );
  }
}
