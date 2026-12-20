import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../downloads.dart';
import '../file_tree.dart';
import '../models.dart';
import '../widgets/edit_book.dart';
import '../bookmark_sync.dart';
import '../offline.dart';
import '../sync_queue.dart';
import '../tree.dart';
import '../widgets/collections_sheet.dart';
import '../widgets/theme_button.dart';
import 'folders_screen.dart';
import 'settings_screen.dart';
import 'bookmarks_screen.dart';
import 'reader_screen.dart';
import 'search_screen.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key, required this.api});

  final Api api;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  late final Offline _offline = Offline(widget.api);
  late final Downloads _downloads = Downloads(_offline);
  List<BookSummary> _books = [];
  LibraryFilter _filter = LibraryFilter.all;
  String _query = '';
  String? _category;
  String? _tag;
  late bool _inText = widget.api.prefs.getBool('search_text') ?? false;
  bool _loading = true;
  bool _isOffline = false;
  late bool _tree = widget.api.prefs.getBool('tree_view') ?? false;
  late final Set<String> _openFolders =
      (widget.api.prefs.getStringList('open_folders') ?? []).toSet();

  List<Collection> _collections = [];
  int? _collectionId;

  @override
  void initState() {
    super.initState();
    _downloads.addListener(_redraw);
    _load();
  }

  /// A dead server must not keep the app waiting for a minute.
  static const _quick = Duration(seconds: 5);

  void _redraw() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _downloads.removeListener(_redraw);
    super.dispose();
  }

  Future<void> _load() async {
    // Downloads that finished while the app was closed.
    await _offline.recover();
    List<dynamic>? data;
    var offline = false;
    try {
      data = await widget.api.call('GET', '/books', null, _quick) as List;
      await widget.api.prefs.setString('library', jsonEncode(data));
    } catch (_) {
      offline = true;
      final cached = widget.api.prefs.getString('library');
      if (cached != null) data = jsonDecode(cached) as List;
    }
    if (!offline) _syncBookmarks();
    final collections = await loadCollections(widget.api);
    if (!mounted) return;
    final books = [
      for (final l in data ?? [])
        BookSummary.fromJson(l as Map<String, dynamic>),
    ];
    // Hearts changed while offline show at once.
    SyncQueue(widget.api).applyToSummaries(books);
    setState(() {
      _books = books;
      _loading = false;
      _isOffline = offline;
      _collections = collections;
      if (offline && _offline.supported) _filter = LibraryFilter.downloaded;
    });
  }

  /// Sends bookmarks made offline and keeps the downloaded PDFs' bookmarks
  /// up to date on the device. Quiet: failures just wait for next time.
  Future<void> _syncBookmarks() async {
    await SyncQueue(widget.api).flush();
    final downloaded = [
      for (final id in _offline.bookIds) _offline.book(id),
    ].whereType<Book>();
    for (final book in downloaded) {
      await _offline.ensureCover(book.id);
    }
    await BookmarkStore(widget.api).syncDownloaded(downloaded);
  }

  Future<void> _toggleOfflineMode() async {
    final on = !widget.api.offlineMode;
    await widget.api.setOfflineMode(on);
    if (on) {
      _message(
          'Mode hors ligne : rien n’est envoyé tant que vous ne le désactivez pas');
    }
    setState(() => _loading = true);
    await _load(); // off: catches up with the server
    if (!on) await _syncBookmarks();
  }

  void _message(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _toggleFavourite(BookSummary book) async {
    final wanted = !book.favourite;
    setState(() => book.favourite = wanted);
    // Kept on the device; the server gets it when it can.
    await SyncQueue(widget.api).put(SyncQueue.favouriteKey(book.id),
        wanted ? 'PUT' : 'DELETE', '/favourites/${book.id}');
  }

  Future<void> _open(BookSummary summary) => _openBook(summary.id);

  /// Every recipe bookmarked in any book; one tap opens it at that page.
  Future<void> _showBookmarks() async {
    final chosen = await Navigator.of(context).push(MaterialPageRoute<PageMark>(
        builder: (_) => BookmarksScreen(api: widget.api)));
    if (chosen != null) {
      await _openBook(chosen.bookId, itemId: chosen.itemId, page: chosen.page);
    }
  }

  /// Search inside the books; a result opens the book at that page.
  Future<void> _searchInside() async {
    final chosen = await Navigator.of(context).push(
        MaterialPageRoute<SearchHit>(
            builder: (_) => SearchScreen(api: widget.api, initial: _query)));
    if (chosen != null) {
      await _openBook(chosen.bookId,
          itemId: chosen.itemId.isEmpty ? null : chosen.itemId,
          page: chosen.page > 0 ? chosen.page : null);
    }
  }

  Future<void> _openBook(String id, {String? itemId, int? page}) async {
    Book? book = _offline.book(id);
    var fromDevice = book != null;
    // Known to be offline and downloaded: don't wait for the server at all.
    if (book == null || !(_isOffline || widget.api.offlineMode)) {
      try {
        book = Book.fromJson(await widget.api
            .call('GET', '/books/$id', null, _quick) as Map<String, dynamic>);
        fromDevice = false;
      } catch (_) {
        // Fall back to the downloaded copy.
      }
    }
    if (!mounted) return;
    if (book == null) {
      _message('Ce livre n’est pas disponible hors ligne');
      return;
    }
    // What you did offline and hasn't reached the server yet.
    SyncQueue(widget.api).applyTo(book);
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ReaderScreen(
          api: widget.api,
          offline: _offline,
          downloads: _downloads,
          book: book!,
          serverUnreachable: fromDevice,
          startItemId: itemId,
          startPage: page),
    ));
    await _load();
  }

  Future<void> _rescan() async {
    _message('Resynchronisation de la bibliothèque…');
    try {
      final result = await widget.api.call('POST', '/scan') as Map;
      await _load();
      if (mounted) _message('${result['books']} livres trouvés');
    } catch (e) {
      if (mounted) _message('$e');
    }
  }

  IconData _icon(List<String> kinds) {
    if (kinds.contains('epub') && !kinds.contains('pdf')) {
      return Icons.menu_book_outlined;
    }
    if (kinds.contains('pages')) return Icons.photo_library_outlined;
    if (kinds.contains('video') && !kinds.contains('pdf')) {
      return Icons.play_circle_outline;
    }
    return Icons.picture_as_pdf_outlined;
  }

  void _toggleFolder(String path) {
    setState(() {
      if (!_openFolders.remove(path)) _openFolders.add(path);
    });
    widget.api.prefs.setStringList('open_folders', _openFolders.toList());
  }

  /// Right-click or long-press in the tree: change how a folder is read.
  Future<void> _folderMenu(TreeRow row, Offset position) async {
    if (!widget.api.isAdmin || _isOffline) return;
    final screen = MediaQuery.sizeOf(context);
    final rule = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(position.dx, position.dy,
          screen.width - position.dx, screen.height - position.dy),
      items: [
        PopupMenuItem(
            enabled: false,
            child: Text(row.name, overflow: TextOverflow.ellipsis)),
        if (row.book == null)
          const PopupMenuItem(
              value: 'book', child: Text('En faire un seul livre')),
        const PopupMenuItem(
            value: 'collection', child: Text('Séparer en livres distincts')),
        const PopupMenuItem(value: 'ignore', child: Text('Masquer')),
        const PopupMenuItem(value: 'auto', child: Text('Automatique')),
      ],
    );
    if (rule == null || !mounted) return;
    _message('Mise à jour de la bibliothèque…');
    try {
      await widget.api.call('PUT', '/folders/rule',
          {'path': row.path, 'rule': rule == 'auto' ? null : rule});
      await _load();
      if (mounted) {
        _message(rule == 'ignore'
            ? 'Masqué. Vous pouvez le rétablir dans Organiser les dossiers.'
            : 'Fait');
      }
    } catch (e) {
      if (mounted) _message('$e');
    }
  }

  Widget _treeLine(TreeRow row) {
    final book = row.book;
    final indent = row.depth * 24.0;
    final line = book != null
        ? _bookLine(book, indent: indent + 28, coverWidth: 48)
        : InkWell(
            onTap: () => _toggleFolder(row.path),
            child: Padding(
              padding: EdgeInsets.fromLTRB(12 + indent, 12, 12, 12),
              child: Row(
                children: [
                  Icon(row.expanded ? Icons.expand_more : Icons.chevron_right),
                  const SizedBox(width: 4),
                  Icon(row.expanded ? Icons.folder_open : Icons.folder),
                  const SizedBox(width: 12),
                  Expanded(
                      child: Text(row.name,
                          style: Theme.of(context).textTheme.titleMedium)),
                  Text('${row.count}'),
                ],
              ),
            ),
          );
    return MouseRegion(
      // Keep the browser's own menu away from our right-click.
      onEnter: (_) {
        if (kIsWeb) BrowserContextMenu.disableContextMenu();
      },
      onExit: (_) {
        if (kIsWeb) BrowserContextMenu.enableContextMenu();
      },
      child: GestureDetector(
        onSecondaryTapUp: (d) => _folderMenu(row, d.globalPosition),
        onLongPressStart: (d) => _folderMenu(row, d.globalPosition),
        child: line,
      ),
    );
  }

  /// The bin: the whole book, or only some of its files.
  Future<void> _removeDownload(BookSummary summary) async {
    if (_downloads.status(summary.id) != null) {
      _message('Attendez la fin du téléchargement');
      return;
    }
    final book = _offline.book(summary.id);
    if (book == null) return;
    final whole = await showModalBottomSheet<bool>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Supprimer tout le livre'),
              subtitle: Text(formatBytes(_offline.bookSize(summary.id))),
              onTap: () => Navigator.pop(sheet, true),
            ),
            ListTile(
              leading: const Icon(Icons.checklist),
              title: const Text('Choisir des fichiers à supprimer'),
              onTap: () => Navigator.pop(sheet, false),
            ),
          ],
        ),
      ),
    );
    if (whole == null || !mounted) return;
    if (whole) {
      await deleteBookDownload(context, _offline, summary.id, summary.title);
    } else {
      await deleteDownloadedFiles(context, _offline, book);
    }
    _redraw();
  }

  /// A book with a large cover.
  Widget _bookLine(BookSummary book,
      {double indent = 0, double coverWidth = 76}) {
    final text = Theme.of(context).textTheme;
    return InkWell(
      onTap: () => _open(book),
      child: Padding(
        padding: EdgeInsets.fromLTRB(12 + indent, 8, 8, 8),
        child: Row(
          children: [
            _cover(book, coverWidth),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(book.title, style: text.titleMedium),
                  const SizedBox(height: 4),
                  Text(
                    [
                      if (book.author.isNotEmpty) book.author,
                      book.category.replaceAll('_', ' '),
                    ].join(' · '),
                    style: text.bodyMedium,
                  ),
                  if (book.tags.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Wrap(
                        spacing: 4,
                        runSpacing: 2,
                        children: [
                          for (final tag in book.tags)
                            InkWell(
                              onTap: () => setState(() => _tag = tag),
                              child: Chip(
                                label: Text(tag,
                                    style: const TextStyle(fontSize: 11)),
                                visualDensity: VisualDensity.compact,
                                padding: EdgeInsets.zero,
                                materialTapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                              ),
                            ),
                        ],
                      ),
                    ),
                  if (_offline.bookIds.contains(book.id))
                    Text(
                        '${formatBytes(_offline.bookSize(book.id))} sur cet appareil',
                        style: text.bodySmall),
                  if (_downloads.status(book.id) case final status?)
                    Text(status,
                        style: text.bodySmall?.copyWith(
                            color: Theme.of(context).colorScheme.primary)),
                ],
              ),
            ),
            if (_filter == LibraryFilter.downloaded)
              IconButton(
                tooltip: 'Supprimer le téléchargement',
                icon: const Icon(Icons.delete_outline),
                onPressed: () => _removeDownload(book),
              ),
            if (!_isOffline && !widget.api.offlineMode)
              IconButton(
                tooltip: 'Modifier : nom et étiquettes',
                icon: const Icon(Icons.edit_outlined),
                onPressed: () => _edit(book),
              ),
            IconButton(
              tooltip: 'Favori',
              icon:
                  Icon(book.favourite ? Icons.favorite : Icons.favorite_border),
              color: book.favourite ? Colors.redAccent : null,
              onPressed: () => _toggleFavourite(book),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _edit(BookSummary book) async {
    final done = await editBook(context, widget.api,
        bookId: book.id,
        title: book.title,
        author: book.author,
        tags: book.tags);
    if (done != null) await _load();
  }

  Widget _coverImage(BookSummary book, Widget icon) {
    // A downloaded book keeps its cover on the device.
    final saved = _offline.coverPath(book.id);
    if (saved != null) {
      return Image(
        image: _offline.fileImage(saved),
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => icon,
      );
    }
    if (widget.api.offlineMode) return icon;
    return Image.network(
      widget.api.coverUri(book.id).toString(),
      fit: BoxFit.cover,
      frameBuilder: (_, image, frame, __) => frame == null ? icon : image,
      errorBuilder: (_, __, ___) => icon,
    );
  }

  /// The cover, or an icon while it loads and when there is none.
  Widget _cover(BookSummary book, double width) {
    final icon = ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Center(child: Icon(_icon(book.kinds), size: width / 2)),
    );
    return SizedBox(
      width: width,
      height: width * 1.4,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: _coverImage(book, icon),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final categories = {for (final l in _books) l.category}
        .where((c) => c.isNotEmpty)
        .toList()
      ..sort();
    final tags = ({for (final l in _books) ...l.tags}.toList()..sort());
    final shown = filterBooks(
      _books,
      query: _inText ? '' : _query,
      category: _category,
      tag: _tag,
      filter: _collectionId != null && _filter == LibraryFilter.all
          ? LibraryFilter.collection
          : _filter,
      downloaded: _offline.bookIds,
      inCollection: _collections
              .where((c) => c.id == _collectionId)
              .firstOrNull
              ?.bookIds ??
          const {},
    );
    // Searching or filtering opens every folder, so matches are visible.
    final rows = _tree
        ? treeRows(shown, _openFolders,
            openAll:
                (!_inText && _query.isNotEmpty) || _filter != LibraryFilter.all)
        : const <TreeRow>[];
    return Scaffold(
      appBar: AppBar(
        title: Text(_isOffline ? 'CookShelf (hors ligne)' : 'CookShelf'),
        actions: [
          IconButton(
              tooltip: _tree ? 'Vue en liste' : 'Vue en dossiers',
              onPressed: () {
                setState(() => _tree = !_tree);
                widget.api.prefs.setBool('tree_view', _tree);
              },
              icon: Icon(_tree ? Icons.view_list : Icons.account_tree)),
          if (_offline.supported)
            IconButton(
                tooltip: widget.api.offlineMode
                    ? 'Mode hors ligne activé : touchez pour utiliser le serveur'
                    : 'Mode hors ligne : n’utiliser que les livres téléchargés',
                onPressed: _toggleOfflineMode,
                icon: Icon(widget.api.offlineMode
                    ? Icons.cloud_off
                    : Icons.cloud_outlined),
                color: widget.api.offlineMode ? Colors.orangeAccent : null),
          IconButton(
              tooltip: 'Chercher dans les livres',
              onPressed: _searchInside,
              icon: const Icon(Icons.manage_search)),
          IconButton(
              tooltip: 'Mes recettes (marque-pages)',
              onPressed: _showBookmarks,
              icon: const Icon(Icons.bookmarks_outlined)),
          ThemeButton(api: widget.api),
          IconButton(
              tooltip: 'Actualiser',
              onPressed: _load,
              icon: const Icon(Icons.refresh)),
          PopupMenuButton<String>(
            onSelected: (choice) async {
              if (choice == 'logout') await widget.api.logout();
              if (choice == 'scan') await _rescan();
              if (choice == 'settings' && context.mounted) {
                await Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) =>
                        SettingsScreen(offline: _offline, api: widget.api)));
                _redraw();
              }
              if (choice == 'folders' && context.mounted) {
                await Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => FoldersScreen(api: widget.api)));
                await _load();
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'settings', child: Text('Réglages')),
              if (widget.api.isAdmin) ...[
                const PopupMenuItem(
                    value: 'folders', child: Text('Organiser les dossiers')),
                const PopupMenuItem(
                    value: 'scan',
                    child: Text('Resynchroniser la bibliothèque')),
              ],
              PopupMenuItem(
                  value: 'logout',
                  child: Text('Se déconnecter (${widget.api.username})')),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: TextField(
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: _inText
                    ? 'Mot à chercher dans le texte des livres (Entrée)'
                    : 'Titre, auteur, étiquette…',
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              textInputAction: TextInputAction.search,
              onChanged: (v) => setState(() => _query = v),
              onSubmitted: (_) {
                if (_inText && _query.trim().isNotEmpty) _searchInside();
              },
            ),
          ),
          if (!_isOffline && !widget.api.offlineMode)
            CheckboxListTile(
              dense: true,
              visualDensity: VisualDensity.compact,
              controlAffinity: ListTileControlAffinity.leading,
              contentPadding: const EdgeInsets.symmetric(horizontal: 12),
              title: const Text(
                  'Chercher dans le texte des livres (y compris OCR)'),
              value: _inText,
              onChanged: (v) {
                setState(() => _inText = v ?? false);
                widget.api.prefs.setBool('search_text', _inText);
              },
            ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                for (final (filter, label) in [
                  (LibraryFilter.all, 'Tous'),
                  (LibraryFilter.favourites, 'Favoris'),
                  (LibraryFilter.recent, 'Récents'),
                  if (_offline.supported)
                    (LibraryFilter.downloaded, 'Téléchargés'),
                ])
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: ChoiceChip(
                      label: Text(label),
                      selected: _filter == filter,
                      onSelected: (_) => setState(() => _filter = filter),
                    ),
                  ),
                const SizedBox(width: 12),
                DropdownButton<String?>(
                  value: categories.contains(_category) ? _category : null,
                  items: [
                    const DropdownMenuItem(
                        child: Text('Toutes les catégories')),
                    for (final c in categories)
                      DropdownMenuItem(
                          value: c, child: Text(c.replaceAll('_', ' '))),
                  ],
                  onChanged: (v) => setState(() => _category = v),
                ),
                if (tags.isNotEmpty) ...[
                  const SizedBox(width: 12),
                  DropdownButton<String?>(
                    value: tags.contains(_tag) ? _tag : null,
                    items: [
                      const DropdownMenuItem(
                          child: Text('Toutes les étiquettes')),
                      for (final t in tags)
                        DropdownMenuItem(value: t, child: Text(t)),
                    ],
                    onChanged: (v) => setState(() => _tag = v),
                  ),
                ],
                if (_collections.isNotEmpty) ...[
                  const SizedBox(width: 12),
                  DropdownButton<int?>(
                    value: _collections.any((c) => c.id == _collectionId)
                        ? _collectionId
                        : null,
                    items: [
                      const DropdownMenuItem(
                          child: Text('Toutes les collections')),
                      for (final c in _collections)
                        DropdownMenuItem(value: c.id, child: Text(c.name)),
                    ],
                    onChanged: (v) => setState(() => _collectionId = v),
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : shown.isEmpty
                    ? const Center(child: Text('Aucun livre'))
                    : ListView.builder(
                        itemCount: _tree ? rows.length : shown.length,
                        itemBuilder: (context, index) => _tree
                            ? _treeLine(rows[index])
                            : _bookLine(shown[index]),
                      ),
          ),
        ],
      ),
    );
  }
}
