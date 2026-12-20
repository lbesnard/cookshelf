import 'package:flutter_test/flutter_test.dart';
import 'package:cookshelf/models.dart';

LessonSummary lesson(String id,
        {String artist = '', bool favourite = false, int? lastOpened}) =>
    LessonSummary(
      id: id,
      title: 'Title $id',
      artist: artist,
      category: 'Jazz',
      kinds: const ['pdf'],
      favourite: favourite,
      lastOpened: lastOpened,
    );

void main() {
  final lessons = [
    lesson('a', artist: 'Stefan Grossman', lastOpened: 1),
    lesson('b', favourite: true, lastOpened: 2),
    lesson('c'),
  ];
  List<String> ids(List<LessonSummary> l) => [for (final x in l) x.id];

  test('search matches every word in any order', () {
    expect(ids(filterLessons(lessons, query: 'grossman stefan')), ['a']);
  });

  test('favourites, recent and downloaded filters', () {
    expect(
        ids(filterLessons(lessons, filter: LibraryFilter.favourites)), ['b']);
    expect(
        ids(filterLessons(lessons, filter: LibraryFilter.recent)), ['b', 'a']);
    expect(
        ids(filterLessons(lessons,
            filter: LibraryFilter.downloaded, downloaded: {'c'})),
        ['c']);
  });

  test('PDFs come before cover scans', () {
    final parsed = Lesson.fromJson({
      'id': 'x',
      'title': 't',
      'items': [
        {'id': '1', 'path': 'a.jpg', 'kind': 'image', 'title': 'a'},
        {'id': '2', 'path': 'b.pdf', 'kind': 'pdf', 'title': 'b'},
      ],
    });
    expect([for (final i in parsed.documents) i.id], ['2', '1']);
  });

  test('server address gets a sensible scheme', () {
    expect(normaliseServerUrl('guitar.example.com/'),
        'https://guitar.example.com');
    expect(normaliseServerUrl('192.168.1.10:8085'), 'http://192.168.1.10:8085');
    expect(normaliseServerUrl('nas:8085'), 'http://nas:8085');
    expect(normaliseServerUrl('http://guitar.example.com'),
        'http://guitar.example.com');
  });

  test('previous and next chapter', () {
    final chapters = [
      for (final s in [0.0, 30.0, 60.0]) Chapter(start: s, title: '$s'),
    ];
    expect(adjacentChapter(chapters, 10, forward: true), 30);
    expect(adjacentChapter(chapters, 31, forward: false), 0);
    expect(adjacentChapter(chapters, 45, forward: false), 30);
    expect(adjacentChapter(chapters, 60, forward: true), null);
    expect(adjacentChapter(const [], 5, forward: false), null);
  });

  test('file format from the name', () {
    LessonItem item(String path, String kind) => LessonItem(
        id: 'i', path: path, kind: kind, title: 't', section: '');
    expect(item('a/b.mp4', 'video').format, 'MP4');
    expect(item('a/Vol. 1/clip.AVI', 'video').format, 'AVI');
    expect(item('a/VIDEO_TS/VTS_01_1.VOB', 'dvd').format, 'DVD');
  });

  test('conversion progress message', () {
    expect(conversionText({'state': 'queued'}),
        'Waiting for another conversion…');
    expect(conversionText({'state': 'running', 'progress': 0.425, 'eta': 150}),
        'Converting… 42%, about 3 min left');
    expect(conversionText({'state': 'running', 'progress': 0.9, 'eta': 20}),
        'Converting… 90%, about 20 s left');
  });

  test('a renamed file chapter replaces the original', () {
    final merged = mergeChapters([
      Chapter(start: 0, title: 'Chapter 1'),
      Chapter(start: 30, title: 'Chapter 2'),
    ], [
      Chapter(start: 30.2, title: 'Solo', bookmarkId: 1),
    ]);
    expect(merged.map((c) => c.title), ['Chapter 1', 'Solo']);
  });

  test('formatTime', () {
    expect(formatTime(const Duration(seconds: 65)), '01:05');
    expect(formatTime(const Duration(hours: 1, seconds: 5)), '1:00:05');
  });
}
