import 'dart:ui' show FontFeature, ImageFilter;

import 'package:flutter/material.dart';

void main() => runApp(const GalleryPreview());

const ink = Color(0xff292b26);
const paper = Color(0xfff4f2eb);
const muted = Color(0xff565d52);
const accent = Color(0xff40604b);
const track = Color(0xffd1d8c9);
const summaryFill = Color(0xffdce5d8);
const summaryRule = Color(0xffb5c3b3);
const selected = Color(0xff1f3027);
const light = Color(0xfffffdf5);
const panelFill = Color(0xffe9ebe2);

class GalleryPreview extends StatelessWidget {
  const GalleryPreview({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'SmartCompressor — галерея',
    theme: ThemeData(fontFamily: 'Arial', scaffoldBackgroundColor: paper),
    home: const Scaffold(body: SafeArea(child: QueuePreview())),
  );
}

enum FileState { compressing, waiting, copy, saved, blocked }

typedef TileData = ({
  String photo,
  String description,
  String? duration,
  FileState state,
});

const List<TileData> files = [
  (
    photo: 'tram',
    description: 'Трамвай на улице Лиссабона',
    duration: '0:42',
    state: FileState.compressing,
  ),
  (
    photo: 'roof',
    description: 'Крыши Лиссабона',
    duration: '0:36',
    state: FileState.waiting,
  ),
  (
    photo: 'tower',
    description: 'Башня Белен',
    duration: null,
    state: FileState.copy,
  ),
  (
    photo: 'bridge',
    description: 'Мост над Тежу',
    duration: '0:28',
    state: FileState.saved,
  ),
  (
    photo: 'tile',
    description: 'Португальская плитка',
    duration: null,
    state: FileState.blocked,
  ),
];

TextStyle textStyle(
  double size, {
  Color color = ink,
  FontWeight weight = FontWeight.w400,
  double height = 1.15,
  double? tracking,
}) => TextStyle(
  fontSize: size,
  color: color,
  fontWeight: weight,
  height: height,
  letterSpacing: tracking ?? 0,
  fontFeatures: const [FontFeature.tabularFigures()],
);

class QueuePreview extends StatelessWidget {
  const QueuePreview({super.key});

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      if (bounds.biggest.isEmpty) return const SizedBox.shrink();
      final width = bounds.maxWidth;
      final compact = width <= 750;
      return SingleChildScrollView(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1192),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                compact ? 15 : 32,
                compact ? 25 : (width >= 1400 ? 70 : 48),
                compact ? 15 : 32,
                compact ? 18 : 24,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _header(compact),
                  SizedBox(height: compact ? 24 : 26),
                  _summary(compact),
                  const SizedBox(height: 18),
                  _categories(compact),
                  SizedBox(height: compact ? 12 : 16),
                  if (width > 900)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: _grid(false, 3)),
                        const SizedBox(width: 34),
                        SizedBox(width: 330, child: _inspector()),
                      ],
                    )
                  else
                    _grid(compact, width <= 330 ? 2 : 3),
                  SizedBox(height: compact ? 25 : 28),
                  _footer(compact),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

Widget _header(bool compact) => Row(
  mainAxisAlignment: MainAxisAlignment.spaceBetween,
  children: [
    Flexible(
      child: Wrap(
        spacing: 10,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            'Очередь',
            style: textStyle(
              compact ? 27 : 32,
              weight: FontWeight.w600,
              tracking: -1.3,
            ),
          ),
          Text(
            '5 файлов',
            style: textStyle(
              compact ? 14 : 17,
              color: muted,
              weight: FontWeight.w600,
            ),
          ),
        ],
      ),
    ),
    const SizedBox(width: 8),
    Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 12 : 17,
        vertical: compact ? 9 : 10,
      ),
      decoration: BoxDecoration(
        color: const Color(0xffebece4),
        border: Border.all(color: const Color(0xffd2d3c8)),
        borderRadius: BorderRadius.circular(24),
        boxShadow: const [
          BoxShadow(
            color: Color(0x082b3025),
            offset: Offset(0, 2),
            blurRadius: 3,
          ),
        ],
      ),
      child: Text('Ⅱ Пауза', style: textStyle(compact ? 12 : 16)),
    ),
  ],
);

Widget _summary(bool compact) {
  final saved = _metric(
    'Уже сэкономлено',
    '420 МБ',
    compact ? 34 : 36,
    compact,
    color: selected,
  );
  final expected = _metric(
    'Ещё ожидается',
    '1,18 ГБ',
    compact ? 23 : 36,
    compact,
  );
  final remaining = _metric(
    'До конца сжатия',
    '≈ 4 мин',
    compact ? 23 : 36,
    compact,
  );
  return Container(
    padding: EdgeInsets.all(compact ? 16 : 24),
    decoration: BoxDecoration(
      color: summaryFill,
      borderRadius: BorderRadius.circular(compact ? 20 : 24),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (compact) ...[
          saved,
          const SizedBox(height: 12),
          const Divider(height: 1, thickness: 1, color: summaryRule),
          const SizedBox(height: 12),
          _metricsRow([expected, remaining], 12),
        ] else
          _metricsRow(
            [saved, expected, remaining],
            24,
            firstFlex: 5,
            otherFlex: 4,
          ),
        SizedBox(height: compact ? 12 : 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(
              child: Text('Сжатие очереди', style: textStyle(13, color: muted)),
            ),
            Text('54%', style: textStyle(13, weight: FontWeight.w700)),
          ],
        ),
        const SizedBox(height: 6),
        Semantics(
          label: 'Сжатие очереди',
          value: '54%',
          child: Container(
            height: 8,
            decoration: BoxDecoration(
              color: track,
              borderRadius: BorderRadius.circular(7),
            ),
            alignment: Alignment.centerLeft,
            child: FractionallySizedBox(
              widthFactor: .54,
              heightFactor: 1,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: accent,
                  borderRadius: BorderRadius.circular(7),
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

Widget _metricsRow(
  List<Widget> metrics,
  double gap, {
  int firstFlex = 1,
  int otherFlex = 1,
}) => IntrinsicHeight(
  child: Row(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(flex: firstFlex, child: metrics.first),
      for (final metric in metrics.skip(1)) ...[
        SizedBox(width: gap),
        Expanded(
          flex: otherFlex,
          child: Container(
            padding: EdgeInsets.only(left: gap),
            decoration: const BoxDecoration(
              border: Border(left: BorderSide(color: summaryRule)),
            ),
            child: metric,
          ),
        ),
      ],
    ],
  ),
);

Widget _metric(
  String label,
  String value,
  double size,
  bool compact, {
  Color color = ink,
}) => Column(
  crossAxisAlignment: CrossAxisAlignment.start,
  mainAxisSize: MainAxisSize.min,
  children: [
    Text(
      label,
      style: textStyle(
        compact ? 12 : 14,
        color: muted,
        height: compact ? 1.45 : 1.4,
      ),
    ),
    const SizedBox(height: 6),
    Text(
      value,
      style: textStyle(
        size,
        color: color,
        weight: FontWeight.w700,
        tracking: compact ? -1 : -1.2,
        height: 1.12,
      ),
    ),
  ],
);

Widget _categories(bool compact) {
  const labels = ['Все', 'В работе', 'Требует действия', 'Сохранено'];
  const counts = ['5', '2', '2', '1'];
  return Wrap(
    spacing: compact ? 2 : 6,
    runSpacing: compact ? 2 : 6,
    children: [
      for (var i = 0; i < labels.length; i++)
        Container(
          constraints: BoxConstraints(minHeight: compact ? 36 : 38),
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 6 : 12,
            vertical: 6,
          ),
          decoration: BoxDecoration(
            color: i == 0 ? selected : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                labels[i],
                style: textStyle(
                  compact ? 12 : 16,
                  color: i == 0 ? light : muted,
                ),
              ),
              SizedBox(width: compact ? 4 : 7),
              Text(
                counts[i],
                style: textStyle(
                  compact ? 12 : 16,
                  color: i == 0 ? summaryFill : muted,
                ),
              ),
            ],
          ),
        ),
    ],
  );
}

Widget _grid(bool compact, int columns) => LayoutBuilder(
  builder: (context, bounds) {
    final gap = compact ? 9.0 : 12.0;
    final width = (bounds.maxWidth - gap * (columns - 1)) / columns;
    return Wrap(
      spacing: gap,
      runSpacing: gap,
      children: [
        for (final file in files)
          SizedBox(width: width, child: _tile(file, compact)),
      ],
    );
  },
);

Widget _tile(TileData file, bool compact) {
  final height = compact ? 27.0 : 30.0;
  final inset = compact ? 6.0 : 8.0;
  final radius = compact ? 12.0 : 17.0;
  final active = file.state == FileState.compressing;
  final status = switch (file.state) {
    FileState.compressing => 'Сжимается, 68%',
    FileState.waiting => 'В очереди',
    FileState.copy => 'Копия ждёт сохранения, меньше на 70%',
    FileState.saved => 'Сохранено, меньше на 70%',
    FileState.blocked => 'Исходник недоступен',
  };
  final duration = file.duration;
  return Semantics(
    image: true,
    label: [file.description, status, ?duration].join(', '),
    child: ExcludeSemantics(
      child: AspectRatio(
        key: ValueKey('tile-${file.photo}'),
        aspectRatio: compact ? 1 / 1.12 : 1 / 1.2,
        child: Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.none,
          children: [
            if (active)
              Positioned.fill(
                left: -5,
                right: -5,
                top: -5,
                bottom: -5,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(radius + 5),
                    border: Border.all(
                      color: const Color(0xff546650),
                      width: 2,
                    ),
                  ),
                ),
              ),
            DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(radius),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x19222a20),
                    offset: Offset(0, 3),
                    blurRadius: 7,
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(radius),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _photo(file.photo),
                    Positioned(
                      top: inset,
                      left: inset,
                      child: _badge(
                        key: ValueKey('media-${file.photo}'),
                        height: height,
                        background: const Color(0xb81e251b),
                        border: const Color(0x36ffffff),
                        blur: 8,
                        width: duration == null ? height : null,
                        child: duration == null
                            ? const Icon(
                                Icons.image_outlined,
                                size: 13,
                                color: Colors.white,
                              )
                            : Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.play_arrow_outlined,
                                    size: 11,
                                    color: Colors.white,
                                  ),
                                  const SizedBox(width: 1),
                                  Text(
                                    duration,
                                    style: textStyle(
                                      compact ? 9 : 11,
                                      color: Colors.white,
                                    ),
                                  ),
                                ],
                              ),
                      ),
                    ),
                    Positioned(
                      left: inset,
                      bottom: inset,
                      right: active ? inset : null,
                      child: _statusBadge(file, compact, height),
                    ),
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border(
                          top: BorderSide(color: Color(0xadffffff)),
                          left: BorderSide(color: Color(0x5cffffff)),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

Widget _statusBadge(TileData file, bool compact, double height) {
  final key = ValueKey('status-${file.photo}');
  switch (file.state) {
    case FileState.compressing:
      return _badge(
        key: key,
        height: height,
        background: const Color(0x9919231c),
        border: const Color(0x5cffffff),
        blur: 7,
        padding: EdgeInsets.zero,
        child: Stack(
          fit: StackFit.expand,
          children: [
            const FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: .68,
              child: ColoredBox(color: Color(0x4af4f2eb)),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: EdgeInsets.only(left: compact ? 6 : 7),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.south_east,
                      size: compact ? 11 : 12,
                      color: Colors.white,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      '68%',
                      style: textStyle(compact ? 11 : 12, color: Colors.white),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    case FileState.copy:
    case FileState.saved:
      final saved = file.state == FileState.saved;
      return _badge(
        key: key,
        height: height,
        background: saved ? const Color(0xff2e4635) : const Color(0xffe5eec9),
        child: Text(
          '−70%',
          style: textStyle(
            compact ? 20 : 24,
            color: saved ? light : const Color(0xff213321),
            weight: FontWeight.w600,
            tracking: -1,
          ),
        ),
      );
    case FileState.waiting:
    case FileState.blocked:
      return _badge(
        key: key,
        height: height,
        width: height,
        background: const Color(0xe8f4f2eb),
        child: file.state == FileState.waiting
            ? const Icon(Icons.schedule_outlined, size: 15, color: ink)
            : Text('!', style: textStyle(15)),
      );
  }
}

Widget _badge({
  required Key key,
  required double height,
  required Color background,
  required Widget child,
  double? width,
  Color? border,
  double? blur,
  EdgeInsets padding = const EdgeInsets.symmetric(horizontal: 6),
}) {
  final content = Container(
    width: width,
    height: height,
    padding: width == null ? padding : EdgeInsets.zero,
    decoration: BoxDecoration(
      color: background,
      border: border == null ? null : Border.all(color: border),
    ),
    child: Center(widthFactor: 1, heightFactor: 1, child: child),
  );
  return ClipRRect(
    key: key,
    borderRadius: BorderRadius.circular(7),
    child: blur == null
        ? content
        : BackdropFilter(
            filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
            child: content,
          ),
  );
}

Widget _photo(String name) => Image.asset(
  'assets/$name.webp',
  fit: BoxFit.cover,
  excludeFromSemantics: true,
);

Widget _inspector() => Container(
  key: const ValueKey('inspector'),
  padding: const EdgeInsets.all(15),
  decoration: BoxDecoration(
    color: panelFill,
    borderRadius: BorderRadius.circular(22),
    border: Border.all(color: const Color(0xffd9ddcf)),
    boxShadow: const [
      BoxShadow(color: Color(0x0a37412b), offset: Offset(0, 9), blurRadius: 24),
    ],
  ),
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SizedBox(
        height: 244,
        width: double.infinity,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: _photo('tram'),
        ),
      ),
      const SizedBox(height: 19),
      Text('Видео · 0:42', style: textStyle(12, color: muted)),
      const SizedBox(height: 7),
      Text(
        'Сжимается',
        style: textStyle(22, weight: FontWeight.w500, tracking: -.5),
      ),
      const SizedBox(height: 15),
      Text(
        'VID_20261028_184538.mp4',
        style: textStyle(
          11,
          color: muted,
          height: 1.5,
        ).copyWith(fontFamily: 'monospace'),
      ),
      const SizedBox(height: 20),
      _spec('Оригинал', '900 МБ'),
      _spec('Оценка копии', '270 МБ'),
      _spec('Разница', '−630 МБ · 70%'),
      const SizedBox(height: 15),
      Text(
        'Оригинал остаётся на месте.',
        style: textStyle(12, color: muted, height: 1.5),
      ),
    ],
  ),
);

Widget _spec(String label, String value) => Container(
  decoration: const BoxDecoration(
    border: Border(top: BorderSide(color: Color(0xffcfd5c6))),
  ),
  padding: const EdgeInsets.symmetric(vertical: 12),
  child: Row(
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    children: [
      Flexible(child: Text(label, style: textStyle(13))),
      const SizedBox(width: 8),
      Text(value, style: textStyle(13, weight: FontWeight.w500)),
    ],
  ),
);

Widget _footer(bool compact) {
  final style = textStyle(compact ? 10 : 11, color: muted, height: 1.5);
  return Container(
    decoration: const BoxDecoration(
      border: Border(top: BorderSide(color: Color(0xffdddcd1))),
    ),
    padding: const EdgeInsets.only(top: 17),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: compact
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      children: [
        Flexible(
          flex: 3,
          child: Text(
            'Оригиналы сохранены.\nЭкономия — разница в размере копий.',
            style: style,
          ),
        ),
        const SizedBox(width: 15),
        Flexible(
          flex: 2,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'Демо: следующий шаг →',
              textAlign: TextAlign.end,
              style: style.copyWith(decoration: TextDecoration.underline),
            ),
          ),
        ),
      ],
    ),
  );
}
