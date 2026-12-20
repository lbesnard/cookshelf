import 'package:flutter/material.dart';

import '../file_tree.dart';
import '../models.dart';

/// Pick files and folders of a lesson, to download or to delete them.
/// Pops with the ids of the chosen files, or null if the user goes back.
///
/// Downloading shows every file, with a tick on those already on the device.
/// Deleting shows only the files on the device.
class FilesScreen extends StatefulWidget {
  const FilesScreen({
    super.key,
    required this.lesson,
    required this.deleting,
    required this.sizeOnDevice,
  });

  final Lesson lesson;
  final bool deleting;

  /// Bytes a file takes on the device, or null if it is not downloaded.
  final int? Function(String itemId) sizeOnDevice;

  @override
  State<FilesScreen> createState() => _FilesScreenState();
}

class _FilesScreenState extends State<FilesScreen> {
  late final Map<String, int?> _onDevice = {
    for (final item in widget.lesson.items)
      if (item.isDownloadable) item.id: widget.sizeOnDevice(item.id),
  };
  late final FileFolder _root = fileTree(widget.lesson.items.where(
      (i) => i.isDownloadable && (!widget.deleting || _onDevice[i.id] != null)));
  final _selected = <String>{};
  final _closed = <FileFolder>{};

  bool _selectable(LessonItem item) =>
      widget.deleting || _onDevice[item.id] == null;

  int? _size(LessonItem item) => _onDevice[item.id] ?? item.size;

  String _total(Iterable<LessonItem> items) {
    final sizes = items.map(_size).whereType<int>();
    return sizes.isEmpty ? '' : formatBytes(sizes.fold(0, (a, b) => a + b));
  }

  void _toggle(Iterable<LessonItem> items) {
    final ids = items.where(_selectable).map((i) => i.id).toSet();
    setState(() {
      _selected.containsAll(ids)
          ? _selected.removeAll(ids)
          : _selected.addAll(ids);
    });
  }

  /// true: all selected, false: none, null: some.
  bool? _state(Iterable<LessonItem> items) {
    final ids = items.where(_selectable).map((i) => i.id).toList();
    final chosen = ids.where(_selected.contains).length;
    if (chosen == 0) return false;
    return chosen == ids.length ? true : null;
  }

  static IconData _icon(LessonItem item) => switch (item.kind) {
        'video' => Icons.movie_outlined,
        'audio' => Icons.audiotrack,
        'image' => Icons.image_outlined,
        _ => Icons.description_outlined,
      };

  Widget _done() => Icon(Icons.check_circle,
      color: Colors.green, semanticLabel: 'Downloaded');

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
          here == files.length ? 'downloaded' : '$here of ${files.length} downloaded',
      ].where((t) => t.isNotEmpty).join(' · ')),
      trailing: Icon(open ? Icons.expand_less : Icons.expand_more),
      onTap: () => setState(() {
        if (!_closed.remove(folder)) _closed.add(folder);
      }),
    );
  }

  Widget _fileRow(LessonItem item, int depth) {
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
        if (!selectable) 'downloaded',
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
    final verb = widget.deleting ? 'Delete' : 'Download';
    return Scaffold(
      appBar: AppBar(
        title:
            Text(widget.deleting ? 'Delete from this device' : 'Choose files'),
        actions: [
          if (all.any(_selectable))
            TextButton(
              onPressed: () => _toggle(all),
              child: Text(_state(all) == true ? 'Select none' : 'Select all'),
            ),
        ],
      ),
      body: ListView(
        children: [
          ListTile(
            title: Text(widget.lesson.title,
                style: Theme.of(context).textTheme.titleMedium),
            subtitle: widget.deleting
                ? Text('${_total(all)} on this device. '
                    'Nothing is deleted from your server.')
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
                ? 'Select files to ${verb.toLowerCase()}'
                : '$verb ${chosen.length} ${chosen.length == 1 ? 'file' : 'files'}'
                    '${size.isEmpty ? '' : ' · $size'}'),
          ),
        ),
      ),
    );
  }
}
