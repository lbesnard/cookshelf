import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:cookshelf/api.dart';
import 'package:cookshelf/models.dart';
import 'package:cookshelf/sync_queue.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Api api;
  late SyncQueue queue;
  late List<String> sent;
  var reachable = false;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'server': 'http://x'});
    sent = [];
    reachable = false;
    api = Api(await SharedPreferences.getInstance(),
        client: MockClient((request) async {
      if (!reachable) throw http.ClientException('no route');
      sent.add('${request.method} ${request.url.path} ${request.body}');
      return http.Response('{}', 200);
    }));
    queue = SyncQueue(api);
  });

  test('only the last change to the same thing is sent, once back online',
      () async {
    await queue.put('progress:a', 'PUT', '/items/a/progress', {'position': 5});
    await queue.put('progress:a', 'PUT', '/items/a/progress', {'position': 9});
    await queue.put('fav:l', 'PUT', '/favourites/l');
    await queue.put('fav:l', 'DELETE', '/favourites/l');
    expect(await queue.flush(), isFalse);
    expect(queue.pending('progress:a'), isNotNull);

    reachable = true;
    expect(await queue.flush(), isTrue);
    expect(sent, [
      'PUT /api/items/a/progress ${jsonEncode({'position': 9})}',
      'DELETE /api/favourites/l ',
    ]);
    expect(queue.pending('fav:l'), isNull);
  });

  test('offline mode sends nothing and keeps everything', () async {
    reachable = true;
    await api.setOfflineMode(true);
    await queue.put('fav:l', 'PUT', '/favourites/l');
    expect(await queue.flush(), isFalse);
    expect(sent, isEmpty);
    expect(queue.pending('fav:l'), isNotNull);

    await api.setOfflineMode(false);
    expect(await queue.flush(), isTrue);
    expect(sent, ['PUT /api/favourites/l ']);
  });

  test('waiting changes show on a lesson and on the library list', () async {
    final lesson = Lesson(
      id: 'l',
      title: 'L',
      artist: '',
      favourite: false,
      items: [
        LessonItem(
            id: 'v', path: 'v.mp4', kind: 'video', title: 'v', section: ''),
        LessonItem(
            id: 'd', path: 'd.pdf', kind: 'pdf', title: 'd', section: ''),
      ],
    );
    await queue.put('fav:l', 'PUT', '/favourites/l');
    await queue.put('progress:v', 'PUT', '/items/v/progress', {'position': 42});
    await queue.put(SyncQueue.linkKey('l', 'v'), 'PUT', '/lessons/l/links/v',
        {'document_id': 'd', 'page': 7});
    queue.applyTo(lesson);
    expect(lesson.favourite, isTrue);
    expect(lesson.items[0].progress, 42);
    expect(lesson.links['v']!.page, 7);

    await queue.put(
        SyncQueue.linkKey('l', 'v'), 'DELETE', '/lessons/l/links/v');
    queue.applyTo(lesson);
    expect(lesson.links, isEmpty);
  });
}
