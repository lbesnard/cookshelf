import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:cookshelf/metronome/controller.dart';
import 'package:cookshelf/metronome/engine_base.dart';
import 'package:cookshelf/metronome/settings.dart';
import 'package:cookshelf/metronome/sounds.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeEngine implements ClickEngine {
  final played = <Float32List>[];
  var stops = 0;
  double? volume;

  @override
  Future<void> play(Float32List bar, int rate, double volume) async {
    played.add(bar);
    this.volume = volume;
  }

  @override
  Future<void> setVolume(double volume) async => this.volume = volume;

  @override
  Future<void> stop() async => stops++;

  @override
  void dispose() {}
}

/// The positions where a click starts: the loud samples after silence.
List<int> _clickStarts(Float32List bar) {
  final starts = <int>[];
  var quietFor = 1000;
  for (var i = 0; i < bar.length; i++) {
    if (bar[i].abs() > 0.01 && quietFor > 500) starts.add(i);
    quietFor = bar[i].abs() > 0.01 ? 0 : quietFor + 1;
  }
  return starts;
}

void main() {
  test('a bar is exactly as long as its beats', () {
    final bar = const MetronomeSettings(bpm: 120, beats: 3).bar();
    expect(bar.length, sampleRate * 3 ~/ 2); // 3 beats of 0.5 s
  });

  test('clicks fall on the beats, and the first is the loudest', () {
    final bar = const MetronomeSettings(bpm: 60, beats: 4).bar();
    final starts = _clickStarts(bar);
    // 1 s apart, to within a few samples
    expect(starts.length, 4);
    for (var i = 0; i < 4; i++) {
      expect((starts[i] - i * sampleRate).abs(), lessThan(100));
    }
    double peak(int from) => bar
        .sublist(from, from + 2000)
        .map((v) => v.abs())
        .reduce((a, b) => a > b ? a : b);
    expect(peak(starts[0]), greaterThan(peak(starts[1])));
  });

  test('subdivisions add quieter clicks between the beats', () {
    final bar = const MetronomeSettings(
            bpm: 60, beats: 2, subdivision: Subdivision.eighths)
        .bar();
    expect(_clickStarts(bar).length, 4);
  });

  test('with no accent every beat is alike', () {
    final bar = const MetronomeSettings(bpm: 60, beats: 2, accent: false).bar();
    final starts = _clickStarts(bar);
    expect(bar.sublist(starts[0], starts[0] + 500),
        bar.sublist(starts[1], starts[1] + 500));
  });

  test('every sound makes audible, bounded samples', () {
    for (final sound in ClickSound.values) {
      for (final tick in Tick.values) {
        final c = clickSamples(sound, tick);
        expect(c, isNotEmpty);
        final peak = c.map((v) => v.abs()).reduce((a, b) => a > b ? a : b);
        expect(peak, inInclusiveRange(0.05, 1.0), reason: '$sound $tick');
      }
    }
  });

  test('wav has a valid header', () {
    final wav = wavBytes(Float32List(100));
    expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
    expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
    expect(wav.length, 44 + 200);
  });

  test('tap tempo', () {
    final start = DateTime(2026);
    final taps = [
      for (var i = 0; i < 5; i++) start.add(Duration(milliseconds: i * 500)),
    ];
    expect(tempoFromTaps(taps), 120);
    expect(tempoFromTaps(taps.sublist(0, 1)), isNull);
  });

  test('settings are kept and bad values are repaired', () {
    const s = MetronomeSettings(
        bpm: 77,
        beats: 7,
        subdivision: Subdivision.triplets,
        sound: ClickSound.cowbell,
        volume: 0.3,
        accent: false);
    final back = MetronomeSettings.load(s.save());
    expect(back.bpm, 77);
    expect(back.beats, 7);
    expect(back.subdivision, Subdivision.triplets);
    expect(back.sound, ClickSound.cowbell);
    expect(back.accent, false);
    expect(
        MetronomeSettings.load(['x', '99', '9', '9', '9', 'true']).beats, 12);
    expect(const MetronomeSettings().copyWith(bpm: 1000).bpm, maxBpm);
  });

  test('tempo names', () {
    expect(tempoName(72), 'Adagio');
    expect(tempoName(140), 'Allegro');
    expect(tempoName(250), 'Prestissimo');
  });

  test('controller plays, restarts on a new tempo, and stops', () async {
    SharedPreferences.setMockInitialValues({});
    final engine = _FakeEngine();
    final m =
        MetronomeController(await SharedPreferences.getInstance(), engine);
    await m.start();
    expect(m.running, isTrue);
    expect(engine.played.length, 1);

    m.change(m.settings.copyWith(volume: 0.2)); // no new bar needed
    expect(engine.volume, 0.2);
    expect(engine.played.length, 1);

    m.change(m.settings.copyWith(bpm: 140));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(engine.played.length, 2);

    await m.stop();
    expect(m.running, isFalse);
    expect(engine.stops, 1);
    m.dispose();
  });
}
