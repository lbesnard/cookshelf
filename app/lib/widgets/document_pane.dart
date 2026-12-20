import 'dart:async';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:pdfrx/pdfrx.dart';

import '../api.dart';
import '../sync_queue.dart';
import '../autoscroll.dart';
import '../models.dart';
import '../offline.dart';
import 'autoscroll_bar.dart';
import 'page_bookmarks.dart';
import 'page_scrubber.dart';

/// A PDF or scanned page, fitted to the pane. Remembers the page you were on.
class DocumentPane extends StatefulWidget {
  const DocumentPane({
    super.key,
    required this.api,
    required this.offline,
    required this.lessonId,
    required this.lessonTitle,
    required this.item,
    this.onPreviousDocument,
    this.onNextDocument,
    this.onPage,
    required this.fullscreen,
    required this.onFullscreen,
  });

  final Api api;
  final Offline offline;
  final String lessonId;
  final String lessonTitle;
  final LessonItem item;

  /// Used when turning past the first or last page. Null if there is none.
  final VoidCallback? onPreviousDocument;
  final VoidCallback? onNextDocument;

  /// Whether the app is in full screen, and the button to enter or leave it.
  final bool fullscreen;
  final VoidCallback onFullscreen;

  /// Called when another page comes into view.
  final VoidCallback? onPage;

  @override
  State<DocumentPane> createState() => DocumentPaneState();
}

class DocumentPaneState extends State<DocumentPane>
    with SingleTickerProviderStateMixin {
  final _pdf = PdfViewerController();
  final _zoom = TransformationController();
  int _page = 1;
  int _pages = 1;

  bool get _isImage => widget.item.kind == 'image';

  // Two pages side by side, like an open book. Not while autoscrolling, which
  // runs down one long column.
  late bool _spread = widget.api.prefs.getBool('pdf_spread') ?? false;
  bool get _twoUp => _spread && !_autoscrollOpen && !_isImage;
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

  void _toggleCover() {
    setState(() => _coverAlone = !_coverAlone);
    widget.api.prefs.setBool('pdf_cover_alone', _coverAlone);
    _fitAfterRelayout();
  }

  void _toggleSpread() {
    setState(() => _spread = !_spread);
    widget.api.prefs.setBool('pdf_spread', _spread);
    _fitAfterRelayout();
  }

  // The toolbar fades out after a few seconds untouched, and back on a touch.
  static const _barIdle = Duration(seconds: 5);
  bool _barVisible = true;
  Timer? _barTimer;

  void _wakeBar() {
    _barTimer?.cancel();
    _barTimer = Timer(_barIdle, () {
      if (mounted) setState(() => _barVisible = false);
    });
    if (!_barVisible) setState(() => _barVisible = true);
  }

  // For turning pages with the mouse wheel or a swipe.
  final _fingers = <int>{};
  Offset _swipeStart = Offset.zero;
  bool _pinched = false;
  DateTime _lastWheel = DateTime(0);

  // Autoscroll: how far through the current page we are, from 0 to 1.
  late ScrollSettings _scroll =
      ScrollSettings.load(widget.api.prefs.getStringList(_scrollKey));
  late final Ticker _ticker = createTicker(_tick);
  Duration _lastTick = Duration.zero;
  double _through = 0;
  double _beats = 0;
  bool _autoscrollOpen = false;

  String get _scrollKey => 'scroll_${widget.item.id}';

  late final _bookmarks = PageBookmarks(
      widget.api, widget.lessonId, widget.lessonTitle, widget.item.id, () {
    if (mounted) setState(() {});
  });

  void addBookmark() {
    if (!_isImage) _bookmarks.add(context, _page);
  }

  Future<void> _askPage() async {
    final typed = await askName(context,
        title: 'Go to page (1–$_pages)',
        initial: '$_page',
        action: 'Go',
        keyboard: TextInputType.number);
    final page = int.tryParse(typed?.trim() ?? '');
    if (page != null && mounted) showPage(page.clamp(1, _pages));
  }

  @override
  void initState() {
    super.initState();
    final saved = widget.item.progress?.round() ?? 1;
    if (!_isImage && saved > 1) _page = saved;
    if (!_isImage) _bookmarks.load();
    _wakeBar();
  }

  @override
  void dispose() {
    _barTimer?.cancel();
    _ticker.dispose();
    _zoom.dispose();
    super.dispose();
  }

  bool get _canGoBack => _page > 1 || widget.onPreviousDocument != null;
  bool get _canGoForward =>
      _nextPage <= _pages || widget.onNextDocument != null;

  void previousPage() {
    if (_page > 1) {
      _show(_previousPage);
    } else {
      widget.onPreviousDocument?.call();
    }
  }

  void nextPage() {
    if (_nextPage <= _pages) {
      _show(_nextPage);
    } else {
      widget.onNextDocument?.call();
    }
  }

  void showPage(int page) {
    _page = page; // if still loading, _ready shows it
    // The pane may be about to change size, so wait for the new layout.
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
    setState(() {
      _page = page;
      _through = 0;
    });
    if (_ticker.isActive) {
      _follow();
    } else {
      // Not goToPage: that never zooms in, so a page would stay small after
      // the pane grows.
      _pdf.goToArea(rect: _area(page), anchor: PdfPageAnchor.all);
    }
    if (_twoUp) _remember(page); // the viewer's report is ignored in pairs
  }

  /// Starts or pauses scrolling the PDF in time with the tempo.
  void toggleAutoscroll() {
    if (_isImage || !_pdf.isReady) return;
    setState(() {
      _autoscrollOpen = true;
      if (_ticker.isActive) {
        _ticker.stop();
      } else {
        // Pressing play again at the very end starts the last page over.
        if (_through >= 1) _through = 0;
        _lastTick = Duration.zero;
        _ticker.start();
      }
    });
  }

  void _openAutoscroll() {
    setState(() => _autoscrollOpen = true);
    _fitAfterRelayout();
  }

  void _closeAutoscroll() {
    _ticker.stop();
    setState(() => _autoscrollOpen = false);
    _fitAfterRelayout();
  }

  /// Opening or closing autoscroll moves the pages, and the viewer takes a
  /// moment to lay them out again.
  void _fitAfterRelayout() {
    final page = _page;
    Future<void>.delayed(const Duration(milliseconds: 100), () {
      if (mounted && !_ticker.isActive) _show(page);
    });
  }

  void changeTempo(int by) {
    if (!_autoscrollOpen) return;
    _setScroll(_scroll.copyWith(bpm: _scroll.bpm + by));
  }

  void _setScroll(ScrollSettings settings) {
    setState(() => _scroll = settings);
    widget.api.prefs.setStringList(_scrollKey, settings.save());
  }

  void _tick(Duration elapsed) {
    final seconds = (elapsed - _lastTick).inMicroseconds / 1e6;
    _lastTick = elapsed;
    final beat = _beats.floor();
    _beats += seconds * _scroll.bpm / 60;
    _moveBy(seconds / _scroll.secondsPerPage);
    if (_page == _pages && _through >= 1) {
      _ticker.stop();
      setState(() {});
    } else if (_beats.floor() != beat) {
      setState(() {});
    }
  }

  /// Moves forward (or back) by a fraction of a page, carrying over into the
  /// neighbouring pages.
  void _moveBy(double pages) {
    var page = _page;
    var through = _through + pages;
    while (through >= 1 && page < _pages) {
      page++;
      through -= 1;
    }
    while (through < 0 && page > 1) {
      page--;
      through += 1;
    }
    _through = through.clamp(0.0, 1.0);
    if (page != _page) {
      setState(() => _page = page);
      _remember(page);
      _later(() => widget.onPage?.call());
    }
    _follow();
  }

  /// Fills the pane's width and keeps the line being played a third of the way
  /// down, rolling straight from one page into the next.
  void _follow() {
    if (!_pdf.isReady) return;
    final rects = _pdf.layout.pageLayouts;
    final margin = _pdf.params.margin;
    final page = rects[_page - 1];
    final width = rects.map((r) => r.width).reduce(max) + 2 * margin;
    final view = _pdf.viewSize;
    final visible = width * view.height / view.width;
    final top = rects.first.top - margin;
    final bottom = max(top, rects.last.bottom + margin - visible);
    final area = Rect.fromLTWH(
        page.center.dx - width / 2,
        (page.top + _through * page.height - visible / 3).clamp(top, bottom),
        width,
        visible);
    _pdf.goToArea(
        rect: area, anchor: PdfPageAnchor.all, duration: Duration.zero);
  }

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
    if (_ticker.isActive) {
      _nudge(event.scrollDelta.dy);
      return;
    }
    // One notch, or one trackpad flick, turns one page.
    final now = DateTime.now();
    final tooSoon = now.difference(_lastWheel).inMilliseconds < 300;
    _lastWheel = now;
    if (tooSoon) return;
    event.scrollDelta.dy > 0 ? nextPage() : previousPage();
  }

  /// Scrolls by a distance on screen without stopping the autoscroll.
  void _nudge(double pixels) {
    if (!_pdf.isReady) return;
    final height = _pdf.layout.pageLayouts[_page - 1].height;
    _moveBy(pixels / _pdf.currentZoom / height);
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
    // While scrolling, dragging has already moved us (see _nudge).
    if (_fingers.isNotEmpty || _pinched || _ticker.isActive || _zoomedIn) {
      return;
    }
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

  /// Pages one under the other, for autoscroll.
  static PdfPageLayout _continuous(
      List<PdfPage> pages, PdfViewerParams params) {
    final widest = pages.map((p) => p.width).reduce(max);
    final rects = <Rect>[];
    var y = params.margin;
    for (final page in pages) {
      rects.add(Rect.fromLTWH(params.margin + (widest - page.width) / 2, y,
          page.width, page.height));
      y += page.height + params.margin;
    }
    return PdfPageLayout(
        pageLayouts: rects, documentSize: Size(widest + 2 * params.margin, y));
  }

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

  /// Pairs of pages, each pair far enough from the next that only one pair is
  /// on screen at a time.
  static PdfPageLayout _pairs(List<PdfPage> pages, PdfViewerParams params) =>
      _pairsOf(pages, coverAlone: false);

  static PdfPageLayout _pairsWithCover(
          List<PdfPage> pages, PdfViewerParams params) =>
      _pairsOf(pages, coverAlone: true);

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

  void fitPage() {
    if (_isImage) {
      _zoom.value = Matrix4.identity();
    } else {
      _show(_page);
    }
  }

  /// Runs after the current frame, as the viewer reports changes during layout.
  void _later(VoidCallback action) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) action();
    });
    // A paused screen draws no new frame unless asked to.
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _ready(PdfDocument document, PdfViewerController controller) {
    _later(() {
      _pages = document.pages.length;
      _show(_page.clamp(1, _pages));
    });
  }

  void _resized(Size size, Size? oldSize, PdfViewerController controller) {
    // While scrolling, the next tick adjusts to the new size by itself.
    if (oldSize != null && size != oldSize && !_ticker.isActive) {
      _later(fitPage);
    }
  }

  void _pageChanged(int? page) {
    // While scrolling, two pages are often on screen: the tempo decides which
    // one we are on, not the viewer.
    // In pairs, the viewer cannot tell which of the two it means: the page
    // buttons decide (see _show).
    if (page == null || _ticker.isActive || _twoUp) return;
    _later(() => setState(() => _page = _first(page)));
    _remember(page);
  }

  void _remember(int page) {
    if (page == widget.item.progress?.round()) return;
    widget.item.progress = page.toDouble();
    _later(() => widget.onPage?.call());
    SyncQueue(widget.api).put('progress:${widget.item.id}', 'PUT',
        '/items/${widget.item.id}/progress', {'position': page}).ignore();
  }

  Widget _viewer() {
    final local = widget.offline.filePath(widget.lessonId, widget.item.id);
    final uri = widget.api.fileUri(widget.item.id);
    if (_isImage) {
      return InteractiveViewer(
        transformationController: _zoom,
        maxScale: 6,
        child: SizedBox.expand(
          child: local != null
              ? Image(
                  image: widget.offline.fileImage(local), fit: BoxFit.contain)
              : Image.network(uri.toString(), fit: BoxFit.contain),
        ),
      );
    }
    final params = PdfViewerParams(
      pageAnchor: PdfPageAnchor.all,
      layoutPages: _autoscrollOpen
          ? _continuous
          : _twoUp
              ? (_coverAlone ? _pairsWithCover : _pairs)
              : _onePageAtATime,
      // The wheel turns pages (see _wheel) instead of scrolling.
      scrollByMouseWheel: 0,
      onViewerReady: _ready,
      onViewSizeChanged: _resized,
      onPageChanged: _pageChanged,
      // The lesson screen handles the keyboard.
      keyHandlerParams: const PdfViewerKeyHandlerParams(enabled: false),
    );
    return Listener(
      onPointerSignal: _wheel,
      onPointerDown: _pointerDown,
      onPointerMove: (e) {
        _wakeBar();
        if (_ticker.isActive && _fingers.length == 1) _nudge(-e.delta.dy);
      },
      onPointerUp: (e) {
        _wakeBar();
        _pointerUp(e);
      },
      onPointerCancel: (e) => _fingers.remove(e.pointer),
      child: local != null
          ? PdfViewer.file(local,
              controller: _pdf, params: params, initialPageNumber: _page)
          : PdfViewer.uri(uri,
              controller: _pdf, params: params, initialPageNumber: _page),
    );
  }

  @override
  Widget build(BuildContext context) {
    final turnable = _pages > 1 ||
        widget.onPreviousDocument != null ||
        widget.onNextDocument != null;
    return Stack(
      children: [
        Positioned.fill(child: _viewer()),
        if (!_isImage && _pages > 5)
          Positioned(
            top: 8,
            bottom: 64,
            right: 0,
            // Wide enough for the page number shown beside the handle.
            width: 160,
            child: PageScrubber(page: _page, pages: _pages, onJump: showPage),
          ),
        if (_autoscrollOpen) ...[
          // Where we are in the page.
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: LinearProgressIndicator(value: _through),
          ),
          Positioned(
            bottom: 60,
            left: 8,
            right: 8,
            child: Center(
              child: AutoscrollBar(
                settings: _scroll,
                running: _ticker.isActive,
                beat: _beats.floor(),
                onToggle: toggleAutoscroll,
                onChanged: _setScroll,
                onClose: _closeAutoscroll,
              ),
            ),
          ),
        ],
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
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Material(
                color: Theme.of(context)
                    .colorScheme
                    .surfaceContainerHighest
                    .withValues(alpha: 0.85),
                shape: const StadiumBorder(),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (turnable)
                      IconButton(
                        tooltip: 'Previous page (←)',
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
                        tooltip: 'Next page (→)',
                        onPressed: _canGoForward ? nextPage : null,
                        icon: const Icon(Icons.chevron_right),
                      ),
                    IconButton(
                      tooltip: 'Fit page (undo zoom)',
                      onPressed: fitPage,
                      icon: const Icon(Icons.zoom_out),
                    ),
                    IconButton(
                      tooltip: widget.fullscreen
                          ? 'Exit full screen (F)'
                          : 'Full screen PDF',
                      onPressed: widget.onFullscreen,
                      icon: Icon(widget.fullscreen
                          ? Icons.fullscreen_exit
                          : Icons.fullscreen),
                    ),
                    if (!_isImage)
                      IconButton(
                        tooltip: _autoscrollOpen
                            ? 'Two pages (not while autoscrolling)'
                            : 'Two pages side by side',
                        isSelected: _spread,
                        onPressed: _autoscrollOpen ? null : _toggleSpread,
                        icon: const Icon(Icons.menu_book_outlined),
                        selectedIcon: const Icon(Icons.menu_book),
                      ),
                    if (_twoUp)
                      IconButton(
                        tooltip: _coverAlone
                            ? 'Pairs are 2+3, 4+5… (tap for 1+2, 3+4…)'
                            : 'Pairs are 1+2, 3+4… (tap to show page 1 alone, then 2+3…)',
                        isSelected: _coverAlone,
                        onPressed: _toggleCover,
                        icon: const Icon(Icons.looks_one_outlined),
                        selectedIcon: const Icon(Icons.looks_one),
                      ),
                    if (!_isImage)
                      IconButton(
                        tooltip: 'Bookmarks (B adds one)',
                        onPressed: () =>
                            _bookmarks.show(context, _page, showPage),
                        icon: Icon(_bookmarks.has(_page) ||
                                (_hasPartner(_page) &&
                                    _bookmarks.has(_page + 1))
                            ? Icons.bookmark
                            : Icons.bookmark_border),
                      ),
                    if (!_isImage)
                      IconButton(
                        tooltip: 'Autoscroll (A)',
                        isSelected: _autoscrollOpen,
                        onPressed: () => _autoscrollOpen
                            ? _closeAutoscroll()
                            : _openAutoscroll(),
                        icon: const Icon(Icons.slow_motion_video),
                      ),
                  ],
                ),
              ),
            ),
          ),
            ),
          ),
        ),
      ],
    );
  }
}
