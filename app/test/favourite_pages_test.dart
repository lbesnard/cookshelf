import 'package:flutter_test/flutter_test.dart';
import 'package:cookshelf/api.dart';
import 'package:cookshelf/favourite_pages.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  FavouritePage page(int n, [String title = 'Intro']) => FavouritePage(
      lessonId: 'l1', lessonTitle: 'Lesson', itemId: 'pdf1', page: n, title: title);

  test('a page is hearted, renamed and unhearted', () async {
    SharedPreferences.setMockInitialValues({'server': 'http://x'});
    final hearts = FavouritePages(Api(await SharedPreferences.getInstance()));

    await hearts.toggle(page(3));
    await hearts.toggle(page(5));
    expect(hearts.has('pdf1', 3), isTrue);
    expect(hearts.all().map((f) => f.page), [3, 5]);

    await hearts.rename('pdf1', 3, 'Solo');
    expect(hearts.all().first.title, 'Solo');
    expect(hearts.all().first.lessonTitle, 'Lesson');

    await hearts.toggle(page(3)); // again: removes it
    expect(hearts.has('pdf1', 3), isFalse);
    await hearts.remove('pdf1', 5);
    expect(hearts.all(), isEmpty);
  });
}
