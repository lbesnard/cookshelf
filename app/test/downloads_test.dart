import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:cookshelf/downloads.dart';
import 'package:cookshelf/models.dart';
import 'package:cookshelf/offline.dart';

class _SlowOffline implements Offline {
  final finish = Completer<void>();
  int started = 0;

  @override
  Future<void> download(Book book, void Function(String) onStatus,
      {String? quality, Set<String>? only}) {
    started++;
    onStatus('Downloading 1/2…');
    return finish.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('one download per book, with a status until it ends', () async {
    final offline = _SlowOffline();
    final downloads = Downloads(offline);
    final book =
        Book(id: 'a', title: 'A', author: '', items: [], favourite: false);

    final first = downloads.start(book);
    await downloads.start(book); // tapped again: ignored
    expect(offline.started, 1);
    expect(downloads.status('a'), 'Downloading 1/2…');

    offline.finish.complete();
    await first;
    expect(downloads.status('a'), isNull);
  });
}
