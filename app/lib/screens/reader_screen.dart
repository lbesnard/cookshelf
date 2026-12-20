import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../api.dart';
import '../bookmark_sync.dart';
import '../downloads.dart';
import '../file_tree.dart';
import '../fullscreen.dart';
import '../models.dart';
import '../offline.dart';
import '../sync_queue.dart';
import '../widgets/bookmarks_sheet.dart';
import '../widgets/collections_sheet.dart';
import '../widgets/dialogs.dart';
import '../widgets/edit_book.dart';
import '../widgets/epub_view.dart';
import '../widgets/media_body.dart';
import '../widgets/not_downloaded.dart';
import '../widgets/pdf_view.dart';
import 'files_screen.dart';

/// Reads one book: its PDF, photo pages or EPUB. Remembers the page, and lets
/// you bookmark a recipe, copy a page's text, download or favourite the book.
class ReaderScreen extends StatefulWidget {
  const ReaderScreen({
    super.key,
    required this.api,
    required this.offline,
    required this.downloads,
    required this.book,
    this.serverUnreachable = false,
    this.startItemId,
    this.startPage,
  });

  final Api api;
  final Offline offline;
  final Downloads downloads;
  final Book book;

  /// The book came from the device because the server did not answer.
  final bool serverUnreachable;

  /// Open this file, and this page of it, instead of where you left off.
  final String? startItemId;
  final int? startPage;

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen> {
  // New keys when the file changes, so a fresh viewer is built.
  var _pdf = GlobalKey<PdfViewState>();
  var _epub = GlobalKey<EpubViewState>();
  late final BookmarkStore _marks = BookmarkStore(widget.api);
  late final List<BookItem> _documents = widget.book.documents;
  bool _showVideo = true;
  late int _index = _firstIndex();
  int? _startPage;
  int _page = 1;
  int _pages = 1;
  // Streaming a file that is not on the device, after "Essayer en ligne".
  bool _tryOnline = false;

  // Full screen hides the app bar; the PDF's own toolbar stays.
  bool _fullscreen = false;
  void Function()? _stopListening;

  // The screen stays on while you cook. Remembered.
  late bool _keepAwake = widget.api.prefs.getBool('keep_awake') ?? true;

  int _firstIndex() {
    final wanted = widget.startItemId;
    if (wanted != null) {
      final at = _documents.indexWhere((i) => i.id == wanted);
      if (at >= 0) return at;
    }
    // The file read last.
    var best = 0;
    for (var n = 0; n < _documents.length; n++) {
      if ((_documents[n].progress ?? 0) > (_documents[best].progress ?? 0)) {
        best = n;
      }
    }
    return best;
  }

  BookItem? get _item => _documents.isEmpty ? null : _documents[_index];

  @override
  void initState() {
    super.initState();
    _startPage = widget.startPage;
    widget.downloads.addListener(_redraw);
    _stopListening = listenFullscreenExit(() {
      if (mounted && _fullscreen) setState(() => _fullscreen = false);
    });
    _applyKeepAwake();
    final item = _item;
    if (item != null) _marks.refresh(item.id).then((_) => _redraw());
    _loadZones();
  }

  @override
  void dispose() {
    widget.downloads.removeListener(_redraw);
    _stopListening?.call();
    if (_fullscreen) setFullscreen(false);
    WakelockPlus.disable().catchError((_) {});
    super.dispose();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  Future<void> _applyKeepAwake() async {
    try {
      await (_keepAwake ? WakelockPlus.enable() : WakelockPlus.disable());
    } catch (_) {
      // No wake lock on this platform or browser.
    }
  }

  void _toggleKeepAwake() {
    setState(() => _keepAwake = !_keepAwake);
    widget.api.prefs.setBool('keep_awake', _keepAwake);
    _applyKeepAwake();
  }

  bool _unavailable(BookItem item) =>
      !_tryOnline &&
      widget.offline.filePath(widget.book.id, item.id) == null &&
      (widget.api.offlineMode || widget.serverUnreachable);

  void _toggleFullscreen() {
    setState(() => _fullscreen = !_fullscreen);
    setFullscreen(_fullscreen);
  }

  /// Name (admin) and tags (everyone). Kept by the server across rescans.
  Future<void> _rename() async {
    final book = widget.book;
    final done = await editBook(context, widget.api,
        bookId: book.id,
        title: book.title,
        author: book.author,
        tags: book.tags);
    if (done == null) return;
    setState(() {
      book.title = done.title;
      book.author = done.author;
      book.tags = done.tags;
    });
    if (mounted) showMessage(context, 'Enregistré');
  }

  void _go(int page) {
    final item = _item;
    if (item == null) return;
    if (item.isEpub) {
      _epub.currentState?.goTo(page);
    } else {
      _pdf.currentState?.goTo(page);
    }
  }

  void _chooseFile(int index) {
    if (index == _index) return;
    setState(() {
      _index = index;
      _startPage = null;
      _page = 1;
      _pages = 1;
      _tryOnline = false;
      _pdf = GlobalKey<PdfViewState>();
      _epub = GlobalKey<EpubViewState>();
      _zones = [];
    });
    _marks.refresh(_documents[index].id).then((_) => _redraw());
    _loadZones();
  }

  void _shown(int page, int pages) {
    if (page == _page && pages == _pages) return;
    setState(() {
      _page = page;
      _pages = pages;
    });
  }

  Future<void> _toggleFavourite() async {
    final book = widget.book;
    final wanted = !book.favourite;
    setState(() => book.favourite = wanted);
    await SyncQueue(widget.api).put(SyncQueue.favouriteKey(book.id),
        wanted ? 'PUT' : 'DELETE', '/favourites/${book.id}');
  }

  // ── bookmarks ───────────────────────────────────────────────────────────
  Future<void> _bookmarkHere() async {
    final item = _item;
    if (item == null) return;
    final existing = _marks.on(item.id, _page);
    if (existing != null && existing.id != null) {
      final changed = await askBookmark(context,
          title: existing.title,
          note: existing.note,
          heading: 'Marque-page, page $_page');
      if (changed != null) {
        await _marks.edit(item.id, existing.id!, changed.title, changed.note);
      }
    } else {
      final made = await askBookmark(context,
          title: 'Page $_page', heading: 'Nouveau marque-page, page $_page');
      if (made != null) {
        await _marks.add(item.id, _page, made.title, made.note);
        if (mounted) showMessage(context, 'Marque-page enregistré');
      }
    }
    _redraw();
  }

  Future<void> _showBookmarks() async {
    final item = _item;
    if (item == null) return;
    await showBookmarksSheet(context, _marks, item.id, _page, _go, _redraw);
    _redraw();
  }

  // ── copying a recipe ────────────────────────────────────────────────────
  /// Copies the page text at once, without showing it.
  Future<void> _copyNow() async {
    final item = _item;
    if (item == null) return;
    final text = item.isEpub ? _epub.currentState?.text : await _pageText(item);
    if (text == null || !mounted) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      showMessage(
          context, 'Copié. Collez-le dans Mealie ou une autre application.');
    }
  }

  // ── boxes read by OCR ───────────────────────────────────────────────────
  List<Zone> _zones = [];
  late bool _showZones = widget.api.prefs.getBool('show_zones') ?? true;

  Future<void> _loadZones() async {
    final item = _item;
    if (item == null || !item.isDocument || item.isEpub) return;
    if (widget.api.offlineMode || widget.serverUnreachable) return;
    try {
      final list =
          await widget.api.call('GET', '/items/${item.id}/zones') as List;
      if (mounted) {
        setState(() => _zones = [
              for (final z in list) Zone.fromJson(z as Map<String, dynamic>)
            ]);
      }
    } catch (_) {
      // Boxes are a bonus: the book reads fine without them.
    }
  }

  void _toggleZones() {
    setState(() => _showZones = !_showZones);
    widget.api.prefs.setBool('show_zones', _showZones);
  }

  /// OCR of a box the user drew on the page: the box is kept and shown.
  Future<void> _readRegion(int page, List<double> box) async {
    final item = _item;
    if (item == null) return;
    if (widget.api.offlineMode || widget.serverUnreachable) {
      showMessage(context, 'L’OCR demande le serveur.');
      return;
    }
    showMessage(context, 'Lecture du cadre…');
    try {
      final reply = await widget.api.call(
          'POST',
          '/items/${item.id}/pages/$page/zones',
          {'box': box},
          const Duration(minutes: 3)) as Map<String, dynamic>;
      final zone = Zone.fromJson(reply);
      if (!mounted) return;
      setState(() {
        _zones = [..._zones, zone];
        _showZones = true;
      });
      await _showZone(zone);
    } catch (e) {
      if (mounted) showMessage(context, '$e');
    }
  }

  /// The text of one box: copy it, correct it, or delete the box.
  Future<void> _showZone(Zone zone) async {
    var editing = false;
    final box = TextEditingController(text: zone.text);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) => StatefulBuilder(
        builder: (context, setSheet) => SafeArea(
          child: DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.6,
            maxChildSize: 0.95,
            builder: (_, scroll) => Column(
              children: [
                ListTile(
                  title: Text('Cadre lu, page ${zone.page}'),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!editing) ...[
                        IconButton(
                          tooltip: 'Corriger le texte',
                          icon: const Icon(Icons.edit_outlined),
                          onPressed: () => setSheet(() => editing = true),
                        ),
                        IconButton(
                          tooltip: 'Supprimer ce cadre',
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () async {
                            try {
                              await widget.api
                                  .call('DELETE', '/zones/${zone.id}');
                              if (mounted) {
                                setState(() => _zones = _zones
                                    .where((z) => z.id != zone.id)
                                    .toList());
                              }
                              if (sheet.mounted) Navigator.pop(sheet);
                            } catch (e) {
                              if (mounted) showMessage(this.context, '$e');
                            }
                          },
                        ),
                        FilledButton.icon(
                          icon: const Icon(Icons.copy),
                          label: const Text('Copier'),
                          onPressed: () async {
                            await Clipboard.setData(
                                ClipboardData(text: zone.text));
                            if (sheet.mounted) {
                              Navigator.pop(sheet);
                              showMessage(this.context,
                                  'Copié. Collez-le dans Mealie ou une autre application.');
                            }
                          },
                        ),
                      ] else ...[
                        TextButton(
                          onPressed: () => setSheet(() {
                            box.text = zone.text;
                            editing = false;
                          }),
                          child: const Text('Annuler'),
                        ),
                        FilledButton(
                          onPressed: () async {
                            try {
                              final reply = await widget.api.call(
                                  'PUT',
                                  '/zones/${zone.id}',
                                  {'text': box.text}) as Map;
                              setSheet(() {
                                zone.text = reply['text'] as String;
                                editing = false;
                              });
                            } catch (e) {
                              if (mounted) showMessage(this.context, '$e');
                            }
                          },
                          child: const Text('Enregistrer'),
                        ),
                      ],
                    ],
                  ),
                ),
                Expanded(
                  child: editing
                      ? Padding(
                          padding: const EdgeInsets.all(16),
                          child: TextField(
                            controller: box,
                            autofocus: true,
                            expands: true,
                            maxLines: null,
                            minLines: null,
                            textAlignVertical: TextAlignVertical.top,
                            decoration: const InputDecoration(
                                border: OutlineInputBorder()),
                          ),
                        )
                      : SingleChildScrollView(
                          controller: scroll,
                          padding: const EdgeInsets.all(16),
                          child: SelectableText(zone.text.isEmpty
                              ? 'Aucun texte reconnu dans ce cadre.'
                              : zone.text),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    box.dispose();
  }

  /// Shows the page text (read by OCR if the page is a picture), with a copy button.
  Future<void> _showText() async {
    final item = _item;
    if (item == null) return;
    String? text;
    if (item.isEpub) {
      text = _epub.currentState?.text;
    } else {
      text = await _pageText(item);
    }
    if (text == null || !mounted) return;
    final editable = !item.isEpub;
    final page = _page;
    var shown = text;
    var editing = false;
    final box = TextEditingController();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) => StatefulBuilder(
        builder: (context, setSheet) => SafeArea(
          child: DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.8,
            maxChildSize: 0.95,
            builder: (_, scroll) => Column(
              children: [
                ListTile(
                  title: Text('Texte de la page $page'),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (editable && !editing)
                        IconButton(
                          tooltip: 'Corriger le texte',
                          icon: const Icon(Icons.edit_outlined),
                          onPressed: () {
                            box.text = shown;
                            setSheet(() => editing = true);
                          },
                        ),
                      if (editing) ...[
                        TextButton(
                          onPressed: () => setSheet(() => editing = false),
                          child: const Text('Annuler'),
                        ),
                        FilledButton(
                          onPressed: () async {
                            try {
                              final reply = await widget.api.call(
                                  'PUT',
                                  '/items/${item.id}/pages/$page/text',
                                  {'text': box.text}) as Map;
                              setSheet(() {
                                shown = reply['text'] as String;
                                editing = false;
                              });
                              if (mounted) {
                                showMessage(this.context,
                                    'Texte enregistré. La recherche l’utilise.');
                              }
                            } catch (e) {
                              if (mounted) showMessage(this.context, '$e');
                            }
                          },
                          child: const Text('Enregistrer'),
                        ),
                      ] else
                        FilledButton.icon(
                          icon: const Icon(Icons.copy),
                          label: const Text('Copier'),
                          onPressed: () async {
                            await Clipboard.setData(ClipboardData(text: shown));
                            if (sheet.mounted) {
                              Navigator.pop(sheet);
                              showMessage(this.context,
                                  'Copié. Collez-le dans Mealie ou une autre application.');
                            }
                          },
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: editing
                      ? Padding(
                          padding: const EdgeInsets.all(16),
                          child: TextField(
                            controller: box,
                            autofocus: true,
                            expands: true,
                            maxLines: null,
                            minLines: null,
                            textAlignVertical: TextAlignVertical.top,
                            decoration: const InputDecoration(
                                border: OutlineInputBorder()),
                          ),
                        )
                      : SingleChildScrollView(
                          controller: scroll,
                          padding: const EdgeInsets.all(16),
                          child: SelectableText(shown.isEmpty
                              ? 'Aucun texte trouvé sur cette page.'
                              : shown),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    box.dispose();
  }

  /// The text of the current page; reads it with OCR if the page is a picture
  /// and the user agrees. Null if there is nothing to show.
  Future<String?> _pageText(BookItem item) async {
    if (widget.api.offlineMode || widget.serverUnreachable) {
      showMessage(context, 'Copier le texte demande le serveur.');
      return null;
    }
    try {
      var reply = await widget.api
          .call('GET', '/items/${item.id}/pages/$_page/text') as Map;
      if (reply['source'] == 'none') {
        if (reply['ocr_available'] != true) {
          if (mounted) {
            showMessage(context,
                'Cette page est une image et l’OCR n’est pas installé sur le serveur.');
          }
          return null;
        }
        if (!mounted) return null;
        final read = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Page sans texte'),
            content: const Text(
                'Cette page est une image. La lire par OCR prend quelques secondes.'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Annuler')),
              FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Lire la page')),
            ],
          ),
        );
        if (read != true) return null;
        if (mounted) showMessage(context, 'Lecture de la page…');
        reply = await widget.api.call(
            'GET',
            '/items/${item.id}/pages/$_page/text?ocr=1',
            null,
            const Duration(minutes: 3)) as Map;
      }
      return reply['text'] as String? ?? '';
    } catch (e) {
      if (mounted) showMessage(context, '$e');
      return null;
    }
  }

  Future<void> _ocrBook() async {
    final item = _item;
    if (item == null) return;
    if (item.searchable && !item.canOcr) {
      final go = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('OCR'),
          content: const Text(
              'Ce livre contient déjà du texte : la recherche et la copie fonctionnent. '
              'Relancer l’OCR n’est utile que si le texte est mauvais.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Annuler')),
            FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Lancer quand même')),
          ],
        ),
      );
      if (go != true) return;
    }
    try {
      await widget.api.call('POST', '/items/${item.id}/ocr');
      if (mounted) {
        showMessage(context,
            'OCR lancé. Le livre deviendra consultable dans la recherche une fois terminé.');
      }
    } catch (e) {
      if (mounted) showMessage(context, '$e');
    }
  }

  // ── downloads ───────────────────────────────────────────────────────────
  Future<void> _downloadMenu() async {
    final book = widget.book;
    final offline = widget.offline;
    final all = book.items.where((i) => i.isDownloadable).toList();
    final missing =
        all.where((i) => offline.filePath(book.id, i.id) == null).toList();
    final saved = offline.bookIds.contains(book.id);
    final sizes = missing.map((i) => i.size).whereType<int>();
    final size =
        sizes.isEmpty ? null : formatBytes(sizes.fold(0, (a, b) => a + b));
    final choice = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) {
        Widget option(String value, IconData icon, String title,
                [String? detail]) =>
            ListTile(
              leading: Icon(icon),
              title: Text(title),
              subtitle: detail == null ? null : Text(detail),
              onTap: () => Navigator.pop(sheet, value),
            );
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (saved)
                  ListTile(
                    leading:
                        const Icon(Icons.check_circle, color: Colors.green),
                    title: Text(
                        '${all.length - missing.length} fichier(s) sur ${all.length} téléchargé(s)'),
                    subtitle: Text(
                        '${formatBytes(offline.bookSize(book.id))} sur cet appareil'),
                  ),
                if (missing.isNotEmpty) ...[
                  option(
                      'all',
                      Icons.download_outlined,
                      saved ? 'Télécharger ce qui manque' : 'Télécharger',
                      [
                        '${missing.length} fichier(s)',
                        if (size != null) size,
                      ].join(' · ')),
                  if (missing.length > 1)
                    option(
                        'choose', Icons.checklist, 'Choisir quoi télécharger'),
                ],
                if (saved) ...[
                  if (all.length > 1)
                    option('delete', Icons.folder_delete_outlined,
                        'Choisir des fichiers à supprimer'),
                  option('remove', Icons.delete_outline,
                      'Supprimer le livre de cet appareil'),
                ],
              ],
            ),
          ),
        );
      },
    );
    if (choice == null || !mounted) return;
    switch (choice) {
      case 'all':
        await widget.downloads
            .start(book, only: {for (final i in missing) i.id});
      case 'choose':
        final ids =
            await Navigator.of(context).push(MaterialPageRoute<Set<String>>(
          builder: (_) => FilesScreen(
            book: book,
            deleting: false,
            sizeOnDevice: (id) => offline.fileSize(book.id, id),
          ),
        ));
        if (ids == null || !mounted) return;
        await widget.downloads.start(book, only: ids);
      case 'delete':
        await deleteDownloadedFiles(context, offline, book);
        _redraw();
      case 'remove':
        await deleteBookDownload(context, offline, book.id, book.title);
        _redraw();
    }
  }

  Future<void> _pickFile() async {
    final chosen = await showModalBottomSheet<int>(
      context: context,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final (n, item) in _documents.indexed)
              ListTile(
                selected: n == _index,
                leading: Icon(item.isEpub
                    ? Icons.menu_book_outlined
                    : Icons.picture_as_pdf_outlined),
                title: Text(item.label),
                subtitle: Text(item.format),
                onTap: () => Navigator.pop(sheet, n),
              ),
          ],
        ),
      ),
    );
    if (chosen != null) _chooseFile(chosen);
  }

  Widget _body(BookItem item) {
    if (_unavailable(item)) {
      return NotDownloaded(
        item: item,
        onDownload: widget.api.offlineMode
            ? null
            : () => widget.downloads.start(widget.book, only: {item.id}),
        onTryAnyway: widget.api.offlineMode
            ? null
            : () => setState(() => _tryOnline = true),
      );
    }
    return item.isEpub
        ? EpubView(
            key: _epub,
            api: widget.api,
            offline: widget.offline,
            bookId: widget.book.id,
            item: item,
            startPage: _startPage,
            onPage: _shown)
        : PdfView(
            key: _pdf,
            api: widget.api,
            offline: widget.offline,
            bookId: widget.book.id,
            item: item,
            startPage: _startPage,
            onPage: _shown,
            fullscreen: _fullscreen,
            onFullscreen: _toggleFullscreen,
            bookmarked: _marks.on(item.id, _page) != null,
            onBookmark: _bookmarkHere,
            onText: _showText,
            onRegion: _readRegion,
            zones: _zones,
            showZones: _showZones,
            onZoneTap: _showZone,
            onToggleZones: _toggleZones,
            onCopy: _copyNow,
            onPreviousFile: _index > 0 ? () => _chooseFile(_index - 1) : null,
            onNextFile: _index < _documents.length - 1
                ? () => _chooseFile(_index + 1)
                : null);
  }

  @override
  Widget build(BuildContext context) {
    final item = _item;
    final book = widget.book;
    final marked = item != null && _marks.on(item.id, _page) != null;
    final status = widget.downloads.status(book.id);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).maybePop(),
      },
      child: Scaffold(
        appBar: _fullscreen
            ? null
            : AppBar(
                title: Text(
                  _documents.length > 1 && item != null
                      ? '${book.title} · ${item.label}'
                      : book.title,
                  overflow: TextOverflow.ellipsis,
                ),
                actions: [
                  if (!widget.api.offlineMode && !widget.serverUnreachable)
                    IconButton(
                      tooltip: 'Modifier : nom et étiquettes',
                      icon: const Icon(Icons.edit_outlined),
                      onPressed: _rename,
                    ),
                  // A PDF has these on its own toolbar.
                  if (item != null && item.isEpub && !_unavailable(item)) ...[
                    IconButton(
                      tooltip: marked
                          ? 'Modifier le marque-page'
                          : 'Ajouter un marque-page ici',
                      icon:
                          Icon(marked ? Icons.bookmark : Icons.bookmark_border),
                      color: marked ? Colors.redAccent : null,
                      onPressed: _bookmarkHere,
                    ),
                    IconButton(
                      tooltip: 'Voir le texte de la page',
                      icon: const Icon(Icons.subject),
                      onPressed: _showText,
                    ),
                    IconButton(
                      tooltip: 'Copier le texte de la page',
                      icon: const Icon(Icons.copy_all_outlined),
                      onPressed: _copyNow,
                    ),
                  ],
                  IconButton(
                    tooltip: 'Favori',
                    icon: Icon(book.favourite
                        ? Icons.favorite
                        : Icons.favorite_border),
                    color: book.favourite ? Colors.redAccent : null,
                    onPressed: _toggleFavourite,
                  ),
                  PopupMenuButton<String>(
                    onSelected: (choice) async {
                      switch (choice) {
                        case 'bookmarks':
                          await _showBookmarks();
                        case 'file':
                          await _pickFile();
                        case 'video':
                          setState(() => _showVideo = !_showVideo);
                        case 'media':
                          await Navigator.of(context)
                              .push(MaterialPageRoute<void>(
                                  builder: (_) => Scaffold(
                                        appBar: AppBar(title: Text(book.title)),
                                        body: MediaBody(
                                            api: widget.api, items: book.media),
                                      )));
                        case 'collections':
                          await showCollectionsSheet(
                              context, widget.api, book.id, () {});
                        case 'download':
                          await _downloadMenu();
                        case 'ocr':
                          await _ocrBook();
                        case 'awake':
                          _toggleKeepAwake();
                      }
                    },
                    itemBuilder: (_) => [
                      if (item != null)
                        const PopupMenuItem(
                            value: 'bookmarks',
                            child: Text('Marque-pages du livre')),
                      if (_documents.length > 1)
                        const PopupMenuItem(
                            value: 'file', child: Text('Choisir un fichier')),
                      if (_documents.isNotEmpty &&
                          book.media.any((i) => i.isVideo))
                        PopupMenuItem(
                            value: 'video',
                            child: Text(_showVideo
                                ? 'Masquer la vidéo'
                                : 'Afficher la vidéo')),
                      if (_documents.isNotEmpty && book.media.isNotEmpty)
                        const PopupMenuItem(
                            value: 'media', child: Text('Vidéos et photos')),
                      const PopupMenuItem(
                          value: 'collections', child: Text('Collections')),
                      if (widget.offline.supported)
                        const PopupMenuItem(
                            value: 'download', child: Text('Télécharger')),
                      if (item != null &&
                          (item.kind == 'pdf' || item.kind == 'pages') &&
                          !widget.api.offlineMode &&
                          !widget.serverUnreachable)
                        const PopupMenuItem(
                            value: 'ocr',
                            child: Text('OCR : reconnaître le texte du livre')),
                      CheckedPopupMenuItem(
                          value: 'awake',
                          checked: _keepAwake,
                          child: const Text('Garder l’écran allumé')),
                    ],
                  ),
                ],
                bottom: status == null
                    ? null
                    : PreferredSize(
                        preferredSize: const Size.fromHeight(24),
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Text(status,
                              style: const TextStyle(fontSize: 12)),
                        ),
                      ),
              ),
        body: item == null
            ? (book.media.isNotEmpty
                ? MediaBody(api: widget.api, items: book.media)
                : const Center(child: Text('Rien à lire dans ce livre.')))
            : _withVideo(book, item),
      ),
    );
  }

  /// A recipe with a video and its pages: the video beside the pages (or above
  /// them on a narrow screen), so the two can be followed together.
  Widget _withVideo(Book book, BookItem item) {
    final videos = book.media.where((i) => i.isVideo).toList();
    if (videos.isEmpty || !_showVideo) return _body(item);
    final video = MediaBody(
        key: const ValueKey('side-video'), api: widget.api, items: videos);
    return LayoutBuilder(builder: (context, box) {
      if (box.maxWidth >= 700) {
        return Row(children: [
          Expanded(child: video),
          const VerticalDivider(width: 1),
          Expanded(child: _body(item)),
        ]);
      }
      return Column(children: [
        SizedBox(height: box.maxHeight * 0.35, child: video),
        const Divider(height: 1),
        Expanded(child: _body(item)),
      ]);
    });
  }
}
