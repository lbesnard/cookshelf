import 'package:flutter_test/flutter_test.dart';
import 'package:cookshelf/models.dart';
import 'package:cookshelf/widgets/edit_book.dart';
import 'package:cookshelf/widgets/media_body.dart';

BookSummary book(String id, List<String> tags) => BookSummary(
      id: id,
      title: 'Livre $id',
      author: '',
      category: '',
      kinds: const ['pdf'],
      favourite: false,
      tags: tags,
    );

void main() {
  final books = [
    book('a', ['glace', 'chocolat']),
    book('b', ['tarte']),
    book('c', []),
  ];
  List<String> ids(List<BookSummary> l) => [for (final x in l) x.id];

  test('a tag filters, and is found by the search box', () {
    expect(ids(filterBooks(books, tag: 'glace')), ['a']);
    expect(ids(filterBooks(books, query: 'CHOCOLAT')), ['a']);
    expect(ids(filterBooks(books)), ['a', 'b', 'c']);
  });

  test('tags are cleaned the way the server stores them', () {
    expect(cleanTag('  Glace   Vanille '), 'glace vanille');
    expect(sameTags(['a', 'b'], ['b', 'a']), isTrue);
    expect(sameTags(['a'], ['a', 'b']), isFalse);
  });

  test('videos and pictures are media, PDFs are not', () {
    BookItem item(String kind) =>
        BookItem(id: kind, path: 'x', kind: kind, title: 't', section: '');
    expect(item('video').isMedia, isTrue);
    expect(item('image').isMedia, isTrue);
    expect(item('pdf').isMedia, isFalse);
    final mixed = Book(
        id: 'b',
        title: 't',
        author: '',
        favourite: false,
        items: [item('pdf'), item('video')]);
    expect(mixed.documents.length, 1);
    expect(mixed.media.single.kind, 'video');
  });

  test('clock formats minutes and hours', () {
    expect(clock(const Duration(seconds: 187)), '3:07');
    expect(clock(const Duration(hours: 1, minutes: 2, seconds: 3)), '1:02:03');
  });
}
