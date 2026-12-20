import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';

import '../api.dart';
import '../models.dart';
import '../offline.dart';
import '../sync_queue.dart';
import 'page_scrubber.dart';

/// A PDF (or a photo book, which the server makes into one). Opens on the
/// last page read and remembers where you get to.
class PdfView extends StatefulWidget {
  const PdfView({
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

  /// A page to open on instead of the last one read.
  final int? startPage;

  /// Called with each page that comes into view, and the page count.
  final void Function(int page, int pages)? onPage;

  @override
  State<PdfView> createState() => PdfViewState();
}

class PdfViewState extends State<PdfView> {
  final _controller = PdfViewerController();
  late int _page = widget.startPage ?? widget.item.progress?.round() ?? 1;
  int _pages = 1;

  int get page => _page;
  int get pages => _pages;

  void goTo(int page) {
    if (!_controller.isReady) return;
    _controller.goToPage(pageNumber: page.clamp(1, _pages));
  }

  void _ready(PdfDocument document, PdfViewerController controller) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() => _pages = document.pages.length);
      widget.onPage?.call(_page, _pages);
    });
  }

  void _changed(int? page) {
    if (page == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() => _page = page);
      widget.onPage?.call(page, _pages);
    });
    if (page != widget.item.progress?.round()) {
      widget.item.progress = page.toDouble();
      SyncQueue(widget.api).put('progress:${widget.item.id}', 'PUT',
          '/items/${widget.item.id}/progress', {'position': page}).ignore();
    }
  }

  @override
  Widget build(BuildContext context) {
    final params = PdfViewerParams(
      onViewerReady: _ready,
      onPageChanged: _changed,
      // The reader screen decides what the keys do.
      keyHandlerParams: const PdfViewerKeyHandlerParams(enabled: false),
    );
    final local = widget.offline.filePath(widget.bookId, widget.item.id);
    return Stack(
      children: [
        Positioned.fill(
          child: local != null
              ? PdfViewer.file(local,
                  controller: _controller,
                  params: params,
                  initialPageNumber: _page)
              : PdfViewer.uri(widget.api.fileUri(widget.item.id),
                  controller: _controller,
                  params: params,
                  initialPageNumber: _page),
        ),
        if (_pages > 5)
          Positioned(
            top: 8,
            bottom: 24,
            right: 0,
            width: 160,
            child: PageScrubber(page: _page, pages: _pages, onJump: goTo),
          ),
      ],
    );
  }
}
