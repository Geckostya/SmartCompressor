import 'dart:async';
import 'dart:math' as math;
import 'dart:io';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player_win/video_player_win.dart' as win;

import 'sha256.dart';
import 'comparison_controls.dart';

class ViewerSource {
  const ViewerSource({
    required this.uri,
    required this.label,
    required this.mime,
    this.sha256,
    this.external,
    this.worker,
  });
  final String uri;
  final String label;
  final String mime;
  final String? sha256;
  final Future<void> Function()? external;
  final String? worker;
}

Future<void> showMediaViewer(
  BuildContext context, {
  required String title,
  required List<ViewerSource> sources,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) => MediaViewerPage(title: title, sources: sources),
  ),
);

/// One normalized viewport and video timeline for both inputs. Native sessions own
/// bounded region decoders / streaming players, never a whole media byte buffer.
class MediaViewerPage extends StatefulWidget {
  const MediaViewerPage({
    super.key,
    required this.title,
    required this.sources,
  });
  final String title;
  final List<ViewerSource> sources;
  @override
  State<MediaViewerPage> createState() => _MediaViewerPageState();
}

class _View {
  _View(this.source);
  final ViewerSource source;
  String? session;
  int? texture;
  Uint8List? image;
  String? error;
  double aspect = 4 / 3;
  int pixelWidth = 0, pixelHeight = 0;
  double canvasWidth = 1, canvasHeight = 1;
  int duration = 0, position = 0;
  int? pts;
  bool ready = false;
  win.WinVideoPlayerController? windowsPlayer;
  FileStat? stamp;
  bool get windows =>
      Platform.isWindows && Uri.tryParse(source.uri)?.scheme == 'file';
}

class _MediaViewerPageState extends State<MediaViewerPage>
    with WidgetsBindingObserver {
  static const channel = MethodChannel('smartcompressor/viewer');
  late final views = widget.sources.map(_View.new).toList();
  double zoom = 1, x = .5, y = .5;
  double baseZoom = 1, baseX = .5, baseY = .5;
  Offset focal = Offset.zero;
  int selected = 0;
  bool playing = false,
      polling = false,
      seeking = false,
      rendering = false,
      renderAgain = false;
  int position = 0;
  Timer? timer, debounce;
  bool get video => views.first.source.mime == 'video/mp4';
  double get maxZoom => math.min(
    65536.0,
    views.fold<double>(
      4,
      (current, view) => math.max(
        current,
        2 *
            math.max(
              view.pixelWidth / math.max(1, view.canvasWidth),
              view.pixelHeight / math.max(1, view.canvasHeight),
            ),
      ),
    ),
  );
  Iterable<_View> get available =>
      views.where((view) => view.session != null && view.error == null);
  int get duration => available
      .where((view) => view.duration > 0)
      .fold<int>(
        0,
        (n, view) => n == 0 ? view.duration : math.min(n, view.duration),
      );
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_open());
  }

  Future<void> _open() async {
    for (final view in views) {
      try {
        final result = await _call(view, 'open', {
          'uri': view.source.uri,
          'mime': view.source.mime,
          'sha256': view.source.sha256,
        });
        final session = result?['session'] as String?;
        if (!mounted) {
          if (session != null) {
            await _call(view, 'close', {'session': session});
          }
          return;
        }
        view.session = session;
        view.texture = result?['texture'] as int?;
        final w = result?['width'] as int? ?? 0,
            h = result?['height'] as int? ?? 0;
        view.pixelWidth = w;
        view.pixelHeight = h;
        if (w > 0 && h > 0) view.aspect = w / h;
        if (session == null) view.error = 'Нет доступа к просмотру';
      } on Object {
        await view.windowsPlayer?.dispose();
        view.windowsPlayer = null;
        view.error = 'Нет доступа, файл изменился или декодер недоступен';
      }
      if (!mounted) return;
      setState(() {});
    }
    if (video) {
      await _poll();
      if (!mounted) return;
      timer = Timer.periodic(
        const Duration(milliseconds: 200),
        (_) => unawaited(_poll()),
      );
    } else {
      await _render();
    }
  }

  Future<Map<String, Object?>?> _call(
    _View view,
    String method,
    Map<String, Object?> args,
  ) async {
    if (!view.windows) {
      if (method == 'photo') {
        return {'bytes': await channel.invokeMethod<Uint8List>(method, args)};
      }
      if (method == 'open' || method == 'state') {
        return channel.invokeMapMethod<String, Object?>(method, args);
      }
      await channel.invokeMethod<void>(method, args);
      return null;
    }
    final file = File.fromUri(Uri.parse(view.source.uri));
    if (method == 'close') {
      await view.windowsPlayer?.dispose();
      view.windowsPlayer = null;
      return null;
    }
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file ||
        view.stamp != null &&
            (view.stamp!.size != stat.size ||
                view.stamp!.modified != stat.modified ||
                view.stamp!.changed != stat.changed)) {
      await view.windowsPlayer?.pause();
      throw StateError('File changed');
    }
    if (method == 'open') {
      view.stamp = stat;
      if (view.source.sha256 != null) {
        final path = file.path;
        final hash = await Isolate.run(() async {
          final hash = Sha256();
          await for (final chunk in File(path).openRead()) {
            hash.add(chunk);
          }
          return hash.close();
        });
        if (hash != view.source.sha256) throw StateError('Saved bytes changed');
      }
      if (video) {
        final controller = win.WinVideoPlayerController.file(file);
        view.windowsPlayer = controller;
        await controller.initialize().timeout(const Duration(seconds: 20));
        await controller.setVolume(0);
        return {
          'session': file.path,
          'texture': controller.value.textureId,
          'width': controller.value.size.width.round(),
          'height': controller.value.size.height.round(),
        };
      }
      final image = await _windowsPhoto(view, 1, .5, .5);
      view.image = image['bytes'] as Uint8List;
      return {
        'session': file.path,
        'width': image['width'],
        'height': image['height'],
      };
    }
    if (method == 'photo') {
      return _windowsPhoto(
        view,
        args['zoom']! as double,
        args['x']! as double,
        args['y']! as double,
      );
    }
    final controller = view.windowsPlayer!;
    if (method == 'state') {
      return {
        'positionMs': controller.value.position.inMilliseconds,
        'durationMs': controller.value.duration.inMilliseconds,
        'ready': controller.value.isInitialized,
        'playing': controller.value.isPlaying,
        'width': controller.value.size.width.round(),
        'height': controller.value.size.height.round(),
        'error': controller.value.errorDescription,
      };
    }
    if (args['audio'] case final bool audio) {
      await controller.setVolume(audio ? 1 : 0);
    }
    if (args['positionMs'] case final int at) {
      await controller.seekTo(Duration(milliseconds: at));
    }
    if (args['playing'] case final bool playing) {
      if (playing) {
        await controller.play();
      } else {
        await controller.pause();
      }
    }
    return null;
  }

  Future<Map<String, Object?>> _windowsPhoto(
    _View view,
    double zoom,
    double x,
    double y,
  ) async {
    final worker = view.source.worker;
    if (worker == null) throw StateError('Viewer backend unavailable');
    final result = await Process.run(worker, [
      'view-photo',
      File.fromUri(Uri.parse(view.source.uri)).path,
      '$zoom',
      '$x',
      '$y',
    ], runInShell: false);
    if (result.exitCode != 0) throw StateError('Image decoder unavailable');
    final json = jsonDecode(result.stdout as String) as Map;
    final encoded = json['image'];
    if (encoded is! String || encoded.length > 6 * 1024 * 1024) {
      throw StateError('Invalid preview');
    }
    return {
      'bytes': base64Decode(encoded),
      'width': json['width'],
      'height': json['height'],
    };
  }

  Future<void> _render() async {
    if (rendering) {
      renderAgain = true;
      return;
    }
    setState(() => rendering = true);
    do {
      renderAgain = false;
      final request = (zoom: zoom, x: x, y: y);
      final images = <_View, Uint8List?>{};
      final errors = <_View, String>{};
      for (final view in available.toList()) {
        try {
          final image = await _call(view, 'photo', {
            'session': view.session,
            'zoom': request.zoom,
            'x': request.x,
            'y': request.y,
          });
          if (!mounted) return;
          images[view] = image?['bytes'] as Uint8List?;
        } on Object {
          if (!mounted) return;
          errors[view] = 'Не удалось прочитать этот участок изображения';
        }
      }
      for (final entry in images.entries) {
        if (entry.value != null && mounted) {
          await precacheImage(
            MemoryImage(entry.value!),
            context,
            onError: (_, _) {
              errors[entry.key] = 'Не удалось показать изображение';
            },
          );
        }
      }
      if (!mounted) {
        for (final bytes in images.values.whereType<Uint8List>()) {
          unawaited(MemoryImage(bytes).evict());
        }
        return;
      }
      if (request != (zoom: zoom, x: x, y: y)) {
        for (final bytes in images.values.whereType<Uint8List>()) {
          unawaited(MemoryImage(bytes).evict());
        }
        renderAgain = true;
        continue;
      }
      setState(() {
        for (final entry in images.entries) {
          final old = entry.key.image;
          entry.key.image = entry.value;
          if (old != null) unawaited(MemoryImage(old).evict());
        }
        for (final entry in errors.entries) {
          entry.key.error = entry.value;
        }
      });
    } while (renderAgain && mounted);
    if (mounted) setState(() => rendering = false);
  }

  Future<void> _control({int? at, bool? play}) async {
    final live = available.toList();
    if (at != null) seeking = true;
    try {
      await Future.wait(
        live.indexed.map(
          (entry) => _call(entry.$2, 'control', {
            'session': entry.$2.session, 'positionMs': at, 'playing': play,
            // Exactly one master is audible, including narrow-screen switching.
            'audio': entry.$1 == 0,
          }),
        ),
      );
      if (mounted) {
        setState(() {
          if (at != null) position = at;
          if (play != null) playing = play;
        });
      }
    } on Object {
      if (mounted) {
        setState(() => playing = false);
      }
    } finally {
      seeking = false;
    }
  }

  Future<void> _poll() async {
    if (!mounted || polling || seeking) return;
    polling = true;
    try {
      for (final view in available.toList()) {
        try {
          final state =
              await _call(view, 'state', {'session': view.session}) ?? {};
          if (!mounted) return;
          view.position = state['positionMs'] as int? ?? 0;
          view.duration = state['durationMs'] as int? ?? 0;
          view.pts = state['ptsUs'] as int?;
          view.ready = state['ready'] == true;
          view.error = state['error'] as String?;
          final w = state['width'] as int? ?? 0,
              h = state['height'] as int? ?? 0;
          view.pixelWidth = w;
          view.pixelHeight = h;
          if (w > 0 && h > 0) {
            view.aspect =
                w * ((state['pixelAspect'] as num?)?.toDouble() ?? 1) / h;
          }
        } on Object {
          if (!mounted) return;
          view.error = 'Доступ к видео потерян';
        }
      }
      if (!mounted) return;
      final live = available.toList();
      if (live.isNotEmpty) {
        position = live.first.position;
        if (playing &&
            live.length == 2 &&
            (live.first.position - live.last.position).abs() > 120) {
          await _call(live.last, 'control', {
            'session': live.last.session,
            'positionMs': position,
            'audio': false,
          });
        }
        if (playing && duration > 0 && position >= duration - 30) {
          await _control(play: false);
        }
      }
      if (mounted) setState(() {});
    } on Object {
      if (mounted) setState(() => playing = false);
    } finally {
      polling = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && video) {
      unawaited(_control(play: false));
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    debounce?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    for (final view in views) {
      if (view.session != null) {
        unawaited(_call(view, 'close', {'session': view.session}));
      }
      if (view.image != null) unawaited(MemoryImage(view.image!).evict());
    }
    super.dispose();
  }

  void _viewport(double newZoom, double newX, double newY) {
    zoom = newZoom.clamp(1.0, maxZoom);
    x = newX.clamp(.5 / zoom, 1 - .5 / zoom);
    y = newY.clamp(.5 / zoom, 1 - .5 / zoom);
    setState(() {});
    if (!video) {
      debounce?.cancel();
      debounce = Timer(
        const Duration(milliseconds: 70),
        () => unawaited(_render()),
      );
    }
  }

  Widget _pane(
    _View view, {
    bool showTitle = true,
    bool showExternal = true,
    bool overlayPan = false,
    bool mobile = false,
  }) => Column(
    children: [
      if (showTitle)
        Padding(
          padding: const EdgeInsets.all(8),
          child: Text(
            view.source.label,
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
      Expanded(
        child: LayoutBuilder(
          builder: (context, box) {
            if (view.error != null) {
              return Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: Text(view.error!),
                ),
              );
            }
            final width = math.min(box.maxWidth, box.maxHeight * view.aspect);
            final height = width / view.aspect;
            view.canvasWidth = width;
            view.canvasHeight = height;
            return Center(
              child: SizedBox(
                key: ValueKey('viewer-canvas-${views.indexOf(view)}'),
                width: width,
                height: height,
                child: GestureDetector(
                  key: ValueKey('viewer-gestures-${views.indexOf(view)}'),
                  behavior: HitTestBehavior.opaque,
                  onScaleStart: (details) {
                    baseZoom = zoom;
                    baseX = x;
                    baseY = y;
                    focal = details.localFocalPoint;
                  },
                  onScaleUpdate: (details) => _viewport(
                    baseZoom * details.scale,
                    baseX -
                        (details.localFocalPoint.dx - focal.dx) /
                            (width * zoom),
                    baseY -
                        (details.localFocalPoint.dy - focal.dy) /
                            (height * zoom),
                  ),
                  onScaleEnd: (_) {
                    debounce?.cancel();
                    if (!video) unawaited(_render());
                  },
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(
                      mobile ? ComparisonUi.radius : 0,
                    ),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (video && view.texture != null)
                          Transform(
                            alignment: Alignment.center,
                            transform: Matrix4.identity()
                              ..translateByDouble(
                                (.5 - x) * width * zoom,
                                (.5 - y) * height * zoom,
                                0,
                                1,
                              )
                              ..scaleByDouble(zoom, zoom, 1, 1),
                            child: Texture(textureId: view.texture!),
                          )
                        else if (view.image != null)
                          Image.memory(
                            view.image!,
                            fit: BoxFit.contain,
                            gaplessPlayback: true,
                            semanticLabel: view.source.label,
                          )
                        else
                          const Center(child: CircularProgressIndicator()),
                        if (overlayPan) ..._panStrips(width, height),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
      if (showExternal && view.source.external != null)
        TextButton.icon(
          onPressed: () => _openExternal(view),
          icon: const Icon(Icons.open_in_new),
          label: const Text('Во внешнем приложении'),
        ),
    ],
  );
  static String _time(int ms) =>
      '${ms ~/ 60000}:${(ms ~/ 1000 % 60).toString().padLeft(2, '0')}';

  Future<void> _openExternal(_View view) async {
    if (video) await _control(play: false);
    try {
      await view.source.external!();
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Внешний просмотр недоступен')),
        );
      }
    }
  }

  bool _canPan(double dx, double dy) {
    final min = .5 / zoom, max = 1 - min;
    return available.isNotEmpty &&
        zoom > 1 &&
        (dx < 0
            ? x > min
            : dx > 0
            ? x < max
            : dy < 0
            ? y > min
            : y < max);
  }

  double _panTarget(double width, double height) =>
      math.min(width, height) >= 144
      ? ComparisonUi.target
      : ComparisonUi.compactTarget;

  bool _overlayFits(double width, double height) {
    final t = _panTarget(width, height);
    return math.min(width, height) >= 2 * t + 8 &&
        math.max(width, height) >= 3 * t;
  }

  // Visual masks are thin and pointer-transparent; disjoint hit strips are
  // larger. The long-axis pair owns corners, leaving the center to pinch/drag.
  List<Widget> _panStrips(double width, double height) {
    if (!_overlayFits(width, height)) return const [];
    final t = _panTarget(width, height), portrait = height >= width;
    final entries = [
      (
        'up',
        Icons.expand_less,
        'Область выше',
        0.0,
        -.2,
        Alignment.topCenter,
        Alignment.bottomCenter,
      ),
      (
        'down',
        Icons.expand_more,
        'Область ниже',
        0.0,
        .2,
        Alignment.bottomCenter,
        Alignment.topCenter,
      ),
      (
        'left',
        Icons.chevron_left,
        'Область левее',
        -.2,
        0.0,
        Alignment.centerLeft,
        Alignment.centerRight,
      ),
      (
        'right',
        Icons.chevron_right,
        'Область правее',
        .2,
        0.0,
        Alignment.centerRight,
        Alignment.centerLeft,
      ),
    ];
    final result = <Widget>[];
    for (final e in entries) {
      final active = _selectedUsable && _canPan(e.$4, e.$5);
      final vertical = e.$1 == 'left' || e.$1 == 'right';
      final start = e.$1 == 'left' || e.$1 == 'up';
      Widget reveal(Widget child) => MediaQuery.disableAnimationsOf(context)
          ? Opacity(opacity: active ? 1 : 0, child: child)
          : AnimatedOpacity(
              opacity: active ? 1 : 0,
              duration: kThemeAnimationDuration,
              child: child,
            );
      final gradient = IgnorePointer(
        child: reveal(
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: e.$6,
                end: e.$7,
                stops: const [0, .3, 1],
                colors: [
                  Colors.black.withValues(alpha: .42),
                  Colors.black.withValues(alpha: .18),
                  Colors.transparent,
                ],
              ),
            ),
          ),
        ),
      );
      result.add(
        Positioned(
          left: vertical ? (start ? 0 : null) : 0,
          right: vertical ? (start ? null : 0) : 0,
          top: vertical ? 0 : (start ? 0 : null),
          bottom: vertical ? 0 : (start ? null : 0),
          width: vertical ? ComparisonUi.gradientDepth : null,
          height: vertical ? null : ComparisonUi.gradientDepth,
          child: gradient,
        ),
      );
      final move = active
          ? () => _viewport(zoom, x + e.$4 / zoom, y + e.$5 / zoom)
          : null;
      final icon = reveal(
        Icon(
          e.$2,
          size: 24,
          color: Colors.white,
          shadows: const [Shadow(color: Colors.black54, blurRadius: 2)],
        ),
      );
      final strip = Tooltip(
        message: e.$3,
        excludeFromSemantics: true,
        child: Semantics(
          label: e.$3,
          button: true,
          enabled: move != null,
          onTap: move,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              key: ValueKey('pan-${e.$1}'),
              onTap: move,
              excludeFromSemantics: true,
              focusColor: Colors.white.withValues(alpha: .18),
              hoverColor: Colors.white.withValues(alpha: .08),
              child: Stack(
                children: [
                  if (vertical)
                    Positioned(
                      top: 0,
                      bottom: 0,
                      left: start ? 0 : null,
                      right: start ? null : 0,
                      width: t,
                      child: Center(child: icon),
                    )
                  else
                    Positioned(
                      left: 0,
                      right: 0,
                      top: start ? 0 : null,
                      bottom: start ? null : 0,
                      height: t,
                      child: Center(child: icon),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      result.add(
        Positioned(
          top: vertical ? (portrait ? t : 0) : (start ? 0 : null),
          bottom: vertical ? (portrait ? t : 0) : (start ? null : 0),
          left: vertical ? (start ? 0 : null) : (portrait ? 0 : t),
          right: vertical ? (start ? null : 0) : (portrait ? 0 : t),
          width: vertical ? t : null,
          height: vertical ? null : t,
          child: strip,
        ),
      );
    }
    return result;
  }

  Widget _panFrame(Widget child) {
    Widget arrow(
      String side,
      IconData icon,
      String label,
      double dx,
      double dy,
    ) {
      final canMove = _canPan(dx, dy);
      return IconButton.filledTonal(
        key: ValueKey('pan-$side'),
        tooltip: label,
        constraints: const BoxConstraints.tightFor(width: 48, height: 48),
        onPressed: canMove
            ? () => _viewport(zoom, x + dx / zoom, y + dy / zoom)
            : null,
        icon: Icon(icon),
      );
    }

    // Perimeter cells leave pinch/drag unobstructed. Both comparison panes
    // retain one viewport and exactly four directional controls.
    return Column(
      children: [
        arrow('up', Icons.expand_less, 'Область выше', 0, -.2),
        Expanded(
          child: Row(
            children: [
              arrow('left', Icons.chevron_left, 'Область левее', -.2, 0),
              Expanded(child: child),
              arrow('right', Icons.chevron_right, 'Область правее', .2, 0),
            ],
          ),
        ),
        arrow('down', Icons.expand_more, 'Область ниже', 0, .2),
      ],
    );
  }

  bool get _framesDiffer =>
      available.length == 2 &&
      available.first.pts != null &&
      available.last.pts != null &&
      (available.first.pts! - available.last.pts!).abs() > 80000;

  bool get _selectedUsable =>
      views[selected].session != null && views[selected].error == null;

  Widget _mobileContents() => Column(
    children: [
      Expanded(
        child: LayoutBuilder(
          builder: (context, stage) {
            final view = views[selected];
            final shortStage = stage.maxHeight < 240;
            return Stack(
              key: const Key('viewer-stage'),
              fit: StackFit.expand,
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    ComparisonUi.stageInset,
                    shortStage ? 0 : ComparisonUi.stageTopInset,
                    ComparisonUi.stageInset,
                    shortStage ? 0 : ComparisonUi.stageBottomInset,
                  ),
                  child: LayoutBuilder(
                    builder: (context, viewport) {
                      final width = math.min(
                        viewport.maxWidth,
                        viewport.maxHeight * view.aspect,
                      );
                      final fits = _overlayFits(width, width / view.aspect);
                      final pane = _pane(
                        view,
                        showTitle: false,
                        showExternal: false,
                        overlayPan: fits,
                        mobile: true,
                      );
                      return fits || view.error != null
                          ? pane
                          : _panFrame(pane);
                    },
                  ),
                ),
                if (video && _framesDiffer)
                  Positioned(
                    top: 8,
                    left: 20,
                    right: 20,
                    child: IgnorePointer(
                      child: Semantics(
                        liveRegion: true,
                        child: Material(
                          color: Theme.of(context)
                              .colorScheme
                              .surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(12),
                          child: const Padding(
                            padding: EdgeInsets.all(8),
                            child: Text(
                              'Моменты кадров отличаются. Остановите и выберите момент заново.',
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
      ComparisonDock(
        video: video,
        zoom: zoom,
        position: position,
        duration: duration,
        playing: playing,
        version: views[selected].source.label == 'Копия' ? 'Копия' : 'Оригинал',
        onZoomOut: !_selectedUsable || zoom <= 1
            ? null
            : () => _viewport(zoom / 1.5, x, y),
        onZoomIn: !_selectedUsable || zoom >= maxZoom
            ? null
            : () => _viewport(zoom * 1.5, x, y),
        onReset: !_selectedUsable ? null : () => _viewport(1, .5, .5),
        onPlay: !_selectedUsable || !available.every((view) => view.ready)
            ? null
            : () => unawaited(_control(play: !playing)),
        onSeek: duration == 0 || !_selectedUsable
            ? null
            : (value) => unawaited(_control(at: value.round(), play: false)),
        onSwitch: views.length < 2
            ? null
            : () => setState(() => selected = (selected + 1) % views.length),
        onExternal: views[selected].source.external == null
            ? null
            : () => _openExternal(views[selected]),
      ),
    ],
  );

  Widget _desktopContents() => Column(
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            IconButton(
              tooltip: 'Уменьшить',
              onPressed: zoom <= 1 ? null : () => _viewport(zoom / 1.5, x, y),
              icon: const Icon(Icons.zoom_out),
            ),
            Text('${zoom.toStringAsFixed(1)}×'),
            IconButton(
              tooltip: 'Приблизить',
              onPressed: zoom >= maxZoom
                  ? null
                  : () => _viewport(zoom * 1.5, x, y),
              icon: const Icon(Icons.zoom_in),
            ),
            IconButton(
              tooltip: 'Сбросить',
              onPressed: () => _viewport(1, .5, .5),
              icon: const Icon(Icons.center_focus_strong),
            ),
          ],
        ),
      ),
      Expanded(
        child: LayoutBuilder(
          builder: (context, box) {
            if (views.length == 1) return _panFrame(_pane(views.first));
            if (box.maxWidth >= 700 &&
                MediaQuery.textScalerOf(context).scale(14) < 25) {
              return _panFrame(
                Row(
                  children: [
                    for (final view in views) Expanded(child: _pane(view)),
                  ],
                ),
              );
            }
            return Column(
              children: [
                Wrap(
                  spacing: 8,
                  children: [
                    for (final entry in views.indexed)
                      ChoiceChip(
                        label: Text(entry.$2.source.label),
                        selected: selected == entry.$1,
                        onSelected: (_) => setState(() => selected = entry.$1),
                      ),
                  ],
                ),
                Expanded(
                  child: _panFrame(_pane(views[selected], showTitle: false)),
                ),
              ],
            );
          },
        ),
      ),
      if (video)
        Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            children: [
              if (available.length == 2 &&
                  available.first.pts != null &&
                  available.last.pts != null &&
                  (available.first.pts! - available.last.pts!).abs() > 80000)
                const Text(
                  'Моменты кадров отличаются. Остановите и выберите момент заново.',
                ),
              Slider(
                value: position.toDouble().clamp(0, duration.toDouble()),
                max: math.max(1, duration).toDouble(),
                label: _time(position),
                onChanged: duration == 0
                    ? null
                    : (value) =>
                          unawaited(_control(at: value.round(), play: false)),
              ),
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  IconButton(
                    tooltip: playing ? 'Пауза' : 'Воспроизвести',
                    onPressed:
                        available.isEmpty ||
                            !available.every((view) => view.ready)
                        ? null
                        : () => unawaited(_control(play: !playing)),
                    icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                  ),
                  Text('${_time(position)} / ${_time(duration)}'),
                ],
              ),
            ],
          ),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: ComparisonUi.background,
    appBar: AppBar(
      backgroundColor: ComparisonUi.background,
      foregroundColor: ComparisonUi.ink,
      toolbarHeight: ComparisonUi.headerHeight,
      leadingWidth: 64,
      titleSpacing: 3,
      titleTextStyle: const TextStyle(
        fontSize: ComparisonUi.headerSize,
        height: 1,
        fontWeight: FontWeight.w700,
        color: ComparisonUi.ink,
      ),
      title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
    ),
    body: LayoutBuilder(
      builder: (context, box) =>
          box.maxWidth >= 700 &&
              box.maxHeight >= 500 &&
              MediaQuery.textScalerOf(context).scale(14) < 25
          ? SafeArea(child: _desktopContents())
          : SafeArea(bottom: false, child: _mobileContents()),
    ),
  );
}
