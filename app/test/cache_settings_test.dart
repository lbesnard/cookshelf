import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cookshelf/api.dart';
import 'package:cookshelf/offline.dart';
import 'package:cookshelf/screens/settings_screen.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late List<String> calls;
  var files = 3;

  Future<Api> api({required bool admin}) async {
    SharedPreferences.setMockInitialValues({'is_admin': admin, 'token': 't'});
    return Api(await SharedPreferences.getInstance(),
        client: MockClient((request) async {
      calls.add('${request.method} ${request.url.path}');
      if (request.method == 'DELETE') files = 0;
      return http.Response(
          jsonEncode({'files': files, 'size': files * 1500000, 'days': 30}), 200);
    }))
      ..server = 'http://test';
  }

  Future<void> open(WidgetTester tester, Api api) => tester.pumpWidget(
      MaterialApp(
          home: SettingsScreen(offline: Offline(api), api: api)));

  setUp(() {
    calls = [];
    files = 3;
  });

  testWidgets('the admin sees the cache size and can clear it', (tester) async {
    await open(tester, await api(admin: true));
    await tester.pumpAndSettle();
    expect(find.textContaining('3 converted files, 5 MB'), findsOneWidget);

    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(calls, ['GET /api/cache']); // asks first
    await tester.tap(find.widgetWithText(FilledButton, 'Clear'));
    await tester.pumpAndSettle();
    expect(calls, ['GET /api/cache', 'DELETE /api/cache']);
    expect(find.textContaining('Empty'), findsOneWidget);
  });

  testWidgets('other users do not see it', (tester) async {
    await open(tester, await api(admin: false));
    await tester.pumpAndSettle();
    expect(find.text('Server cache'), findsNothing);
    expect(calls, isEmpty);
  });
}
