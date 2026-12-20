import 'package:flutter_test/flutter_test.dart';
import 'package:cookshelf/models.dart';
import 'package:cookshelf/tree.dart';

LessonSummary lesson(String path) => LessonSummary(
      id: path,
      path: path,
      title: path.split('/').last,
      artist: '',
      category: path.split('/').first,
      kinds: const [],
      favourite: false,
    );

void main() {
  final lessons = [
    lesson('Blues/Rick Payne/Part 2'),
    lesson('Blues/Rick Payne/Part 1'),
    lesson('Blues/Intro'),
    lesson('Jazz/Chords'),
  ];

  List<String> names(Set<String> open, {bool openAll = false}) => [
        for (final r in treeRows(lessons, open, openAll: openAll))
          '${'  ' * r.depth}${r.name}'
      ];

  test('closed folders hide their contents', () {
    expect(names({}), ['Blues', 'Jazz']);
    expect(treeRows(lessons, {}).first.count, 3);
  });

  test('open folders list sub-folders first, then lessons', () {
    expect(names({'Blues'}), ['Blues', '  Rick Payne', '  Intro', 'Jazz']);
  });

  test('searching opens everything', () {
    expect(names({}, openAll: true), [
      'Blues',
      '  Rick Payne',
      '    Part 1',
      '    Part 2',
      '  Intro',
      'Jazz',
      '  Chords',
    ]);
  });
}
