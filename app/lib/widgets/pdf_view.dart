import 'dart:async';
import 'dart:math';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:pdfrx/pdfrx.dart';

import '../api.dart';
import '../file_tree.dart' show formatBytes;
import '../models.dart';
import '../offline.dart';
import '../sync_queue.dart';
import 'dialogs.dart';
import 'page_scrubber.dart';

/// A PDF (or a photo book, which the server makes into one), one page at a
/// time and fitted to the screen. Swipe, scroll the wheel or use the arrow
/// keys to turn pages; the toolbar fades away when untouched and comes back
/// on a touch. Opens on the last page read and remembers where you get to.
class PdfView extends StatefulWidget {
  const PdfView({
    super.key,
    required this.api,
    required this.offline,
    required this.bookId,
    required this.item,
    this.startPage,
    this.onPage,
    this.fullscreen = false,
    this.onFullscreen,
    this.bookmarked = false,
    this.onBookmark,
    this.onText,
    this.onRegion,
    this.zones = const [],
    this.showZones = true,
    this.onZoneTap,
    this.onToggleZones,
    this.onCopy,
    this.onPreviousFile,
    this.onNextFile,
  });

  final Api api;
  final Offline offline;
  final String bookId;
  final BookItem item;

  /// A page to open on instead of the last one read.
  final int? startPage;

  /// Called with each page that comes into view, and the page count.
  final void Function(int page, int pages)? onPage;

  /// Whether the app is in full screen, and the button to enter or leave it.
  final bool fullscreen;
  final VoidCallback? onFullscreen;

  /// Whether the page on screen is bookmarked, and the buttons that act on it.
  final bool bookmarked;
  final VoidCallback? onBookmark;
  final VoidCallback? onText;

  /// A box drawn on a page, as fractions of the page: left, top, right, bottom.
  final void Function(int page, List<double> box)? onRegion;

  /// Boxes already read, drawn over the pages when `showZones`; a tap opens one.
  final List<Zone> zones;
  final bool showZones;
  final void Function(Zone zone)? onZoneTap;
  final VoidCallback? onToggleZones;
  final VoidCallback? onCopy;

  /// Used when turning past the first or last page of a book with several files.
  final VoidCallback? onPreviousFile;
  final VoidCallback? onNextFile;

  @override
  State<PdfView> createState() => PdfViewState();
}

class PdfViewState extends State<PdfView> {
  final _pdf = PdfViewerController();

  // Loading a PDF can fail on the way (a dropped connection, a proxy) while the
  // file is fine. 0 streams it, 1 asks for ranges, 2 downloads it whole first.
  // Drawing a box on the page to read it by OCR.
  bool _selecting = false;
  Offset? _dragFrom; // where the finger or mouse went down, on screen
  Offset? _dragTo;
  (int, List<double>)? _pendingBox; // drawn, waiting for the user to confirm

  int _mode = 0;
  int _handledMode = -1;
  Uint8List? _bytes;
  String? _failure;
  Map? _diagnosis;
  bool _loadingWhole = false;
  int _received = 0;
  int? _total;

  late int _page = widget.startPage ?? widget.item.progress?.round() ?? 1;
  int _pages = 1;

  int get page => _page;
  int get pages => _pages;

  // Two pages side by side, like an open book.
  late bool _spread = widget.api.prefs.getBool('pdf_spread') ?? false;
  bool get _twoUp => _spread;
  int get _step => _twoUp ? 2 : 1;

  // Page 1 on its own, so the next pair is 2 and 3, as in a printed book.
  late bool _coverAlone = widget.api.prefs.getBool('pdf_cover_alone') ?? false;

  /// The left page of the pair that [page] is in.
  int _first(int page) {
    if (!_twoUp) return page;
    return _coverAlone
        ? (page.isEven ? page : max(1, page - 1))
        : (page.isEven ? page - 1 : page);
  }

  /// Whether the pair that starts at [page] has a right page.
  bool _hasPartner(int page) =>
      _twoUp && page < _pages && !(_coverAlone && page == 1);

  int get _nextPage => _twoUp && _coverAlone && _page == 1 ? 2 : _page + _step;
  int get _previousPage =>
      _twoUp && _coverAlone && _page == 2 ? 1 : max(1, _page - _step);

  // The toolbar fades out after a few seconds untouched, and back on a touch.
  static const _barIdle = Duration(seconds: 5);
  bool _barVisible = true;
  Timer? _barTimer;

  // For turning pages with the mouse wheel or a swipe.
  final _fingers = <int>{};
  Offset _swipeStart = Offset.zero;
  bool _pinched = false;
  DateTime _lastWheel = DateTime(0);

  @override
  void initState() {
    super.initState();
    _wakeBar();
  }

  @override
  void dispose() {
    _barTimer?.cancel();
    super.dispose();
  }

  void _wakeBar() {
    _barTimer?.cancel();
    _barTimer = Timer(_barIdle, () {
      if (mounted) setState(() => _barVisible = false);
    });
    if (!_barVisible) setState(() => _barVisible = true);
  }

  /// Runs after the current frame, as the viewer reports changes during layout.
  void _later(VoidCallback action) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) action();
    });
    // A paused screen draws no new frame unless asked to.
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  // ── turning pages ───────────────────────────────────────────────────────
  bool get _canGoBack => _page > 1 || widget.onPreviousFile != null;
  bool get _canGoForward => _nextPage <= _pages || widget.onNextFile != null;

  void previousPage() {
    if (_page > 1) {
      _show(_previousPage);
    } else {
      widget.onPreviousFile?.call();
    }
  }

  void nextPage() {
    if (_nextPage <= _pages) {
      _show(_nextPage);
    } else {
      widget.onNextFile?.call();
    }
  }

  /// Goes to [page]. Also usable before the viewer is ready.
  void goTo(int page) {
    _page = page;
    _later(() {
      if (_pdf.isReady) _show(page.clamp(1, _pages));
    });
  }

  Rect _area(int page) {
    final layouts = _pdf.layout.pageLayouts;
    var rect = layouts[page - 1];
    if (_hasPartner(page)) rect = rect.expandToInclude(layouts[page]);
    return rect.inflate(_pdf.params.margin);
  }

  void _show(int page) {
    if (!_pdf.isReady) return;
    page = _first(page);
    setState(() => _page = page);
    // Not goToPage: that never zooms in, so a page would stay small after
    // the screen changes size.
    _pdf.goToArea(rect: _area(page), anchor: PdfPageAnchor.all);
    if (_twoUp) _remember(page); // the viewer's report is ignored in pairs
    widget.onPage?.call(_page, _pages);
  }

  /// Fits the page (or pair) to the screen again, undoing any zoom.
  void fitPage() => _show(_page);

  void _toggleSpread() {
    setState(() => _spread = !_spread);
    widget.api.prefs.setBool('pdf_spread', _spread);
    _fitAfterRelayout();
  }

  void _toggleCover() {
    setState(() => _coverAlone = !_coverAlone);
    widget.api.prefs.setBool('pdf_cover_alone', _coverAlone);
    _fitAfterRelayout();
  }

  /// Changing the layout moves the pages, and the viewer takes a moment to
  /// lay them out again.
  void _fitAfterRelayout() {
    final page = _page;
    Future<void>.delayed(const Duration(milliseconds: 100), () {
      if (mounted) _show(page);
    });
  }

  Future<void> _askPage() async {
    final typed = await askName(context,
        title: 'Aller à la page (1–$_pages)',
        initial: '$_page',
        action: 'Aller',
        keyboard: TextInputType.number);
    final page = int.tryParse(typed?.trim() ?? '');
    if (page != null && mounted) goTo(page.clamp(1, _pages));
  }

  // ── viewer events ───────────────────────────────────────────────────────
  void _ready(PdfDocument document, PdfViewerController controller) {
    _later(() {
      _pages = document.pages.length;
      _show(_page.clamp(1, _pages));
    });
  }

  void _resized(Size size, Size? oldSize, PdfViewerController controller) {
    if (oldSize != null && size != oldSize) _later(fitPage);
  }

  void _pageChanged(int? page) {
    // In pairs, the viewer cannot tell which of the two it means: the page
    // buttons decide (see _show).
    if (page == null || _twoUp) return;
    _later(() {
      setState(() => _page = page);
      widget.onPage?.call(page, _pages);
    });
    _remember(page);
  }

  void _remember(int page) {
    if (page == widget.item.progress?.round()) return;
    widget.item.progress = page.toDouble();
    SyncQueue(widget.api).put('progress:${widget.item.id}', 'PUT',
        '/items/${widget.item.id}/progress', {'position': page}).ignore();
  }

  // ── touch, wheel and keys ───────────────────────────────────────────────
  /// Zoomed in, dragging moves around the page instead of turning it.
  bool get _zoomedIn {
    if (!_pdf.isReady) return false;
    final fit = _pdf
        .calcMatrixForArea(rect: _area(_page), anchor: PdfPageAnchor.all)
        .getMaxScaleOnAxis();
    return _pdf.currentZoom > fit * 1.05;
  }

  void _wheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || event.scrollDelta.dy == 0) return;
    // One notch, or one trackpad flick, turns one page.
    final now = DateTime.now();
    final tooSoon = now.difference(_lastWheel).inMilliseconds < 300;
    _lastWheel = now;
    if (tooSoon) return;
    event.scrollDelta.dy > 0 ? nextPage() : previousPage();
  }

  void _pointerDown(PointerDownEvent event) {
    _wakeBar();
    if (_fingers.isEmpty) {
      _swipeStart = event.position;
      _pinched = false;
    }
    _fingers.add(event.pointer);
    if (_fingers.length > 1) _pinched = true;
  }

  void _pointerUp(PointerEvent event) {
    _fingers.remove(event.pointer);
    if (_fingers.isNotEmpty || _pinched || _zoomedIn) return;
    final moved = event.position - _swipeStart;
    if (moved.distance < 10) return;
    _later(() {
      if (moved.distance < 50) {
        fitPage();
        return;
      }
      // Swiping left or up goes forward.
      final along = moved.dx.abs() > moved.dy.abs() ? moved.dx : moved.dy;
      final before = _page;
      along < 0 ? nextPage() : previousPage();
      if (_page == before) fitPage(); // first or last page: snap back
    });
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    _wakeBar();
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.pageDown ||
        key == LogicalKeyboardKey.space) {
      nextPage();
    } else if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.pageUp) {
      previousPage();
    } else if (key == LogicalKeyboardKey.keyF) {
      widget.onFullscreen?.call();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  // ── page layouts ────────────────────────────────────────────────────────
  /// Pages far enough apart that only one is on screen at a time.
  static PdfPageLayout _onePageAtATime(
      List<PdfPage> pages, PdfViewerParams params) {
    final widest = pages.map((p) => p.width).reduce(max);
    final tallest = pages.map((p) => p.height).reduce(max);
    final double gap = max(widest, tallest) * 4;
    final rects = <Rect>[];
    var y = gap;
    for (final page in pages) {
      rects.add(Rect.fromLTWH(
          gap + (widest - page.width) / 2, y, page.width, page.height));
      y += page.height + gap;
    }
    return PdfPageLayout(
        pageLayouts: rects, documentSize: Size(widest + 2 * gap, y));
  }

  static PdfPageLayout _pairs(List<PdfPage> pages, PdfViewerParams params) =>
      _pairsOf(pages, coverAlone: false);

  static PdfPageLayout _pairsWithCover(
          List<PdfPage> pages, PdfViewerParams params) =>
      _pairsOf(pages, coverAlone: true);

  /// Pairs of pages, each pair far enough from the next that only one pair is
  /// on screen at a time.
  static PdfPageLayout _pairsOf(List<PdfPage> pages,
      {required bool coverAlone}) {
    final widest = pages.map((p) => p.width).reduce(max);
    final tallest = pages.map((p) => p.height).reduce(max);
    final double gap = max(widest, tallest) * 4;
    final rects = <Rect>[];
    var y = gap;
    var right = 0.0;
    var i = 0;
    while (i < pages.length) {
      final size = coverAlone && i == 0 ? 1 : 2;
      final pair = pages.sublist(i, min(i + size, pages.length));
      i += size;
      final height = pair.map((p) => p.height).reduce(max);
      var x = gap;
      for (final page in pair) {
        rects.add(Rect.fromLTWH(
            x, y + (height - page.height) / 2, page.width, page.height));
        x += page.width + 4;
      }
      right = max(right, x);
      y += height + gap;
    }
    return PdfPageLayout(
        pageLayouts: rects, documentSize: Size(right + gap, y));
  }

  // ── building ────────────────────────────────────────────────────────────
  void _finishBox(Offset from, Offset to) {
    final a = _pdf.globalToDocument(from);
    final b = _pdf.globalToDocument(to);
    void again() => setState(() => _dragFrom = _dragTo = null);
    if (a == null || b == null) return again();
    final layouts = _pdf.layout.pageLayouts;
    final index = layouts.indexWhere((r) => r.contains(a));
    if (index < 0) return again();
    final page = layouts[index];
    double across(double v, double start, double size) =>
        ((v - start) / size).clamp(0.0, 1.0);
    final box = [
      across(min(a.dx, b.dx), page.left, page.width),
      across(min(a.dy, b.dy), page.top, page.height),
      across(max(a.dx, b.dx), page.left, page.width),
      across(max(a.dy, b.dy), page.top, page.height),
    ];
    if (box[2] - box[0] < 0.02 || box[3] - box[1] < 0.01) return again();
    // Ask first: the box stays on screen with "Lire" and "Annuler".
    setState(() {
      _selecting = true;
      _dragFrom = from;
      _dragTo = to;
      _pendingBox = (index + 1, box);
    });
  }

  void _confirmBox() {
    final pending = _pendingBox;
    setState(() {
      _selecting = false;
      _dragFrom = _dragTo = null;
      _pendingBox = null;
    });
    if (pending != null) widget.onRegion?.call(pending.$1, pending.$2);
  }

  void _cancelBox() => setState(() {
        _selecting = false;
        _dragFrom = _dragTo = null;
        _pendingBox = null;
      });

  Widget _boxLayer() {
    final from = _dragFrom;
    final to = _dragTo;
    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: (d) => setState(() {
          _pendingBox = null;
          _dragFrom = d.globalPosition;
          _dragTo = d.globalPosition;
        }),
        onPanUpdate: (d) => setState(() => _dragTo = d.globalPosition),
        onPanEnd: (_) {
          if (_dragFrom != null && _dragTo != null) {
            _finishBox(_dragFrom!, _dragTo!);
          }
        },
        child: Stack(
          children: [
            if (from != null && to != null)
              CustomPaint(
                size: Size.infinite,
                painter: _BoxPainter(
                  (context.findRenderObject() as RenderBox?)
                          ?.globalToLocal(from) ??
                      from,
                  (context.findRenderObject() as RenderBox?)
                          ?.globalToLocal(to) ??
                      to,
                  Theme.of(context).colorScheme.primary,
                ),
              ),
            Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Material(
                  color: Theme.of(context).colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(20),
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_pendingBox == null
                            ? 'Tracez un cadre sur le texte à lire'
                            : 'Lire le texte de ce cadre ?'),
                        const SizedBox(width: 8),
                        if (_pendingBox != null) ...[
                          FilledButton(
                              onPressed: _confirmBox,
                              child: const Text('Lire')),
                          const SizedBox(width: 4),
                        ],
                        InkWell(
                          onTap: _cancelBox,
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: _pendingBox == null
                                ? const Icon(Icons.close, size: 18)
                                : const Text('Annuler'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _viewer() {
    final params = PdfViewerParams(
      pageAnchor: PdfPageAnchor.all,
      layoutPages:
          _twoUp ? (_coverAlone ? _pairsWithCover : _pairs) : _onePageAtATime,
      // The wheel turns pages (see _wheel) instead of scrolling.
      scrollByMouseWheel: 0,
      onViewerReady: _ready,
      pageOverlaysBuilder: (context, pageRect, page) {
        if (!widget.showZones) return const [];
        final colour = Theme.of(context).colorScheme.primary;
        return [
          for (final zone in widget.zones)
            if (zone.page == page.pageNumber)
              Positioned(
                left: zone.box[0] * pageRect.width,
                top: zone.box[1] * pageRect.height,
                width: (zone.box[2] - zone.box[0]) * pageRect.width,
                height: (zone.box[3] - zone.box[1]) * pageRect.height,
                child: PdfOverlayInteractionRegion(
                  onTap: (_) {
                    widget.onZoneTap?.call(zone);
                    return true;
                  },
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colour.withValues(alpha: 0.14),
                      border: Border.all(color: colour, width: 1.5),
                    ),
                  ),
                ),
              ),
        ];
      },
      onViewSizeChanged: _resized,
      onPageChanged: _pageChanged,
      // This widget handles the keyboard.
      keyHandlerParams: const PdfViewerKeyHandlerParams(enabled: false),
      errorBannerBuilder: (context, error, stack, ref) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _failed('$error'));
        return _problem(error);
      },
    );
    final local = widget.offline.filePath(widget.bookId, widget.item.id);
    return Listener(
      onPointerSignal: _wheel,
      onPointerDown: _pointerDown,
      onPointerMove: (_) => _wakeBar(),
      onPointerUp: (e) {
        _wakeBar();
        _pointerUp(e);
      },
      onPointerCancel: (e) => _fingers.remove(e.pointer),
      child: local != null
          ? PdfViewer.file(local,
              controller: _pdf, params: params, initialPageNumber: _page)
          : _remote(params),
    );
  }

  Widget _remote(PdfViewerParams params) {
    final key = ValueKey('pdf-${widget.item.id}-$_mode');
    if (_mode == 2) {
      final bytes = _bytes;
      if (bytes == null) {
        return _failure != null
            ? _problem(_failure!)
            : Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(
                        value: _total == null || _total == 0
                            ? null
                            : _received / _total!),
                    const SizedBox(height: 12),
                    Text(_total == null
                        ? 'Chargement…'
                        : 'Chargement par morceaux : ${formatBytes(_received)} / ${formatBytes(_total!)}'),
                  ],
                ),
              );
      }
      return PdfViewer.data(bytes,
          key: key,
          sourceName: 'item-${widget.item.id}',
          controller: _pdf,
          params: params,
          initialPageNumber: _page);
    }
    return PdfViewer.uri(widget.api.fileUri(widget.item.id),
        key: key, controller: _pdf, params: params, initialPageNumber: _page);
  }

  /// The first two failures try another way of loading. A third means
  /// something is really wrong: ask the server whether the file is readable.
  void _failed(String error) {
    if (!mounted || _handledMode == _mode) return;
    _handledMode = _mode;
    if (widget.offline.filePath(widget.bookId, widget.item.id) != null) return;
    if (_mode == 0) {
      _loadWhole();
    } else {
      _diagnose();
    }
  }

  /// Downloads the file in small pieces, each one retried on its own. A
  /// connection that gets cut after a few megabytes (some routers and proxies
  /// do) then only costs one piece, not the whole book.
  Future<void> _loadWhole() async {
    setState(() {
      _mode = 2;
      _bytes = null;
      _failure = null;
      _loadingWhole = true;
      _received = 0;
      _total = null;
    });
    final client = http.Client();
    try {
      const piece = 512 * 1024;
      final out = BytesBuilder(copy: false);
      while (_total == null || out.length < _total!) {
        final from = out.length;
        Uint8List? got;
        Object? last;
        for (var attempt = 0; attempt < 6 && got == null; attempt++) {
          if (!mounted) return;
          try {
            final request =
                http.Request('GET', widget.api.fileUri(widget.item.id))
                  ..headers['Range'] = 'bytes=$from-${from + piece - 1}';
            final reply = await http.Response.fromStream(await client
                    .send(request)
                    .timeout(const Duration(seconds: 30)))
                .timeout(const Duration(seconds: 60));
            if (reply.statusCode == 200) {
              // The server ignored the range: this is the whole file.
              got = reply.bodyBytes;
              _total = got.length;
            } else if (reply.statusCode == 206) {
              got = reply.bodyBytes;
              final total = reply.headers['content-range']?.split('/').last;
              _total = int.tryParse(total ?? '') ?? _total;
            } else {
              throw 'le serveur répond ${reply.statusCode}';
            }
          } catch (e) {
            last = e;
            await Future<void>.delayed(
                Duration(milliseconds: 400 * (attempt + 1)));
          }
        }
        if (got == null) throw last ?? 'téléchargement interrompu';
        out.add(got);
        if (mounted) setState(() => _received = out.length);
        if (_total == null) break;
      }
      if (mounted) setState(() => _bytes = out.takeBytes());
    } catch (e) {
      if (mounted) {
        setState(() => _failure = '$e');
        _diagnose();
      }
    } finally {
      client.close();
      if (mounted) setState(() => _loadingWhole = false);
    }
  }

  Future<void> _diagnose() async {
    try {
      final reply =
          await widget.api.call('GET', '/items/${widget.item.id}/check');
      if (mounted) setState(() => _diagnosis = reply as Map);
    } catch (e) {
      if (mounted) setState(() => _diagnosis = {'ok': null, 'error': '$e'});
    }
  }

  void _retry() => setState(() {
        _mode = 0;
        _handledMode = -1;
        _bytes = null;
        _failure = null;
        _diagnosis = null;
      });

  /// Says which file failed (the address bar never changes, so the user could
  /// not tell us otherwise) and whether the file itself is damaged.
  Widget _problem(Object error) {
    final d = _diagnosis;
    final String verdict;
    if (_loadingWhole || (_mode == 0 && d == null)) {
      verdict = 'Nouvelle tentative…';
    } else if (d == null) {
      verdict = 'Vérification du fichier sur le serveur…';
    } else if (d['ok'] == true) {
      verdict = 'Le fichier est lisible sur le serveur '
          '(${d['pages']} pages, ${formatBytes(d['size'] as int)}). '
          'Le problème vient du transfert : connexion coupée, ou limite du '
          'proxy / du réseau.';
    } else if (d['ok'] == false) {
      verdict = 'Le fichier est abîmé sur le serveur : ${d['error']}. '
          'Il faut le remplacer par une autre copie.';
    } else {
      verdict = 'Le serveur ne répond pas : ${d['error']}';
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, size: 40),
              const SizedBox(height: 12),
              Text('Impossible d’ouvrir ce PDF',
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              SelectableText(widget.item.path,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 12),
              Text(verdict, textAlign: TextAlign.center),
              const SizedBox(height: 8),
              Text('$error',
                  textAlign: TextAlign.center,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                children: [
                  OutlinedButton(
                      onPressed: _retry, child: const Text('Réessayer')),
                  OutlinedButton(
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(
                          text:
                              '${widget.item.path}\n$error\n$_failure\n$_diagnosis'));
                      if (mounted) showMessage(context, 'Message copié');
                    },
                    child: const Text('Copier le message'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _toolbar() {
    final turnable = _pages > 1 ||
        widget.onPreviousFile != null ||
        widget.onNextFile != null;
    return Material(
      color: Theme.of(context)
          .colorScheme
          .surfaceContainerHighest
          .withValues(alpha: 0.88),
      shape: const StadiumBorder(),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (turnable)
            IconButton(
              tooltip: 'Page précédente (←)',
              onPressed: _canGoBack ? previousPage : null,
              icon: const Icon(Icons.chevron_left),
            ),
          if (_pages > 1)
            TextButton(
              onPressed: _askPage,
              child: Text(_hasPartner(_page)
                  ? '$_page–${_page + 1} / $_pages'
                  : '$_page / $_pages'),
            ),
          if (turnable)
            IconButton(
              tooltip: 'Page suivante (→)',
              onPressed: _canGoForward ? nextPage : null,
              icon: const Icon(Icons.chevron_right),
            ),
          IconButton(
            tooltip: 'Ajuster à l’écran (annule le zoom)',
            onPressed: fitPage,
            icon: const Icon(Icons.fit_screen_outlined),
          ),
          IconButton(
            tooltip: _spread ? 'Une seule page' : 'Deux pages côte à côte',
            isSelected: _spread,
            onPressed: _toggleSpread,
            icon: const Icon(Icons.menu_book_outlined),
            selectedIcon: const Icon(Icons.menu_book),
          ),
          if (_twoUp)
            IconButton(
              tooltip: _coverAlone
                  ? 'Paires 2+3, 4+5… (touchez pour 1+2, 3+4…)'
                  : 'Paires 1+2, 3+4… (touchez pour la page 1 seule, puis 2+3…)',
              isSelected: _coverAlone,
              onPressed: _toggleCover,
              icon: const Icon(Icons.looks_one_outlined),
              selectedIcon: const Icon(Icons.looks_one),
            ),
          if (widget.onBookmark != null)
            IconButton(
              tooltip: widget.bookmarked
                  ? 'Modifier le marque-page'
                  : 'Ajouter un marque-page ici',
              onPressed: widget.onBookmark,
              color: widget.bookmarked ? Colors.redAccent : null,
              icon: Icon(
                  widget.bookmarked ? Icons.bookmark : Icons.bookmark_border),
            ),
          if (widget.onToggleZones != null && widget.zones.isNotEmpty)
            IconButton(
              tooltip: widget.showZones
                  ? 'Masquer les cadres lus (${widget.zones.length})'
                  : 'Afficher les cadres lus (${widget.zones.length})',
              onPressed: widget.onToggleZones,
              icon: Icon(widget.showZones
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined),
            ),
          if (widget.onRegion != null)
            IconButton(
              tooltip: 'Lire une zone par OCR (tracer un cadre)',
              onPressed: () => setState(() => _selecting = !_selecting),
              icon: Icon(Icons.crop_free,
                  color: _selecting
                      ? Theme.of(context).colorScheme.primary
                      : null),
            ),
          if (widget.onText != null)
            IconButton(
              tooltip: 'Voir le texte de la page (OCR)',
              onPressed: widget.onText,
              icon: const Icon(Icons.subject),
            ),
          if (widget.onCopy != null)
            IconButton(
              tooltip: 'Copier le texte de la page',
              onPressed: widget.onCopy,
              icon: const Icon(Icons.copy_all_outlined),
            ),
          if (widget.onFullscreen != null)
            IconButton(
              tooltip: widget.fullscreen
                  ? 'Quitter le plein écran (F)'
                  : 'Plein écran (F)',
              onPressed: widget.onFullscreen,
              icon: Icon(
                  widget.fullscreen ? Icons.fullscreen_exit : Icons.fullscreen),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: true,
      onKeyEvent: _key,
      child: Stack(
        children: [
          Positioned.fill(child: _viewer()),
          if (_selecting) _boxLayer(),
          if (_pages > 5 && !_selecting)
            Positioned(
              top: 8,
              bottom: 64,
              right: 0,
              // Wide enough for the page number shown beside the handle.
              width: 160,
              child: PageScrubber(page: _page, pages: _pages, onJump: goTo),
            ),
          Positioned(
            bottom: 8,
            left: 4,
            right: 4,
            child: IgnorePointer(
              ignoring: !_barVisible,
              child: AnimatedOpacity(
                opacity: _barVisible ? 1 : 0,
                duration: const Duration(milliseconds: 300),
                child: Center(
                  child: FittedBox(fit: BoxFit.scaleDown, child: _toolbar()),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BoxPainter extends CustomPainter {
  _BoxPainter(this.from, this.to, this.color);

  final Offset from;
  final Offset to;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromPoints(from, to);
    canvas.drawRect(rect, Paint()..color = color.withValues(alpha: 0.15));
    canvas.drawRect(
        rect,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
  }

  @override
  bool shouldRepaint(_BoxPainter old) =>
      old.from != from || old.to != to || old.color != color;
}
