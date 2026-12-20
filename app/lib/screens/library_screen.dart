import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../downloads.dart';
import '../favourite_pages.dart';
import '../file_tree.dart';
import '../models.dart';
import '../bookmark_sync.dart';
import '../offline.dart';
import '../sync_queue.dart';
import '../tree.dart';
import '../widgets/theme_button.dart';
import 'folders_screen.dart';
import 'settings_screen.dart';
import 'study_screen.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key, required this.api});

  final Api api;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  late final Offline _offline = Offline(widget.api);
  late final Downloads _downloads = Downloads(_offline);
  List<LessonSummary> _lessons = [];
  LibraryFilter _filter = LibraryFilter.all;
  String _query = '';
  String? _category;
  bool _loading = true;
  bool _isOffline = false;
  late bool _tree = widget.api.prefs.getBool('tree_view') ?? false;
  late final Set<String> _openFolders =
      (widget.api.prefs.getStringList('open_folders') ?? []).toSet();

  late final AppLifecycleListener _lifecycle;
  final _askedAbout = <String>{};
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    _downloads.addListener(_redraw);
    _lifecycle = AppLifecycleListener(onResume: _offerReady);
    _load();
  }

  Future<void> _offerReady() async {
    if (_asking || !_offline.supported || widget.api.offlineMode) return;
    _asking = true;
    try {
      await offerReadyDownloads(context, _offline, _downloads, _askedAbout);
    } finally {
      _asking = false;
    }
  }

  /// A dead server must not keep the app waiting for a minute.
  static const _quick = Duration(seconds: 5);

  void _redraw() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _downloads.removeListener(_redraw);
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    // Downloads that finished while the app was closed.
    await _offline.recover();
    List<dynamic>? data;
    var offline = false;
    try {
      data = await widget.api.call('GET', '/lessons', null, _quick) as List;
      await widget.api.prefs.setString('library', jsonEncode(data));
    } catch (_) {
      offline = true;
      final cached = widget.api.prefs.getString('library');
      if (cached != null) data = jsonDecode(cached) as List;
    }
    if (!offline) _syncBookmarks();
    if (!mounted) return;
    if (!offline) _offerReady();
    final lessons = [
      for (final l in data ?? [])
        LessonSummary.fromJson(l as Map<String, dynamic>),
    ];
    // Hearts changed while offline show at once.
    SyncQueue(widget.api).applyToSummaries(lessons);
    setState(() {
      _lessons = lessons;
      _loading = false;
      _isOffline = offline;
      if (offline && _offline.supported) _filter = LibraryFilter.downloaded;
    });
  }

  /// Sends bookmarks made offline and keeps the downloaded PDFs' bookmarks
  /// up to date on the device. Quiet: failures just wait for next time.
  Future<void> _syncBookmarks() async {
    await SyncQueue(widget.api).flush();
    final downloaded = [
      for (final id in _offline.lessonIds) _offline.lesson(id),
    ].whereType<Lesson>();
    for (final lesson in downloaded) {
      await _offline.ensureCover(lesson.id);
    }
    await BookmarkStore(widget.api).syncDownloaded(downloaded);
  }

  Future<void> _toggleOfflineMode() async {
    final on = !widget.api.offlineMode;
    await widget.api.setOfflineMode(on);
    if (on) {
      _message('Offline mode: nothing is sent until you turn it off');
    }
    setState(() => _loading = true);
    await _load(); // off: catches up with the server
    if (!on) await _syncBookmarks();
  }

  void _message(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _toggleFavourite(LessonSummary lesson) async {
    final wanted = !lesson.favourite;
    setState(() => lesson.favourite = wanted);
    // Kept on the device; the server gets it when it can.
    await SyncQueue(widget.api).put(SyncQueue.favouriteKey(lesson.id),
        wanted ? 'PUT' : 'DELETE', '/favourites/${lesson.id}');
  }

  Future<void> _open(LessonSummary summary) => _openLesson(summary.id);

  /// Lists the hearted PDF pages; one tap opens the lesson at that page.
  Future<void> _showFavouritePages() async {
    final hearts = FavouritePages(widget.api);
    final chosen = await showModalBottomSheet<FavouritePage>(
      context: context,
      builder: (sheet) => StatefulBuilder(
        builder: (sheet, redraw) {
          final pages = hearts.all();
          if (pages.isEmpty) {
            return const Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                  'No favourite pages yet. In a PDF, open Bookmarks and tap '
                  'the heart on one.'),
            );
          }
          return ListView(
            children: [
              for (final f in pages)
                ListTile(
                  leading: const Icon(Icons.favorite, color: Colors.redAccent),
                  title: Text(f.title),
                  subtitle: Text('${f.lessonTitle} · p. ${f.page}'),
                  onTap: () => Navigator.pop(sheet, f),
                  trailing: IconButton(
                    tooltip: 'Remove from favourite pages',
                    icon: const Icon(Icons.close),
                    onPressed: () async {
                      await hearts.remove(f.itemId, f.page);
                      redraw(() {});
                    },
                  ),
                ),
            ],
          );
        },
      ),
    );
    if (chosen != null) {
      await _openLesson(chosen.lessonId,
          itemId: chosen.itemId, page: chosen.page);
    }
  }

  Future<void> _openLesson(String id, {String? itemId, int? page}) async {
    Lesson? lesson = _offline.lesson(id);
    var fromDevice = lesson != null;
    // Known to be offline and downloaded: don't wait for the server at all.
    if (lesson == null || !(_isOffline || widget.api.offlineMode)) {
      try {
        lesson = Lesson.fromJson(
            await widget.api.call('GET', '/lessons/$id', null, _quick)
                as Map<String, dynamic>);
        fromDevice = false;
      } catch (_) {
        // Fall back to the downloaded copy.
      }
    }
    if (!mounted) return;
    if (lesson == null) {
      _message('This lesson is not available offline');
      return;
    }
    // What you did offline and hasn't reached the server yet.
    SyncQueue(widget.api).applyTo(lesson);
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => StudyScreen(
          api: widget.api,
          offline: _offline,
          downloads: _downloads,
          lesson: lesson!,
          serverUnreachable: fromDevice,
          startItemId: itemId,
          startPage: page),
    ));
    await _load();
  }

  Future<void> _rescan() async {
    _message('Scanning library…');
    try {
      final result = await widget.api.call('POST', '/scan') as Map;
      await _load();
      if (mounted) _message('Found ${result['lessons']} lessons');
    } catch (e) {
      if (mounted) _message('$e');
    }
  }

  IconData _icon(List<String> kinds) {
    if (kinds.contains('video') || kinds.contains('dvd')) {
      return Icons.smart_display_outlined;
    }
    if (kinds.contains('audio')) return Icons.headphones_outlined;
    return Icons.description_outlined;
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
        if (row.lesson == null)
          const PopupMenuItem(
              value: 'lesson', child: Text('Make this one lesson')),
        const PopupMenuItem(
            value: 'collection', child: Text('Split into separate lessons')),
        const PopupMenuItem(value: 'ignore', child: Text('Hide')),
        const PopupMenuItem(value: 'auto', child: Text('Automatic')),
      ],
    );
    if (rule == null || !mounted) return;
    _message('Updating library…');
    try {
      await widget.api.call('PUT', '/folders/rule',
          {'path': row.path, 'rule': rule == 'auto' ? null : rule});
      await _load();
      if (mounted) {
        _message(rule == 'ignore'
            ? 'Hidden. Bring it back from Organise folders.'
            : 'Done');
      }
    } catch (e) {
      if (mounted) _message('$e');
    }
  }

  Widget _treeLine(TreeRow row) {
    final lesson = row.lesson;
    final indent = row.depth * 24.0;
    final line = lesson != null
        ? _lessonLine(lesson, indent: indent + 28, coverWidth: 48)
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

  /// The bin: the whole lesson, or only some of its files.
  Future<void> _removeDownload(LessonSummary summary) async {
    if (_downloads.status(summary.id) != null) {
      _message('Wait for the download to finish first');
      return;
    }
    final lesson = _offline.lesson(summary.id);
    if (lesson == null) return;
    final whole = await showModalBottomSheet<bool>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Delete the whole lesson'),
              subtitle: Text(formatBytes(_offline.lessonSize(summary.id))),
              onTap: () => Navigator.pop(sheet, true),
            ),
            ListTile(
              leading: const Icon(Icons.checklist),
              title: const Text('Choose files or folders to delete'),
              onTap: () => Navigator.pop(sheet, false),
            ),
          ],
        ),
      ),
    );
    if (whole == null || !mounted) return;
    if (whole) {
      await deleteLessonDownload(context, _offline, summary.id, summary.title);
    } else {
      await deleteDownloadedFiles(context, _offline, lesson);
    }
    _redraw();
  }

  /// A lesson with a large cover.
  Widget _lessonLine(LessonSummary lesson,
      {double indent = 0, double coverWidth = 76}) {
    final text = Theme.of(context).textTheme;
    return InkWell(
      onTap: () => _open(lesson),
      child: Padding(
        padding: EdgeInsets.fromLTRB(12 + indent, 8, 8, 8),
        child: Row(
          children: [
            _cover(lesson, coverWidth),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(lesson.title, style: text.titleMedium),
                  const SizedBox(height: 4),
                  Text(
                    [
                      if (lesson.artist.isNotEmpty) lesson.artist,
                      lesson.category.replaceAll('_', ' '),
                    ].join(' · '),
                    style: text.bodyMedium,
                  ),
                  if (_offline.lessonIds.contains(lesson.id))
                    Text(
                        '${formatBytes(_offline.lessonSize(lesson.id))} on this device',
                        style: text.bodySmall),
                  if (_downloads.status(lesson.id) case final status?)
                    Text(status,
                        style: text.bodySmall?.copyWith(
                            color: Theme.of(context).colorScheme.primary)),
                ],
              ),
            ),
            if (_filter == LibraryFilter.downloaded)
              IconButton(
                tooltip: 'Delete download',
                icon: const Icon(Icons.delete_outline),
                onPressed: () => _removeDownload(lesson),
              ),
            IconButton(
              tooltip: 'Favourite',
              icon: Icon(
                  lesson.favourite ? Icons.favorite : Icons.favorite_border),
              color: lesson.favourite ? Colors.redAccent : null,
              onPressed: () => _toggleFavourite(lesson),
            ),
          ],
        ),
      ),
    );
  }

  Widget _coverImage(LessonSummary lesson, Widget icon) {
    // A downloaded lesson keeps its cover on the device.
    final saved = _offline.coverPath(lesson.id);
    if (saved != null) {
      return Image(
        image: _offline.fileImage(saved),
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => icon,
      );
    }
    if (widget.api.offlineMode) return icon;
    return Image.network(
      widget.api.coverUri(lesson.id).toString(),
      fit: BoxFit.cover,
      frameBuilder: (_, image, frame, __) => frame == null ? icon : image,
      errorBuilder: (_, __, ___) => icon,
    );
  }

  /// The cover, or an icon while it loads and when there is none.
  Widget _cover(LessonSummary lesson, double width) {
    final icon = ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Center(child: Icon(_icon(lesson.kinds), size: width / 2)),
    );
    return SizedBox(
      width: width,
      height: width * 1.4,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: _coverImage(lesson, icon),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final categories = {for (final l in _lessons) l.category}
        .where((c) => c.isNotEmpty)
        .toList()
      ..sort();
    final shown = filterLessons(
      _lessons,
      query: _query,
      category: _category,
      filter: _filter,
      downloaded: _offline.lessonIds,
    );
    // Searching or filtering opens every folder, so matches are visible.
    final rows = _tree
        ? treeRows(shown, _openFolders,
            openAll: _query.isNotEmpty || _filter != LibraryFilter.all)
        : const <TreeRow>[];
    return Scaffold(
      appBar: AppBar(
        title: Text(_isOffline ? 'CookShelf (offline)' : 'CookShelf'),
        actions: [
          IconButton(
              tooltip: _tree ? 'List view' : 'Folder view',
              onPressed: () {
                setState(() => _tree = !_tree);
                widget.api.prefs.setBool('tree_view', _tree);
              },
              icon: Icon(_tree ? Icons.view_list : Icons.account_tree)),
          if (_offline.supported)
            IconButton(
                tooltip: widget.api.offlineMode
                    ? 'Offline mode is on: tap to use the server'
                    : 'Offline mode: use only downloaded lessons',
                onPressed: _toggleOfflineMode,
                icon: Icon(widget.api.offlineMode
                    ? Icons.cloud_off
                    : Icons.cloud_outlined),
                color: widget.api.offlineMode ? Colors.orangeAccent : null),
          IconButton(
              tooltip: 'Favourite pages',
              onPressed: _showFavouritePages,
              icon: const Icon(Icons.bookmark_added_outlined)),
          ThemeButton(api: widget.api),
          IconButton(
              tooltip: 'Refresh',
              onPressed: _load,
              icon: const Icon(Icons.refresh)),
          PopupMenuButton<String>(
            onSelected: (choice) async {
              if (choice == 'logout') await widget.api.logout();
              if (choice == 'scan') await _rescan();
              if (choice == 'settings' && context.mounted) {
                await Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => SettingsScreen(offline: _offline, api: widget.api)));
                _redraw();
              }
              if (choice == 'folders' && context.mounted) {
                await Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => FoldersScreen(api: widget.api)));
                await _load();
              }
            },
            itemBuilder: (_) => [
              if (_offline.supported)
                const PopupMenuItem(value: 'settings', child: Text('Settings')),
              if (widget.api.isAdmin) ...[
                const PopupMenuItem(
                    value: 'folders', child: Text('Organise folders')),
                const PopupMenuItem(
                    value: 'scan', child: Text('Rescan library')),
              ],
              PopupMenuItem(
                  value: 'logout',
                  child: Text('Log out ${widget.api.username}')),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: TextField(
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Search artist, title…',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                for (final (filter, label) in [
                  (LibraryFilter.all, 'All'),
                  (LibraryFilter.favourites, 'Favourites'),
                  (LibraryFilter.recent, 'Recent'),
                  if (_offline.supported)
                    (LibraryFilter.downloaded, 'Downloaded'),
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
                    const DropdownMenuItem(child: Text('All categories')),
                    for (final c in categories)
                      DropdownMenuItem(
                          value: c, child: Text(c.replaceAll('_', ' '))),
                  ],
                  onChanged: (v) => setState(() => _category = v),
                ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : shown.isEmpty
                    ? const Center(child: Text('No lessons here'))
                    : ListView.builder(
                        itemCount: _tree ? rows.length : shown.length,
                        itemBuilder: (context, index) => _tree
                            ? _treeLine(rows[index])
                            : _lessonLine(shown[index]),
                      ),
          ),
        ],
      ),
    );
  }
}
