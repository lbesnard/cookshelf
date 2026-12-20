import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

import '../api.dart';
import '../models.dart';
import '../sync_queue.dart';

/// "3:07" or "1:02:03".
String clock(Duration d) {
  String two(int n) => n.toString().padLeft(2, '0');
  final h = d.inHours;
  final m = d.inMinutes.remainder(60);
  final s = d.inSeconds.remainder(60);
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
}

/// Plays the videos and shows the pictures of a book, with a playlist.
/// The place in each video is remembered, and found again next time.
class MediaBody extends StatefulWidget {
  const MediaBody({super.key, required this.api, required this.items});

  final Api api;
  final List<BookItem> items;

  @override
  State<MediaBody> createState() => _MediaBodyState();
}

class _MediaBodyState extends State<MediaBody> {
  static const _speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

  VideoPlayerController? _video;
  int _index = 0;
  String? _error;
  double _speed = 1;
  bool _barVisible = true;
  Timer? _hideBar;
  Timer? _saver;
  bool _finished = false;
  final _focus = FocusNode();

  BookItem get _item => widget.items[_index];

  @override
  void initState() {
    super.initState();
    // Where the user stopped last: the video with a saved place, else the first.
    final resume =
        widget.items.indexWhere((i) => i.isVideo && (i.progress ?? 0) > 0);
    _index = resume < 0 ? 0 : resume;
    _open();
    _saver = Timer.periodic(const Duration(seconds: 10), (_) => _save());
  }

  @override
  void dispose() {
    _saver?.cancel();
    _hideBar?.cancel();
    _save();
    _video?.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _save() {
    final video = _video;
    if (video == null || !video.value.isInitialized) return;
    final left = video.value.duration - video.value.position;
    // Near the end counts as watched: start over next time.
    final seconds = left < const Duration(seconds: 5)
        ? 0.0
        : video.value.position.inMilliseconds / 1000;
    _item.progress = seconds;
    SyncQueue(widget.api).put('progress:${_item.id}', 'PUT',
        '/items/${_item.id}/progress', {'position': seconds}).ignore();
  }

  Future<void> _open() async {
    final item = _item;
    final old = _video;
    if (old != null) _save();
    setState(() {
      _video = null;
      _error = null;
      _finished = false;
    });
    await old?.dispose();
    if (!item.isVideo) return;
    final video = VideoPlayerController.networkUrl(widget.api.fileUri(item.id));
    try {
      await video.initialize();
      if (!mounted || item != _item) {
        await video.dispose();
        return;
      }
      final resume = item.progress ?? 0;
      if (resume > 0) {
        await video.seekTo(Duration(milliseconds: (resume * 1000).round()));
      }
      await video.setPlaybackSpeed(_speed);
      video.addListener(_tick);
      setState(() => _video = video);
      // Browsers may refuse to start by themselves; the button still works.
      await video.play();
      _wakeBar();
    } catch (e) {
      await video.dispose();
      if (mounted) setState(() => _error = '$e');
    }
  }

  void _tick() {
    final video = _video;
    if (video == null) return;
    final value = video.value;
    if (!_finished &&
        value.duration > Duration.zero &&
        value.position >= value.duration) {
      _finished = true;
      _save();
      if (_index < widget.items.length - 1) _choose(_index + 1);
    }
    if (mounted) setState(() {});
  }

  void _choose(int index) {
    if (index < 0 || index >= widget.items.length) return;
    _index = index;
    _open();
  }

  void _wakeBar() {
    _hideBar?.cancel();
    if (!_barVisible) setState(() => _barVisible = true);
    _hideBar = Timer(const Duration(seconds: 4), () {
      if (mounted && (_video?.value.isPlaying ?? false)) {
        setState(() => _barVisible = false);
      }
    });
  }

  void _togglePlay() {
    final video = _video;
    if (video == null) return;
    video.value.isPlaying ? video.pause() : video.play();
    _wakeBar();
  }

  void _skip(int seconds) {
    final video = _video;
    if (video == null) return;
    video.seekTo(video.value.position + Duration(seconds: seconds));
    _wakeBar();
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.space && _item.isVideo) {
      _togglePlay();
    } else if (key == LogicalKeyboardKey.arrowRight) {
      _item.isVideo ? _skip(10) : _choose(_index + 1);
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      _item.isVideo ? _skip(-10) : _choose(_index - 1);
    } else if (key == LogicalKeyboardKey.pageDown) {
      _choose(_index + 1);
    } else if (key == LogicalKeyboardKey.pageUp) {
      _choose(_index - 1);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  // ── pieces ──────────────────────────────────────────────────────────────
  Widget _stage() {
    final item = _item;
    if (item.isPhoto) {
      return Stack(
        fit: StackFit.expand,
        children: [
          InteractiveViewer(
            maxScale: 6,
            child: Image.network(
              widget.api.fileUri(item.id).toString(),
              fit: BoxFit.contain,
              errorBuilder: (_, e, __) => const Center(
                  child: Text('Impossible d’afficher cette photo.')),
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: _pill([
                IconButton(
                  tooltip: 'Précédent',
                  onPressed: _index > 0 ? () => _choose(_index - 1) : null,
                  icon: const Icon(Icons.chevron_left),
                ),
                Text('${_index + 1} / ${widget.items.length}'),
                IconButton(
                  tooltip: 'Suivant',
                  onPressed: _index < widget.items.length - 1
                      ? () => _choose(_index + 1)
                      : null,
                  icon: const Icon(Icons.chevron_right),
                ),
              ]),
            ),
          ),
        ],
      );
    }
    final video = _video;
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
              'Impossible de lire cette vidéo.\n'
              'Le format n’est peut-être pas pris en charge par cet appareil.\n\n$_error',
              textAlign: TextAlign.center),
        ),
      );
    }
    if (video == null) return const Center(child: CircularProgressIndicator());
    final value = video.value;
    return MouseRegion(
      onHover: (_) => _wakeBar(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _togglePlay,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: AspectRatio(
                aspectRatio:
                    value.aspectRatio == 0 ? 16 / 9 : value.aspectRatio,
                child: VideoPlayer(video),
              ),
            ),
            if (value.isBuffering)
              const Center(child: CircularProgressIndicator()),
            Align(
              alignment: Alignment.bottomCenter,
              child: AnimatedOpacity(
                opacity: _barVisible || !value.isPlaying ? 1 : 0,
                duration: const Duration(milliseconds: 400),
                child: IgnorePointer(
                  ignoring: !(_barVisible || !value.isPlaying),
                  child: _controls(video),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _pill(List<Widget> children) => Material(
        color: Theme.of(context)
            .colorScheme
            .surfaceContainerHighest
            .withValues(alpha: 0.88),
        shape: const StadiumBorder(),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(mainAxisSize: MainAxisSize.min, children: children),
        ),
      );

  Widget _controls(VideoPlayerController video) {
    final value = video.value;
    final total = value.duration.inMilliseconds.toDouble();
    return Padding(
      padding: const EdgeInsets.all(8),
      child: Material(
        color: Theme.of(context)
            .colorScheme
            .surfaceContainerHighest
            .withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(24),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Text(clock(value.position)),
                  Expanded(
                    child: Slider(
                      value: value.position.inMilliseconds
                          .toDouble()
                          .clamp(0, total <= 0 ? 1 : total),
                      max: total <= 0 ? 1 : total,
                      onChanged: (v) {
                        video.seekTo(Duration(milliseconds: v.round()));
                        _wakeBar();
                      },
                    ),
                  ),
                  Text(clock(value.duration)),
                ],
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    tooltip: 'Vidéo précédente',
                    onPressed: _index > 0 ? () => _choose(_index - 1) : null,
                    icon: const Icon(Icons.skip_previous),
                  ),
                  IconButton(
                    tooltip: 'Reculer de 10 s (←)',
                    onPressed: () => _skip(-10),
                    icon: const Icon(Icons.replay_10),
                  ),
                  IconButton(
                    tooltip: 'Lecture / pause (espace)',
                    iconSize: 36,
                    onPressed: _togglePlay,
                    icon:
                        Icon(value.isPlaying ? Icons.pause : Icons.play_arrow),
                  ),
                  IconButton(
                    tooltip: 'Avancer de 10 s (→)',
                    onPressed: () => _skip(10),
                    icon: const Icon(Icons.forward_10),
                  ),
                  IconButton(
                    tooltip: 'Vidéo suivante',
                    onPressed: _index < widget.items.length - 1
                        ? () => _choose(_index + 1)
                        : null,
                    icon: const Icon(Icons.skip_next),
                  ),
                  PopupMenuButton<double>(
                    tooltip: 'Vitesse',
                    initialValue: _speed,
                    onSelected: (v) {
                      setState(() => _speed = v);
                      video.setPlaybackSpeed(v);
                    },
                    itemBuilder: (_) => [
                      for (final s in _speeds)
                        PopupMenuItem(value: s, child: Text('×$s')),
                    ],
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Text('×$_speed'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _playlist() {
    return ListView.builder(
      itemCount: widget.items.length,
      itemBuilder: (context, n) {
        final item = widget.items[n];
        final resume = item.progress ?? 0;
        return ListTile(
          dense: true,
          selected: n == _index,
          leading: Icon(item.isVideo
              ? (n == _index ? Icons.play_circle : Icons.play_circle_outline)
              : Icons.photo_outlined),
          title: Text(item.title.replaceAll('_', ' '),
              maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: [
            if (item.section.isNotEmpty) item.section.replaceAll('_', ' '),
            if (item.isVideo && resume > 0)
              'reprendre à ${clock(Duration(seconds: resume.round()))}',
          ].isEmpty
              ? null
              : Text([
                  if (item.section.isNotEmpty)
                    item.section.replaceAll('_', ' '),
                  if (item.isVideo && resume > 0)
                    'reprendre à ${clock(Duration(seconds: resume.round()))}',
                ].join(' · ')),
          onTap: () => _choose(n),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _key,
      child: LayoutBuilder(builder: (context, box) {
        final stage = ColoredBox(color: Colors.black, child: _stage());
        if (widget.items.length == 1) return stage;
        if (box.maxWidth >= 800) {
          return Row(children: [
            Expanded(flex: 3, child: stage),
            SizedBox(width: 340, child: _playlist()),
          ]);
        }
        return Column(children: [
          AspectRatio(aspectRatio: 16 / 9, child: stage),
          Expanded(child: _playlist()),
        ]);
      }),
    );
  }
}
