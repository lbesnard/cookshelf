import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cookshelf/api.dart';
import 'package:cookshelf/fetcher.dart';
import 'package:cookshelf/file_tree.dart';
import 'package:cookshelf/models.dart';
import 'package:cookshelf/offline_io.dart';
import 'package:cookshelf/screens/files_screen.dart';
import 'package:cookshelf/widgets/not_downloaded.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeFetcher implements Fetcher {
  final fetched = <String>[];
  final cancelled = <String>[];
  final active = <String>{};
  String? failing;

  @override
  Future<void> fetch(String id, Uri uri, File target,
      {required String title, required void Function(int) onPercent}) async {
    fetched.add(id);
    if (id == failing) throw ApiException(500, 'nope');
    target.writeAsBytesSync([1, 2, 3]);
  }

  @override
  Future<bool> isActive(String id) async => active.contains(id);

  @override
  Future<void> cancel(List<String> ids) async => cancelled.addAll(ids);
}

LessonItem item(String id, String kind, String section, {int? size}) =>
    LessonItem(
        id: id,
        path: 'x/$id.$kind',
        kind: kind,
        title: id,
        section: section,
        size: size);

final lesson = Lesson(id: 'l', title: 'Blues', artist: '', favourite: false, items: [
  item('tab', 'pdf', '', size: 2000000),
  item('one', 'video', 'DVD1', size: 300000000),
  item('jam', 'audio', 'DVD1/MP3', size: 5000000),
  item('two', 'video', 'DVD2', size: 400000000),
]);

void main() {
  test('sizes are readable', () {
    expect(formatBytes(512), '512 B');
    expect(formatBytes(2000000), '2 MB');
    expect(formatBytes(999999), '1 MB');
    expect(formatBytes(1500000000), '1.5 GB');
  });

  test('folders nest', () {
    final root = fileTree(lesson.items);
    expect(root.files.single.id, 'tab');
    expect(root.folders.map((f) => f.name), ['DVD1', 'DVD2']);
    expect(root.folders.first.all.map((i) => i.id), ['jam', 'one']);
  });

  test('size survives being saved', () {
    final saved = Lesson.fromJson(
        jsonDecode(jsonEncode(lesson.toJson())) as Map<String, dynamic>);
    expect(saved.items.first.size, 2000000);
  });

  group('files on disk', () {
    late Directory dir;
    late Offline offline;
    late Api api;
    late FakeFetcher fetcher;

    File file(String name, int bytes) =>
        File('${dir.path}/$name')..writeAsBytesSync(List.filled(bytes, 0));

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      dir = Directory.systemTemp.createTempSync('cookshelf');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'),
              (_) async => dir.path);
      SharedPreferences.setMockInitialValues({
        'offline.l': jsonEncode({
          'lesson': lesson.toJson(),
          'files': {
            'tab': file('tab.pdf', 20).path,
            'one': file('one.mp4', 300).path,
          },
        }),
      });
      api = Api(await SharedPreferences.getInstance());
      fetcher = FakeFetcher();
      offline = Offline(api, fetcher: fetcher);
    });

    tearDown(() => dir.deleteSync(recursive: true));

    test('measures a file and the lesson', () {
      expect(offline.fileSize('l', 'one'), 300);
      expect(offline.fileSize('l', 'two'), isNull);
      expect(offline.lessonSize('l'), 320);
    });

    test('deleting one file keeps the others', () async {
      await offline.removeFiles('l', {'one'});
      expect(offline.filePath('l', 'one'), isNull);
      expect(File('${dir.path}/one.mp4').existsSync(), isFalse);
      expect(offline.filePath('l', 'tab'), isNotNull);
      expect(offline.lessonIds, {'l'});
    });

    test('deleting the last file removes the lesson', () async {
      await offline.removeFiles('l', {'one', 'tab'});
      expect(offline.lessonIds, isEmpty);
    });

    test('asking for files already here downloads nothing', () async {
      await api.setOfflineMode(true);
      await offline.download(lesson, (s) => fail(s), only: {'tab', 'one'});
      expect(offline.lessonSize('l'), 320);
    });
  });

  group('background downloads', () {
    late Directory dir;
    late Api api;
    late FakeFetcher fetcher;
    late Offline offline;
    final pdfs = Lesson(id: 'p', title: 'Tabs', artist: '', favourite: false, items: [
      item('a', 'pdf', ''),
      item('b', 'pdf', ''),
    ]);

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      dir = Directory.systemTemp.createTempSync('cookshelf');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'),
              (_) async => dir.path);
      SharedPreferences.setMockInitialValues({});
      api = Api(await SharedPreferences.getInstance());
      // Keeps the cover lookup off the network.
      await api.setOfflineMode(true);
      fetcher = FakeFetcher();
      offline = Offline(api, fetcher: fetcher);
    });

    tearDown(() => dir.deleteSync(recursive: true));

    Future<void> pending(String path) => api.prefs.setString(
        'pending.p.a',
        jsonEncode({'lesson': pdfs.toJson(), 'item': 'a', 'path': path}));

    test('one failure keeps the files that arrived', () async {
      fetcher.failing = 'p.a';
      await expectLater(
          offline.download(pdfs, (_) {}), throwsA(isA<ApiException>()));
      expect(fetcher.fetched, ['p.a', 'p.b']);
      expect(offline.filePath('p', 'a'), isNull);
      expect(offline.filePath('p', 'b'), isNotNull);
      expect(api.prefs.getKeys().where((k) => k.startsWith('pending.')), isEmpty);
    });

    test('a file that finished while the app was closed is picked up', () async {
      final file = File('${dir.path}/a.pdf')..writeAsBytesSync([1]);
      await pending(file.path);
      await offline.recover();
      expect(offline.filePath('p', 'a'), file.path);
      expect(api.prefs.containsKey('pending.p.a'), isFalse);
    });

    test('a file still downloading is left alone', () async {
      await pending('${dir.path}/a.pdf');
      fetcher.active.add('p.a');
      await offline.recover();
      expect(api.prefs.containsKey('pending.p.a'), isTrue);
    });

    test('deleting the lesson cancels its downloads', () async {
      await pending('${dir.path}/a.pdf');
      await offline.remove('p');
      expect(fetcher.cancelled, ['p.a']);
      expect(api.prefs.containsKey('pending.p.a'), isFalse);
    });
  });

  group('converted while the app was closed', () {
    late Api api;
    late Offline offline;
    late List<String> calls;
    var state = 'ready';
    const key = 'awaiting.l.one';

    setUp(() async {
      calls = [];
      state = 'ready';
      SharedPreferences.setMockInitialValues({
        key: jsonEncode(
            {'lesson': lesson.toJson(), 'item': 'one', 'quality': '360'}),
      });
      api = Api(await SharedPreferences.getInstance(),
          client: MockClient((request) async {
        calls.add('${request.method} ${request.url.path}?${request.url.query}');
        return http.Response(jsonEncode({'state': state}), 200);
      }))
        ..server = 'http://test';
      offline = Offline(api, fetcher: FakeFetcher());
    });

    test('a ready file is offered, without starting a conversion', () async {
      final ready = (await offline.readyDownloads()).single;
      expect(ready.items.single.id, 'one');
      expect(ready.quality, '360');
      expect(calls, ['GET /api/items/one/prepare?quality=360']);
    });

    test('one still converting is kept for later', () async {
      state = 'running';
      expect(await offline.readyDownloads(), isEmpty);
      expect(api.prefs.containsKey(key), isTrue);
    });

    test('one that failed is forgotten', () async {
      state = 'failed';
      expect(await offline.readyDownloads(), isEmpty);
      expect(api.prefs.containsKey(key), isFalse);
    });

    test('nothing is lost without a connection', () async {
      await api.setOfflineMode(true);
      expect(await offline.readyDownloads(), isEmpty);
      expect(api.prefs.containsKey(key), isTrue);
    });

    test('no deletes it from the server and stops asking', () async {
      await offline.declineReady((await offline.readyDownloads()).single);
      expect(calls.last, 'DELETE /api/items/one/prepare?quality=360');
      expect(await offline.readyDownloads(), isEmpty);
    });
  });

  group('choosing files', () {
    Future<Set<String>? Function()> open(WidgetTester tester,
        {required bool deleting}) async {
      Set<String>? result;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => FilesScreen(
                  lesson: lesson,
                  deleting: deleting,
                  sizeOnDevice: (id) => id == 'tab' ? 2000000 : null,
                ),
              ));
            },
            child: const Text('open'),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return () => result;
    }

    testWidgets('a folder selects everything below it', (tester) async {
      final result = await open(tester, deleting: false);
      await tester.tap(find.descendant(
          of: find.widgetWithText(ListTile, 'DVD1'),
          matching: find.byType(Checkbox)));
      await tester.pump();
      await tester.tap(find.text('Download 2 files · 305 MB'));
      await tester.pumpAndSettle();
      expect(result(), {'one', 'jam'});
    });

    testWidgets('part of a folder shows as partly selected', (tester) async {
      await open(tester, deleting: false);
      await tester.tap(find.text('jam'));
      await tester.pump();
      final box = tester.widget<Checkbox>(find.descendant(
          of: find.widgetWithText(ListTile, 'DVD1'),
          matching: find.byType(Checkbox)));
      expect(box.value, isNull);
    });

    testWidgets('what is downloaded is ticked and left out of select all',
        (tester) async {
      final result = await open(tester, deleting: false);
      expect(find.text('PDF · 2 MB · downloaded'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      await tester.tap(find.text('Select all'));
      await tester.pump();
      await tester.tap(find.textContaining('Download 3 files'));
      await tester.pumpAndSettle();
      expect(result(), {'one', 'jam', 'two'});
    });

    testWidgets('deleting lists only what is on the device', (tester) async {
      final result = await open(tester, deleting: true);
      expect(find.text('DVD1'), findsNothing);
      await tester.tap(find.text('tab'));
      await tester.pump();
      await tester.tap(find.text('Delete 1 file · 2 MB'));
      await tester.pumpAndSettle();
      expect(result(), {'tab'});
    });
  });

  testWidgets('placeholder offers a download, but not in offline mode',
      (tester) async {
    var asked = false;
    await tester.pumpWidget(MaterialApp(
        home: NotDownloaded(
            item: lesson.items[1],
            onDownload: () => asked = true,
            onTryAnyway: () {})));
    expect(find.text('This video is not downloaded'), findsOneWidget);
    await tester.tap(find.text('Download'));
    expect(asked, isTrue);
    await tester.pumpWidget(MaterialApp(
        home: NotDownloaded(
            item: lesson.items[1], onDownload: null, onTryAnyway: null)));
    expect(find.text('Download'), findsNothing);
    expect(find.textContaining('Turn off offline mode'), findsOneWidget);
  });
}
