import 'package:flutter/material.dart';

import '../models.dart';

/// A pane with a header: a file picker, extra actions and a close button.
class Pane extends StatelessWidget {
  const Pane({
    super.key,
    required this.files,
    required this.selected,
    required this.onSelected,
    required this.child,
    this.actions = const [],
    this.onClose,
    this.closeTooltip,
    this.banner,
  });

  final List<LessonItem> files;
  final int selected;
  final ValueChanged<int> onSelected;
  final Widget child;
  final List<Widget> actions;

  /// Null when this is the only pane shown.
  final VoidCallback? onClose;
  final String? closeTooltip;
  final Widget? banner;

  @override
  Widget build(BuildContext context) {
    final header = files.length > 1 || actions.isNotEmpty || onClose != null;
    return Column(
      children: [
        // Always three children, so the content keeps its state.
        header
            ? SizedBox(
                height: 40,
                child: Row(
                  children: [
                    const SizedBox(width: 8),
                    Expanded(child: _picker()),
                    ...actions,
                    if (onClose != null)
                      IconButton(
                        tooltip: closeTooltip,
                        visualDensity: VisualDensity.compact,
                        onPressed: onClose,
                        icon: const Icon(Icons.close),
                      ),
                  ],
                ),
              )
            : const SizedBox.shrink(),
        banner ?? const SizedBox.shrink(),
        Expanded(child: child),
      ],
    );
  }

  Widget _picker() {
    if (files.isEmpty) return const SizedBox.shrink();
    if (files.length == 1) return _name(files.first);
    return DropdownButtonHideUnderline(
      child: DropdownButton<int>(
        isExpanded: true,
        isDense: true,
        value: selected,
        onChanged: (n) {
          if (n != null) onSelected(n);
        },
        items: [
          for (final (n, file) in files.indexed)
            DropdownMenuItem(value: n, child: _name(file)),
        ],
      ),
    );
  }

  /// The file's name, with its type on the far right.
  Widget _name(LessonItem file) => Row(
        children: [
          Expanded(
            child: Text(file.label,
                maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          const SizedBox(width: 8),
          Text(file.format, style: const TextStyle(fontSize: 12)),
        ],
      );
}
