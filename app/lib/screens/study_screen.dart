import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../api.dart';
import '../sync_queue.dart';
import '../downloads.dart';
import '../file_tree.dart';
import '../fullscreen.dart';
import '../metronome/controller.dart';
import '../models.dart';
import '../offline.dart';
import '../widgets/document_pane.dart';
import '../widgets/media_pane.dart';
import '../widgets/metronome_drawer.dart';
import '../widgets/metronome_icon.dart';
import '../widgets/pane.dart';
import '../widgets/split_view.dart';
import '../widgets/theme_button.dart';
import '../widgets/not_downloaded.dart';
import 'files_screen.dart';

class StudyScreen extends StatefulWidget {
  const StudyScreen({
    super.key,
    required this.api,
    required this.offline,
    required this.downloads,
    required this.lesson,
    this.startItemId,
    this.startPage,
    this.serverUnreachable = false,
  });

  /// The lesson was opened from its downloaded copy: files that are not on
  /// the device can't be shown.
  final bool serverUnreachable;

  final Api api;
  final Offline offline;
  final Downloads downloads;
  final Lesson lesson;

  /// Opens this PDF at this page, as from a favourite page.
  final String? startItemId;
  final int? startPage;

  @override
  State<StudyScreen> createState() => _StudyScreenState();
}

class _StudyScreenState extends State<StudyScreen> {
  // One key per file: picking another file must build a new player or viewer,
  // not hand the old one a new file.
  GlobalKey<MediaPaneState>? get _player =>
      _media.isEmpty ? null : GlobalObjectKey<MediaPaneState>(_media[_track]);
  GlobalKey<DocumentPaneState>? get _viewer => _documents.isEmpty
      ? null
      : GlobalObjectKey<DocumentPaneState>(_documents[_document]);
  late final void Function() _stopListening;
  bool _fullscreen = false;
  final _scaffold = GlobalKey<ScaffoldState>();
  late final MetronomeController _metronome =
      MetronomeController(widget.api.prefs);

  /// Set while the PDF alone fills the screen: the view to go back to.
  ViewMode? _beforePdfFullscreen;
  late final List<LessonItem> _media = widget.lesson.media;
  late final List<LessonItem> _documents = widget.lesson.documents;
  late ViewMode _mode;
  late ViewMode _split;
  final _dismissed = <String>{};

  bool get _hasBoth => _media.isNotEmpty && _documents.isNotEmpty;
  int _track = 0;
  int _document = 0;
  bool _autoPlay = false;
  String? get _downloading => widget.downloads.status(widget.lesson.id);

  void _redraw() {
    if (mounted) setState(() {});
  }

  /// Files the user asked to stream although the server seemed away.
  final _tryAnyway = <String>{};

  bool _unavailable(LessonItem item) =>
      widget.offline.supported &&
      item.isDownloadable &&
      widget.offline.filePath(widget.lesson.id, item.id) == null &&
      (widget.api.offlineMode ||
          (widget.serverUnreachable && !_tryAnyway.contains(item.id)));

  Widget _placeholder(LessonItem item) => NotDownloaded(
        item: item,
        onDownload: widget.api.offlineMode || _downloading != null
            ? null
            : () => _download([item]),
        onTryAnyway: widget.api.offlineMode
            ? null
            : () => setState(() => _tryAnyway.add(item.id)),
      );

  // Keeps the screen from dimming while you play along. Remembered.
  late bool _keepAwake = widget.api.prefs.getBool('keep_awake') ?? false;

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

  @override
  void initState() {
    super.initState();
    widget.downloads.addListener(_redraw);
    if (_keepAwake) _applyKeepAwake();
    final view = WidgetsBinding.instance.platformDispatcher.views.first;
    final portrait = view.physicalSize.height > view.physicalSize.width;
    final saved = widget.api.prefs.getInt('view_mode') ??
        (portrait ? ViewMode.stacked : ViewMode.sideBySide).index;
    _split = portrait ? ViewMode.stacked : ViewMode.sideBySide;
    _mode = _media.isEmpty
        ? ViewMode.document
        : _documents.isEmpty
            ? ViewMode.video
            : ViewMode.values[saved.clamp(0, ViewMode.values.length - 1)];
    // Resume at the last part that was started.
    final started =
        _media.lastIndexWhere((i) => (i.progress ?? 0) > 0);
    if (started >= 0) _track = started;
    if (_isSplit(_mode)) _split = _mode;
    // With only part of the lesson on the device, open on what is there.
    if (_media.isNotEmpty && _unavailable(_media[_track])) {
      final there = _media.indexWhere((i) => !_unavailable(i));
      if (there >= 0) {
        _track = there;
      } else if (_documents.any((i) => !_unavailable(i))) {
        _mode = ViewMode.document;
      }
    }
    _applyLink();
    if (_documents.isNotEmpty && _unavailable(_documents[_document])) {
      final there = _documents.indexWhere((i) => !_unavailable(i));
      if (there >= 0) {
        _document = there;
      } else if (_media.any((i) => !_unavailable(i))) {
        _mode = ViewMode.video;
      }
    }
    _openStartPage();
    _stopListening = listenFullscreenExit(() {
      if (mounted) setState(_leftFullscreen);
    });
  }

  @override
  void dispose() {
    widget.downloads.removeListener(_redraw);
    _metronome.dispose();
    _stopListening();
    if (_keepAwake) WakelockPlus.disable().catchError((_) {});
    if (_fullscreen) setFullscreen(false);
    super.dispose();
  }

  void _toggleFullscreen() {
    setState(() => _fullscreen ? _leftFullscreen() : _fullscreen = true);
    setFullscreen(_fullscreen);
  }

  void _leftFullscreen() {
    _fullscreen = false;
    _mode = _beforePdfFullscreen ?? _mode;
    _beforePdfFullscreen = null;
  }

  /// The button on the PDF: hides everything else, including the video, which
  /// keeps playing.
  void _togglePdfFullscreen() {
    if (!_fullscreen) {
      _beforePdfFullscreen = _mode;
      _mode = ViewMode.document;
    }
    _toggleFullscreen();
  }

  /// Arrow keys turn pages, or skip the video when only the video is shown.
  void _arrow(int direction) {
    if (_mode == ViewMode.video) {
      _player?.currentState?.skip(5 * direction);
    } else if (direction < 0) {
      _viewer?.currentState?.previousPage();
    } else {
      _viewer?.currentState?.nextPage();
    }
  }

  static bool _isSplit(ViewMode mode) =>
      mode == ViewMode.sideBySide || mode == ViewMode.stacked;

  void _setMode(ViewMode mode) {
    if (_isSplit(mode)) _split = mode;
    setState(() => _mode = mode);
    widget.api.prefs.setInt('view_mode', mode.index);
  }

  /// Flip between video and tab; from a split view, go to the tab.
  void _swap() {
    if (!_hasBoth) return;
    _setMode(
        _mode == ViewMode.document ? ViewMode.video : ViewMode.document);
  }

  void _play(int track) => setState(() {
        _track = track;
        _autoPlay = true;
        _applyLink();
      });

  /// Goes to the page a favourite points at, and makes sure the PDF is shown.
  void _openStartPage() {
    final n = _documents.indexWhere((d) => d.id == widget.startItemId);
    final page = widget.startPage;
    if (n < 0 || page == null) return;
    _document = n;
    _documents[n].progress = page.toDouble();
    if (_mode == ViewMode.video) _mode = _split;
  }

  /// Opens the PDF page linked to the current video or audio file.
  void _applyLink() {
    if (_media.isEmpty) return;
    final link = widget.lesson.links[_media[_track].id];
    if (link == null) return;
    final n = _documents.indexWhere((d) => d.id == link.documentId);
    if (n < 0) return;
    if (_documents[n].kind == 'pdf') {
      _documents[n].progress = link.page.toDouble();
    }
    if (n == _document) _viewer?.currentState?.showPage(link.page);
    _document = n;
  }

  int get _page => _documents[_document].progress?.round() ?? 1;

  /// Whether the current video is linked to exactly what is on screen.
  bool get _linkedHere {
    final link = widget.lesson.links[_media[_track].id];
    return link != null &&
        link.documentId == _documents[_document].id &&
        (_documents[_document].kind != 'pdf' || link.page == _page);
  }

  Future<void> _saveLink(PageLink link) async {
    // Kept on the device first; the server gets it when it can.
    await SyncQueue(widget.api).put(
        SyncQueue.linkKey(widget.lesson.id, link.mediaId),
        'PUT',
        '/lessons/${widget.lesson.id}/links/${link.mediaId}',
        {'document_id': link.documentId, 'page': link.page});
    if (!mounted) return;
    setState(() => widget.lesson.links[link.mediaId] = link);
    _message('Linked: this will open with the video');
  }

  Future<void> _removeLink(String mediaId) async {
    await SyncQueue(widget.api).put(
        SyncQueue.linkKey(widget.lesson.id, mediaId),
        'DELETE',
        '/lessons/${widget.lesson.id}/links/$mediaId');
    if (!mounted) return;
    setState(() => widget.lesson.links.remove(mediaId));
    _message('Link removed');
  }

  Widget _linkButton() {
    final mediaId = _media[_track].id;
    final linked = _linkedHere;
    return IconButton(
      tooltip: linked ? 'Unlink from this video' : 'Link this page to the video',
      visualDensity: VisualDensity.compact,
      isSelected: linked,
      onPressed: () => linked
          ? _removeLink(mediaId)
          : _saveLink(PageLink(
              mediaId: mediaId,
              documentId: _documents[_document].id,
              page: _page)),
      icon: const Icon(Icons.add_link),
      selectedIcon: const Icon(Icons.link),
    );
  }

  /// Offers the PDF whose name matches the current video, until confirmed.
  Widget? _suggestion() {
    if (!_hasBoth) return null;
    final mediaId = _media[_track].id;
    final guess = widget.lesson.suggestions[mediaId];
    if (guess == null ||
        widget.lesson.links.containsKey(mediaId) ||
        _dismissed.contains(mediaId)) {
      return null;
    }
    final n = _documents.indexWhere((d) => d.id == guess.documentId);
    if (n < 0) return null;
    return Material(
      color: Theme.of(context).colorScheme.secondaryContainer,
      child: Row(
        children: [
          const SizedBox(width: 8),
          Expanded(
            child: Text('Match: ${_documents[n].label}',
                maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          TextButton(
            onPressed: () {
              setState(() => _document = n);
              _saveLink(guess);
            },
            child: const Text('Link'),
          ),
          IconButton(
            tooltip: 'Dismiss',
            visualDensity: VisualDensity.compact,
            onPressed: () => setState(() => _dismissed.add(mediaId)),
            icon: const Icon(Icons.close, size: 18),
          ),
        ],
      ),
    );
  }

  void _message(String text) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(text)));

  Future<void> _toggleFavourite() async {
    final lesson = widget.lesson;
    final wanted = !lesson.favourite;
    setState(() => lesson.favourite = wanted);
    await SyncQueue(widget.api).put(SyncQueue.favouriteKey(lesson.id),
        wanted ? 'PUT' : 'DELETE', '/favourites/${lesson.id}');
  }

  /// Returns 'original', a height such as '480', or null if cancelled.
  Future<String?> _askQuality() async {
    const options = [
      ('original', 'Original', 'Largest, ready at once'),
      ('720', '720p', 'Up to about 16 MB a minute'),
      ('480', '480p', 'Up to about 8 MB a minute'),
      ('360', '360p', 'Smallest: about 5 MB a minute at most'),
    ];
    final last = widget.api.prefs.getString('download_quality') ?? 'original';
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Download quality'),
        children: [
          for (final (value, name, detail) in options)
            ListTile(
              title: Text(name),
              subtitle: Text(detail),
              selected: value == last,
              trailing: value == last ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(context, value),
            ),
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 8, 24, 0),
            child: Text('Smaller copies are made by the server first, '
                'which can take a few minutes.'),
          ),
        ],
      ),
    );
    if (choice != null) {
      await widget.api.prefs.setString('download_quality', choice);
    }
    return choice;
  }

  Future<void> _download(List<LessonItem> items) async {
    String? quality;
    if (items.any((i) => i.kind == 'video')) {
      final choice = await _askQuality();
      if (choice == null || !mounted) return;
      if (choice != 'original') quality = choice;
    }
    await widget.downloads.start(widget.lesson,
        quality: quality, only: {for (final i in items) i.id});
  }

  Future<void> _downloadMenu() async {
    final lesson = widget.lesson;
    final offline = widget.offline;
    final all = lesson.items.where((i) => i.isDownloadable).toList();
    final missing =
        all.where((i) => offline.filePath(lesson.id, i.id) == null).toList();
    final saved = offline.lessonIds.contains(lesson.id);
    final sizes = missing.map((i) => i.size).whereType<int>();
    final size = sizes.isEmpty
        ? null
        : formatBytes(sizes.fold(0, (a, b) => a + b));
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
                        '${all.length - missing.length} of ${all.length} files downloaded'),
                    subtitle: Text(
                        '${formatBytes(offline.lessonSize(lesson.id))} on this device'),
                  ),
                if (missing.isNotEmpty) ...[
                  option(
                      'all',
                      Icons.download_outlined,
                      saved ? "Download what's missing" : 'Download all',
                      [
                        '${missing.length} ${missing.length == 1 ? 'file' : 'files'}',
                        if (size != null) size,
                      ].join(' · ')),
                  option('choose', Icons.checklist, 'Choose what to download'),
                ],
                if (saved) ...[
                  option('delete', Icons.folder_delete_outlined,
                      'Choose files or folders to delete'),
                  option('remove', Icons.delete_outline,
                      'Delete the whole lesson from this device'),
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
        await _download(missing);
      case 'choose':
        final ids =
            await Navigator.of(context).push(MaterialPageRoute<Set<String>>(
          builder: (_) => FilesScreen(
            lesson: lesson,
            deleting: false,
            sizeOnDevice: (id) => offline.fileSize(lesson.id, id),
          ),
        ));
        if (ids == null || !mounted) return;
        await _download(missing.where((i) => ids.contains(i.id)).toList());
      case 'delete':
        await deleteDownloadedFiles(context, offline, lesson);
        _redraw();
      case 'remove':
        await deleteLessonDownload(context, offline, lesson.id, lesson.title);
        _redraw();
    }
  }

  static const _shortcuts = [
    ('Space', 'Play / pause'),
    ('\u2190  \u2192', 'Previous / next PDF page\n(video only view: skip 5 s)'),
    ('H  L', 'Video back / forward 5 s'),
    ('M', 'Mute / unmute'),
    ('N', 'Metronome on / off'),
    ('C', 'Add a chapter here'),
    ('B', 'Bookmark this PDF page'),
    ('A', 'Start / pause PDF autoscroll'),
    ('K  J', 'Autoscroll faster / slower\n(or \u2191  \u2193)'),
    ('S', 'Swap video and PDF'),
    ('F', 'Full screen'),
    ('?', 'Show this list'),
  ];

  void _showShortcuts() {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Keyboard shortcuts'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (keys, what) in _shortcuts)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      SizedBox(
                          width: 72,
                          child: Text(keys,
                              style: const TextStyle(
                                  fontWeight: FontWeight.bold))),
                      Flexible(child: Text(what)),
                    ],
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close')),
        ],
      ),
    );
  }

  void _showFiles() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) {
        Widget tile(LessonItem item, IconData icon, bool selected,
                VoidCallback onTap) =>
            ListTile(
              leading: Icon(icon),
              title: Text(item.label),
              trailing:
                  Text(item.format, style: const TextStyle(fontSize: 12)),
              selected: selected,
              onTap: () {
                Navigator.pop(context);
                onTap();
              },
            );
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.7,
          builder: (context, controller) => ListView(
            controller: controller,
            children: [
              for (final (n, item) in _media.indexed)
                tile(
                    item,
                    item.kind == 'audio'
                        ? Icons.audiotrack
                        : Icons.movie_outlined,
                    n == _track, () {
                  _play(n);
                  if (_mode == ViewMode.document) _setMode(ViewMode.video);
                }),
              if (_documents.isNotEmpty) const Divider(),
              for (final (n, item) in _documents.indexed)
                tile(item, Icons.description_outlined, n == _document, () {
                  setState(() => _document = n);
                  if (_mode == ViewMode.video) _setMode(ViewMode.document);
                }),
              if (widget.lesson.others.isNotEmpty) const Divider(),
              for (final item in widget.lesson.others)
                tile(item, Icons.download_outlined, false, () {
                  launchUrl(widget.api.fileUri(item.id, download: true),
                      mode: LaunchMode.externalApplication);
                }),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final lesson = widget.lesson;
    final downloaded = widget.offline.lessonIds.contains(lesson.id);
    final player = _media.isEmpty
        ? const Center(child: Text('No video or audio in this lesson'))
        : _unavailable(_media[_track])
        ? _placeholder(_media[_track])
        : MediaPane(
            key: _player,
            api: widget.api,
            offline: widget.offline,
            lessonId: lesson.id,
            item: _media[_track],
            autoPlay: _autoPlay,
            onFinished: () {
              if (_track + 1 < _media.length) _play(_track + 1);
            },
          );
    final document = _documents.isEmpty
        ? const Center(child: Text('No PDF in this lesson'))
        : _unavailable(_documents[_document])
        ? _placeholder(_documents[_document])
        : DocumentPane(
            fullscreen: _fullscreen,
            onFullscreen: _togglePdfFullscreen,
            key: _viewer,
            api: widget.api,
            offline: widget.offline,
            lessonId: lesson.id,
            lessonTitle: lesson.title,
            item: _documents[_document],
            onPreviousDocument:
                _document > 0 ? () => setState(() => _document--) : null,
            onNextDocument: _document + 1 < _documents.length
                ? () => setState(() => _document++)
                : null,
            onPage: () => setState(() {}),
          );
    final split = _isSplit(_mode);
    final videoPane = Pane(
      files: _media,
      selected: _track,
      onSelected: _play,
      actions: [
        if (_hasBoth && _mode == ViewMode.video)
          TextButton.icon(
            onPressed: () => _setMode(_split),
            icon: const Icon(Icons.description_outlined),
            label: const Text('Show PDF'),
          ),
      ],
      onClose: split ? () => _setMode(ViewMode.document) : null,
      closeTooltip: 'Close video',
      child: player,
    );
    final documentPane = Pane(
      files: _documents,
      selected: _document,
      onSelected: (n) => setState(() => _document = n),
      actions: [
        if (_hasBoth) _linkButton(),
        if (_hasBoth && _mode == ViewMode.document)
          TextButton.icon(
            onPressed: () => _setMode(_split),
            icon: const Icon(Icons.movie_outlined),
            label: const Text('Show video'),
          ),
      ],
      onClose: split ? () => _setMode(ViewMode.video) : null,
      closeTooltip: 'Close PDF',
      banner: _suggestion(),
      child: document,
    );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyS): _swap,
        const CharacterActivator('?'): _showShortcuts,
        const SingleActivator(LogicalKeyboardKey.keyA): () =>
            _viewer?.currentState?.toggleAutoscroll(),
        // Vim style: K is up (faster), J is down (slower).
        const SingleActivator(LogicalKeyboardKey.keyK): () =>
            _viewer?.currentState?.changeTempo(5),
        const SingleActivator(LogicalKeyboardKey.keyJ): () =>
            _viewer?.currentState?.changeTempo(-5),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _viewer?.currentState?.changeTempo(5),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _viewer?.currentState?.changeTempo(-5),
        const SingleActivator(LogicalKeyboardKey.space): () =>
            _player?.currentState?.togglePlay(),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _arrow(-1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _arrow(1),
        const SingleActivator(LogicalKeyboardKey.keyH): () =>
            _player?.currentState?.skip(-5),
        const SingleActivator(LogicalKeyboardKey.keyL): () =>
            _player?.currentState?.skip(5),
        const SingleActivator(LogicalKeyboardKey.keyF): _toggleFullscreen,
        const SingleActivator(LogicalKeyboardKey.keyM): () =>
            _player?.currentState?.toggleMute(),
        const SingleActivator(LogicalKeyboardKey.keyN): _metronome.toggle,
        const SingleActivator(LogicalKeyboardKey.keyB): () =>
            _viewer?.currentState?.addBookmark(),
        const SingleActivator(LogicalKeyboardKey.keyC): () =>
            _player?.currentState?.addChapter(),
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_fullscreen) _toggleFullscreen();
        },
      },
      child: Focus(
        autofocus: true,
        child: PopScope(
          // Android's back button leaves full screen before leaving the lesson.
          canPop: !_fullscreen,
          onPopInvokedWithResult: (popped, _) {
            if (!popped) _toggleFullscreen();
          },
          child: Scaffold(
          key: _scaffold,
          // Dragging in from the edge would fight with the PDF page handle.
          endDrawerEnableOpenDragGesture: false,
          endDrawer: MetronomeDrawer(metronome: _metronome),
          appBar: _fullscreen ? null : AppBar(
            title: downloaded
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(lesson.title, overflow: TextOverflow.ellipsis),
                      Text(
                          '${formatBytes(widget.offline.lessonSize(lesson.id))} on this device',
                          style: Theme.of(context).textTheme.bodySmall),
                    ],
                  )
                : Text(lesson.title),
            actions: [
              if (kIsWeb)
                IconButton(
                    tooltip: 'Keyboard shortcuts (?)',
                    onPressed: _showShortcuts,
                    icon: const Icon(Icons.keyboard_outlined)),
              ThemeButton(api: widget.api),
              IconButton(
                tooltip: _keepAwake
                    ? 'Screen stays on: tap to let it sleep'
                    : 'Keep the screen on',
                isSelected: _keepAwake,
                onPressed: _toggleKeepAwake,
                icon: const Icon(Icons.lightbulb_outline),
                selectedIcon: const Icon(Icons.lightbulb),
              ),
              ListenableBuilder(
                listenable: _metronome,
                builder: (context, _) => IconButton(
                  tooltip: 'Metronome (N starts and stops it)',
                  isSelected: _metronome.running,
                  onPressed: () => _scaffold.currentState?.openEndDrawer(),
                  icon: const MetronomeIcon(),
                  selectedIcon: const MetronomeIcon(filled: true),
                ),
              ),
              IconButton(
                tooltip: 'Favourite',
                onPressed: _toggleFavourite,
                icon: Icon(
                    lesson.favourite ? Icons.favorite : Icons.favorite_border),
                color: lesson.favourite ? Colors.redAccent : null,
              ),
              if (widget.offline.supported)
                IconButton(
                  tooltip: downloaded ? 'Manage download' : 'Download',
                  onPressed: _downloading == null ? _downloadMenu : null,
                  icon: Icon(!downloaded
                      ? Icons.download_outlined
                      : lesson.items.any((i) =>
                              i.isDownloadable &&
                              widget.offline.filePath(lesson.id, i.id) == null)
                          ? Icons.downloading
                          : Icons.download_done),
                ),
              IconButton(
                  tooltip: 'All files',
                  onPressed: _showFiles,
                  icon: const Icon(Icons.folder_open)),
            ],
          ),
          body: SafeArea(
            child: Column(
              children: [
                if (_downloading != null)
                  Column(children: [
                    const LinearProgressIndicator(),
                    Text(_downloading!),
                  ]),
                Expanded(
                  child: SplitView(
                      mode: _mode, first: videoPane, second: documentPane),
                ),
                // Back again if you bring the video up while in full screen.
                if (_beforePdfFullscreen == null || _mode != ViewMode.document) Padding(
                  padding: const EdgeInsets.all(4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (_media.length > 1)
                        IconButton(
                          tooltip: 'Previous part',
                          onPressed:
                              _track > 0 ? () => _play(_track - 1) : null,
                          icon: const Icon(Icons.skip_previous),
                        ),
                      // Nothing to switch between in a PDF-only lesson.
                      if (_hasBoth) SegmentedButton<ViewMode>(
                        showSelectedIcon: false,
                        segments: const [
                          ButtonSegment(
                              value: ViewMode.video,
                              icon: Icon(Icons.movie_outlined),
                              tooltip: 'Video only (S swaps)'),
                          ButtonSegment(
                              value: ViewMode.document,
                              icon: Icon(Icons.description_outlined),
                              tooltip: 'PDF only (S swaps)'),
                          ButtonSegment(
                              value: ViewMode.sideBySide,
                              icon: Icon(Icons.vertical_split),
                              tooltip: 'Side by side'),
                          ButtonSegment(
                              value: ViewMode.stacked,
                              icon: Icon(Icons.horizontal_split),
                              tooltip: 'Top and bottom'),
                        ],
                        selected: {_mode},
                        onSelectionChanged: (s) => _setMode(s.first),
                      ),
                      if (_media.length > 1)
                        IconButton(
                          tooltip: 'Next part',
                          onPressed: _track + 1 < _media.length
                              ? () => _play(_track + 1)
                              : null,
                          icon: const Icon(Icons.skip_next),
                        ),
                      IconButton(
                        tooltip: _fullscreen
                            ? 'Exit full screen (F)'
                            : 'Full screen (F)',
                        onPressed: _toggleFullscreen,
                        icon: Icon(_fullscreen
                            ? Icons.fullscreen_exit
                            : Icons.fullscreen),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        ),
      ),
    );
  }
}
