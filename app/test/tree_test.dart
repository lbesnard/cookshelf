import 'package:flutter_test/flutter_test.dart';
import 'package:cookshelf/models.dart';
import 'package:cookshelf/tree.dart';

BookSummary book(String path) => BookSummary(
      id: path,
      path: path,
      title: path.split('/').last,
      author: '',
      category: path.split('/').first,
      kinds: const [],
      favourite: false,
    );

void main() {
  final books = [
    book('Blues/Rick Payne/Part 2'),
    book('Blues/Rick Payne/Part 1'),
    book('Blues/Intro'),
    book('Jazz/Chords'),
  ];

  List<String> names(Set<String> open, {bool openAll = false}) => [
        for (final r in treeRows(books, open, openAll: openAll))
          '${'  ' * r.depth}${r.name}'
      ];

  test('closed folders hide their contents', () {
    expect(names({}), ['Blues', 'Jazz']);
    expect(treeRows(books, {}).first.count, 3);
  });

  test('open folders list sub-folders first, then books', () {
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
