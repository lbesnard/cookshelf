import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cookshelf/widgets/split_view.dart';

class Counter extends StatefulWidget {
  const Counter({super.key});
  @override
  State<Counter> createState() => _CounterState();
}

class _CounterState extends State<Counter> {
  int count = 0;
  @override
  Widget build(BuildContext context) => TextButton(
      onPressed: () => setState(() => count++), child: Text('count $count'));
}

void main() {
  testWidgets('changing the view keeps the state of both panes',
      (tester) async {
    Future<void> show(ViewMode mode) => tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: SplitView(
                mode: mode, first: const Counter(), second: const Text('pdf')),
          ),
        ));

    await show(ViewMode.video);
    await tester.tap(find.text('count 0'));
    await tester.pump();
    for (final mode in [
      ViewMode.document,
      ViewMode.sideBySide,
      ViewMode.stacked,
      ViewMode.video,
    ]) {
      await show(mode);
      expect(find.text('count 1', skipOffstage: false), findsOneWidget);
    }
  });
}
