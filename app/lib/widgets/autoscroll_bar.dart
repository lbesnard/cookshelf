import 'package:flutter/material.dart';

import '../autoscroll.dart';

/// Start/stop and tempo controls for scrolling a PDF in time.
class AutoscrollBar extends StatefulWidget {
  const AutoscrollBar({
    super.key,
    required this.settings,
    required this.running,
    required this.beat,
    required this.onToggle,
    required this.onChanged,
    required this.onClose,
  });

  final ScrollSettings settings;
  final bool running;

  /// Counts beats while running, to flash in time.
  final int beat;
  final VoidCallback onToggle;
  final ValueChanged<ScrollSettings> onChanged;
  final VoidCallback onClose;

  @override
  State<AutoscrollBar> createState() => _AutoscrollBarState();
}

class _AutoscrollBarState extends State<AutoscrollBar> {
  final _taps = TapTempo();

  void _bpm(int bpm) => widget.onChanged(widget.settings.copyWith(bpm: bpm));

  void _editTiming() {
    var s = widget.settings;
    showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, redraw) {
        Widget row(String label, int value, ScrollSettings Function(int) set) {
          void change(int to) {
            redraw(() => s = set(to));
            widget.onChanged(s);
          }

          return Row(children: [
            Expanded(child: Text(label)),
            IconButton(
                tooltip: 'Fewer',
                onPressed: () => change(value - 1),
                icon: const Icon(Icons.remove)),
            SizedBox(
                width: 24, child: Text('$value', textAlign: TextAlign.center)),
            IconButton(
                tooltip: 'More',
                onPressed: () => change(value + 1),
                icon: const Icon(Icons.add)),
          ]);
        }

        return AlertDialog(
          title: const Text('Page timing'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              row('Beats per bar', s.beatsPerBar,
                  (v) => s.copyWith(beatsPerBar: v)),
              row('Bars per line', s.barsPerLine,
                  (v) => s.copyWith(barsPerLine: v)),
              row('Lines per page', s.linesPerPage,
                  (v) => s.copyWith(linesPerPage: v)),
              Text('${s.secondsPerPage.round()} seconds per page'),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Done')),
          ],
        );
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final bpm = widget.settings.bpm;
    final downbeat = widget.beat % widget.settings.beatsPerBar == 0;
    Widget button(String tooltip, IconData icon, VoidCallback onPressed) =>
        IconButton(
            tooltip: tooltip,
            visualDensity: VisualDensity.compact,
            onPressed: onPressed,
            icon: Icon(icon));

    return Material(
      color: colors.surfaceContainerHighest.withValues(alpha: 0.9),
      shape: const StadiumBorder(),
      // Shrinks to fit a narrow pane.
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            button(widget.running ? 'Pause (A)' : 'Start scrolling (A)',
                widget.running ? Icons.pause : Icons.play_arrow,
                widget.onToggle),
            // Blinks on each beat, brighter on the first of the bar.
            Icon(Icons.circle,
                size: 10,
                color: !widget.running || widget.beat.isOdd
                    ? colors.outlineVariant
                    : downbeat
                        ? colors.error
                        : colors.primary),
            button('Slower (J)', Icons.remove, () => _bpm(bpm - 5)),
            Text('$bpm BPM'),
            button('Faster (K)', Icons.add, () => _bpm(bpm + 5)),
            TextButton(
              onPressed: () {
                final tapped = _taps.tap(DateTime.now());
                if (tapped != null) _bpm(tapped);
              },
              child: const Text('Tap'),
            ),
            button('Page timing', Icons.tune, _editTiming),
            button('Close autoscroll', Icons.close, widget.onClose),
          ],
        ),
      ),
    );
  }
}
