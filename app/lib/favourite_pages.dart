import 'dart:convert';

import 'api.dart';

/// A bookmarked PDF page marked with a heart, to open straight from the home
/// screen. Kept on this device.
class FavouritePage {
  FavouritePage({
    required this.lessonId,
    required this.lessonTitle,
    required this.itemId,
    required this.page,
    required this.title,
  });

  final String lessonId;
  final String lessonTitle;
  final String itemId;
  final int page;
  final String title;

  factory FavouritePage.fromJson(Map<String, dynamic> json) => FavouritePage(
        lessonId: json['lesson'] as String,
        lessonTitle: json['lesson_title'] as String? ?? '',
        itemId: json['item'] as String,
        page: json['page'] as int,
        title: json['title'] as String,
      );

  Map<String, dynamic> toJson() => {
        'lesson': lessonId,
        'lesson_title': lessonTitle,
        'item': itemId,
        'page': page,
        'title': title,
      };
}

class FavouritePages {
  FavouritePages(this.api);

  final Api api;

  static const _key = 'favourite_pages';

  List<FavouritePage> all() {
    final raw = api.prefs.getString(_key);
    if (raw == null) return [];
    return [
      for (final f in jsonDecode(raw) as List)
        FavouritePage.fromJson(f as Map<String, dynamic>),
    ];
  }

  Future<void> _write(List<FavouritePage> pages) => pages.isEmpty
      ? api.prefs.remove(_key)
      : api.prefs.setString(_key, jsonEncode([for (final p in pages) p.toJson()]));

  bool has(String itemId, int page) =>
      all().any((f) => f.itemId == itemId && f.page == page);

  /// Adds the page, or removes it if it is already one.
  Future<void> toggle(FavouritePage page) async {
    final pages = all();
    final before = pages.length;
    pages.removeWhere((f) => f.itemId == page.itemId && f.page == page.page);
    if (pages.length == before) pages.add(page);
    await _write(pages);
  }

  Future<void> remove(String itemId, int page) async {
    await _write(
        all().where((f) => !(f.itemId == itemId && f.page == page)).toList());
  }

  /// Keeps the heart's name in step with its bookmark.
  Future<void> rename(String itemId, int page, String title) async {
    await _write([
      for (final f in all())
        f.itemId == itemId && f.page == page
            ? FavouritePage(
                lessonId: f.lessonId,
                lessonTitle: f.lessonTitle,
                itemId: f.itemId,
                page: f.page,
                title: title)
            : f,
    ]);
  }
}
