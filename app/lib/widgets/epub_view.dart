import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../api.dart';
import '../epub_text.dart';
import '../models.dart';
import '../offline.dart';
import '../sync_queue.dart';

/// An EPUB as plain text, one chapter at a time. Text can be selected to copy.
class EpubView extends StatefulWidget {
  const EpubView({
    super.key,
    required this.api,
    required this.offline,
    required this.bookId,
    required this.item,
    this.startPage,
    this.onPage,
  });

  final Api api;
  final Offline offline;
  final String bookId;
  final BookItem item;
  final int? startPage;
  final void Function(int chapter, int chapters)? onPage;

  @override
  State<EpubView> createState() => EpubViewState();
}

class EpubViewState extends State<EpubView> {
  List<String>? _chapters;
  Object? _error;
  late int _chapter = widget.startPage ?? widget.item.progress?.round() ?? 1;
  final _scroll = ScrollController();

  int get page => _chapter;
  int get pages => _chapters?.length ?? 1;

  /// The text on screen, to copy.
  String get text => _chapters == null ? '' : _chapters![_chapter - 1];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final local = widget.offline.filePath(widget.bookId, widget.item.id);
      final Uint8List bytes;
      if (local != null) {
        bytes = await widget.offline.readBytes(local);
      } else {
        final response = await http.get(widget.api.fileUri(widget.item.id));
        if (response.statusCode != 200) {
          throw ApiException(response.statusCode, 'Livre indisponible');
        }
        bytes = response.bodyBytes;
      }
      final chapters = epubChapters(bytes);
      if (!mounted) return;
      setState(() {
        _chapters = chapters;
        _chapter = _chapter.clamp(1, chapters.isEmpty ? 1 : chapters.length);
      });
      widget.onPage?.call(_chapter, chapters.length);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  void goTo(int chapter) {
    final chapters = _chapters;
    if (chapters == null || chapters.isEmpty) return;
    setState(() => _chapter = chapter.clamp(1, chapters.length));
    if (_scroll.hasClients) _scroll.jumpTo(0);
    widget.onPage?.call(_chapter, chapters.length);
    widget.item.progress = _chapter.toDouble();
    SyncQueue(widget.api).put('progress:${widget.item.id}', 'PUT',
        '/items/${widget.item.id}/progress', {'position': _chapter}).ignore();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Center(child: Text('Lecture impossible : $_error'));
    }
    final chapters = _chapters;
    if (chapters == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (chapters.isEmpty) {
      return const Center(child: Text('Ce livre est vide.'));
    }
    return Column(
      children: [
        Expanded(
          child: Scrollbar(
            controller: _scroll,
            child: SingleChildScrollView(
              controller: _scroll,
              padding: const EdgeInsets.all(20),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: SelectableText(
                    chapters[_chapter - 1],
                    style: Theme.of(context)
                        .textTheme
                        .bodyLarge
                        ?.copyWith(height: 1.5),
                  ),
                ),
              ),
            ),
          ),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
                tooltip: 'Chapitre précédent',
                onPressed: _chapter > 1 ? () => goTo(_chapter - 1) : null,
                icon: const Icon(Icons.chevron_left)),
            Text('Chapitre $_chapter / ${chapters.length}'),
            IconButton(
                tooltip: 'Chapitre suivant',
                onPressed:
                    _chapter < chapters.length ? () => goTo(_chapter + 1) : null,
                icon: const Icon(Icons.chevron_right)),
          ],
        ),
      ],
    );
  }
}
