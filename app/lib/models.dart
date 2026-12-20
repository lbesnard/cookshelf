class LessonSummary {
  LessonSummary({
    required this.id,
    required this.title,
    required this.artist,
    required this.category,
    required this.kinds,
    required this.favourite,
    this.lastOpened,
    this.path = '',
  });

  final String id;
  final String title;
  final String artist;
  final String category;
  final List<String> kinds;
  bool favourite;

  /// Folder path in the library, used by the tree view.
  final String path;
  final int? lastOpened;

  factory LessonSummary.fromJson(Map<String, dynamic> json) => LessonSummary(
        id: json['id'] as String,
        title: json['title'] as String,
        artist: json['artist'] as String? ?? '',
        category: json['category'] as String? ?? '',
        kinds: List<String>.from(json['kinds'] as List? ?? const []),
        favourite: json['favourite'] as bool? ?? false,
        lastOpened: json['last_opened'] as int?,
        path: json['path'] as String? ?? '',
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'artist': artist,
        'category': category,
        'kinds': kinds,
        'favourite': favourite,
        'last_opened': lastOpened,
        'path': path,
      };
}

class LessonItem {
  LessonItem({
    required this.id,
    required this.path,
    required this.kind,
    required this.title,
    required this.section,
    this.progress,
    this.size,
  });

  final String id;
  final String path;
  final String kind;
  final String title;
  final String section;

  /// Seconds for media, page number for PDFs.
  double? progress;

  /// Bytes on the server. Null from servers too old to say.
  final int? size;

  bool get isMedia => kind == 'video' || kind == 'audio' || kind == 'dvd';
  bool get isDocument => kind == 'pdf' || kind == 'image';

  /// Whether the file can be kept on the device for offline use.
  bool get isDownloadable => (isMedia && kind != 'dvd') || isDocument;

  String get label => section.isEmpty ? title : '$section · $title';

  /// The file type, such as MP4 or AVI.
  String get format {
    if (kind == 'dvd') return 'DVD';
    final dot = path.lastIndexOf('.');
    return dot < 0 ? '' : path.substring(dot + 1).toUpperCase();
  }

  factory LessonItem.fromJson(Map<String, dynamic> json) => LessonItem(
        id: json['id'] as String,
        path: json['path'] as String,
        kind: json['kind'] as String,
        title: json['title'] as String,
        section: json['section'] as String? ?? '',
        progress: (json['progress'] as num?)?.toDouble(),
        size: json['size'] as int?,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'path': path,
        'kind': kind,
        'title': title,
        'section': section,
        'progress': progress,
        'size': size,
      };
}

/// The PDF page that goes with a video or audio file.
class PageLink {
  PageLink({required this.mediaId, required this.documentId, this.page = 1});

  final String mediaId;
  final String documentId;
  final int page;

  factory PageLink.fromJson(Map<String, dynamic> json) => PageLink(
        mediaId: json['media_id'] as String,
        documentId: json['document_id'] as String,
        page: json['page'] as int,
      );

  Map<String, dynamic> toJson() =>
      {'media_id': mediaId, 'document_id': documentId, 'page': page};

  /// By media id. Missing in lessons saved by older versions.
  static Map<String, PageLink> mapFrom(Object? list) => {
        for (final json in list as List? ?? const [])
          (json as Map)['media_id'] as String:
              PageLink.fromJson(json.cast<String, dynamic>()),
      };
}

class Lesson {
  Lesson({
    required this.id,
    required this.title,
    required this.artist,
    required this.items,
    required this.favourite,
    Map<String, PageLink>? links,
    Map<String, PageLink>? suggestions,
  })  : links = links ?? {},
        suggestions = suggestions ?? {};

  final String id;
  final String title;
  final String artist;
  final List<LessonItem> items;
  bool favourite;

  /// Confirmed by a user, and guessed from file names. Keyed by media id.
  final Map<String, PageLink> links;
  final Map<String, PageLink> suggestions;

  List<LessonItem> get media => items.where((i) => i.isMedia).toList();
  List<LessonItem> get documents {
    final docs = items.where((i) => i.isDocument).toList();
    // Tab booklets first, cover scans after.
    return [
      ...docs.where((i) => i.kind == 'pdf'),
      ...docs.where((i) => i.kind == 'image'),
    ];
  }

  List<LessonItem> get others =>
      items.where((i) => !i.isMedia && !i.isDocument).toList();

  factory Lesson.fromJson(Map<String, dynamic> json) => Lesson(
        id: json['id'] as String,
        title: json['title'] as String,
        artist: json['artist'] as String? ?? '',
        favourite: json['favourite'] as bool? ?? false,
        items: [
          for (final item in json['items'] as List)
            LessonItem.fromJson(item as Map<String, dynamic>),
        ],
        links: PageLink.mapFrom(json['links']),
        suggestions: PageLink.mapFrom(json['suggestions']),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'artist': artist,
        'favourite': favourite,
        'items': [for (final item in items) item.toJson()],
        'links': [for (final link in links.values) link.toJson()],
        'suggestions': [for (final link in suggestions.values) link.toJson()],
      };
}

class Chapter {
  Chapter({required this.start, required this.title, this.bookmarkId});

  final double start;
  final String title;

  /// Set when the user added it, so it can be removed.
  final int? bookmarkId;

  factory Chapter.fromJson(Map<String, dynamic> json) => Chapter(
        start: (json['start'] as num).toDouble(),
        title: json['title'] as String,
        bookmarkId: json['id'] as int?,
      );
}

/// The file's own chapters plus the user's, in order. A user chapter at the
/// same moment as one from the file replaces it: that is how renaming works.
List<Chapter> mergeChapters(List<Chapter> fromFile, List<Chapter> own) => [
      ...fromFile.where(
          (f) => !own.any((o) => (o.start - f.start).abs() < 0.5)),
      ...own,
    ]..sort((a, b) => a.start.compareTo(b.start));

/// The chapter start to jump to from [position], in seconds, or null.
/// [chapters] must be sorted. Going back within two seconds of a chapter's
/// start goes to the one before, so repeated presses keep moving.
double? adjacentChapter(List<Chapter> chapters, double position,
    {required bool forward}) {
  final starts = chapters.map((c) => c.start);
  return forward
      ? starts.where((s) => s > position + 0.5).firstOrNull
      : starts.where((s) => s < position - 2).lastOrNull;
}

/// What to show while the server converts a file, from its status reply.
String conversionText(Map<dynamic, dynamic> status) {
  if (status['state'] == 'queued') return 'Waiting for another conversion…';
  final done = status['progress'] as num?;
  if (done == null) return 'Converting…';
  final percent = '${(done * 100).floor()}%';
  final eta = status['eta'] as num?;
  if (eta == null) return 'Converting… $percent';
  final left = eta < 60 ? '${eta.round()} s' : '${(eta / 60).ceil()} min';
  return 'Converting… $percent, about $left left';
}

/// Files of a lesson that the server has finished converting for a download
/// which was interrupted while it waited for them.
class ReadyDownload {
  ReadyDownload(this.lesson, this.quality, this.items);

  final Lesson lesson;
  final String? quality;
  final List<LessonItem> items;
}

enum LibraryFilter { all, favourites, recent, downloaded }

List<LessonSummary> filterLessons(
  List<LessonSummary> lessons, {
  String query = '',
  String? category,
  LibraryFilter filter = LibraryFilter.all,
  Set<String> downloaded = const {},
}) {
  final words = query.toLowerCase().split(RegExp(r'\s+'))
    ..removeWhere((w) => w.isEmpty);
  final result = lessons.where((l) {
    if (category != null && l.category != category) return false;
    if (filter == LibraryFilter.favourites && !l.favourite) return false;
    if (filter == LibraryFilter.recent && l.lastOpened == null) return false;
    if (filter == LibraryFilter.downloaded && !downloaded.contains(l.id)) {
      return false;
    }
    final text = '${l.artist} ${l.title} ${l.category}'.toLowerCase();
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
