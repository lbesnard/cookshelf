/// How fast a page of tab goes by at a given tempo.
/// The defaults are a medium blues: 4/4, 4 bars a line, 4 lines a page.
class ScrollSettings {
  const ScrollSettings({
    this.bpm = 80,
    this.beatsPerBar = 4,
    this.barsPerLine = 4,
    this.linesPerPage = 4,
  });

  static const minBpm = 30;
  static const maxBpm = 260;

  final int bpm;
  final int beatsPerBar;
  final int barsPerLine;
  final int linesPerPage;

  double get secondsPerPage =>
      beatsPerBar * barsPerLine * linesPerPage * 60 / bpm;

  ScrollSettings copyWith(
          {int? bpm, int? beatsPerBar, int? barsPerLine, int? linesPerPage}) =>
      ScrollSettings(
        bpm: (bpm ?? this.bpm).clamp(minBpm, maxBpm),
        beatsPerBar: (beatsPerBar ?? this.beatsPerBar).clamp(1, 12),
        barsPerLine: (barsPerLine ?? this.barsPerLine).clamp(1, 12),
        linesPerPage: (linesPerPage ?? this.linesPerPage).clamp(1, 16),
      );

  List<String> save() =>
      ['$bpm', '$beatsPerBar', '$barsPerLine', '$linesPerPage'];

  static ScrollSettings load(List<String>? saved) {
    final n = saved?.map(int.tryParse).toList();
    if (n == null || n.length != 4) return const ScrollSettings();
    return const ScrollSettings().copyWith(
        bpm: n[0], beatsPerBar: n[1], barsPerLine: n[2], linesPerPage: n[3]);
  }
}

/// The tempo of the user's taps, averaged over the last few.
class TapTempo {
  final _taps = <DateTime>[];

  /// Returns the tempo once there are two taps close enough together.
  int? tap(DateTime now) {
    if (_taps.isNotEmpty && now.difference(_taps.last).inMilliseconds > 2000) {
      _taps.clear();
    }
    _taps.add(now);
    if (_taps.length > 5) _taps.removeAt(0);
    if (_taps.length < 2) return null;
    final total = _taps.last.difference(_taps.first).inMilliseconds;
    return total <= 0 ? null : (60000 * (_taps.length - 1) / total).round();
  }
}
