import 'models.dart';

/// One visible line of the folder tree: a folder, or a lesson.
class TreeRow {
  TreeRow.folder(this.path, this.name, this.depth,
      {required this.expanded, required this.count})
      : lesson = null;

  TreeRow.lesson(LessonSummary this.lesson, this.depth)
      : path = lesson.path,
        name = lesson.title,
        expanded = false,
        count = 0;

  final String path;
  final String name;
  final int depth;
  final bool expanded;

  /// Lessons inside a folder, at any depth.
  final int count;
  final LessonSummary? lesson;
}

class _Folder {
  final folders = <String, _Folder>{};
  final lessons = <LessonSummary>[];

  int get count =>
      folders.values.fold(lessons.length, (sum, f) => sum + f.count);
}

/// The lines to show for [lessons], given which folder paths are open.
/// Folders come first, each followed by its contents if open.
List<TreeRow> treeRows(List<LessonSummary> lessons, Set<String> open,
    {bool openAll = false}) {
  final root = _Folder();
  for (final lesson in lessons) {
    final parts = lesson.path.split('/');
    var folder = root;
    for (final name in parts.take(parts.length - 1)) {
      folder = folder.folders.putIfAbsent(name, _Folder.new);
    }
    folder.lessons.add(lesson);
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
    for (final lesson in folder.lessons
      ..sort((a, b) => byName(a.title, b.title))) {
      rows.add(TreeRow.lesson(lesson, depth));
    }
  }

  add(root, '', 0);
  return rows;
}
