import 'package:flutter_test/flutter_test.dart';
import 'package:cookshelf/models.dart';

BookSummary book(String id,
        {String author = '',
        String title = '',
        bool favourite = false,
        int? lastOpened}) =>
    BookSummary(
      id: id,
      title: title.isEmpty ? 'Titre $id' : title,
      author: author,
      category: 'Gâteaux',
      kinds: const ['pdf'],
      favourite: favourite,
      lastOpened: lastOpened,
    );

void main() {
  final books = [
    book('a', author: 'Pierre Hermé', title: 'Crème brûlée', lastOpened: 1),
    book('b', favourite: true, lastOpened: 2),
    book('c'),
  ];
  List<String> ids(List<BookSummary> l) => [for (final x in l) x.id];

  test('search matches every word in any order, ignoring accents', () {
    expect(ids(filterBooks(books, query: 'herme pierre')), ['a']);
    expect(ids(filterBooks(books, query: 'CREME brulee')), ['a']);
    expect(ids(filterBooks(books, query: 'Crème')), ['a']);
  });

  test('favourites, recent, downloaded and collection filters', () {
    expect(ids(filterBooks(books, filter: LibraryFilter.favourites)), ['b']);
    expect(ids(filterBooks(books, filter: LibraryFilter.recent)), ['b', 'a']);
    expect(
        ids(filterBooks(books,
            filter: LibraryFilter.downloaded, downloaded: {'c'})),
        ['c']);
    expect(
        ids(filterBooks(books,
            filter: LibraryFilter.collection, inCollection: {'a', 'c'})),
        ['a', 'c']);
  });

  test('only readable files are documents, and they know their format', () {
    final parsed = Book.fromJson({
      'id': 'x',
      'title': 't',
      'items': [
        {'id': '1', 'path': 'a.jpg', 'kind': 'image', 'title': 'a'},
        {'id': '2', 'path': 'b.pdf', 'kind': 'pdf', 'title': 'b'},
        {'id': '3', 'path': 'c.epub', 'kind': 'epub', 'title': 'c'},
        {'id': '4', 'path': 'photos', 'kind': 'pages', 'title': 'd'},
      ],
    });
    expect([for (final i in parsed.documents) i.id], ['2', '3', '4']);
    expect([for (final i in parsed.documents) i.extension],
        ['pdf', 'epub', 'pdf']);
    expect(parsed.documents[2].format, 'Photos');
  });

  test('a scan with no text can be OCR\'d, until it has been', () {
    BookItem item({required bool searchable, required bool ocr}) =>
        BookItem.fromJson({
          'id': '1',
          'path': 'a.pdf',
          'kind': 'pdf',
          'title': 'a',
          'searchable': searchable,
          'ocr': ocr ? 1 : 0,
        });
    expect(item(searchable: false, ocr: false).canOcr, isTrue);
    expect(item(searchable: false, ocr: true).canOcr, isFalse);
    expect(item(searchable: true, ocr: false).canOcr, isFalse);
  });

  test('server address gets a sensible scheme', () {
    expect(normaliseServerUrl('recettes.example.com/'),
        'https://recettes.example.com');
    expect(normaliseServerUrl('192.168.1.10:8085'), 'http://192.168.1.10:8085');
    expect(normaliseServerUrl('nas:8085'), 'http://nas:8085');
    expect(normaliseServerUrl('http://recettes.example.com'),
        'http://recettes.example.com');
  });

  test('bookmarks and collections read the server\'s replies', () {
    final mark = PageMark.fromJson({
      'id': 7,
      'item_id': 'i',
      'book_id': 'b',
      'page': 42,
      'title': 'Paris-Brest',
      'note': 'moins de sucre',
      'book_title': 'Desserts',
    });
    expect((mark.page, mark.note, mark.bookTitle), (42, 'moins de sucre', 'Desserts'));
    final collection = Collection.fromJson(
        {'id': 1, 'name': 'Noël', 'book_ids': ['a', 'b']});
    expect(collection.bookIds, {'a', 'b'});
  });

  test('search results read the snippet markers', () {
    final hit = SearchHit.fromJson({
      'item_id': 'i',
      'book_id': 'b',
      'page': 3,
      'snippet': 'une \x02crème\x03 brûlée',
    });
    expect(hit.snippet.contains('\x02'), isTrue);
  });
}
