import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:cookshelf/api.dart';
import 'package:cookshelf/bookmark_sync.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('bookmarks made offline are kept, then sent when the server is back',
      () async {
    SharedPreferences.setMockInitialValues({'server': 'http://x'});
    final prefs = await SharedPreferences.getInstance();
    var online = false;
    final calls = <String>[];
    final api = Api(prefs, client: MockClient((request) async {
      if (!online) throw http.ClientException('no route');
      calls.add('${request.method} ${request.url.path}');
      if (request.method == 'POST') {
        return http.Response(jsonEncode({'id': 7}), 201);
      }
      if (request.method == 'GET') {
        return http.Response(
            jsonEncode({
              'bookmarks': [
                {'id': 7, 'page': 3, 'title': 'Soup', 'note': ''}
              ]
            }),
            200);
      }
      return http.Response('{}', 200);
    }));
    final store = BookmarkStore(api);

    var marks = await store.add('it', 3, 'Soup', 'less salt');
    expect(marks.single.title, 'Soup');
    expect(store.on('it', 3)?.note, 'less salt');
    marks = await store.edit('it', marks.single.id!, 'Tomato soup', 'less salt');
    expect(store.read('it').single.title, 'Tomato soup'); // still on the device
    expect(await store.flush(), isFalse); // offline: stays queued
    expect(store.hasPending('it'), isTrue);

    online = true;
    expect(await store.flush(), isTrue);
    expect(calls, ['POST /api/items/it/bookmarks', 'PUT /api/bookmarks/7']);
    expect(store.hasPending('it'), isFalse);
    expect(store.read('it').single.id, 7);

    expect((await store.refresh('it')).single.page, 3);
    await store.remove('it', 7);
    expect(store.read('it'), isEmpty);
    expect(await store.flush(), isTrue);
    expect(calls.last, 'DELETE /api/bookmarks/7');
  });
}
