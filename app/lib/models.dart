class BookSummary {
  BookSummary({
    required this.id,
    required this.title,
    required this.author,
    required this.category,
    required this.kinds,
    required this.favourite,
    this.bookmarks = 0,
    this.lastOpened,
    this.path = '',
    this.tags = const [],
  });

  final String id;
  final String title;
  final String author;
  final String category;
  final List<String> kinds;
  bool favourite;

  /// Pages the user bookmarked in this book.
  final int bookmarks;

  /// Folder path in the library, used by the tree view.
  final String path;
  final int? lastOpened;

  /// Shared labels ("glace", "chocolat").
  List<String> tags;

  factory BookSummary.fromJson(Map<String, dynamic> json) => BookSummary(
        id: json['id'] as String,
        title: json['title'] as String,
        author: json['author'] as String? ?? '',
        category: json['category'] as String? ?? '',
        kinds: List<String>.from(json['kinds'] as List? ?? const []),
        favourite: json['favourite'] as bool? ?? false,
        bookmarks: json['bookmarks'] as int? ?? 0,
        lastOpened: json['last_opened'] as int?,
        path: json['path'] as String? ?? '',
        tags: List<String>.from(json['tags'] as List? ?? const []),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'author': author,
        'category': category,
        'tags': tags,
        'kinds': kinds,
        'favourite': favourite,
        'bookmarks': bookmarks,
        'last_opened': lastOpened,
        'path': path,
      };
}

class BookItem {
  BookItem({
    required this.id,
    required this.path,
    required this.kind,
    required this.title,
    required this.section,
    this.progress,
    this.size,
    this.pages,
    this.ocr = false,
    this.searchable = true,
  });

  final String id;
  final String path;

  /// 'pdf', 'epub', 'pages' (photographed pages, served as a PDF), 'video' or
  /// 'image' (a loose picture).
  final String kind;
  final String title;
  final String section;

  /// The page the user was on.
  double? progress;

  /// Bytes on the server. Null for photo books, which are assembled on demand.
  final int? size;

  /// Pages (chapters for an EPUB) once the server has read the text.
  final int? pages;

  /// Whether OCR has been run on it.
  final bool ocr;

  /// False for a scan with no text to search or copy, until OCR is run.
  final bool searchable;

  bool get isDocument => kind == 'pdf' || kind == 'epub' || kind == 'pages';
  bool get isEpub => kind == 'epub';
  bool get isVideo => kind == 'video';
  bool get isPhoto => kind == 'image';

  /// Played or looked at as it is, not read page by page.
  bool get isMedia => isVideo || isPhoto;

  /// Whether the file can be kept on the device for offline use.
  bool get isDownloadable => isDocument;

  /// File extension of what the server sends.
  String get extension => kind == 'epub' ? 'epub' : 'pdf';

  /// Scans can be read by OCR; EPUBs already have their text.
  bool get canOcr => kind != 'epub' && !ocr && !searchable;

  String get label => section.isEmpty ? title : '$section · $title';

  String get format => switch (kind) {
        'pages' => 'Photos',
        'epub' => 'EPUB',
        'video' => 'Vidéo',
        'image' => 'Photo',
        _ => 'PDF',
      };

  factory BookItem.fromJson(Map<String, dynamic> json) => BookItem(
        id: json['id'] as String,
        path: json['path'] as String,
        kind: json['kind'] as String,
        title: json['title'] as String,
        section: json['section'] as String? ?? '',
        progress: (json['progress'] as num?)?.toDouble(),
        size: json['size'] as int?,
        pages: json['pages'] as int?,
        ocr: (json['ocr'] ?? 0) == 1 || json['ocr'] == true,
        searchable: json['searchable'] as bool? ?? true,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'path': path,
        'kind': kind,
        'title': title,
        'section': section,
        'progress': progress,
        'size': size,
        'pages': pages,
        'ocr': ocr,
        'searchable': searchable,
      };
}

class Book {
  Book({
    required this.id,
    required this.title,
    required this.author,
    required this.items,
    required this.favourite,
    this.collections = const [],
    this.tags = const [],
  });

  final String id;
  String title;
  String author;
  final List<BookItem> items;
  bool favourite;

  /// Ids of the user's collections this book is in.
  List<int> collections;

  List<String> tags;

  /// Videos and loose pictures, played or viewed one by one. Pictures already
  /// bound into a readable book of pages are not repeated.
  List<BookItem> get media {
    final bound = items.any((i) => i.kind == 'pages');
    return items.where((i) => i.isVideo || (i.isPhoto && !bound)).toList();
  }

  /// What can be read: PDFs, photo books and EPUBs. Loose cover pictures are not.
  List<BookItem> get documents => items.where((i) => i.isDocument).toList();

  factory Book.fromJson(Map<String, dynamic> json) => Book(
        id: json['id'] as String,
        title: json['title'] as String,
        author: json['author'] as String? ?? '',
        favourite: json['favourite'] as bool? ?? false,
        collections: List<int>.from(json['collections'] as List? ?? const []),
        tags: List<String>.from(json['tags'] as List? ?? const []),
        items: [
          for (final item in json['items'] as List)
            BookItem.fromJson(item as Map<String, dynamic>),
        ],
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'author': author,
        'favourite': favourite,
        'collections': collections,
        'tags': tags,
        'items': [for (final item in items) item.toJson()],
      };
}

/// A named page: a recipe worth coming back to.
class PageMark {
  PageMark({
    required this.page,
    required this.title,
    this.note = '',
    this.id,
    this.itemId = '',
    this.bookId = '',
    this.bookTitle = '',
    this.bookAuthor = '',
  });

  final int page;
  final String title;
  final String note;

  /// Set once the server knows it; negative while it only exists on the device.
  final int? id;

  // Only filled in the list of every bookmark.
  final String itemId;
  final String bookId;
  final String bookTitle;
  final String bookAuthor;

  PageMark copyWith({String? title, String? note, int? id}) => PageMark(
        page: page,
        title: title ?? this.title,
        note: note ?? this.note,
        id: id ?? this.id,
        itemId: itemId,
        bookId: bookId,
        bookTitle: bookTitle,
        bookAuthor: bookAuthor,
      );

  factory PageMark.fromJson(Map<String, dynamic> json) => PageMark(
        page: json['page'] as int,
        title: json['title'] as String,
        note: json['note'] as String? ?? '',
        id: json['id'] as int?,
        itemId: json['item_id'] as String? ?? '',
        bookId: json['book_id'] as String? ?? '',
        bookTitle: json['book_title'] as String? ?? '',
        bookAuthor: json['book_author'] as String? ?? '',
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'page': page,
        'title': title,
        'note': note,
        'item_id': itemId,
        'book_id': bookId,
        'book_title': bookTitle,
        'book_author': bookAuthor,
      };
}

/// One of the user's own lists of books ("Noël", "À essayer").
class Collection {
  Collection({required this.id, required this.name, required this.bookIds});

  final int id;
  final String name;
  final Set<String> bookIds;

  factory Collection.fromJson(Map<String, dynamic> json) => Collection(
        id: json['id'] as int,
        name: json['name'] as String,
        bookIds: Set<String>.from(json['book_ids'] as List? ?? const []),
      );
}

/// A box drawn on a page and read by OCR. `box` is left, top, right, bottom,
/// as fractions of the page.
class Zone {
  Zone(
      {required this.id,
      required this.page,
      required this.box,
      required this.text});

  final int id;
  final int page;
  final List<double> box;
  String text;

  factory Zone.fromJson(Map<String, dynamic> json) => Zone(
        id: json['id'] as int,
        page: json['page'] as int,
        box: [for (final v in json['box'] as List) (v as num).toDouble()],
        text: json['text'] as String? ?? '',
      );
}

/// A page that matched a search.
class SearchHit {
  SearchHit({
    required this.itemId,
    required this.bookId,
    required this.bookTitle,
    required this.bookAuthor,
    required this.page,
    required this.snippet,
  });

  final String itemId;
  final String bookId;
  final String bookTitle;
  final String bookAuthor;
  final int page;

  /// Text around the match, with the matched words between \x02 and \x03.
  final String snippet;

  factory SearchHit.fromJson(Map<String, dynamic> json) => SearchHit(
        itemId: json['item_id'] as String,
        bookId: json['book_id'] as String,
        bookTitle: json['book_title'] as String? ?? '',
        bookAuthor: json['book_author'] as String? ?? '',
        page: json['page'] as int,
        snippet: json['snippet'] as String? ?? '',
      );
}

/// Lower case without accents, so "creme" finds "Crème".
String fold(String text) {
  const from = 'àâäáãåçéèêëíìîïñóòôöõúùûüýÿœæ';
  const to = 'aaaaaaceeeeiiiinooooouuuuyyoa';
  final lower = text.toLowerCase();
  final out = StringBuffer();
  for (final rune in lower.runes) {
    final char = String.fromCharCode(rune);
    final at = from.indexOf(char);
    out.write(at < 0 ? char : to[at]);
  }
  return out.toString();
}

enum LibraryFilter { all, favourites, recent, downloaded, collection }

List<BookSummary> filterBooks(
  List<BookSummary> books, {
  String query = '',
  String? category,
  LibraryFilter filter = LibraryFilter.all,
  Set<String> downloaded = const {},
  Set<String> inCollection = const {},
  String? tag,
}) {
  final words = fold(query).split(RegExp(r'\s+'))
    ..removeWhere((w) => w.isEmpty);
  final result = books.where((l) {
    if (category != null && l.category != category) return false;
    if (filter == LibraryFilter.favourites && !l.favourite) return false;
    if (filter == LibraryFilter.recent && l.lastOpened == null) return false;
    if (filter == LibraryFilter.downloaded && !downloaded.contains(l.id)) {
      return false;
    }
    if (filter == LibraryFilter.collection && !inCollection.contains(l.id)) {
      return false;
    }
    if (tag != null && !l.tags.contains(tag)) return false;
    final text =
        fold('${l.author} ${l.title} ${l.category} ${l.tags.join(' ')}');
    return words.every(text.contains);
  }).toList();
  if (filter == LibraryFilter.recent) {
    result.sort((a, b) => b.lastOpened!.compareTo(a.lastOpened!));
  }
  return result;
}

/// Completes what the user typed as the server address. A domain name gets
/// https; an IP address or local host name gets http.
String normaliseServerUrl(String input) {
  final url = input.trim().replaceAll(RegExp(r'/+$'), '');
  if (url.isEmpty || url.contains('://')) return url;
  final host = Uri.tryParse('http://$url')?.host ?? '';
  final local = RegExp(r'^\d+\.\d+\.\d+\.\d+$').hasMatch(host) ||
      !host.contains('.') ||
      host.endsWith('.local') ||
      host.endsWith('.lan');
  return '${local ? 'http' : 'https'}://$url';
}

String formatTime(Duration d) {
  final minutes = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return d.inHours > 0 ? '${d.inHours}:$minutes:$seconds' : '$minutes:$seconds';
}
