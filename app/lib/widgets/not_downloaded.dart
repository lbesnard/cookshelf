import 'package:flutter/material.dart';

import '../models.dart';

/// Stands in for the player or the PDF when the file is not on the device and
/// there is no server to get it from.
class NotDownloaded extends StatelessWidget {
  const NotDownloaded({
    super.key,
    required this.item,
    required this.onDownload,
    required this.onTryAnyway,
  });

  final LessonItem item;
  final VoidCallback? onDownload;
  final VoidCallback? onTryAnyway;

  @override
  Widget build(BuildContext context) {
    final what = switch (item.kind) {
      'video' => 'This video',
      'audio' => 'This audio track',
      'pdf' => 'This PDF',
      _ => 'This picture',
    };
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_outlined, size: 48),
            const SizedBox(height: 12),
            Text('$what is not downloaded',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(item.label, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            if (onTryAnyway == null)
              const Text('Turn off offline mode to stream or download it.',
                  textAlign: TextAlign.center)
            else
              Wrap(
                spacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: onDownload,
                    icon: const Icon(Icons.download_outlined),
                    label: const Text('Download'),
                  ),
                  TextButton(
                    onPressed: onTryAnyway,
                    child: const Text('Try streaming'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
