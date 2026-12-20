import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cookshelf/models.dart';
import 'package:cookshelf/widgets/pane.dart';

LessonItem file(String name) => LessonItem(
    id: name, path: name, kind: 'pdf', title: name, section: '');

void main() {
  testWidgets('picks another file and closes', (tester) async {
    int? picked;
    var closed = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Pane(
          files: [file('First'), file('Second')],
          selected: 0,
          onSelected: (n) => picked = n,
          onClose: () => closed = true,
          closeTooltip: 'Close PDF',
          child: const Text('content'),
        ),
      ),
    ));
    await tester.tap(find.text('First'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Second').last);
    await tester.pumpAndSettle();
    expect(picked, 1);
    await tester.tap(find.byTooltip('Close PDF'));
    expect(closed, isTrue);
  });

  testWidgets('a single file on its own needs no header', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Pane(
          files: [file('Only')],
          selected: 0,
          onSelected: (_) {},
          child: const Text('content'),
        ),
      ),
    ));
    expect(find.text('Only'), findsNothing);
    expect(find.text('content'), findsOneWidget);
  });
}
