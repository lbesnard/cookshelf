import 'models.dart';

/// One visible line of the folder tree: a folder, or a book.
class TreeRow {
  TreeRow.folder(this.path, this.name, this.depth,
      {required this.expanded, required this.count})
      : book = null;

  TreeRow.book(BookSummary this.book, this.depth)
      : path = book.path,
        name = book.title,
        expanded = false,
        count = 0;

  final String path;
  final String name;
  final int depth;
  final bool expanded;

  /// Books inside a folder, at any depth.
  final int count;
  final BookSummary? book;
}

class _Folder {
  final folders = <String, _Folder>{};
  final books = <BookSummary>[];

  int get count =>
      folders.values.fold(books.length, (sum, f) => sum + f.count);
}

/// The lines to show for [books], given which folder paths are open.
/// Folders come first, each followed by its contents if open.
List<TreeRow> treeRows(List<BookSummary> books, Set<String> open,
    {bool openAll = false}) {
  final root = _Folder();
  for (final book in books) {
    final parts = book.path.split('/');
    var folder = root;
    for (final name in parts.take(parts.length - 1)) {
      folder = folder.folders.putIfAbsent(name, _Folder.new);
    }
    folder.books.add(book);
  }

  final rows = <TreeRow>[];
  int byName(String a, String b) => a.toLowerCase().compareTo(b.toLowerCase());
  void add(_Folder folder, String path, int depth) {
    for (final name in folder.folders.keys.toList()..sort(byName)) {
      final child = folder.folders[name]!;
      final childPath = path.isEmpty ? name : '$path/$name';
      final expanded = openAll || open.contains(childPath);
      rows.add(TreeRow.folder(childPath, name.replaceAll('_', ' '), depth,
          expanded: expanded, count: child.count));
      if (expanded) add(child, childPath, depth + 1);
    }
    for (final book in folder.books
      ..sort((a, b) => byName(a.title, b.title))) {
      rows.add(TreeRow.book(book, depth));
    }
  }

  add(root, '', 0);
  return rows;
}
