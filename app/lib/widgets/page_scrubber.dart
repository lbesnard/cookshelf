import 'package:flutter/material.dart';

/// The page at [fraction] (0 is the top, 1 the bottom) of a document.
int pageAt(double fraction, int pages) =>
    (fraction.clamp(0.0, 1.0) * (pages - 1)).round() + 1;

/// A handle down the side of a long document. Drag it, or tap anywhere on the
/// track, to jump to a page. The page number shows while dragging, and the
/// jump happens on release so pages in between are not loaded.
class PageScrubber extends StatefulWidget {
  const PageScrubber(
      {super.key,
      required this.page,
      required this.pages,
      required this.onJump});

  final int page;
  final int pages;
  final ValueChanged<int> onJump;

  @override
  State<PageScrubber> createState() => _PageScrubberState();
}

class _PageScrubberState extends State<PageScrubber> {
  static const _handle = 48.0;
  int? _target; // while dragging

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (context, box) {
      final track = box.maxHeight - _handle;
      if (track <= 0) return const SizedBox.shrink();
      final shown = _target ?? widget.page;
      final top = track * (shown - 1) / (widget.pages - 1);

      void aim(Offset at) => setState(() =>
          _target = pageAt((at.dy - _handle / 2) / track, widget.pages));
      void jump() {
        final target = _target;
        setState(() => _target = null);
        if (target != null) widget.onJump(target);
      }

      return Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            width: 28,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) => aim(d.localPosition),
              onTapUp: (_) => jump(),
              onVerticalDragStart: (d) => aim(d.localPosition),
              onVerticalDragUpdate: (d) => aim(d.localPosition),
              onVerticalDragEnd: (_) => jump(),
              child: Stack(
                children: [
                  Positioned(
                    top: top,
                    right: 4,
                    width: 14,
                    height: _handle,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.primary
                            .withValues(alpha: _target == null ? 0.65 : 1),
                        borderRadius: BorderRadius.circular(7),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_target != null)
            Positioned(
              right: 36,
              top: top + 6,
              child: Material(
                color: colors.primary,
                borderRadius: BorderRadius.circular(18),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  child: Text('Page $_target',
                      style: TextStyle(color: colors.onPrimary, fontSize: 16)),
                ),
              ),
            ),
        ],
      );
    });
  }
}
