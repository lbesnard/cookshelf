import 'package:flutter/material.dart';

import 'file_tree.dart';
import 'models.dart';
import 'offline.dart';
import 'screens/files_screen.dart';

/// For messages that must show up whichever screen is open.
final messengerKey = GlobalKey<ScaffoldMessengerState>();

Future<bool> _confirmDelete(
    BuildContext context, String title, String text) async {
  final delete = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(text),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep')),
        FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete')),
      ],
    ),
  );
  return delete ?? false;
}

/// Deletes the whole downloaded copy of a lesson, after asking.
Future<void> deleteLessonDownload(
    BuildContext context, Offline offline, String id, String title) async {
  final size = formatBytes(offline.lessonSize(id));
  if (await _confirmDelete(
      context,
      'Delete the whole lesson?',
      'Everything saved of "$title" on this device ($size) will be deleted. '
          'The lesson stays on your server.')) {
    await offline.remove(id);
  }
}

/// Lets the user pick downloaded files and folders of a lesson to delete.
Future<void> deleteDownloadedFiles(
    BuildContext context, Offline offline, Lesson lesson) async {
  final ids = await Navigator.of(context).push(MaterialPageRoute<Set<String>>(
    builder: (_) => FilesScreen(
      lesson: lesson,
      deleting: true,
      sizeOnDevice: (item) => offline.fileSize(lesson.id, item),
    ),
  ));
  if (ids == null || !context.mounted) return;
  final size = formatBytes(ids.fold<int>(
      0, (sum, item) => sum + (offline.fileSize(lesson.id, item) ?? 0)));
  final files = ids.length == 1 ? 'file' : 'files';
  if (await _confirmDelete(
      context,
      'Delete ${ids.length} $files?',
      '$size will be freed on this device. '
          'The files stay on your server.')) {
    await offline.removeFiles(lesson.id, ids);
  }
}

/// Asks what to do with files the server converted while the app was closed.
/// Closing the question without answering changes nothing; [asked] keeps it
/// from coming back until the app is started again.
Future<void> offerReadyDownloads(BuildContext context, Offline offline,
    Downloads downloads, Set<String> asked) async {
  for (final ready in await offline.readyDownloads()) {
    final id = ready.lesson.id;
    final key = '$id ${ready.quality}';
    if (!context.mounted) return;
    if (asked.contains(key) || downloads.status(id) != null) continue;
    asked.add(key);
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Ready to download'),
        content: SingleChildScrollView(
          child: Text([
            'The server has finished converting:',
            '',
            ready.lesson.title,
            for (final item in ready.items) '• ${item.label}',
            '',
            'Download to this device?',
            '',
            'No deletes the converted copy from the server. '
                'Your original files are not touched.',
            if (ready.quality == null)
              'It is also the copy used for playing, so playing this later '
                  'would convert it again.',
          ].join('\n')),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('No, delete')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Yes, download')),
        ],
      ),
    );
    if (yes == null) continue;
    if (yes) {
      // Not awaited: the next question shouldn't wait for this download.
      downloads.start(ready.lesson,
          quality: ready.quality, only: {for (final i in ready.items) i.id});
    } else {
      try {
        await offline.declineReady(ready);
      } catch (e) {
        messengerKey.currentState?.showSnackBar(
            SnackBar(content: Text('Could not delete it from the server: $e')));
      }
    }
  }
}

/// Downloads in progress. They belong to the app, not to a screen, so they
/// carry on when you leave the lesson.
class Downloads extends ChangeNotifier {
  Downloads(this.offline);

  final Offline offline;
  final _active = <String, String>{};

  /// What the lesson's download is doing, or null if it is not downloading.
  String? status(String lessonId) => _active[lessonId];

  Future<void> start(Lesson lesson,
      {String? quality, Set<String>? only}) async {
    final id = lesson.id;
    if (_active.containsKey(id)) return;
    _set(id, 'Starting download…');
    try {
      await offline.download(lesson, (status) => _set(id, status),
          quality: quality, only: only);
      _message('Saved "${lesson.title}" for offline use');
    } catch (e) {
      _message('Download of "${lesson.title}" failed: $e');
    } finally {
      _active.remove(id);
      notifyListeners();
    }
  }

  void _set(String id, String status) {
    _active[id] = status;
    notifyListeners();
  }

  void _message(String text) =>
      messengerKey.currentState?.showSnackBar(SnackBar(content: Text(text)));
}
