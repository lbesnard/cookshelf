import 'models.dart';

/// A lesson's files arranged in their folders, for choosing what to download
/// or delete.
class FileFolder {
  FileFolder(this.name);

  final String name;
  final folders = <FileFolder>[];
  final files = <LessonItem>[];

  /// Every file in here, at any depth.
  Iterable<LessonItem> get all =>
      folders.expand((f) => f.all).followedBy(files);
}

FileFolder fileTree(Iterable<LessonItem> items) {
  final root = FileFolder('');
  for (final item in items) {
    var folder = root;
    for (final name in item.section.split('/').where((p) => p.isNotEmpty)) {
      folder = folder.folders.firstWhere((f) => f.name == name, orElse: () {
        final created = FileFolder(name);
        folder.folders.add(created);
        return created;
      });
    }
    folder.files.add(item);
  }
  return root;
}

String formatBytes(int bytes) {
  if (bytes < 1000) return '$bytes B';
  var value = bytes / 1000;
  for (final unit in ['kB', 'MB']) {
    if (value < 999.5) return '${value.round()} $unit';
    value /= 1000;
  }
  return '${value.toStringAsFixed(1)} GB';
}
