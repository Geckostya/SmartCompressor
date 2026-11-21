import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Measured from the approved 824x1784 PNG at 2 pixels per logical unit.
/// Local to comparison: the rest of AstraQueue keeps its existing theme.
abstract final class ComparisonUi {
  static const background = Color(0xfff6f4ec), dock = Color(0xfffaf9f3);
  static const ink = Color(0xff242c25), muted = Color(0xff657062);
  static const primary = Color(0xff365945), zoomFill = Color(0xffeef1e6);
  static const switchFill = Color(0xffe4edcc), line = Color(0xffdfe5d8);
  static const stageInset = 20.0, stageTopInset = 2.5, stageBottomInset = 17.0;
  static const radius = 20.0, headerSize = 26.0, headerHeight = 56.0;
  static const gradientDepth = 28.0, target = 48.0, compactTarget = 44.0;
  static const dockInset = 16.0, dockTop = 12.0, dockBottom = 15.0;
  static const rowGap = 14.0, rowHeight = 48.0, playSize = 44.0;
  static const timeSize = 13.0, timeWidth = 64.0, timeGap = 11.0;
  static const controlSize = 15.0, compactControlSize = 14.0;
  static const controlGap = 8.0, controlRadius = 14.0;
}

class ComparisonDock extends StatelessWidget {
  const ComparisonDock({
    super.key,
    required this.video,
    required this.zoom,
    required this.position,
    required this.duration,
    required this.playing,
    required this.version,
    this.onPlay,
    this.onSeek,
    this.onZoomIn,
    this.onZoomOut,
    this.onReset,
    this.onSwitch,
    this.onExternal,
  });
  final bool video, playing;
  final double zoom;
  final int position, duration;
  final String version;
  final VoidCallback? onPlay,
      onZoomIn,
      onZoomOut,
      onReset,
      onSwitch,
      onExternal;
  final ValueChanged<double>? onSeek;
  static String _time(int ms) =>
      '${ms ~/ 60000}:${(ms ~/ 1000 % 60).toString().padLeft(2, '0')}';
  static String zoomLabel(double value) => value < 100
      ? '${value.toStringAsFixed(1).replaceAll('.', ',')}×'
      : value < 1000
      ? '${value.round()}×'
      : '${(value / 1000).toStringAsFixed(1)}k×';

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final compact =
          box.maxWidth < 380 || MediaQuery.textScalerOf(context).scale(1) > 1.3;
      final controlText = TextStyle(
        fontSize: compact
            ? ComparisonUi.compactControlSize
            : ComparisonUi.controlSize,
        fontWeight: FontWeight.w700,
        height: 1.05,
        color: ComparisonUi.ink,
        fontFeatures: const [FontFeature.tabularFigures()],
      );
      const timeText = TextStyle(
        fontSize: ComparisonUi.timeSize,
        height: 1.05,
        color: ComparisonUi.muted,
        fontFeatures: [FontFeature.tabularFigures()],
      );
      final grid = _DockLayout(
        context,
        box.maxWidth,
        controlText,
        compact,
        video,
      );
      final current = _time(position),
          total = duration > 0 ? _time(duration) : '—';
      final time = '$current / $total';
      final span = TextSpan(
        style: timeText,
        children: [
          TextSpan(
            text: current,
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              color: ComparisonUi.ink,
            ),
          ),
          TextSpan(text: ' / $total'),
        ],
      );
      final painter = TextPainter(
        text: span,
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout(maxWidth: grid.timeWidth);
      final singleTimeLine = painter.maxIntrinsicWidth <= grid.timeWidth + .01;
      painter.dispose();
      Widget timeField() => SizedBox(
        key: const Key('viewer-time'),
        width: grid.timeWidth,
        height: grid.transportHeight,
        child: Tooltip(
          message: time,
          child: Semantics(
            label: time,
            excludeSemantics: true,
            child: Align(
              alignment: Alignment.centerLeft,
              child: singleTimeLine
                  ? Text.rich(span, maxLines: 1, softWrap: false)
                  : Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          current,
                          style: timeText.copyWith(
                            fontWeight: FontWeight.w700,
                            color: ComparisonUi.ink,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          '/ $total',
                          style: timeText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
            ),
          ),
        ),
      );
      Widget play() => SizedBox(
        width: ComparisonUi.playSize,
        height: grid.transportHeight,
        child: Center(
          child: IconButton.filled(
            key: const Key('viewer-play'),
            tooltip: playing ? 'Пауза' : 'Воспроизвести',
            onPressed: onPlay,
            icon: Icon(playing ? Icons.pause : Icons.play_arrow, size: 28),
            style: IconButton.styleFrom(
              fixedSize: const Size.square(44),
              minimumSize: const Size.square(44),
              maximumSize: const Size.square(44),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              shape: const CircleBorder(),
              backgroundColor: ComparisonUi.primary,
              foregroundColor: Colors.white,
              disabledBackgroundColor: ComparisonUi.primary.withValues(
                alpha: .35,
              ),
              disabledForegroundColor: Colors.white.withValues(alpha: .7),
            ),
          ),
        ),
      );
      Widget seek() => SizedBox(
        height: 48,
        child: SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 4,
            activeTrackColor: ComparisonUi.primary,
            inactiveTrackColor: ComparisonUi.line,
            thumbColor: ComparisonUi.primary,
            overlayColor: ComparisonUi.primary.withValues(alpha: .12),
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
          ),
          child: Slider(
            key: const Key('viewer-seek'),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            value: position.toDouble().clamp(0, duration.toDouble()),
            max: math.max(1, duration).toDouble(),
            label: _time(position),
            onChanged: onSeek,
          ),
        ),
      );
      Widget transport() => SizedBox(
        key: const Key('viewer-transport'),
        height: grid.transportHeight + (grid.transportRows == 2 ? 48 : 0),
        child: grid.transportRows == 1
            ? Row(
                children: [
                  play(),
                  const SizedBox(width: 11),
                  timeField(),
                  const SizedBox(width: 8),
                  Expanded(child: seek()),
                ],
              )
            : Column(
                children: [
                  Row(
                    children: [
                      play(),
                      const SizedBox(width: 11),
                      timeField(),
                      const Spacer(),
                    ],
                  ),
                  seek(),
                ],
              ),
      );
      Widget zoomButton(
        IconData icon,
        String label,
        VoidCallback? action, {
        Widget? glyph,
      }) => IconButton(
        tooltip: label,
        onPressed: action,
        icon: glyph ?? Icon(icon, size: 24),
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(width: 44, height: 48),
        style: IconButton.styleFrom(
          fixedSize: const Size(44, 48),
          minimumSize: const Size(44, 48),
          maximumSize: const Size(44, 48),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          foregroundColor: ComparisonUi.primary,
        ),
      );
      Widget zoomGroup() => SizedBox(
        width: grid.zoomWidth,
        height: 48,
        child: Material(
          color: ComparisonUi.zoomFill,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: ComparisonUi.line),
          ),
          child: Row(
            children: [
              zoomButton(Icons.remove, 'Уменьшить', onZoomOut),
              SizedBox(
                width: grid.zoomValueWidth,
                child: Tooltip(
                  message: '${zoom.toStringAsFixed(1)}×',
                  child: Text(
                    zoomLabel(zoom),
                    key: const Key('viewer-zoom'),
                    style: controlText,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              zoomButton(Icons.add, 'Приблизить', onZoomIn),
              const SizedBox(
                height: 28,
                child: VerticalDivider(
                  width: 1,
                  thickness: 1,
                  color: ComparisonUi.line,
                ),
              ),
              zoomButton(
                Icons.center_focus_strong,
                'Сбросить',
                onReset,
                glyph: const SizedBox.square(
                  dimension: 22,
                  child: CustomPaint(painter: _ResetReticle()),
                ),
              ),
            ],
          ),
        ),
      );
      Widget switchVersion() => SizedBox(
        width: grid.switchWidth,
        height: 48,
        child: FilledButton(
          key: const Key('viewer-switch-version'),
          onPressed: onSwitch,
          style: FilledButton.styleFrom(
            backgroundColor: ComparisonUi.switchFill,
            foregroundColor: ComparisonUi.ink,
            disabledBackgroundColor: ComparisonUi.switchFill.withValues(
              alpha: .6,
            ),
            disabledForegroundColor: ComparisonUi.muted.withValues(alpha: .6),
            padding: const EdgeInsets.symmetric(horizontal: 7),
            minimumSize: const Size(0, 48),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: controlText,
            side: const BorderSide(color: Color(0xffd8e3bd)),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.swap_horiz, size: compact ? 16 : 20),
              SizedBox(width: compact ? 4 : 8),
              Flexible(
                child: Text(
                  version,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      );
      Widget external() => SizedBox(
        width: 45,
        height: 48,
        child: IconButton.outlined(
          key: const Key('viewer-external'),
          onPressed: onExternal,
          tooltip: onExternal == null
              ? 'Внешний просмотр недоступен'
              : 'Открыть во внешнем приложении',
          icon: const Icon(Icons.open_in_new, size: 22),
          style: IconButton.styleFrom(
            fixedSize: const Size(45, 48),
            minimumSize: const Size(45, 48),
            maximumSize: const Size(45, 48),
            padding: EdgeInsets.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            foregroundColor: ComparisonUi.primary,
            side: const BorderSide(color: ComparisonUi.line),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
        ),
      );
      Widget controls() => SizedBox(
        height: grid.controlRows * 48,
        child: grid.controlRows == 1
            ? Row(
                children: [
                  zoomGroup(),
                  const Spacer(),
                  switchVersion(),
                  const SizedBox(width: 8),
                  external(),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  zoomGroup(),
                  Row(children: [switchVersion(), const Spacer(), external()]),
                ],
              ),
      );
      return DecoratedBox(
        key: const Key('viewer-dock'),
        decoration: const BoxDecoration(
          color: ComparisonUi.dock,
          border: Border(top: BorderSide(color: ComparisonUi.line)),
        ),
        child: SafeArea(
          top: false,
          left: false,
          right: false,
          child: SizedBox(
            width: double.infinity,
            height: grid.height,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 15),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (video) ...[transport(), SizedBox(height: grid.gap)],
                  controls(),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _ResetReticle extends CustomPainter {
  const _ResetReticle();
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = ComparisonUi.primary
      ..strokeWidth = 1.7
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    final path = Path()
      ..moveTo(8, 4)
      ..lineTo(4, 4)
      ..lineTo(4, 8)
      ..moveTo(14, 4)
      ..lineTo(18, 4)
      ..lineTo(18, 8)
      ..moveTo(4, 14)
      ..lineTo(4, 18)
      ..lineTo(8, 18)
      ..moveTo(14, 18)
      ..lineTo(18, 18)
      ..lineTo(18, 14);
    canvas.drawPath(path, p);
    canvas.drawCircle(
      const Offset(11, 11),
      1.2,
      Paint()..color = ComparisonUi.primary,
    );
  }

  @override
  bool shouldRepaint(covariant _ResetReticle oldDelegate) => false;
}

class _DockLayout {
  _DockLayout(
    BuildContext context,
    double width,
    TextStyle style,
    bool compact,
    bool video,
  ) {
    final inner = math.max(0.0, width - 32);
    double measure(String value) {
      final p = TextPainter(
        text: TextSpan(text: value, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      final w = p.width;
      p.dispose();
      return w;
    }

    timeWidth = math.min(
      64 * MediaQuery.textScalerOf(context).scale(13) / 13,
      math.max(0, inner - 55),
    );
    transportHeight = math.max(
      48,
      (MediaQuery.textScalerOf(context).scale(13) * 2.1).ceilToDouble(),
    );
    zoomValueWidth = math.min(
      math.max(compact ? 36 : 40, measure('99,9×')),
      math.max(0, inner - 133),
    );
    zoomWidth = 133 + zoomValueWidth;
    switchWidth = math.min(
      math.max(compact ? 100 : 113, measure('Оригинал') + (compact ? 34 : 42)),
      math.max(0, inner - 52),
    );
    transportRows = !video
        ? 0
        : (44 + 11 + timeWidth + 8 + 72 <= inner ? 1 : 2);
    controlRows = zoomWidth + switchWidth + 45 + 8 <= inner ? 1 : 2;
    gap = MediaQuery.sizeOf(context).height < 500 ? 6 : 14;
    height =
        27 +
        (video ? transportHeight + (transportRows == 2 ? 48 : 0) + gap : 0) +
        controlRows * 48;
  }
  late final double timeWidth,
      zoomValueWidth,
      zoomWidth,
      switchWidth,
      height,
      transportHeight,
      gap;
  late final int transportRows, controlRows;
}
