import 'package:flutter/material.dart';

import '../models.dart';

/// Stands in for the reader when the file is not on the device and
/// there is no server to get it from.
class NotDownloaded extends StatelessWidget {
  const NotDownloaded({
    super.key,
    required this.item,
    required this.onDownload,
    required this.onTryAnyway,
  });

  final BookItem item;
  final VoidCallback? onDownload;
  final VoidCallback? onTryAnyway;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_outlined, size: 48),
            const SizedBox(height: 12),
            Text('Ce livre n’est pas téléchargé',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(item.label, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            if (onTryAnyway == null)
              const Text('Désactivez le mode hors ligne pour le lire ou le télécharger.',
                  textAlign: TextAlign.center)
            else
              Wrap(
                spacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: onDownload,
                    icon: const Icon(Icons.download_outlined),
                    label: const Text('Télécharger'),
                  ),
                  TextButton(
                    onPressed: onTryAnyway,
                    child: const Text('Essayer en ligne'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
