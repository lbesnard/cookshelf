import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cookshelf/widgets/page_scrubber.dart';

void main() {
  test('pageAt covers the first to the last page', () {
    expect(pageAt(0, 200), 1);
    expect(pageAt(1, 200), 200);
    expect(pageAt(-1, 200), 1);
    expect(pageAt(0.5, 201), 101);
  });

  testWidgets('dragging to the bottom jumps to the last page', (tester) async {
    final jumps = <int>[];
    await tester.pumpWidget(MaterialApp(
        home: Center(
            child: SizedBox(
                width: 200,
                height: 400,
                child: PageScrubber(page: 1, pages: 200, onJump: jumps.add)))));
    final box = tester.getRect(find.byType(PageScrubber));
    final drag =
        await tester.startGesture(Offset(box.right - 10, box.top + 20));
    await drag.moveTo(Offset(box.right - 10, box.bottom + 50));
    await tester.pump();
    expect(find.text('Page 200'), findsOneWidget);
    expect(jumps, isEmpty); // not until released
    await drag.up();
    expect(jumps, [200]);
  });
}
