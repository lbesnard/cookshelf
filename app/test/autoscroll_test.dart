import 'package:flutter_test/flutter_test.dart';
import 'package:cookshelf/autoscroll.dart';

void main() {
  test('a medium blues page lasts 48 seconds', () {
    expect(const ScrollSettings().secondsPerPage, 48);
    expect(const ScrollSettings(bpm: 120).secondsPerPage, 32);
  });

  test('settings are remembered, within limits', () {
    final saved = const ScrollSettings().copyWith(bpm: 95, linesPerPage: 6);
    expect(ScrollSettings.load(saved.save()).bpm, 95);
    expect(ScrollSettings.load(saved.save()).linesPerPage, 6);
    expect(ScrollSettings.load(null).bpm, 80);
    expect(const ScrollSettings().copyWith(bpm: 999).bpm, 260);
  });

  test('tap tempo', () {
    final tempo = TapTempo();
    final start = DateTime(2026);
    DateTime at(int ms) => start.add(Duration(milliseconds: ms));
    expect(tempo.tap(at(0)), null);
    expect(tempo.tap(at(500)), 120);
    expect(tempo.tap(at(1000)), 120);
    // A long pause starts again.
    expect(tempo.tap(at(9000)), null);
  });
}
