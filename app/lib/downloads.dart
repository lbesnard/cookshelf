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
            child: const Text('Garder')),
        FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Supprimer')),
      ],
    ),
  );
  return delete ?? false;
}

/// Deletes the whole downloaded copy of a book, after asking.
Future<void> deleteBookDownload(
    BuildContext context, Offline offline, String id, String title) async {
  final size = formatBytes(offline.bookSize(id));
  if (await _confirmDelete(
      context,
      'Supprimer tout le livre ?',
      'Tout ce qui est enregistré de « $title » sur cet appareil ($size) sera '
          'supprimé. Le livre reste sur votre serveur.')) {
    await offline.remove(id);
  }
}

/// Lets the user pick downloaded files of a book to delete.
Future<void> deleteDownloadedFiles(
    BuildContext context, Offline offline, Book book) async {
  final ids = await Navigator.of(context).push(MaterialPageRoute<Set<String>>(
    builder: (_) => FilesScreen(
      book: book,
      deleting: true,
      sizeOnDevice: (item) => offline.fileSize(book.id, item),
    ),
  ));
  if (ids == null || !context.mounted) return;
  final size = formatBytes(ids.fold<int>(
      0, (sum, item) => sum + (offline.fileSize(book.id, item) ?? 0)));
  final files = ids.length == 1 ? 'fichier' : 'fichiers';
  if (await _confirmDelete(
      context,
      'Supprimer ${ids.length} $files ?',
      '$size seront libérés sur cet appareil. '
          'Les fichiers restent sur votre serveur.')) {
    await offline.removeFiles(book.id, ids);
  }
}

/// Downloads in progress. They belong to the app, not to a screen, so they
/// carry on when you leave the book.
class Downloads extends ChangeNotifier {
  Downloads(this.offline);

  final Offline offline;
  final _active = <String, String>{};

  /// What the book's download is doing, or null if it is not downloading.
  String? status(String bookId) => _active[bookId];

  Future<void> start(Book book, {Set<String>? only}) async {
    final id = book.id;
    if (_active.containsKey(id)) return;
    _set(id, 'Démarrage du téléchargement…');
    try {
      await offline.download(book, (status) => _set(id, status), only: only);
      _message('« ${book.title} » est disponible hors ligne');
    } catch (e) {
      _message('Échec du téléchargement de « ${book.title} » : $e');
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
