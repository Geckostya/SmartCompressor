/// Measured facts only: no paths, metadata values, credentials or requested settings.
class MediaFacts {
  MediaFacts._(this.values);

  final Map<String, Object> values;

  factory MediaFacts.fromJson(Object? raw) {
    if (raw is! Map ||
        raw['schema'] != 1 ||
        !const {'image/jpeg', 'video/mp4'}.contains(raw['mime'])) {
      throw const FormatException('Invalid media facts');
    }
    final clean = <String, Object>{'schema': 1, 'mime': raw['mime'] as String};
    for (final key in ['width', 'height', 'encodedWidth', 'encodedHeight']) {
      final value = raw[key];
      if (value is! int || value <= 0 || value > 1000000) {
        throw const FormatException('Invalid media dimensions');
      }
      clean[key] = value;
    }
    for (final key in ['hasAudio', 'hasDate', 'hasLocation']) {
      final value = raw[key];
      if (value is! bool) throw const FormatException('Invalid media presence');
      clean[key] = value;
    }
    for (final key in [
      'durationMs',
      'frameCount',
      'videoBitrateBps',
      'overallBitrateBps',
      'videoDataBitrateBps',
      'audioDataBitrateBps',
      'audioChannels',
      'audioSampleRate',
      'audioBitrateBps',
      'bitDepth',
    ]) {
      final value = raw[key];
      if (value == null) continue;
      if (value is! int || value <= 0 || value > 1000000000000) {
        throw const FormatException('Invalid measured media value');
      }
      clean[key] = value;
    }
    for (final key in ['nominalFrameRate', 'pixelAspectRatio']) {
      final value = raw[key];
      if (value == null) continue;
      if (value is! num || !value.isFinite || value <= 0) {
        throw const FormatException('Invalid media ratio');
      }
      clean[key] = value.toDouble();
    }
    final rotation = raw['rotation'];
    if (rotation != null) {
      if (rotation is! int || !const {0, 90, 180, 270}.contains(rotation)) {
        throw const FormatException('Invalid media rotation');
      }
      clean['rotation'] = rotation;
    }
    final orientation = raw['exifOrientation'];
    if (orientation != null) {
      if (orientation is! int || orientation < 1 || orientation > 8) {
        throw const FormatException('Invalid EXIF orientation');
      }
      clean['exifOrientation'] = orientation;
    }
    final conflict = raw['colorTagsConflict'];
    if (conflict != null) {
      if (conflict is! bool) {
        throw const FormatException('Invalid color consistency');
      }
      clean['colorTagsConflict'] = conflict;
    }
    final extra = raw['hasExtraExif'];
    if (extra != null) {
      if (extra is! bool) throw const FormatException('Invalid EXIF presence');
      clean['hasExtraExif'] = extra;
    }
    const labels = {
      'videoCodec': {'video/avc', 'video/hevc'},
      'audioCodec': {'audio/mp4a-latm', 'audio/mpeg'},
      'colorSpace': {'srgb', 'bt709', 'bt601', 'bt601-pal', 'bt601-ntsc'},
      'colorRange': {'full', 'limited'},
      'colorTransfer': {'linear', 'sdr'},
    };
    for (final entry in labels.entries) {
      final value = raw[entry.key];
      if (value == null) continue;
      if (!entry.value.contains(value)) {
        throw const FormatException('Invalid media color');
      }
      clean[entry.key] = value as String;
    }
    return MediaFacts._(Map.unmodifiable(clean));
  }

  static MediaFacts? stored(Object? raw) {
    try {
      return MediaFacts.fromJson(raw);
    } on FormatException {
      return null;
    }
  }

  static Map<String, Object>? capture(Object? raw) =>
      raw == null ? null : MediaFacts.fromJson(raw).values;

  int? integer(String key) => values[key] as int?;
  double? decimal(String key) => (values[key] as num?)?.toDouble();
  bool? flag(String key) => values[key] as bool?;
  String? text(String key) => values[key] as String?;
  String get mime => text('mime')!;
  String get videoCodecLabel => switch (text('videoCodec')) {
    'video/avc' => 'H.264',
    'video/hevc' => 'HEVC/H.265',
    _ => 'кодек не указан',
  };
}

typedef MediaProperty = ({String label, String value});

String mediaNumber(num value, [int digits = 2]) =>
    value.toStringAsFixed(digits).replaceAll('.', ',');

String mediaDuration(int? ms) =>
    ms == null ? 'неизвестна' : '${mediaNumber(ms / 1000, 3)} с';

String mediaBytes(int? bytes) => bytes == null ? 'неизвестен' : '$bytes байт';

List<MediaProperty> measuredProperties(MediaFacts facts) {
  String number(String key, [String suffix = '']) => facts.integer(key) == null
      ? 'неизвестно'
      : '${facts.integer(key)}$suffix';
  String presence(String key) => facts.flag(key) == true ? 'есть' : 'нет';
  const colors = {
    'srgb': 'sRGB',
    'bt709': 'BT.709',
    'bt601': 'BT.601',
    'bt601-pal': 'BT.601 PAL',
    'bt601-ntsc': 'BT.601 NTSC',
    'full': 'полный',
    'limited': 'ограниченный',
    'linear': 'линейная',
    'sdr': 'SDR',
  };
  String color(String key) => colors[facts.text(key)] ?? 'не указан';
  final video = facts.mime == 'video/mp4';
  return [
    (label: 'Формат', value: video ? 'MP4 · ${facts.videoCodecLabel}' : 'JPEG'),
    (
      label: 'Размер отображения',
      value: '${facts.integer('width')}×${facts.integer('height')}',
    ),
    (
      label: 'Пиксели файла',
      value:
          '${facts.integer('encodedWidth')}×${facts.integer('encodedHeight')}',
    ),
    if (video) ...[
      (label: 'Поворот', value: number('rotation', '°')),
      (
        label: 'Длительность',
        value: mediaDuration(facts.integer('durationMs')),
      ),
      (label: 'Кадров', value: number('frameCount')),
      (
        label: 'Номинальная частота дорожки',
        value: facts.decimal('nominalFrameRate') == null
            ? 'не указана'
            : '${mediaNumber(facts.decimal('nominalFrameRate')!)} кадр/с',
      ),
      if (facts.integer('frameCount') != null &&
          facts.integer('durationMs') != null)
        (
          label: 'Средняя по числу кадров и длительности',
          value:
              '${mediaNumber(facts.integer('frameCount')! * 1000 / facts.integer('durationMs')!)} кадр/с',
        ),
      (
        label: 'Пропорция пикселя при отображении',
        value: facts.decimal('pixelAspectRatio') == null
            ? 'неизвестна'
            : mediaNumber(facts.decimal('pixelAspectRatio')!, 4),
      ),
      (
        label: 'Видеобитрейт дорожки',
        value: number('videoBitrateBps', ' бит/с'),
      ),
      (
        label: 'Средний битрейт видеоданных',
        value: number('videoDataBitrateBps', ' бит/с'),
      ),
      (
        label: 'Общий битрейт контейнера',
        value: number('overallBitrateBps', ' бит/с'),
      ),
      (
        label: 'Звук',
        value: facts.flag('hasAudio') == true
            ? switch (facts.text('audioCodec')) {
                'audio/mp4a-latm' => 'AAC',
                'audio/mpeg' => 'MP3',
                _ => 'кодек не указан',
              }
            : 'нет',
      ),
      if (facts.integer('bitDepth') case final depth?)
        (label: 'Глубина цвета', value: '$depth бит'),
      if (facts.flag('hasAudio') == true) ...[
        (label: 'Каналов звука', value: number('audioChannels')),
        (label: 'Частота звука', value: number('audioSampleRate', ' Гц')),
        (
          label: 'Битрейт звуковой дорожки',
          value: number('audioBitrateBps', ' бит/с'),
        ),
        (
          label: 'Средний битрейт звуковых данных',
          value: number('audioDataBitrateBps', ' бит/с'),
        ),
      ],
      if (facts.flag('colorTagsConflict') == true)
        (
          label: 'Цветовые теги',
          value:
              'MP4 и видеопоток различаются. Показана интерпретация Android.',
        ),
      (label: 'Диапазон цвета', value: color('colorRange')),
      (label: 'Передача яркости', value: color('colorTransfer')),
    ] else
      (label: 'Ориентация EXIF', value: number('exifOrientation')),
    (label: 'Цвет', value: color('colorSpace')),
    (
      label: video ? 'Поле даты MP4' : 'Дата съёмки в метаданных',
      value: presence('hasDate'),
    ),
    (
      label: video ? 'Поле геометки MP4' : 'Геометка в метаданных',
      value: presence('hasLocation'),
    ),
  ];
}
